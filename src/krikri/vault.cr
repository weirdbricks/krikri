require "openssl"
require "openssl/hmac"
require "json"
require "yaml"
require "krikri-jinja/krikri_jinja"
require "./ansible_config"
require "./python_yaml_time"

module Krikri
  # Vault - Ansible Vault (AES256) encrypt/decrypt.
  #
  # File format (verified against `Ansible-vault`, not assumed from
  # memory):
  #   $ANSIBLE_VAULT;1.1;AES256
  #   <hex, wrapped at 80 columns>
  #
  # Where the wrapped hex, once unwrapped and hex-decoded, is itself ASCII
  # text: "<hex(salt)>\n<hex(hmac)>\n<hex(ciphertext)>". That's a
  # deliberate double hex-encoding, not a bug - Ansible's own format does
  # this. salt is 32 random bytes; a single PBKDF2-HMAC-SHA256 call over
  # (password, salt, 10_000 iterations, 80-byte output) is split into a
  # 32-byte AES key, a 32-byte HMAC key, and a 16-byte CTR IV; the
  # plaintext is PKCS7-padded to a 16-byte boundary before AES-256-CTR
  # encryption; the HMAC is computed over the ciphertext (encrypt-then-MAC)
  # using the derived HMAC key.
  # Marker for a parse-time refusal real ansible makes (defined here
  # because this file loads before playbook_parser): the parser rescues
  # re-raise these instead of degrading the play/task/import to a
  # warning. A bare `raise "msg"` is a plain Exception and stays on the
  # swallow path, so a refusal must carry this marker (issue #3279).
  module TypedRefusal
  end

  module Vault
    HEADER_PREFIX = "$ANSIBLE_VAULT;"
    PBKDF2_ROUNDS = 10_000
    SALT_SIZE     =     32
    DERIVED_SIZE  =     80 # 32 (AES key) + 32 (HMAC key) + 16 (IV)
    BLOCK_SIZE    =     16
    WRAP_COLUMN   =     80

    class Error < Exception
    end

    # The HMAC of a well-formed envelope did not verify: the password is
    # wrong for this blob. Its own class so a caller trying several
    # passwords can move on to the next one, while a malformed envelope
    # (also an Error) stops at once, as ansible's AnsibleVaultFormatError does.
    class WrongPasswordError < Error
    end

    # maybe_decrypt's "no vault secret is configured at all" case,
    # distinguished from "secrets exist but none of them fit" - ansible's
    # VaultLib.decrypt branches on exactly this and words the two
    # AnsibleVaultErrors differently ("Attempting to decrypt but no vault
    # secrets found." vs "Decryption failed (no vault secrets were found
    # that could decrypt)."), so a whole-file load refusal needs to know
    # which one it is (VaultFileError's render).
    class NoSecretsError < Error
    end

    # The vault password for this run, set once from --vault-password-file
    # or --ask-vault-pass before any playbook/role/task/vars file is read.
    # A single session-wide password (rather than threading one through
    # every file-loading call site individually - PlaybookParser,
    # RoleLoader, TaskExecutor's dynamic include_tasks: loader) matches how
    # Ansible itself treats the vault password: one secret for the run,
    # not a per-file argument.
    @@password : String? = nil
    # --vault-id label@source and password files: several passwords, each
    # tagged with the identity it belongs to. Ansible tries them all in
    # load order (a 1.2 header's label only narrows that when
    # DEFAULT_VAULT_ID_MATCH is on), so an unlabeled or mislabeled blob
    # still decrypts when any supplied identity fits.
    # An ordered list, not a map: ansible keeps its (vault_id, secret)
    # pairs in a list, so two secrets may share a label and both are tried.
    @@vault_ids = [] of {String, String}
    # DEFAULT_VAULT_ID_MATCH: with it on, a vault names its identity in the
    # header and only the secret carrying that label is tried.
    @@vault_id_match = false

    def self.password=(value : String?)
      @@password = value
    end

    def self.vault_id_match=(value : Bool)
      @@vault_id_match = value
    end

    def self.add_vault_id(label : String, secret : String) : Nil
      @@vault_ids << {label, secret}
      # The first identity also serves as the single-password fallback,
      # so everything that predates --vault-id keeps working.
      @@password ||= secret
    end

    def self.vault_ids : Array({String, String})
      @@vault_ids
    end

    # The vault id a blob's header names ($ANSIBLE_VAULT;1.2;AES256;<label>).
    # A header with no id field (1.1) counts as the default identity, as
    # ansible's parse_vaulttext_envelope does; an empty id field stays empty.
    def self.header_vault_id(content : String) : String
      header = content.lstrip.lines.first? || ""
      parts = header.split(';')
      return AnsibleConfig.vault_identity if parts.size < 4
      parts[3].strip
    end

    # Every password worth trying for *content*, in the order ansible's
    # VaultLib.decrypt tries them: the loaded secrets in load order, filtered
    # by the vault id when DEFAULT_VAULT_ID_MATCH is on (a vault with no
    # id then gets no candidate at all).
    def self.candidate_passwords(content : String) : Array(String)
      candidates = [] of String

      if @@vault_id_match
        label = header_vault_id(content)
        unless label.empty?
          @@vault_ids.each { |id, secret| candidates << secret if id == label }
        end
        @@password.try { |secret| candidates << secret } if @@vault_ids.empty?
      else
        @@vault_ids.each { |_, secret| candidates << secret unless candidates.includes?(secret) }
        @@password.try { |secret| candidates << secret unless candidates.includes?(secret) }
      end

      candidates
    end

    # True when no secret at all is loaded: the "no vault secrets found"
    # wording, as against secrets that were tried and rejected.
    def self.no_secrets? : Bool
      @@vault_ids.empty? && @@password.nil?
    end

    def self.password : String?
      @@password
    end

    # A whole armored envelope, not merely a leading prefix: the
    # "$ANSIBLE_VAULT;<major>.<minor>;<cipher>" header line (1.2 may also
    # carry a vault id after the cipher), a newline, then nothing but hex
    # body lines. ansible-core 2.21.6's vault_encrypted test full-matches
    # the envelope, so `$ANSIBLE_VAULT;1.1;AES256;x` is False there while a
    # prefix check called it True - the divergence pinned by issue #2738.
    ENVELOPE_PATTERN = /\A\$ANSIBLE_VAULT;\d+\.\d+;[A-Z0-9]+(?:;[^\r\n;]*)?\r?\n[0-9a-fA-F\r\n]*\z/

    # True if `content` is an Ansible Vault-armored file/string, whatever
    # its cipher/version are (decrypt() is what validates those).
    def self.encrypted?(content : String) : Bool
      !!(content =~ ENVELOPE_PATTERN)
    end

    # Decrypts `content` if it's vault-encrypted (using the configured
    # password), otherwise returns it unchanged. This is what every
    # file-loading call site should call instead of using the raw file
    # content directly.
    def self.maybe_decrypt(content : String) : String
      return content unless encrypted?(content)

      candidates = candidate_passwords(content)
      if candidates.empty?
        # Secrets that were loaded but filtered out by DEFAULT_VAULT_ID_MATCH
        # are "could not decrypt", not "none found" (VaultLib.decrypt).
        if no_secrets?
          raise NoSecretsError.new("This content is vault-encrypted, but no vault password was provided (use --vault-password-file, --vault-id or --ask-vault-pass)")
        end
        raise Error.new("Decryption failed (no vault secrets were found that could decrypt).")
      end

      last_error = nil
      candidates.each do |candidate|
        begin
          return decrypt(content, candidate)
        rescue ex
          last_error = ex
        end
      end

      raise(last_error || Error.new("Unable to decrypt vault-encrypted content with any supplied vault password"))
    end

    # The wording ansible-core's VaultLib uses for a decryption that
    # failed, chosen by WHY it failed: no secret configured at all, versus
    # secrets that were all tried and rejected. Whole-file loaders
    # (vars_files, group_vars/host_vars) surface this inside their own
    # error wrappers, exactly like ansible's DataLoader does.
    def self.decrypt_failure_message(error : Exception) : String
      case error
      when NoSecretsError
        "Attempting to decrypt but no vault secrets found."
      else
        "Decryption failed (no vault secrets were found that could decrypt)."
      end
    end

    # Like maybe_decrypt, but for a parsed variable value rather than a raw
    # file - covers Ansible's other vault use case: a single value inline in
    # an otherwise-plaintext vars file, tagged `!vault` (what `ansible-vault
    # encrypt_string` produces, e.g. `db_password: !vault |`). Crystal's
    # YAML parser drops unknown tags and hands back the tagged scalar as a
    # plain string, so an inline-vault value already looks exactly like a
    # vault-encrypted file's content by the time it reaches here - the same
    # header check and decrypt() do the job. Recurses into arrays/hashes so
    # a vault-encrypted value nested inside a list or mapping var is also
    # caught.
    def self.maybe_decrypt_json(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when String
        # A blob none of the supplied secrets can open is left AS IS
        # rather than aborting the parse. Ansible defers the
        # failure to the point of USE - a playbook carrying a prod-only
        # vault var still runs fine on a dev box with only the dev
        # secret, as long as no task actually references it. The
        # substitutor raises if such a value is ever rendered.
        if encrypted?(raw)
          begin
            JSON::Any.new(maybe_decrypt(raw))
          rescue
            value
          end
        else
          value
        end
      when Array
        JSON::Any.new(raw.map { |item| maybe_decrypt_json(item) })
      when Hash
        JSON::Any.new(raw.transform_values { |item| maybe_decrypt_json(item) })
      else
        value
      end
    end

    # Converts a YAML::Any value to JSON::Any, recursively stringifying
    # every hash key at every nesting level - unlike the `JSON.parse(
    # value.to_json)` round-trip used in several places in this codebase,
    # which crashes ("Can't convert Bool to a JSON object key") on a real,
    # supported Ansible/Jinja2 idiom: a dict keyed by a bare YAML boolean
    # (`true:`/`false:`/`yes:`/`no:`), which Python's own YAML loader
    # happily parses as a bool-keyed dict and Jinja2 happily indexes with
    # `dict[some_bool_expression]`. JSON has no non-string-key concept at
    # all, so krikri-playbook's own JSON::Any-based variable
    # representation encodes the key instead. Found benchmarking
    # robertdebock.tailscale's own `tailscale_sysctl_file`/
    # `tailscale_command` vars, both keyed by a bare boolean - the crash
    # happened at PARSE time, before any task ran, taking down the entire
    # playbook.
    #
    # *typed_keys* keeps a Python scalar key's type the way the engine
    # encodes a dict literal's non-string key (issue #2801): Python's
    # loader turns an unquoted `1:` into an int and `true:` into True, so
    # dict2items reports the int and to_yaml dumps it bare. Variable values
    # ask for that; module arguments keep plain strings, the same JSON text
    # json.dumps writes for a non-string key.
    #
    # *time_mode* selects the text a YAML Time scalar becomes (issue #3626):
    # :text keeps Python str(date)/str(datetime) (the default, matching the
    # YAML::Any#to_json override); :iso is datetime.isoformat(), which
    # AnsibleJSONEncoder writes when a raw YAML date/time becomes a module
    # argument; :marker carries the native host object marker so a stored
    # variable/fact keeps its Python date/datetime type into the Jinja
    # layer. Recurses through Hash/Array so nested leaves get the same mode.
    def self.yaml_value_to_json(value : YAML::Any, typed_keys : Bool = false, time_mode : Symbol = :text) : JSON::Any
      case raw = value.raw
      when Hash
        result = Hash(String, JSON::Any).new
        raw.each do |k, v|
          result[yaml_key_text(k, typed_keys, time_mode)] = yaml_value_to_json(v, typed_keys, time_mode)
        end
        JSON::Any.new(result)
      when Array
        JSON::Any.new(raw.map { |item| yaml_value_to_json(item, typed_keys, time_mode) })
      when Time
        case time_mode
        when :marker
          JSON::Any.new(Krikri.temporal_wire_marker_for_time(raw))
        when :iso
          JSON::Any.new(Krikri.python_yaml_time_iso_text(raw))
        else
          JSON::Any.new(Krikri.python_yaml_time_text(raw))
        end
      when Float64
        # Crystal's Float64#to_json raises JSON::Error for NaN/infinite
        # floats ("Infinity not allowed in JSON"), which aborted the whole
        # parse for a perfectly legal YAML value like a role default
        # `x: .inf`. JSON::Any holds the raw float fine in memory; only
        # serializing it back to JSON text would fail, and ansible (whose
        # loader produces the same Python float) accepts the role.
        JSON::Any.new(raw)
      when Slice(UInt8)
        # A YAML `!!binary` scalar is Bytes in Crystal, while ansible's
        # PyYAML loader keeps it as bytes that template to their text
        # content ("hi" for aGk=). JSON has no bytes type, so carry the
        # text instead of letting Slice(UInt8)#to_json raise.
        JSON::Any.new(String.new(raw))
      else
        JSON.parse(value.to_json)
      end
    end

    private def self.stringify_yaml_key(key : YAML::Any) : String
      case raw = key.raw
      when Bool
        raw.to_s
      else
        key.to_s
      end
    end

    # A variable mapping key as the engine's key marker: the Python scalar
    # types YAML resolves (int, bool, None, float, and a too-wide int
    # literal from yaml_bigint.cr) keep their type the way a dict literal
    # in a template does (KrikriJinja.dict_key is that same encoding, so
    # `d[1]` and `{% for %}` see one convention). Dates and containers have
    # no Python JSON key form here and keep their previous text. Public
    # because the from_yaml filter loads documents into the same variable
    # world and must type their keys the same way.
    def self.yaml_key_text(key : YAML::Any, typed_keys : Bool, time_mode : Symbol = :text) : String
      # A YAML date/datetime mapping key (issue #3626): :iso uses the ISO
      # 'T' text module args JSON serialization writes, :marker uses Python
      # str(date)/str(datetime) for stored variable keys, and :text keeps
      # the historical Crystal key.to_s stringification.
      if time_mode != :text && (raw = key.raw).is_a?(Time)
        time = raw.as(Time)
        case time_mode
        when :iso    then return Krikri.python_yaml_time_iso_text(time)
        when :marker then return Krikri.python_yaml_time_text(time)
        end
      end
      return stringify_yaml_key(key) unless typed_keys
      scalar = case raw = key.raw
               when Nil     then JSON::Any.new(nil)
               when Bool    then JSON::Any.new(raw)
               when Int64   then JSON::Any.new(raw)
               when Float64 then JSON::Any.new(raw)
               when String  then JSON::Any.new(raw)
               else              return stringify_yaml_key(key)
               end
      KrikriJinja.dict_key(KrikriJinja.from_json_any(scalar))
    end

    def self.decrypt(content : String, password : String) : String
      lines = content.strip.lines
      raise Error.new("Not a vault-encrypted file (missing header)") if lines.empty?

      header = lines[0]
      raise Error.new("Not a vault-encrypted file (missing $ANSIBLE_VAULT header)") unless header.starts_with?(HEADER_PREFIX)

      cipher_name = header.split(";")[2]?
      raise Error.new("Unsupported vault cipher: #{cipher_name || "unknown"} (only AES256 is supported)") unless cipher_name == "AES256"

      wrapped_hex = lines[1..].join
      body = hex_decode(wrapped_hex)
      parts = String.new(body).split("\n")
      raise Error.new("Malformed vault content") unless parts.size == 3

      salt = hex_decode(parts[0])
      expected_hmac = parts[1]
      ciphertext = hex_decode(parts[2])

      key, hmac_key, iv = derive_keys(password, salt)

      computed_hmac = OpenSSL::HMAC.hexdigest(:sha256, hmac_key, ciphertext)
      unless constant_time_compare(computed_hmac, expected_hmac)
        raise WrongPasswordError.new("Vault decryption failed: HMAC mismatch (wrong password?)")
      end

      padded = aes_ctr(ciphertext, key, iv, encrypt: false)
      String.new(remove_pkcs7_padding(padded))
    end

    # *vault_id* is the identity label `ansible-vault encrypt --encrypt-vault-id`
    # picked. Like ansible's format_vaulttext_envelope, a label other than
    # "default" writes the 1.2 header that names it; no label or "default"
    # keeps the 1.1 header.
    def self.encrypt(plaintext : String, password : String, vault_id : String? = nil) : String
      salt = Random::Secure.random_bytes(SALT_SIZE)
      key, hmac_key, iv = derive_keys(password, salt)

      padded = add_pkcs7_padding(plaintext.to_slice)
      ciphertext = aes_ctr(padded, key, iv, encrypt: true)
      hmac_hex = OpenSSL::HMAC.hexdigest(:sha256, hmac_key, ciphertext)

      body = "#{salt.hexstring}\n#{hmac_hex}\n#{ciphertext.hexstring}"
      wrapped_hex = body.to_slice.hexstring

      header = if vault_id && !vault_id.empty? && vault_id != "default"
                 "#{HEADER_PREFIX}1.2;AES256;#{vault_id}\n"
               else
                 "#{HEADER_PREFIX}1.1;AES256\n"
               end

      String.build do |str|
        str << header
        pos = 0
        while pos < wrapped_hex.size
          str << wrapped_hex.byte_slice(pos, Math.min(WRAP_COLUMN, wrapped_hex.size - pos)) << '\n'
          pos += WRAP_COLUMN
        end
      end
    end

    # PBKDF2-HMAC-SHA256(password, salt, 10_000, 80 bytes) split into
    # {aes_key(32), hmac_key(32), iv(16)}.
    private def self.derive_keys(password : String, salt : Bytes) : {Bytes, Bytes, Bytes}
      derived = OpenSSL::PKCS5.pbkdf2_hmac(password, salt, PBKDF2_ROUNDS, OpenSSL::Algorithm::SHA256, DERIVED_SIZE)
      {derived[0, 32], derived[32, 32], derived[64, 16]}
    end

    private def self.aes_ctr(data : Bytes, key : Bytes, iv : Bytes, encrypt : Bool) : Bytes
      cipher = OpenSSL::Cipher.new("aes-256-ctr")
      encrypt ? cipher.encrypt : cipher.decrypt
      cipher.key = key
      cipher.iv = iv

      io = IO::Memory.new
      io.write(cipher.update(data))
      io.write(cipher.final)
      io.to_slice
    end

    private def self.add_pkcs7_padding(data : Bytes) : Bytes
      pad_len = BLOCK_SIZE - (data.size % BLOCK_SIZE)
      data + Bytes.new(pad_len, pad_len.to_u8)
    end

    private def self.remove_pkcs7_padding(data : Bytes) : Bytes
      return data if data.empty?
      pad_len = data[-1].to_i
      raise Error.new("Vault decryption failed: invalid padding") if pad_len == 0 || pad_len > data.size
      data[0, data.size - pad_len]
    end

    private def self.hex_decode(hex : String) : Bytes
      hex = hex.strip
      raise Error.new("Malformed vault content: odd-length hex data") if hex.size.odd?
      Bytes.new(hex.size // 2) { |i| hex[i * 2, 2].to_u8(16) }
    rescue ArgumentError
      raise Error.new("Malformed vault content: invalid hex data")
    end

    # Constant-time string comparison so a mistyped/wrong vault password
    # can't be distinguished from a corrupted file via response-time
    # side channels.
    private def self.constant_time_compare(a : String, b : String) : Bool
      return false if a.bytesize != b.bytesize
      result = 0
      a.each_byte.zip(b.each_byte) { |x, y| result |= (x ^ y) }
      result == 0
    end
  end

  # A vault-encrypted FILE a play loads (a role's vars/main.yml, its
  # defaults/main.yml, its tasks/main.yml, ...) that no supplied vault
  # secret can open. ansible-core's DataLoader raises AnsibleVaultError
  # there and ansible-playbook refuses the WHOLE run before any play
  # output: "[ERROR]: <vault message>" plus the file's Origin block (path
  # only - no line/column, no source excerpt) on STDERR, rc=1 (verified
  # against 2.19.11 with fogartyp.oraswdb-install's own vault-encrypted
  # vars/main.yml, issue #873: with no secrets configured it prints
  # "Attempting to decrypt but no vault secrets found.", with secrets that
  # all fail it prints "Decryption failed (no vault secrets were found
  # that could decrypt)." - both rc=1). Not the parser-error rc=4, and
  # not the per-play soft-skip ("Warning: Failed to parse play N" -> "No
  # valid plays found in playbook", rc=4) this engine used to degrade
  # into when the raw Vault::Error reached the per-play rescue.
  class VaultFileError < Exception
    include TypedRefusal
    getter path : String

    def initialize(@path : String, message : String)
      super(message)
    end

    def render : String
      "[ERROR]: #{message}\nOrigin: #{File.expand_path(@path)}\n\n"
    end

    def exit_code : Int32
      1
    end
  end

  # A vault-encrypted `vars_files:` entry no supplied vault secret can
  # open. ansible-core's vars manager wraps the loader's vault error as
  # "Invalid vars_files file '<path>'", printed as a two-level exception
  # block BEFORE any PLAY output with rc=1 (live-verified vs 2.21.6): the
  # first line repeats the path and reason, then the same two-level chain
  # ansible renders for every wrapped error. A path templated against host
  # facts can only be resolved once those facts exist, and ansible's late
  # load is NOT wrapped: just the bare reason line after the PLAY banner,
  # rc=4 (also live-verified) - the `deferred` shape below.
  class VarsFilesVaultError < Exception
    include TypedRefusal
    getter path : String
    getter detail : String

    def initialize(@path : String, @detail : String, @deferred : Bool = false)
      super(deferred ? detail : "Invalid vars_files file '#{path}': #{detail}")
    end

    def render : String
      return "[ERROR]: #{detail}\n" if @deferred
      "[ERROR]: #{message}\n\nInvalid vars_files file '#{path}'.\n\n<<< caused by >>>\n\n#{detail}\nOrigin: #{File.expand_path(path)}\n\n"
    end

    def exit_code : Int32
      @deferred ? 4 : 1
    end
  end
end
