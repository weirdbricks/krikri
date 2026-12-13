require "json"
require "base64"

module Krikri
  module PluginHelpers
    # DockerLogin - the credential-store half of community.docker's
    # docker_login, ported from the collection's vendored SDK so krikri
    # never depends on the docker CLI or a real registry (issue #2569:
    # once the daemon accepted the credentials the module's own
    # store/erase paths are pure client-side file and helper handling).
    #
    # Everything here mirrors docker_login.py + _api/auth.py +
    # _api/credentials/{store,errors}.py + _api/utils/config.py at the
    # pinned community.docker 5.2.1: config-file discovery, auths
    # parsing (base64 "user:pass" under auths[<registry>]), the
    # credential-helper Store, and DockerFileStore's JSON rewrite. The
    # one place a value is rendered differently is the config file
    # itself: Python's json.dumps(indent=4, sort_keys=True,
    # ensure_ascii=True), which #python_json_dumps reproduces byte for
    # byte because the file is part of the module's observable result.
    module DockerLogin
      DEFAULT_REGISTRY_URL = "https://index.docker.io/v1/"
      DEFAULT_CONFIG_PATH  = "~/.docker/config.json"
      # _api/auth.py's hub aliases. The default endpoint, the bare names
      # and any URL whose host resolves to one of them are the same
      # registry to resolve_authconfig, which is why a stored
      # "https://index.docker.io/v1/" entry answers a "docker.io" login.
      INDEX_NAME     = "docker.io"
      INDEX_URL      = "https://index.docker.io/v1/"
      TOKEN_USERNAME = "<token>"
      # _api/credentials/constants.py's helper executable prefix.
      PROGRAM_PREFIX = "docker-credential-"

      # _api/auth.py's InvalidConfigFile: a malformed auths entry aborts
      # the whole load (parse_auth(raise_on_error=True)).
      class InvalidConfigFile < Exception
      end

      # The credential store's own exception family
      # (_api/credentials/errors.py). StoreError covers both a helper
      # that failed and one that isn't installed; CredentialsNotFound is
      # the "no entry" answer DockerFileStore.get/store.get convert into
      # their not-found result.
      class StoreError < Exception
      end

      class CredentialsNotFound < StoreError
      end

      class InitializationError < StoreError
      end

      # auth.py wraps a StoreError from _resolve_authconfig_credstore in
      # DockerException("Credentials store error: <text>"), which is what
      # a login failure quotes. Kept distinct so the plugin can print
      # real's wrapper text without pretending it is a bare StoreError.
      class CredentialsStoreError < Exception
      end

      # decode_auth's Python errors: base64's own binascii message for a
      # bad payload, or the unpack ValueError when the decoded text has
      # no "user:pass" colon (both are quoted verbatim by the module).
      class AuthDecodeError < Exception
      end

      record Credentials, username : String, secret : String

      # Python json.dumps(value, indent=4, sort_keys=True) - the exact
      # rendering DockerFileStore._write puts on disk (ensure_ascii
      # defaults to True, so non-ASCII is escaped too). JSON semantics
      # are otherwise identical: sorted keys, a 4-column indent and no
      # trailing newline.
      def self.python_json_dumps(value : JSON::Any) : String
        String.build { |io| write_python_json(io, value, 0) }
      end

      private def self.write_python_json(io : IO, value : JSON::Any, depth : Int32) : Nil
        case raw = value.raw
        when Hash(String, JSON::Any)
          write_python_json_object(io, raw, depth)
        when Array(JSON::Any)
          write_python_json_array(io, raw, depth)
        when Nil
          io << "null"
        when Bool
          io << (raw ? "true" : "false")
        when Int64, Int32
          io << raw
        when Float64
          # Python's float repr, except for exponent spellings ("1e+20"
          # vs Crystal's "1.0e+20"); docker config files carry no
          # numbers large enough to reach that branch.
          io << raw
        when String
          write_python_json_string(io, raw)
        else
          io << value.to_s.to_json
        end
      end

      private def self.write_python_json_object(io : IO, raw : Hash(String, JSON::Any), depth : Int32) : Nil
        if raw.empty?
          io << "{}"
          return
        end
        io << '{'
        raw.to_a.sort_by(&.[0]).each_with_index do |(key, item), index|
          io << ',' if index > 0
          io << '\n'
          io << " " * (4 * (depth + 1))
          write_python_json_string(io, key)
          io << ": "
          write_python_json(io, item, depth + 1)
        end
        io << '\n' << " " * (4 * depth) << '}'
      end

      private def self.write_python_json_array(io : IO, raw : Array(JSON::Any), depth : Int32) : Nil
        if raw.empty?
          io << "[]"
          return
        end
        io << '['
        raw.each_with_index do |item, index|
          io << ',' if index > 0
          io << '\n'
          io << " " * (4 * (depth + 1))
          write_python_json(io, item, depth + 1)
        end
        io << '\n' << " " * (4 * depth) << ']'
      end

      # json.encoder.py_encode_basestring_ascii: quote/backslash escapes,
      # the short control escapes, \u00XX for every other C0 byte and
      # \uXXXX (surrogate pairs above the BMP) for non-ASCII text.
      private def self.write_python_json_string(io : IO, value : String) : Nil
        io << '"'
        value.each_char do |char|
          case char
          when '"'  then io << "\\\""
          when '\\' then io << "\\\\"
          when '\n' then io << "\\n"
          when '\r' then io << "\\r"
          when '\t' then io << "\\t"
          when '\b' then io << "\\b"
          when '\f' then io << "\\f"
          else
            code = char.ord
            if code < 0x20 || code > 0x7e
              if code > 0xffff
                rest = code - 0x10000
                io << "\\u" << (0xd800 + (rest >> 10)).to_s(16).rjust(4, '0')
                io << "\\u" << (0xdc00 + (rest & 0x3ff)).to_s(16).rjust(4, '0')
              else
                io << "\\u" << code.to_s(16).rjust(4, '0')
              end
            else
              io << char
            end
          end
        end
        io << '"'
      end

      # _api/auth.py's decode_auth: base64 text split on the FIRST colon.
      # Python's b64decode(validate=False) ignores characters outside the
      # alphabet, so a payload like "!!!!" decodes to "" and then fails
      # the unpack, which is why the malformed-entry messages below are
      # the ValueError wording rather than a base64 one.
      def self.decode_auth(auth : String) : {String, String}
        cleaned = auth.gsub(/[^A-Za-z0-9+\/=]/, "")
        if cleaned.size % 4 == 1
          raise AuthDecodeError.new("Invalid base64-encoded string: number of data characters (#{cleaned.size}) cannot be 1 more than a multiple of 4")
        end
        decoded = begin
          Base64.decode_string(cleaned)
        rescue
          raise AuthDecodeError.new("Incorrect padding")
        end
        # Python decodes the base64 bytes as UTF-8; an invalid sequence
        # surfaces as a UnicodeDecodeError whose str() names the first
        # bad byte and its position.
        unless decoded.valid_encoding?
          decoded.bytes.each_with_index do |byte, index|
            next if byte < 0x80
            next if (byte & 0xe0) == 0xc0 || (byte & 0xf0) == 0xe0 || (byte & 0xf8) == 0xf0
            raise AuthDecodeError.new("'utf-8' codec can't decode byte 0x#{byte.to_s(16).rjust(2, '0')} in position #{index}: invalid start byte")
          end
        end
        login, separator, password = decoded.partition(':')
        raise AuthDecodeError.new("not enough values to unpack (expected 2, got 1)") if separator.empty?
        {login, password}
      end

      # _api/utils/config.py's find_config_file: the explicit path first,
      # then DOCKER_CONFIG, then ~/.docker/config.json, then the legacy
      # ~/.dockercfg - the first one that exists wins.
      def self.find_config_file(config_path : String?, home : String? = nil) : String?
        candidates = [] of String
        candidates << config_path if config_path
        if config_dir = ENV["DOCKER_CONFIG"]?
          candidates << File.join(config_dir, "config.json") unless config_dir.empty?
        end
        if home
          candidates << File.join(home, ".docker", "config.json")
          candidates << File.join(home, ".dockercfg")
        end
        candidates.find { |path| File.exists?(path) }
      end

      # _api/utils/config.py's _load_legacy_config: the pre-1.11
      # "key = value" auth file. Any malformed line aborts the whole
      # parse and leaves the config empty, exactly like the bare
      # IndexError/InvalidConfigFile the Python helper catches.
      private def self.load_legacy_config(config_file : String) : AuthConfig
        values = [] of String
        File.read_lines(config_file).each do |line|
          parts = line.strip.split(" = ", 2)
          raise InvalidConfigFile.new("invalid legacy config line") if parts.size < 2
          values << parts[1]
        end
        raise InvalidConfigFile.new("Invalid or empty configuration file!") if values.size < 2
        username, password = decode_auth(values[0])
        auths = {} of String => Hash(String, JSON::Any)
        auths[INDEX_NAME] = parsed_entry(username, password, JSON::Any.new(values[1]), INDEX_URL)
        AuthConfig.new(auths: auths)
      rescue
        AuthConfig.new
      end

      private def self.parsed_entry(username : String, password : String, email : JSON::Any?, serveraddress : String) : Hash(String, JSON::Any)
        entry = {} of String => JSON::Any
        entry["username"] = JSON::Any.new(username)
        entry["password"] = JSON::Any.new(password)
        entry["email"] = email || JSON::Any.new(nil)
        entry["serveraddress"] = JSON::Any.new(serveraddress)
        entry
      end

      # AuthConfig.parse_auth: the DECODED view of the auths section
      # (lower-case username/password/email/serveraddress), an
      # IdentityToken entry, or an empty dict for a helper-managed entry.
      def self.parse_auth(entries : JSON::Any?, raise_on_error : Bool = true) : Hash(String, Hash(String, JSON::Any))
        parsed = {} of String => Hash(String, JSON::Any)
        table = entries.as_h?
        return parsed unless table
        table.each do |registry, entry|
          fields = entry.as_h?
          unless fields
            raise InvalidConfigFile.new("Invalid configuration for registry #{registry}") if raise_on_error
            return {} of String => Hash(String, JSON::Any)
          end
          if token = fields["identitytoken"]?
            parsed[registry] = {"IdentityToken" => token}
            next
          end
          auth = fields["auth"]?
          unless auth
            parsed[registry] = {} of String => JSON::Any
            next
          end
          username, password = decode_auth(auth.as_s? || auth.to_s)
          parsed[registry] = parsed_entry(username, password, fields["email"]?, registry)
        end
        parsed
      end

      # AuthConfig.load_config: explicit config_path, else the default
      # discovery chain. A JSON load failure falls back to the legacy
      # format; a missing/invalid file is an empty config, not an error.
      def self.load_config(config_path : String?, home : String? = nil) : AuthConfig
        config_file = find_config_file(config_path, home)
        return AuthConfig.new unless config_file
        config = begin
          JSON.parse(File.read(config_file)).as_h
        rescue
          nil
        end
        return load_legacy_config(config_file) unless config
        AuthConfig.from_raw(config)
      end

      # convert_to_hostname + resolve_index_name: the host part without a
      # scheme/path, with the legacy index host folded onto docker.io.
      def self.resolve_index_name(name : String) : String
        hostname = name.gsub("http://", "").gsub("https://", "").split('/', 2)[0]
        hostname == "index.#{INDEX_NAME}" ? INDEX_NAME : hostname
      end

      # get_credential_store: credHelpers[registry] wins over credsStore,
      # with the hub's name normalized to the full legacy URL first.
      def self.credential_store_name(config : AuthConfig, registry : String?) : String?
        key = registry
        key = INDEX_URL if key.nil? || key.empty? || key == INDEX_NAME
        config.cred_helpers[key]? || config.creds_store
      end

      # OSError's Python str(): [Errno 13] Permission denied: '<path>'.
      def self.os_error_text(ex : File::Error, path : String) : String
        errno = ex.os_error.try(&.value)
        strerror = ex.os_error.try(&.message) || ex.message || "I/O error"
        errno ? "[Errno #{errno}] #{strerror}: '#{path}'" : "#{strerror}: '#{path}'"
      end

      # Python truthiness of a decoded JSON value: DockerFileStore.get
      # treats a falsey entry ({} for a helper-managed registry, null)
      # as "no credentials", not as a malformed one.
      def self.python_truthy?(value : JSON::Any?) : Bool
        case raw = value.try(&.raw)
        when Nil     then false
        when Bool    then raw
        when Int64   then raw != 0
        when Float64 then raw != 0.0
        when String  then !raw.empty?
        when Array   then !raw.empty?
        when Hash    then !raw.empty?
        else              true
        end
      end

      # AuthConfig: the subset of the parsed docker config the module
      # reads. `auths` is parse_auth's output; the raw top-level keys
      # (credsStore/credHelpers) decide which credential store answers.
      class AuthConfig
        getter auths : Hash(String, Hash(String, JSON::Any))
        getter creds_store : String?
        getter cred_helpers : Hash(String, String)
        @stores = {} of String => CredentialStore

        def initialize(@auths = {} of String => Hash(String, JSON::Any),
                       @creds_store = nil,
                       @cred_helpers = {} of String => String)
        end

        # AuthConfig.load_config's top-level branch order: auths, then
        # credsStore, then credHelpers; if none of those keys exists the
        # file itself is parsed as an auth-only dict (legacy behaviour).
        def self.from_raw(config : Hash(String, JSON::Any)) : AuthConfig
          auths = {} of String => Hash(String, JSON::Any)
          if raw_auths = config["auths"]?
            if raw_auths.as_h?
              auths = DockerLogin.parse_auth(raw_auths, raise_on_error: true)
            end
          end
          creds_store = config["credsStore"]?.try(&.as_s?)
          helpers = {} of String => String
          config["credHelpers"]?.try(&.as_h?).try &.each do |registry, name|
            if text = name.as_s?
              helpers[registry] = text
            end
          end
          configed = AuthConfig.new(auths: auths, creds_store: creds_store, cred_helpers: helpers)
          return configed unless configed.empty?
          # None of the auth-related keys was present: the file itself is
          # the auths section (the pre-1.11 layout).
          AuthConfig.new(auths: DockerLogin.parse_auth(JSON::Any.new(config), raise_on_error: false))
        end

        def empty? : Bool
          @auths.empty? && @creds_store.nil? && @cred_helpers.empty?
        end

        # add_auth keeps the parsed view the module's in-memory config
        # carries after a successful POST /auth; nothing reads it back
        # before exit, but keeping it makes the resolver faithful.
        def add_auth(registry : String, data : Hash(String, JSON::Any)) : Nil
          @auths[registry] = data
        end

        # AuthConfig.resolve_authconfig: the credential store answers
        # first when configured, then the auths dict by normalized name.
        def resolve_authconfig(registry : String?) : Hash(String, JSON::Any)?
          if store_name = DockerLogin.credential_store_name(self, registry)
            store_registry = registry.nil? || registry.empty? || registry == INDEX_NAME ? INDEX_URL : registry
            cfg = resolve_authconfig_credstore(store_registry, store_name)
            return cfg if cfg
          end
          name = registry && !registry.empty? ? DockerLogin.resolve_index_name(registry) : INDEX_NAME
          if matched = @auths[name]?
            return matched
          end
          @auths.each do |auth_key, auth_entry|
            return auth_entry if DockerLogin.resolve_index_name(auth_key) == name
          end
          nil
        end

        private def resolve_authconfig_credstore(registry : String, store_name : String) : Hash(String, JSON::Any)?
          # The Store is built OUTSIDE the rescue: an uninstalled helper
          # raises InitializationError there and real lets that StoreError
          # escape unwrapped ("docker-credential-x not installed ..."),
          # while a failing get() is reworded under "Credentials store
          # error:".
          store = store_for(store_name)
          credentials = begin
            store.get(registry)
          rescue CredentialsNotFound
            return nil
          rescue ex : StoreError
            raise CredentialsStoreError.new("Credentials store error: #{ex.message}")
          end
          result = {} of String => JSON::Any
          result["ServerAddress"] = JSON::Any.new(registry)
          if credentials.username == TOKEN_USERNAME
            result["IdentityToken"] = JSON::Any.new(credentials.secret)
          else
            result["Username"] = JSON::Any.new(credentials.username)
            result["Password"] = JSON::Any.new(credentials.secret)
          end
          result
        end

        private def store_for(name : String) : CredentialStore
          @stores[name] ||= CredentialStore.new(name)
        end
      end

      # _api/credentials/store.py's Store: the docker-credential-<name>
      # executable protocol (get/store/erase with the server on stdin,
      # JSON on stdout).
      class CredentialStore
        getter program : String
        @exe : String?

        def initialize(name : String)
          @program = "#{PROGRAM_PREFIX}#{name}"
          @exe = Process.find_executable(@program)
          unless @exe
            raise InitializationError.new("#{@program} not installed or not available in PATH")
          end
        end

        def get(server : String?) : Credentials
          # Python's `server.encode("utf-8")` on None is an AttributeError
          # crash; only reachable with `registry_url: ~` plus a helper.
          raise StoreError.new("'NoneType' object has no attribute 'encode'") if server.nil?
          output = execute("get", server)
          parsed = JSON.parse(output).as_h? || raise StoreError.new("'Username'")
          username = parsed["Username"]?.try(&.as_s?) || raise StoreError.new("'Username'")
          secret = parsed["Secret"]?.try(&.as_s?) || raise StoreError.new("'Secret'")
          # docker-credential-pass answers an inexistent server with an
          # empty object instead of a nonzero exit.
          if username.empty? && secret.empty?
            raise CredentialsNotFound.new("No matching credentials in #{@program}")
          end
          Credentials.new(username, secret)
        rescue ex : JSON::ParseException
          raise StoreError.new(ex.message || "invalid credential helper output")
        end

        def store(server : String?, username : String, secret : String) : Nil
          raise StoreError.new("'NoneType' object has no attribute 'encode'") if server.nil?
          payload = JSON.build do |json|
            json.object do
              json.field("ServerURL", server)
              json.field("Username", username)
              json.field("Secret", secret)
            end
          end
          execute("store", payload)
        end

        def erase(server : String?) : Nil
          raise StoreError.new("'NoneType' object has no attribute 'encode'") if server.nil?
          execute("erase", server)
        end

        private def execute(subcmd : String, input : String) : String
          exe = @exe || raise StoreError.new("#{@program} not installed or not available in PATH")
          stdout = IO::Memory.new
          status = Process.run(exe, [subcmd], input: IO::Memory.new(input),
            output: stdout, error: Process::Redirect::Inherit)
          unless status.success?
            output = stdout.to_s
            raise CredentialsNotFound.new("No matching credentials in #{@program}") if output.includes?("credentials not found in native keychain")
            raise StoreError.new("Credentials store #{@program} exited with \"#{output.strip}\".")
          end
          stdout.to_s
        rescue File::NotFoundError
          raise StoreError.new("#{@program} not installed or not available in PATH")
        rescue ex : File::Error
          raise StoreError.new("Unexpected OS error \"#{ex.message}\", errno=#{ex.os_error.try(&.value) || 0}")
        end
      end

      # docker_login.py's DockerFileStore: the config file IS the store
      # when no credential helper is configured. _write's
      # json.dumps(indent=4, sort_keys=True) and the 0600-at-creation
      # mode are observably part of the module's result (the file is what
      # a later task sees), so both are reproduced exactly.
      class DockerFileStore
        getter program = "<legacy config>"

        def initialize(@config_path : String)
          @config = {} of String => JSON::Any
          @config["auths"] = JSON::Any.new({} of String => JSON::Any)
          config = begin
            JSON.parse(File.read(@config_path)).as_h
          rescue
            nil
          end
          config.try &.each { |key, value| @config[key] = value }
        end

        # DockerFileStore.get: the RAW auths entry (unlike parse_auth),
        # so "auth" is decoded here. A missing entry is the store's
        # not-found answer; a malformed one raises like Python's
        # KeyError/ValueError (which is an uncaught module crash).
        def get(server : String?) : Credentials
          # Python's auths.get(None) can never match a JSON object key,
          # so a null registry_url is the store's not-found answer.
          raise CredentialsNotFound.new("No matching credentials") if server.nil?
          auths = @config["auths"]?.try(&.as_h?)
          entry = auths.try &.[]?(server)
          raise CredentialsNotFound.new("No matching credentials") unless entry
          raise CredentialsNotFound.new("No matching credentials") unless DockerLogin.python_truthy?(entry)
          fields = entry.as_h? || raise StoreError.new("'auth'")
          auth = fields["auth"]? || raise StoreError.new("'auth'")
          username, password = DockerLogin.decode_auth(auth.as_s? || auth.to_s)
          Credentials.new(username, password)
        end

        def store(server : String?, username : String, password : String) : Nil
          auths = @config["auths"]?.try(&.as_h?)
          unless auths
            auths = {} of String => JSON::Any
            @config["auths"] = JSON::Any.new(auths)
          end
          encoded = Base64.strict_encode("#{username}:#{password}")
          # A None key is json.dumps' "null" string, Python's own
          # rendering of the null registry_url.
          auths[server || "null"] = JSON::Any.new({"auth" => JSON::Any.new(encoded)})
          write
        end

        # erase leaves the config untouched when the entry is absent -
        # DockerFileStore.erase's own guard.
        def erase(server : String?) : Bool
          return false if server.nil?
          auths = @config["auths"]?.try(&.as_h?)
          return false unless auths && auths.has_key?(server)
          auths.delete(server)
          @config["auths"] = JSON::Any.new(auths)
          write
          true
        end

        private def write : Nil
          # Crystal's dirname("config.json") is ".", Python's is "" - and
          # it is the empty string that makes os.makedirs raise.
          directory = @config_path.includes?('/') ? File.dirname(@config_path) : ""
          # os.makedirs('') is Python's [Errno 2] crash for a bare
          # relative config_path ("config.json"), which the module
          # reports as an uncaught exception rather than a fail_json.
          raise StoreError.new("[Errno 2] No such file or directory: ''") if directory.empty?
          content = DockerLogin.python_json_dumps(JSON::Any.new(@config))
          begin
            Dir.mkdir_p(directory) unless Dir.exists?(directory)
          rescue ex : File::Error
            # os.makedirs' OSError names the directory it could not create.
            raise StoreError.new(DockerLogin.os_error_text(ex, directory))
          end
          begin
            # O_CREAT's mode applies only when the file is created; an
            # existing config keeps its own mode (real's os.open semantics).
            File.write(@config_path, content.to_slice, perm: 0o600)
          rescue ex : File::Error
            raise StoreError.new(DockerLogin.os_error_text(ex, @config_path))
          end
        end
      end
    end
  end
end
