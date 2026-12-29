require "json"
require "yaml"
require "system/user"
require "./ansible_splitter"
require "./unsafe_values"
require "./var_origin"
require "./vault"
require "./yaml_user_data"

module Krikri
  # `-e` / `--extra-vars`, Ansible's highest-precedence variable
  # scope. Every accepted form below was checked against a
  # ansible-core 2.21.6 before being implemented here:
  #
  #   -e key=value            one or more whitespace-separated k=v pairs;
  #                           the value is ALWAYS a string, so
  #                           `-e num=5` yields "5" (type_debug: str),
  #                           not the integer 5
  #   -e '{"k": 1}'          a JSON object - real types preserved, so
  #                           num stays an int here
  #   -e @vars.yml            load a YAML (or JSON) file, whole-file or
  #                           inline vault values decrypted
  #   repeated -e             later occurrences win on a key collision
  #
  # Precedence relative to everything else is handled by the executor,
  # which applies the parsed result last - see TaskExecutor's @extra_vars.
  module ExtraVarsParser
    class Error < Exception
    end

    # Parses CLI occurrences in order, merging later over earlier.
    def self.parse(occurrences : Array(String)) : Hash(String, JSON::Any)
      parse_with_origins(occurrences)[0]
    end

    # Same merge, plus the ORIGINS of the values that came from an
    # `-e @file` occurrence (see VarOrigin): real points a name-template
    # error inside such a value at the FILE's own value position
    # (live-verified vs 2.19.11: an `-e @extra.yml` entry
    # `evf: "{{ undef_evf }}"` reports `Origin: .../extra.yml:1:6` with
    # the usual excerpt+caret, NOT `Origin: <CLI option '-e'>`). k=v and
    # inline-JSON occurrences have no file origin; a key they (re)define
    # ERASES any file origin an earlier occurrence gave it, matching the
    # value that actually wins.
    def self.parse_with_origins(occurrences : Array(String)) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      occurrences.each do |raw|
        values, file_origins = parse_one_with_origins(raw)
        values.each do |key, value|
          merged[key] = value
          origin = file_origins.try(&.[key]?)
          if origin
            origins[key] = origin
          else
            origins.delete(key)
          end
        end
      end
      {merged, origins}
    end

    # The dispatch reads the RAW occurrence, never a stripped copy: real's
    # load_extra_vars skips only a falsy string, so `-e '   '` and a
    # leading-space JSON/`@file` go through parse_kv, and a trailing space
    # in an `@file` path is part of the path.
    private def self.parse_one_with_origins(raw : String) : {Hash(String, JSON::Any), Hash(String, VarOrigin)?}
      if raw.empty?
        empty = {} of String => JSON::Any
        return {empty, nil}
      end

      case raw[0]
      when '@'      then from_file(raw[1..])
      when '{', '[' then {from_structured(raw), nil}
      when '/', '.' then raise Error.new("Please prepend extra_vars filename '#{raw}' with '@'")
      else               {from_pairs(raw), nil}
      end
    end

    private def self.from_file(path : String) : {Hash(String, JSON::Any), Hash(String, VarOrigin)?}
      expanded = expand_user(path)
      raise Error.new("extra-vars file not found: #{path}") unless File.exists?(expanded)
      if File.directory?(expanded)
        message = "An error occurred while trying to read the file '#{expanded}': " +
                  "[Errno 21] Is a directory: '#{expanded}'"
        raise Error.new(message)
      end

      text = begin
        Vault.maybe_decrypt(File.read(expanded))
      rescue ex : Vault::Error
        raise Error.new(Vault.decrypt_failure_message(ex))
      rescue ex : IO::Error
        raise Error.new("An error occurred while trying to read the file '#{expanded}': #{ex.message}")
      end

      values = from_structured(text, source: expanded)
      # The file's top-level keys' own source positions - real reports
      # the failing value's own line/column (and excerpt) in the file,
      # exactly like a vars_files: entry.
      {values, VarOrigin.vars_file_origins(expanded, values.keys)}
    end

    # os.path.expanduser for the `@file` path, which real's DataLoader
    # resolves through path_dwim before reading: `~`/`~/...` use HOME
    # (falling back to the passwd entry), `~user` the user's passwd home,
    # and an unknown user leaves the path untouched.
    private def self.expand_user(path : String) : String
      return path unless path.starts_with?('~')

      slash = path.index('/', 1)
      index = slash || path.size
      home = if index == 1
               ENV["HOME"]? || System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
             else
               System::User.find_by?(name: path[1...index]).try(&.home_directory)
             end
      return path unless home && !home.empty?

      home + path[index..]
    end

    # JSON and YAML both, because Ansible accepts either for an
    # inline value and for an @file - and JSON is a subset of YAML, so
    # one parser covers both. Parsed via YAML::Any then re-encoded to
    # JSON::Any, the representation the rest of the engine uses.
    private def self.from_structured(text : String, source : String? = nil) : Hash(String, JSON::Any)
      parsed = begin
        UnsafeValues.mark_yaml_text(text, source)
        Krikri::YamlUserData.parse(text)
      rescue ex
        raise Error.new("could not parse extra-vars#{source ? " from #{source}" : ""}: #{ex.message}")
      end

      hash = parsed.as_h?
      unless hash
        where = source ? " from #{source}" : ""
        raise Error.new("extra-vars#{where} must be a mapping of names to values, not a #{parsed.raw.class}")
      end

      result = {} of String => JSON::Any
      hash.each do |key, value|
        # A YAML extra-vars file's nested mapping keys keep their Python
        # types, the same variable semantics every other vars source has
        # (issue #2801); the top-level names stay text.
        result[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
      end
      result
    end

    # `-e "k1=v1 k2=v2"` - Ansible's parse_kv, so values stay strings,
    # escapes decode (\n, \t, \xNN, \uNNNN, \N{name}, quotes) and only the
    # first unescaped '=' separates key from value; a token whose `=`
    # signs are all escaped joins `_raw_params` with the escapes removed.
    private def self.from_pairs(text : String) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      begin
        AnsibleSplitter.parse_kv(text).each do |key, value|
          result[key] = JSON::Any.new(value)
        end
      rescue ex : AnsibleSplitter::ParserError
        raise Error.new(ex.message)
      end
      result
    end
  end
end
