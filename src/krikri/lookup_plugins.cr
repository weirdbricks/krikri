require "http/client"
require "uri"
require "base64"
require "./ansible_config"
require "./py_random"
require "./plugin_helpers/crypt_hash"
require "./lookups/file_url"
require "./lookups/file_parse_lookups"
require "./python_lookup_runner"

module Krikri
  # Controller-side lookup plugin helpers shared by every template engine
  # (paths, config defaults, url/sequence/csvfile/ini/password lookups).
  # Plain String in, plain values out, so no engine's value type leaks in.
  module LookupPlugins
    private def self.default_colors : Hash(String, String)
      {
        "COLOR_OK"          => "green",
        "COLOR_CHANGED"     => "yellow",
        "COLOR_SKIP"        => "cyan",
        "COLOR_UNREACHABLE" => "bright red",
        "COLOR_ERROR"       => "red",
        "COLOR_FAILED"      => "red",
        "COLOR_DEBUG"       => "dark gray",
        "COLOR_VERBOSE"     => "blue",
        "COLOR_WARN"        => "bright purple",
      }
    end

    private def self.default_general : Hash(String, String)
      {
        "DEFAULT_BECOME_USER"   => "root",
        "DEFAULT_ROLES_PATH"    => "~/.ansible/roles:/usr/share/ansible/roles:/etc/ansible/roles",
        "DEFAULT_HOST_LIST"     => "/etc/ansible/hosts",
        "RETRY_FILES_SAVE_PATH" => "",
        "DEFAULT_TIMEOUT"       => "10",
        "DEFAULT_FORKS"         => "5",
      }
    end

    # Options ansible's config manager casts to a LIST of paths (base.yml
    # `type: pathspec`): the config lookup hands back the split,
    # home-expanded list, not the colon-joined raw string - real
    # ansible-core 2.19 renders `['/root/.ansible/roles', ...]` for
    # lookup('config', 'DEFAULT_ROLES_PATH') (buluma.multi's "Print out
    # role paths" msg interpolates it).
    private PATHSPEC_CONFIG_OPTIONS = ["DEFAULT_ROLES_PATH"]

    # Options ansible's config manager declares BOOLEAN, mapped to the
    # declared default real answers with when ANSIBLE_<OPTION> is unset
    # (this helper reads the env layer only, like the tables above - no
    # ansible.cfg parser). The config lookup must hand back the
    # cast value, not the option's text: real 2.21.6 renders
    # `lookup('config', 'HOST_KEY_CHECKING')` as the BOOLEAN False under
    # ANSIBLE_HOST_KEY_CHECKING=False, while krikri returned the string
    # "False" - truthy in a `when:` clause. gzm55.local_ssh_known_hosts
    # builds its known-hosts gate from two such lookups
    # (`inv_conn_native_ssh_host_key_cheking or
    # inv_conn_paramiko_ssh_host_key_cheking`), so real ansible skipped
    # the block where krikri failed it with "Conditional result (True)
    # was derived from value of type 'str'" (issue #1730).
    private BOOLEAN_CONFIG_DEFAULTS = {"HOST_KEY_CHECKING" => true}

    # Same for the INTEGER-typed options this helper serves: real's
    # config lookup returns Python ints (DEFAULT_FORKS 5, DEFAULT_TIMEOUT
    # 10), which keeps `| int`-less comparisons and arithmetic working.
    private INTEGER_CONFIG_OPTIONS = ["DEFAULT_FORKS", "DEFAULT_TIMEOUT"]

    # The config lookup's value with ansible's own TYPE casting applied:
    # pathspec options come back as a real JSON array, boolean ones as a
    # real Bool, integer ones as a number, everything else as the plain
    # string. *plugin_kwargs carries the call's `key=value`
    # keyword arguments (strings already unquoted) - `remote_tmp` is only
    # resolvable as a plugin-scoped option (plugin_type/plugin_name), so a
    # bare `lookup('config', 'remote_tmp')` with no plugin kwargs fails with
    # real's own "No config definition exists" (issue #2755) rather than
    # inventing a value.
    def self.ansible_config_typed_value(name : String, plugin_kwargs : Hash(String, String) = {} of String => String) : JSON::Any
      key = name.upcase
      plugin_type = plugin_kwargs["plugin_type"]?.try(&.strip).presence
      plugin_name = plugin_kwargs["plugin_name"]?.try(&.strip).presence
      # Real's plugin-scoped lookup refuses half a plugin identity before it
      # looks anything up ("Both plugin_type and plugin_name are required,
      # cannot use one without the other.").
      if plugin_type.nil? != plugin_name.nil?
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'config' failed: Both plugin_type and plugin_name are required, cannot use one without the other."
        )
      end
      if key == "REMOTE_TMP" && plugin_type
        # 'remote_tmp' is NOT a global ansible.cfg option (real's config
        # lookup fails with "No config definition exists for 'remote_tmp'"
        # unless plugin_type/plugin_name are given) - it only exists per
        # connection/shell plugin, and every shell plugin's default is the
        # same unexpanded '~/.ansible/tmp' (buluma.multi queries the sh
        # shell plugin's). Same resolution the shell plugin's own option
        # follows (env > default; krikri has no ansible.cfg parser to
        # consult the ini key in between).
        return JSON::Any.new(ENV["ANSIBLE_REMOTE_TMP"]? || ENV["ANSIBLE_REMOTE_TEMP"]? || "~/.ansible/tmp")
      end
      # A name the tables know but whose value is unset is still a real
      # definition (BOOLEAN_CONFIG_DEFAULTS' HOST_KEY_CHECKING has no raw
      # value and answers its declared default).
      raw = default_colors[key]? || default_general[key]? || ENV["ANSIBLE_#{key}"]?
      known = !raw.nil? || PATHSPEC_CONFIG_OPTIONS.includes?(key) ||
              BOOLEAN_CONFIG_DEFAULTS.has_key?(key) || INTEGER_CONFIG_OPTIONS.includes?(key)
      unless known
        # Real's config manager raises AnsibleUndefinedConfigEntry for a name
        # no config definition covers, which the plugin's wrapper reports as
        # "The lookup plugin 'config' failed: No config definition exists for
        # '<name>'." (issue #2755: krikri answered "" for a typo'd option, a
        # value indistinguishable from a defined empty setting). Only the
        # option subset modeled above is a definition here, so anything else
        # fails exactly like real.
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'config' failed: No config definition exists for #{config_option_label(name, plugin_kwargs)}."
        )
      end
      raw ||= ""
      if PATHSPEC_CONFIG_OPTIONS.includes?(key)
        JSON::Any.new(raw.split(':').reject(&.empty?).map { |part| JSON::Any.new(expand_home(part.strip)) })
      elsif (boolean_default = BOOLEAN_CONFIG_DEFAULTS[key]?)
        JSON::Any.new(raw.empty? ? boolean_default : AnsibleConfig.boolean(raw))
      elsif INTEGER_CONFIG_OPTIONS.includes?(key) && (int = raw.strip.to_i64?)
        JSON::Any.new(int)
      else
        JSON::Any.new(raw)
      end
    end

    # ansible-core's own config label (config/manager.py's _get_config_label):
    # the option name repr, plus the plugin's name and type when the lookup
    # carried plugin_type/plugin_name kwargs. The unknown-option failure
    # names exactly this, so a plugin-scoped typo keeps real's wording.
    private def self.config_option_label(name : String, plugin_kwargs : Hash(String, String)) : String
      label = "'#{name}'"
      plugin_type = plugin_kwargs["plugin_type"]?.try(&.strip).presence
      return label unless plugin_type
      label += " for"
      if plugin_name = plugin_kwargs["plugin_name"]?.try(&.strip).presence
        label += " '#{plugin_name}'"
      end
      label + " #{plugin_type} plugin"
    end

    # Ansible's file-family lookups run the term through os.path.expanduser
    # BEFORE the search-path walk, so a leading `~` names the controller
    # user's home, not a role-relative `files/~/.ssh/...` (issue #52: the
    # andrewrothstein.ssh-user-keygen idiom `lookup('file',
    # '~/.ssh/id_rsa.pub')` reads fine in ansible-playbook but raised
    # "Unable to access the file" here). Only a bare `~` or `~/`-prefixed
    # term expands; `~user/...` stays untouched (it implies a controller
    # userdb lookup with no parallel in this engine).
    def self.expand_home(path : String) : String
      return path unless path == "~" || path.starts_with?("~/")
      home = ENV["HOME"]?
      return path unless home && !home.empty?
      path == "~" ? home : File.join(home, path[2..])
    end

    # Real `file` lookup's find_file_in_search_path probe order, observed
    # against ansible-playbook (pgvillage.linux, issue #308): the role's
    # files/ dir, then the role ROOT, then the directory of the task file
    # doing the lookup (roles/<r>/tasks/ for an ordinary role task). A
    # role's `query('file', 'os-specifics-Debian.yml')` naming a file that
    # lives in its own tasks/ dir returns the content in real, where
    # files/-forced resolution missed it and handed the caller None (and
    # `| length` then died: "object of type 'NoneType' has no len()"). files/ stays the
    # no-candidate default so missing-file outcomes - and the password
    # lookup's persist target - keep landing where they did before the
    # search widened.
    def self.resolve_lookup_path(path : String, role_path : String?) : String
      path = expand_home(path)
      return path if path.starts_with?('/')
      return path unless role_path
      candidates = [
        File.join(role_path, "files", path),
        File.join(role_path, path),
        File.join(role_path, "tasks", path),
      ]
      candidates.find { |candidate| File.exists?(candidate) } || File.join(role_path, "files", path)
    end

    # Real template lookup's file search: find_file_in_search_path(
    # variables, 'templates', term) - the role's templates/ directory
    # comes FIRST, then the rest of the role-relative search path
    # (files/, role root). resolve_lookup_path above only ever looked
    # under files/, so a lookup('template', 'redis.conf.j2') inside a
    # role never found the role's own template and its missing-file
    # fallback got written straight into task targets (hifis.redis,
    # round 1300014: blockinfile wrote the literal string "undefined"
    # into /etc/redis/redis.conf, and redis-server then refused to
    # start with "Bad directive or wrong number of arguments").
    def self.resolve_template_lookup_path(path : String, role_path : String?) : String
      path = expand_home(path)
      return path if path.starts_with?('/') || role_path.nil?
      candidates = [
        File.join(role_path, "templates", path),
        File.join(role_path, "files", path),
        File.join(role_path, path),
      ]
      candidates.find { |candidate| File.exists?(candidate) } || File.join(role_path, path)
    end

    # A relative first_found `paths:` entry can resolve against either
    # the role's own ROOT directory OR (buluma.confluence's own `paths:
    # ['../vars']` idiom, Ansible resolves this relative to tasks/,
    # not role_path itself) its tasks/ subdirectory - same two-root
    # search ExpressionEvaluator's own #resolve_first_found_roots
    # applies (see that method's comment for the full story and the
    # round165 repro that found this gap independently on this,
    # separate, Crinja-backed evaluator).
    def self.resolve_first_found_roots(path : String, role_path : String?) : Array(String)
      return [path] if path.starts_with?('/')
      return [path] unless role_path

      [File.join(role_path, path), Path.new(role_path, "tasks", path).normalize.to_s]
    end

    # Mirrors ExpressionEvaluator's own #fetch_url_lines (redirect-
    # following GET, stripped/blank-rejected lines), returning a real
    # Array(String)? here instead of JSON array text - nil on any
    # failure (unreachable host, non-2xx, too many redirects).
    # split_lines=False matches Ansible's url lookup's own option: the
    # WHOLE response body comes back as one untouched string (no strip,
    # no line splitting, newlines preserved) - diodonfrost.puppet_agent
    # feeds a PGP key through it into apt_key, and comma-joining the
    # armor lines breaks the key import.
    def self.fetch_url_lines(url : String, redirects_left : Int32 = 5, split_lines : Bool = true) : Array(String)?
      return nil if redirects_left < 0

      # urllib's file: handler decides this, not a scheme prefix strip:
      # file://<word> names a HOST, so only file:///abs (empty host) and
      # file://localhost/abs read anything; a relative file://body.txt
      # asks urlopen for '' and fails. A failed read raises the plugin's
      # chained error, which ansible's lookup fails the task on.
      if Lookups::FileUrl.file_url?(url)
        begin
          body = Lookups::FileUrl.read(url)
        rescue ex : Lookups::FileUrl::Error
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'url' failed: Failed lookup url for #{url}: #{ex.message}")
        end
        return split_lines ? body.lines.map(&.strip).reject(&.empty?) : [body]
      end

      response = HTTP::Client.get(url)

      if response.status.redirection? && (location = response.headers["Location"]?)
        resolved = URI.parse(location).absolute? ? location : URI.parse(url).resolve(location).to_s
        return fetch_url_lines(resolved, redirects_left - 1, split_lines)
      end

      return nil unless response.success?

      split_lines ? response.body.lines.map(&.strip).reject(&.empty?) : [response.body]
    rescue
      nil
    end

    # ansible-core 2.21's password lookup (`ansible/plugins/lookup/password.py`).
    # The plugin validates the key=value pairs embedded in its term against
    # this set (unknown ones fail the task), while unknown **kwargs are
    # silently ignored - set_options(direct=...) does not reject them.
    PASSWORD_VALID_PARAMS = {"length", "encrypt", "chars", "ident", "seed"}
    PASSWORD_LENGTH       = 20
    # `_gen_candidate_chars` resolves each chars spec with
    # getattr(string, spec, spec), so these names expand to the Python
    # `string` module attributes and anything else is literal text.
    PYTHON_STRING_ATTRIBUTES = {
      "ascii_lowercase" => "abcdefghijklmnopqrstuvwxyz",
      "ascii_uppercase" => "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
      "ascii_letters"   => "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ",
      "digits"          => "0123456789",
      "hexdigits"       => "0123456789abcdefABCDEF",
      "octdigits"       => "01234567",
      "punctuation"     => "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~",
      "whitespace"      => " \t\n\r\v\f",
      "printable"       => "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ \t\n\r\v\f",
    }
    # encrypt.py's `_SALT_CHARS`: random_salt draws from these.
    PASSWORD_SALT_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789./"

    # Raised with real's own wording; each engine wraps it as
    # "The lookup plugin 'password' failed: ...".
    class PasswordLookupError < Exception
    end

    # lookup('sequence', 'start=1 end=5 stride=1 format=web%02d') - same
    # logic as ExpressionEvaluator's own #evaluate_sequence_lookup,
    # returning a real Array(String) here instead of JSON array text.
    # The first token may also be the plugin's own shortcut form
    # (`[start-]end[/stride][:format]`: '5', '2-10/2', '4:host%02d'), which
    # the sanity check needs parsed to tell a real range from an invalid one.
    # Shared with the with_sequence LOOP source (LoopResolver), which is the
    # same lookup invoked through a query().
    def self.sequence_options(tokens : Array(String)) : Hash(String, String)
      opts = Hash(String, String).new
      if tokens[0]? && !tokens[0].includes?('=') && (shortcut = tokens[0].match(/^(?:(\d+)-)?(\d+)(?:\/(\d+))?(?::(.+))?$/))
        opts["start"] = shortcut[1] if shortcut[1]?
        opts["end"] = shortcut[2]
        opts["stride"] = shortcut[3] if shortcut[3]?
        opts["format"] = shortcut[4] if shortcut[4]?
        tokens = tokens[1..]
      end
      tokens.each do |token|
        key, sep, val = token.partition('=')
        opts[key] = val unless sep.empty?
      end
      opts
    end

    # ansible-core's sequence plugin sanity_check(): the same checks in the
    # same order, so both engines fail an impossible range with the plugin's
    # own wording. Returns the message to fail with, or nil when the
    # expression is valid - a caller then treats count=0/stride=0 as an
    # empty sequence, which real does not consider an error.
    def self.sequence_sanity_error(start : Int32, stride : Int32, count : Int32?, finish : Int32?, format : String?) : String?
      if count.nil? && finish.nil?
        return "must specify count or end in with_sequence"
      elsif !count.nil? && !finish.nil?
        return "can't specify both count and end in with_sequence"
      end
      return nil if count == 0 || stride == 0

      effective_end = if (cnt = count)
                        start + cnt * stride - 1
                      elsif (fin = finish)
                        fin
                      else
                        return nil
                      end
      if stride > 0 && effective_end < start
        return "to count backwards make stride negative"
      end
      if stride < 0 && effective_end > start
        return "to count forward don't make stride negative"
      end
      if (fmt = format) && fmt.count('%') != 1
        return "bad formatting string: #{fmt}"
      end
      nil
    end

    # The plugin's range length after sanity_check: count when given, else
    # the closed range start..end stepped by stride (nil only when neither
    # was given, which sanity_check already rejected).
    def self.sequence_total(start : Int32, stride : Int32, count : Int32?, finish : Int32?) : Int32?
      return count if count
      return nil unless finish
      ((finish - start) // stride) + 1
    end

    def self.sequence_lookup(raw_arg : String) : Array(String)
      opts = sequence_options(raw_arg.strip.split(/\s+/))

      start = opts["start"]?.try(&.to_i) || 1
      stride = opts["stride"]?.try(&.to_i) || 1
      count = opts["count"]?.try(&.to_i)
      finish = opts["end"]?.try(&.to_i)
      format = opts["format"]?

      if message = sequence_sanity_error(start, stride, count, finish, format)
        raise PythonLookupRunner::LookupError.new("The lookup plugin 'sequence' failed: #{message}")
      end
      return [] of String if count == 0 || stride == 0

      total = sequence_total(start, stride, count, finish) || return [] of String
      values = (0...total).map { |i| start + i * stride }
      format ? values.map { |v| (format % v) rescue v.to_s } : values.map(&.to_s)
    end

    # Raised with the real plugin's own wording when no character class is
    # left to draw from; each engine wraps it as
    # "The lookup plugin 'community.general.random_string' failed: ...".
    class RandomStringError < Exception
    end

    # community.general's random_string lookup (pinned release 12.5.0),
    # shared by every template engine because the plugin runs on the
    # CONTROLLER. *opts* carries the call's keyword arguments already
    # evaluated to text. Reproduces the plugin's generation pipeline: build
    # the character pool from the upper/lower/numbers/special flags, draw
    # the guaranteed-minimum characters FIRST (min_numeric/min_lower/
    # min_upper/min_special, in that fixed order), fill the rest from the
    # full pool, shuffle (only when unseeded - the real plugin skips the
    # shuffle when seed= is given, leaving min_* characters clustered at the
    # front, a documented quirk this replicates), then optional base64.
    def self.random_string_generate(opts : Hash(String, String)) : String
      length = opts["length"]?.try(&.to_i?) || 8
      seed = opts["seed"]?
      rng = seed ? Random.new(seed.hash) : nil
      pick = ->(n : Int32) {
        r = rng
        r ? r.rand(n) : Random::Secure.rand(n)
      }

      char_classes = random_string_char_classes(opts)
      available_chars_set, values = random_string_pool_and_minimums(opts, char_classes, pick)

      values += draw_random_chars(pick, available_chars_set, length - values.size)
      # Only reached when seed is nil (the `unless seed` guard) - rng is
      # always nil there too, so this always shuffles with a fresh RNG.
      values = values.chars.shuffle!(Random.new).join unless seed
      random_string_flag(opts, "base64", false) ? Base64.strict_encode(values) : values
    end

    # The four base character-class pools for #random_string_generate, with
    # ignore_similar_chars: filtering already applied (matching the real
    # plugin's ordering - this filtering happens BEFORE
    # override_special/override_all are ever considered, so an override
    # bypasses it entirely, same as the real plugin's own
    # `special_chars = override_special` REPLACING the filtered value).
    private def self.random_string_char_classes(opts : Hash(String, String)) : Tuple(String, String, String, String)
      number_chars = "0123456789"
      lower_chars = "abcdefghijklmnopqrstuvwxyz"
      upper_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
      special_chars = "!\\\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
      return {number_chars, lower_chars, upper_chars, special_chars} unless random_string_flag(opts, "ignore_similar_chars", false)

      similar = opts["similar_chars"]? || "il1LoO0"
      {number_chars.delete(similar), lower_chars.delete(similar), upper_chars.delete(similar), special_chars.delete(similar)}
    end

    # override_all: bypasses everything below it (upper:/lower:/
    # numbers:/special:/override_special:/min_*) entirely, matching the real
    # plugin's own `if override_all: ... else: ...` shape - nothing in this
    # branch runs at all when it's set, min_* draws included. Returns
    # {available_chars_set, values-drawn-so-far}.
    private def self.random_string_pool_and_minimums(opts : Hash(String, String), char_classes : Tuple(String, String, String, String), pick : Proc(Int32, Int32)) : Tuple(String, String)
      if override_all = opts["override_all"]?.presence
        return {override_all, ""}
      end

      number_chars, lower_chars, upper_chars, special_chars = char_classes
      special_chars = opts["override_special"]?.presence || special_chars

      available_chars_set = String.build do |io|
        io << upper_chars if random_string_flag(opts, "upper", true)
        io << lower_chars if random_string_flag(opts, "lower", true)
        io << number_chars if random_string_flag(opts, "numbers", true)
        io << special_chars if random_string_flag(opts, "special", true)
      end

      minimums = {
        {number_chars, "min_numeric"}, {lower_chars, "min_lower"},
        {upper_chars, "min_upper"}, {special_chars, "min_special"},
      }
      values = String.build do |io|
        minimums.each do |(pool, key)|
          io << draw_random_chars(pick, pool, opts[key]?.try(&.to_i?) || 0)
        end
      end

      {available_chars_set, values}
    end

    # One guaranteed-minimum/remainder draw for #random_string_generate.
    # Mirrors the real plugin's get_random(): an empty pool raises
    # ("Available characters cannot be None, please change constraints")
    # BEFORE the count check, so a negative/zero count still raises when the
    # pool itself is empty (all four class flags false with nothing to draw
    # from), while a zero count against a live pool draws nothing.
    private def self.draw_random_chars(pick : Proc(Int32, Int32), pool : String, count : Int32) : String
      raise RandomStringError.new("Available characters cannot be None, please change constraints") if pool.empty?
      return "" if count <= 0
      String.build(count) { |io| count.times { io << pool[pick.call(pool.size)] } }
    end

    # Ansible-style boolean coercion for a random_string keyword's evaluated
    # text (a bare `true` variable renders "True"/"False" via format_value,
    # so both cases must be accepted).
    private def self.random_string_flag(opts : Hash(String, String), key : String, default : Bool) : Bool
      raw = opts[key]?
      return default unless raw
      raw.downcase.in?("true", "1", "yes", "on")
    end

    # lookup('csvfile', 'key file=data.csv delimiter=, col=1') - the
    # shared csvfile plugin (Lookups::FileParseLookups::Csvfile), so the
    # hand-rolled evaluator and this engine-side arm answer identically:
    # one value per term, TAB by default, and the plugin's own errors.
    def self.csvfile_lookup(terms : Array(String), kwargs : Hash(String, String?),
                            role_path : String?) : Array(String)
      begin
        Lookups::FileParseLookups::Csvfile.run(terms, kwargs) do |file|
          resolve_lookup_path(file, role_path)
        end
      rescue ex : Lookups::FileParseLookups::CsvMissingFileError
        ResultDisplay.emit_display_warning(
          "Unable to find '#{ex.name}' in expected paths (use -vvvvv to see paths)"
        )
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'csvfile' failed: expected str, bytes or os.PathLike object, not NoneType"
        )
      rescue ex : Lookups::FileParseLookups::Error
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'csvfile' failed: #{ex.message}"
        )
      end
    end

    # lookup('ini', 'value section=section1 file=file.ini') - the shared
    # ini plugin (Lookups::FileParseLookups::Ini), which parses with a
    # configparser equivalent and passes every documented option through.
    def self.ini_lookup(terms : Array(String), kwargs : Hash(String, String?),
                        role_path : String?) : Array(String?)
      begin
        Lookups::FileParseLookups::Ini.run(terms, kwargs) do |file|
          resolve_lookup_path(file, role_path)
        end
      rescue ex : Lookups::FileParseLookups::IniMissingFileError
        # ansible's find_file_in_search_path warns, then the plugin hands
        # the None filename to the loader and fails on it.
        ResultDisplay.emit_display_warning(
          "Unable to find '#{ex.name}' in expected paths (use -vvvvv to see paths)"
        )
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'ini' failed: Invalid filename None."
        )
      rescue ex : Lookups::FileParseLookups::InvalidTypeError
        error = PythonLookupRunner::LookupError.new(
          "The lookup plugin 'ini' failed: #{ex.message}")
        error.cause_record = ex.detail
        raise error
      rescue ex : Lookups::FileParseLookups::Error
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin 'ini' failed: #{ex.message}"
        )
      end
    end

    # lookup('password', 'path [length=N chars=... encrypt=... ident=... seed=...]')
    # - Ansible's own password lookup: generate a random password ONCE and
    # persist it to *path* (on the CONTROLLER) so repeated runs/lookups
    # return the SAME value; an existing file is read back instead. The
    # term-embedded key=value form is the plugin's own free-form parse
    # (parse_kv), and kwargs= are set as plugin options first, with the
    # term's own pairs overriding them.
    #
    # encrypt= returns a crypt hash of the plaintext (the file still stores
    # plaintext plus the salt, so the hash is stable across runs) and seed=
    # initializes CPython's Mersenne Twister, so a seeded lookup is
    # reproducible. Both are delegated to the helpers already matching
    # ansible: PyRandom (random.Random(seed) bit-for-bit) and CryptHash
    # (libxcrypt's crypt/crypt_gensalt).
    def self.password_lookup(raw_arg : String, role_path : String?,
                             kwargs : Hash(String, JSON::Any) = Hash(String, JSON::Any).new) : String
      relpath, term_params = parse_password_term(raw_arg)

      options = Hash(String, JSON::Any).new
      kwargs.each do |key, value|
        options[key] = password_coerce_option(key, value) if PASSWORD_VALID_PARAMS.includes?(key)
      end
      term_params.each do |key, value|
        options[key] = password_coerce_option(key, JSON::Any.new(value))
      end
      # parse_kv hands chars= through as a string; the plugin's own ",,"
      # escape (a literal comma) applies only there, not to a kwargs list.
      if term_params.has_key?("chars")
        options["chars"] = JSON::Any.new(
          password_split_chars(term_params["chars"]).map { |chars_spec| JSON::Any.new(chars_spec) }
        )
      end

      length = password_option(options, "length").try(&.as_i64.to_i) || PASSWORD_LENGTH
      encrypt = password_option(options, "encrypt").try { |value| value.raw.as?(String) }
      seed = password_option(options, "seed").try { |value| value.raw.as?(String) }
      requested_ident = password_option(options, "ident").try { |value| value.raw.as?(String) }

      chars = password_candidate_chars(password_char_specs(password_option(options, "chars")))
      generated = password_generate(length, chars, seed)

      resolved_path = resolve_lookup_path(relpath, role_path)
      dev_null = resolved_path == "/dev/null"

      changed = false
      plaintext = generated
      salt : String? = nil
      stored_ident : String? = nil
      content = password_read_file(resolved_path)
      if content.nil? || dev_null
        changed = true
      else
        plaintext, salt, stored_ident = password_parse_content(content)
      end

      cipher = encrypt.try { |name| name.empty? ? nil : name }
      if cipher && (salt.nil? || salt.empty?)
        changed = true
        salt = password_random_salt(password_salt_size(cipher))
      end

      ident = stored_ident
      if ident.nil? || ident.empty?
        ident = requested_ident
      elsif !requested_ident.nil? && !requested_ident.empty? && ident != requested_ident
        raise PasswordLookupError.new(
          "The ident parameter provided (#{ident}) does not match the stored one (#{requested_ident})."
        )
      end

      if cipher && (ident.nil? || ident.empty?)
        ident = password_implicit_ident(cipher)
        changed = true unless ident.nil?
      end

      if changed && !dev_null
        password_write_file(resolved_path, password_format_content(plaintext, salt, encrypt, ident))
      end

      cipher ? password_encrypt(plaintext, cipher, salt, ident) : plaintext
    end

    private def self.password_option(options : Hash(String, JSON::Any), key : String) : JSON::Any?
      options[key]?
    end

    # `_parse_parameters`: split the term at its FIRST space, then parse_kv
    # the remainder. A bare token in the remainder means the path had a
    # space in it; anything after recognised key=value pairs is a typo.
    private def self.parse_password_term(raw_arg : String) : {String, Hash(String, String)}
      first_split = raw_arg.split(' ', 2)
      return {raw_arg, Hash(String, String).new} if first_split.size <= 1

      relpath = first_split[0]
      params = Hash(String, String).new
      raw_params = [] of String
      password_split_args(first_split[1]).each do |token|
        if eq = password_param_equal_index(token)
          params[token[0...eq].strip] = password_unquote(token[(eq + 1)..].strip)
        else
          raw_params << token
        end
      end
      unless raw_params.empty?
        relpath = "#{relpath} #{raw_params.join(' ')}"
        unless raw_arg.starts_with?(relpath)
          raise PasswordLookupError.new(
            "Unrecognized value after key=value parameters given to password lookup"
          )
        end
      end

      invalid = params.keys.reject { |key| PASSWORD_VALID_PARAMS.includes?(key) }
      unless invalid.empty?
        raise PasswordLookupError.new(
          "Unrecognized parameter(s) given to password lookup: #{invalid.join(", ")}"
        )
      end
      {relpath, params}
    end

    # ansible.parsing.splitter.split_args: split on whitespace, but keep a
    # space that occurs inside quotes with its token (the quotes themselves
    # stay in the token; parse_kv unquotes the value afterwards).
    private def self.password_split_args(text : String) : Array(String)
      tokens = [] of String
      current = String::Builder.new
      quote : Char? = nil
      pending = false
      text.each_char do |char|
        if quote
          current << char
          quote = nil if char == quote
          pending = true
        elsif char == '\'' || char == '"'
          quote = char
          current << char
          pending = true
        elsif char.whitespace?
          if pending
            tokens << current.to_s
            current = String::Builder.new
            pending = false
          end
        else
          current << char
          pending = true
        end
      end
      tokens << current.to_s if pending
      tokens
    end

    # The first '=' that is not at position 0 and not backslash-escaped.
    private def self.password_param_equal_index(token : String) : Int32?
      offset = 0
      while offset < token.size
        pos = token.index('=', offset)
        return nil if pos.nil?
        return pos if pos > 0 && token[pos - 1] != '\\'
        offset = pos + 1
      end
      nil
    end

    private def self.password_unquote(value : String) : String
      return value if value.size < 2
      first = value[0]
      last = value[-1]
      if (first == '"' && last == '"') || (first == '\'' && last == '\'')
        value[1..-2]
      else
        value
      end
    end

    # The plugin's `if chars and isinstance(chars, str)` branch: ",," is a
    # literal comma, everything else splits on ','.
    private def self.password_split_chars(text : String) : Array(String)
      specs = [] of String
      specs << "," if text.includes?(",,")
      text.gsub(",,", ",").split(',').each { |part| specs << part unless part.empty? }
      specs
    end

    private def self.password_char_specs(value : JSON::Any?) : Array(String)
      return ["ascii_letters", "digits", ".,:-_"] if value.nil?
      case raw = value.raw
      when Array
        raw.map { |item| item.raw.as?(String) || item.to_s }
      when String
        # A kwargs chars string went through config's list conversion:
        # split on ',' with each item stripped and unquoted.
        raw.split(',').map { |item| password_unquote(item.strip) }
      else
        [raw.to_s]
      end
    end

    private def self.password_candidate_chars(specs : Array(String)) : String
      chars = specs.map { |spec| PYTHON_STRING_ATTRIBUTES[spec]? || spec }.join
      chars.delete('"').delete('\'')
    end

    # random_password(): secrets.SystemRandom().choice unseeded, or
    # random.Random(seed).choice for the reproducible form.
    private def self.password_generate(length : Int32, chars : String, seed : String?) : String
      return "" if length <= 0
      pool = chars.chars
      raise PasswordLookupError.new("Cannot choose from an empty sequence") if pool.empty?
      if seed
        rng = PyRandom.new(seed)
        String.build(length) { |io| length.times { io << rng.choice(pool) } }
      else
        String.build(length) { |io| length.times { io << pool[Random::Secure.rand(pool.size)] } }
      end
    end

    # _read_password_file: nil when absent, otherwise the content with ALL
    # trailing whitespace removed (bytes.rstrip()), not just one newline.
    private def self.password_read_file(path : String) : String?
      return nil unless File.exists?(path)
      File.read(path).rstrip(" \t\n\r\v\f")
    end

    # _parse_content: "password salt=SALT[ ident=IDENT]" with a last-of
    # match for each marker, so a password that itself contains " salt=" is
    # split at the final occurrence.
    private def self.password_parse_content(content : String) : {String, String?, String?}
      password = content
      salt = nil
      ident = nil
      rem = ""
      if sep = content.rindex(" salt=")
        rem = content[(sep + " salt=".size)..]
        password = content[0...sep]
      end
      unless rem.empty?
        if sep = rem.rindex(" ident=")
          ident = rem[(sep + " ident=".size)..]
          salt = rem[0...sep]
        else
          salt = rem
        end
      end
      {password, salt, ident}
    end

    # _format_content: the plaintext is always what gets stored; the salt
    # (and bcrypt's ident) are kept beside it so re-encryption is stable.
    private def self.password_format_content(password : String, salt : String?,
                                             encrypt : String?, ident : String?) : String
      encrypting = !encrypt.nil? && !encrypt.empty?
      return password if !encrypting && (salt.nil? || salt.empty?)
      raise PasswordLookupError.new("_format_content was called with encryption requested but no salt value") if salt.nil? || salt.empty?
      if !ident.nil? && !ident.empty?
        "#{password} salt=#{salt} ident=#{ident}"
      else
        "#{password} salt=#{salt}"
      end
    end

    # _write_password_file: owner-only file, 0700 directory, one trailing
    # newline after the formatted content.
    private def self.password_write_file(path : String, content : String) : Nil
      dir = File.dirname(path)
      Dir.mkdir_p(dir, 0o700) unless Dir.exists?(dir)
      File.open(path, "w") do |io|
        io.chmod(0o600)
        io.write((content + "\n").to_slice)
      end
    rescue
    end

    private def self.password_salt_size(algorithm : String) : Int32
      # BaseHash.algorithms (not CryptHash's extended table): an unknown
      # encrypt name hits the KeyError fallback, random_salt() = 8.
      case algorithm
      when "md5_crypt"                    then 8
      when "bcrypt"                       then 22
      when "sha256_crypt", "sha512_crypt" then 16
      else                                     8
      end
    end

    private def self.password_implicit_ident(algorithm : String) : String?
      algorithm == "bcrypt" ? "2b" : nil
    end

    private def self.password_random_salt(size : Int32) : String
      String.build(size) do |io|
        size.times { io << PASSWORD_SALT_CHARS.byte_at(Random::Secure.rand(PASSWORD_SALT_CHARS.bytesize)).unsafe_chr }
      end
    end

    # do_encrypt() -> CryptHash on this host: libxcrypt re-encodes a stored
    # salt with crypt's base64 and adds the scheme's rounds marker.
    private def self.password_encrypt(plaintext : String, algorithm : String,
                                      salt : String?, ident : String?) : String
      PluginHelpers::CryptHash.hash(plaintext, algorithm, salt: salt, ident: ident)
    rescue ex : PasswordLookupError
      raise ex
    rescue ex
      raise PasswordLookupError.new(ex.message || "Unable to encrypt nor hash")
    end

    # Config's type casting for the plugin's declared option types.
    private def self.password_coerce_option(key : String, value : JSON::Any) : JSON::Any
      case key
      when "length"
        JSON::Any.new(password_integer_option(value).to_i64)
      when "chars"
        case raw = value.raw
        when Array
          JSON::Any.new(raw.map { |item| JSON::Any.new(item.raw.as?(String) || item.to_s) })
        when String
          JSON::Any.new(raw.split(',').map { |item| JSON::Any.new(password_unquote(item.strip)) })
        else
          JSON::Any.new([JSON::Any.new(value.to_s)])
        end
      else
        JSON::Any.new(password_string_option(value) || "")
      end
    end

    private def self.password_integer_option(value : JSON::Any) : Int32
      case raw = value.raw
      when Int64 then raw.to_i32
      when Bool  then raw ? 1 : 0
      when Float64
        return raw.to_i32 if raw == raw.to_i
        password_invalid_integer(value)
      when String
        text = raw.strip
        if parsed = text.to_i?
          parsed
        elsif parsed = text.to_f?
          return parsed.to_i32 if parsed == parsed.to_i
          password_invalid_integer(value)
        else
          password_invalid_integer(value)
        end
      else
        password_invalid_integer(value)
      end
    end

    private def self.password_invalid_integer(value : JSON::Any) : NoReturn
      rendered = value.raw.as?(String).try { |text| "'#{text}'" } || value.to_s
      raise PasswordLookupError.new(
        "Config 'length' for 'password' lookup plugin from 'Direct' has an invalid value: " \
        "Invalid value provided for 'integer': #{rendered}"
      )
    end

    private def self.password_string_option(value : JSON::Any) : String?
      case raw = value.raw
      when String then raw
      when Nil    then nil
      when Bool   then raw ? "True" : "False"
      else             raw.to_s
      end
    end
  end
end
