require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Raised for a `-a` string that passes real's brace test (`startswith('{')`
    # and `endswith('}')`) but is not valid JSON: ansible's json.loads
    # raises an uncaught JSONDecodeError there (issue #3624).
    class AdhocJsonParseError < Exception
    end

    # Parses an ad-hoc `-a` string into the same wire #parse_module_params
    # builds for a playbook task's YAML args, so native JSON types and
    # containers survive the strings-only wire (issue #3624). A JSON object
    # is detected the way ansible-core 2.21.6's AdHocCLI._play_ds does:
    # literal startswith('{') and endswith('}') on the UNSTRIPPED string,
    # with `{}` falsy and therefore falling through to parse_kv. The second
    # return value is the args mapping real puts in the generated task dict
    # (the ad-hoc [ERROR] Origin body and `<CLI option '-a'>` values).
    def self.parse_adhoc_args(module_name : String, raw_args : String) : {Hash(String, String), Hash(String, LiteralParam)?, Hash(String, JSON::Any)}
      params = Hash(String, String).new
      repr_args = Hash(String, JSON::Any).new
      return {params, nil, repr_args} if raw_args.empty?

      json_object = nil.as(Hash(String, JSON::Any)?)
      if raw_args.starts_with?("{") && raw_args.ends_with?("}")
        parsed = begin
          Krikri::BigJson.parse(raw_args, escape_user_strings: true)
        rescue ex : JSON::ParseException | OverflowError
          detail = ex.is_a?(JSON::ParseException) ? python_json_error_detail(raw_args, ex) : (ex.message || "Invalid JSON")
          raise AdhocJsonParseError.new(detail)
        end
        if hash = parsed.as_h?
          json_object = hash unless hash.empty?
        end
      end

      literal_params = nil.as(Hash(String, LiteralParam)?)
      json_path = !json_object.nil?
      if json_object
        yaml_value = yaml_from_json(JSON::Any.new(json_object))
        yaml_hash = yaml_value.as_h
        module_short = module_name.rpartition('.')[2]
        yaml_hash.each do |key, value|
          key_text = key.to_s
          params[key_text] = module_param_wire(module_short, key_text, value) ||
                             generic_param_wire(module_name, key_text, value)
        end
        literal_params = literal_param_values(yaml_value, params)
        json_object.each { |k, v| repr_args[k] = v }
      elsif RAW_COMMAND_MODULES.includes?(module_name)
        # Ad-hoc `-a` strings go through the same mod_args → parse_kv →
        # split_args path as playbook task free-form strings in
        # Ansible, so the line-continuation strip applies here too.
        cmd, special = extract_command_special_params(strip_line_continuation_tokens(raw_args))
        # Same empty-free-form rule as TaskExecutor.drop_empty_free_form_
        # command (which the ad-hoc Task never reaches - only raw: marks
        # module_args_string_form): real's parse_kv adds no command key
        # when the string is empty (`-m command -a 'creates=/x'`), so the
        # required_one_of gate sees no command source at all.
        params["cmd"] = cmd unless cmd.empty?
        special.each do |key, value|
          params[key] = value
          repr_args[key] = JSON::Any.new(value)
        end
        repr_args["_raw_params"] = JSON::Any.new(cmd) unless cmd.empty?
      else
        # Same "_raw_params" rule as the playbook-task string branch of
        # #parse_module_params below: only when leftover non-kv tokens
        # exist, never for a fully key=value string.
        kv_params, raw_leftover = parse_inline_kv_params(raw_args)
        kv_params.each do |key, value|
          params[key] = value
          repr_args[key] = JSON::Any.new(value)
        end
        if raw_leftover
          params["_raw_params"] = raw_leftover
          repr_raw = raw_args.ends_with?(' ') && raw_leftover.empty? == false ? "#{raw_leftover} " : raw_leftover
          repr_args["_raw_params"] = JSON::Any.new(repr_raw)
        end
      end

      # `that=<condition>` on an ad-hoc `-a` string is a single bare
      # condition string, same shape Ansible accepts for assert:'s
      # `that:` - but AssertPlugin (see plugins/assert.cr) always expects
      # the JSON-array-encoded form #parse_module_params's own yaml.as_h?
      # branch produces for a playbook task, not a raw string. Without
      # this, `ansible host -m assert -a 'that="1 == 1"'` crashed outright
      # (Array(String).from_json on a bare "1 == 1" - "Expected
      # BeginArray but was Int"). The JSON-object path above already
      # leaves a list-valued `that` as a JSON array through AssertThat, so
      # only a string-valued one needs wrapping here.
      if !json_path && module_name.rpartition('.')[2] == "assert" && (that = params["that"]?) && !that.starts_with?("[")
        params["that"] = [that].to_json
      end

      {params, literal_params, repr_args}
    end

    # Python json.JSONDecodeError's wording for a Crystal parse failure: the
    # detail string real's uncaught json.loads prints in its Unexpected
    # Exception traceback (issue #3624).
    private def self.python_json_error_detail(raw : String, ex : JSON::ParseException) : String
      chars = raw.chars
      if ex.message.try(&.starts_with?("Unterminated string"))
        if pos = json_unterminated_string_start(chars)
          line, col = json_line_col(chars, pos)
          return "Unterminated string starting at: line #{line} column #{col} (char #{pos})"
        end
      end
      line = ex.line_number
      col = ex.column_number
      pos = json_char_index(chars, line, col)
      ch = chars[pos]?
      prev_idx = json_prev_nonspace(chars, pos - 1)
      if ch && (ch == '}' || ch == ']') && prev_idx && chars[prev_idx] == ','
        comma_pos = prev_idx
        l, c = json_line_col(chars, comma_pos)
        kind = ch == '}' ? "object" : "array"
        return "Illegal trailing comma before end of #{kind}: line #{l} column #{c} (char #{comma_pos})"
      end
      if pos > 0
        prefix = chars[0...pos].join
        begin
          JSON.parse(prefix)
          return "Extra data: line #{line} column #{col} (char #{pos})"
        rescue
        end
      end
      before = chars[0...pos].join.rstrip
      prev = before[-1]?
      container = json_enclosing_container(chars, pos)
      if ch && (prev_idx = json_prev_nonspace(chars, pos - 1)) &&
         (chars[prev_idx].letter? || ('0'..'9').includes?(chars[prev_idx]))
        tok_start = prev_idx
        while tok_start > 0 && (chars[tok_start - 1].letter? || ('0'..'9').includes?(chars[tok_start - 1]) || chars[tok_start - 1] == '.' || chars[tok_start - 1] == '_')
          tok_start -= 1
        end
        token = chars[tok_start..prev_idx].join
        unless token.in?("true", "false", "null", "NaN", "Infinity", "-Infinity") || token.match(/\A-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\z/)
          l, c = json_line_col(chars, tok_start)
          return "Expecting value: line #{l} column #{c} (char #{tok_start})"
        end
      end
      message = if prev == ':'
                  "Expecting value"
                elsif prev == '{' || prev == ','
                  container == '{' ? "Expecting property name enclosed in double quotes" : "Expecting value"
                elsif prev == '"' && json_string_was_object_key?(chars, pos)
                  "Expecting ':' delimiter"
                elsif container == '{' || container == '['
                  "Expecting ',' delimiter"
                else
                  "Expecting value"
                end
      "#{message}: line #{line} column #{col} (char #{pos})"
    end

    private def self.json_unterminated_string_start(chars : Array(Char)) : Int32?
      in_string = false
      escaped = false
      start = 0
      chars.each_with_index do |char, char_index|
        if in_string
          if escaped
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == '"'
            in_string = false
          end
        elsif char == '"'
          in_string = true
          start = char_index
        end
      end
      in_string ? start : nil
    end

    private def self.json_char_index(chars : Array(Char), line : Int32, col : Int32) : Int32
      l = 1
      c = 1
      chars.each_with_index do |char, char_index|
        return char_index if l == line && c == col
        if char == '\n'
          l += 1
          c = 1
        else
          c += 1
        end
      end
      chars.size
    end

    private def self.json_line_col(chars : Array(Char), pos : Int32) : {Int32, Int32}
      line = 1
      col = 1
      pos.times do |i|
        if chars[i] == '\n'
          line += 1
          col = 1
        else
          col += 1
        end
      end
      {line, col}
    end

    private def self.json_prev_nonspace(chars : Array(Char), index : Int32) : Int32?
      i = index
      while i >= 0
        return i unless chars[i].whitespace?
        i -= 1
      end
      nil
    end

    private def self.json_enclosing_container(chars : Array(Char), pos : Int32) : Char?
      stack = [] of Char
      in_string = false
      escaped = false
      pos.times do |i|
        ch = chars[i]
        if in_string
          if escaped
            escaped = false
          elsif ch == '\\'
            escaped = true
          elsif ch == '"'
            in_string = false
          end
          next
        end
        case ch
        when '"'
          in_string = true
        when '{', '['
          stack << ch
        when '}', ']'
          stack.pop?
        end
      end
      stack.last?
    end

    # Whether the string literal immediately before *pos* is an object key
    # (preceded by `{` or `,` rather than `:` or `[`).
    private def self.json_string_was_object_key?(chars : Array(Char), pos : Int32) : Bool
      i = pos - 1
      while i >= 0 && chars[i].whitespace?
        i -= 1
      end
      return false unless i >= 0 && chars[i] == '"'
      i -= 1
      while i >= 0
        ch = chars[i]
        if ch == '"'
          before = json_prev_nonspace(chars, i - 1)
          return before ? (chars[before] == '{' || chars[before] == ',') : true
        end
        i -= 1
      end
      false
    end

    def self.parse_adhoc_params(module_name : String, raw_args : String) : Hash(String, String)
      parse_adhoc_args(module_name, raw_args)[0]
    end

    # JSON -> YAML::Any so the playbook parser's module_param_wire strategies
    # and literal_param_values can be reused for ad-hoc JSON args (issue #3624).
    private def self.yaml_from_json(value : JSON::Any) : YAML::Any
      case raw = value.raw
      when Hash(String, JSON::Any)
        hash = Hash(YAML::Any, YAML::Any).new
        raw.each { |k, v| hash[YAML::Any.new(k)] = yaml_from_json(v) }
        YAML::Any.new(hash)
      when Array(JSON::Any)
        YAML::Any.new(raw.map { |item| yaml_from_json(item) })
      when Nil
        YAML::Any.new(nil)
      when Bool, Int64, Float64, String
        YAML::Any.new(raw)
      else
        YAML::Any.new(raw.as_s)
      end
    end

    # docker_container's list-typed options (`command`, `entrypoint`,
    # `volumes`, `ports`/`published_ports`, and the list form of the
    # dict-typed `env` / `labels`) travel JSON-encoded rather than on
    # the generic comma-joined wire, because a comma inside one element
    # is meaningful there - see #parse_module_params.
    DOCKER_CONTAINER_LIST_PARAMS = {"docker_container"}
    DOCKER_CONTAINER_LIST_KEYS   = %w[
      command entrypoint volumes ports published_ports env labels tmpfs
      exposed_ports expose exposed capabilities cap_drop devices dns_servers
      dns_opts dns_search_domains groups links security_opts ulimits
      volumes_from device_cgroup_rules env_file sysctls storage_opts etc_hosts
      log_options log_opt mounts networks device_read_bps device_write_bps
      device_read_iops device_write_iops device_requests
      comparisons healthcheck pull
    ]
    # containers.podman.podman_container's list-typed options (plus the raw
    # `command:`) keep their YAML list shape under the whole-value literal
    # marker: the generic comma-joined wire would fuse an argv/volume/env
    # member containing a comma into two entries (and a list `command:` into
    # one string that PodmanModuleParams then whitespace-splits instead of
    # passing as argv). PodmanContainerPlugin decodes the marker back.
    PODMAN_CONTAINER_LIST_PARAMS = {"podman_container"}
    PODMAN_CONTAINER_LIST_KEYS   = %w[
      attach cap_add cap_drop capabilities cmd_args command device
      device_read_bps device_read_iops device_write_bps device_write_iops
      dns dns_search dns_search_domains dns_servers env_file env_files
      expose exposed exposed_ports gidmap group_add groups hooks_dir mount
      mounts net network network_alias network_aliases network_mode ports
      preserve_fd publish published published_ports quadlet_options requires
      secrets security_opt uidmap ulimit ulimits unsetenv volume volumes
      volumes_from
      annotation blkio_weight_device cgroup_conf env env_merge etc_hosts
      add_hosts generate_systemd label labels log_opt log_options sysctl tmpfs
    ]

    # The docker_container list wire: a list whose members are all
    # scalars keeps the historical stringify-then-JSON form, while a
    # list with dict/nested members (mounts:, networks:,
    # device_*_bps:) travels as its native JSON - stringifying those
    # would crush each dict to its to_s text (issue #2529).
    private def self.docker_container_list_wire(items : Array(YAML::Any)) : String
      if items.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
        native_wire_json(YAML::Any.new(items))
      else
        items.map { |item| stringify_value(item) }.to_json
      end
    end

    # Whether the YAML-octal rescue for an integer mode:/directory_mode:
    # literal should fire for this module. The rescue exists for the
    # permission-style modules whose argspec declares the option
    # `type: raw` (file/copy/template...) - those reinterpret the int
    # through `'%04o'` as a permission. A module whose `mode` is an
    # ordinary typed option must keep the int's DECIMAL text instead:
    # async_status's `mode` is a str-typed choices param (status/cleanup),
    # and real ansible-playbook's invalid-choice error for
    # `async_status: mode: 36` echoes "got: 36" - the unconditioned octal
    # wire made krikri report "got: 044" there (issue #759). A module the
    # argspec table doesn't know keeps the old always-convert behavior, so
    # a table coverage gap can't newly corrupt a real permission mode.
    private def self.mode_octal_rescue_applies?(module_name : String, option : String) : Bool
      spec_type = ArgspecValidator.option_type(module_name, option)
      return true unless spec_type
      spec_type == "raw"
    end

    # The argspec types whose checker REPLACES a non-string YAML container
    # with Python's str()/repr() of it before the module body runs
    # (validation.py: check_type_str goes through to_native, whose
    # nonstring strategy is 'simplerepr'; check_type_path delegates to it),
    # so the module - or its action plugin - really operates on that text.
    SCALAR_CONVERTING_OPTION_TYPES = {"str", "path"}

    # The argspec types whose checker REJECTS a non-string YAML container
    # outright, so the task fails on the container's own type/repr and the
    # module body never runs (validation.py's check_type_int/float/bool/
    # dict and the two callables AnsibleModule registers by name).
    SCALAR_REJECTING_OPTION_TYPES = {"int", "int_callable", "float", "bool", "dict", "str_no_conversion"}

    # The argspec types whose checker keeps a container as the native Python
    # list/dict the module sees (validation.py's check_type_raw/jsonarg/...):
    # the container rides NON_STRING_PARAM_PREFIX so the plugin's
    # non_string_param still exposes it instead of a comma-joined scalar.
    SCALAR_NATIVE_CONTAINER_OPTION_TYPES = {"raw", "jsonarg", "bytes", "bits"}

    # Wire for a non-string container under a SCALAR-typed option, else nil.
    # Real's checker runs first (live-verified vs 2.21.6): str/path keep the
    # Python str() repr (goes on the wire); int/float/bool/dict fail with the
    # container's type/repr - that rides NON_STRING_PARAM_PREFIX (issue #2661).
    private def self.scalar_option_container_wire(module_name : String, option : String, value : YAML::Any) : String?
      return nil unless value.as_a? || value.as_h?
      spec_type = ArgspecValidator.option_type(module_name, option) || return nil
      if SCALAR_CONVERTING_OPTION_TYPES.includes?(spec_type)
        if Krikri.action_precheck_native_option?(module_name, option)
          return Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
        return RoleBoolKeywords.python_repr(value)
      end
      if SCALAR_NATIVE_CONTAINER_OPTION_TYPES.includes?(spec_type)
        return Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
      end
      # A list under a rejecting type is the shape the generic comma-join
      # destroys; a dict already reaches the checkers as its JSON text.
      return nil unless value.as_a?
      return nil unless SCALAR_REJECTING_OPTION_TYPES.includes?(spec_type)
      Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
    end

    private def self.native_container_option?(module_name : String, option : String) : Bool
      spec_type = ArgspecValidator.option_type(module_name, option)
      !!spec_type && SCALAR_NATIVE_CONTAINER_OPTION_TYPES.includes?(spec_type)
    end

    # Native JSON text for a YAML value on the plugin wire: Vault's converter
    # carries non-finite floats as Float64 and turns YAML !!binary bytes into
    # their text, and encode_native_wire_json rewrites non-finite floats to
    # the sentinel string every plugin-side decoder restores - JSON::Any's
    # own to_json raises "Infinity not allowed in JSON" on them.
    # *time_mode* selects how a YAML Time scalar serializes (issue #3626):
    # :iso (the default) is Python's isoformat() as module args JSON
    # serialization renders it (`AnsibleJSONEncoder`), while :marker keeps
    # the native date/datetime marker for nested values in stored facts.
    private def self.native_wire_json(value : YAML::Any, typed_keys : Bool = false, time_mode : Symbol = :iso) : String
      Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value, typed_keys: typed_keys, time_mode: time_mode))
    end

    # Whether a scalar string parses as a JSON object/array - the shape
    # Ansible's argument-spec machinery sees as text for str/list options
    # unless the parser marks it (see the deploy_helper/dnf_config_manager
    # branch above).
    private def self.json_container_string?(text : String) : Bool
      stripped = text.lstrip
      return false unless stripped.starts_with?('{') || stripped.starts_with?('[')
      parsed = JSON.parse(text) rescue return false
      parsed.raw.is_a?(Hash) || parsed.raw.is_a?(Array)
    end

    # The wire key for one module param (see the VARNAME_KEY_TYPE_PREFIX
    # comment in param_sentinels.cr, issue #2673): Ansible's loader keeps
    # YAML keys' native tagged types. Task-args finalization crashes when a
    # string key is mixed with a non-string one, controller-side action
    # validation's unsupported-params join dies on a non-string key
    # (issue #3627), and set_fact/set_stats validate non-string fact names
    # with that type named; so every module's non-string key keeps its
    # native type behind the marker. The string keys stay plain text.
    private def self.param_wire_key(key : YAML::Any) : String
      text = key.to_s
      case raw = key.raw
      when String
        # A too-wide integer literal arrives as a bigint-sentinel STRING
        # (yaml_bigint.cr) - it IS an int to real, so it marks as one,
        # payload digits and all, rather than falling through unmarked
        # with the sentinel text as its wire key (issue #2673).
        if digits = Krikri.bigint_digits(raw)
          Krikri.varname_key_marked(digits, JSON::Any.new(digits.to_i64? || 0_i64))
        else
          text
        end
      when Time
        # A YAML date/datetime key: no JSON form, so the payload is its
        # ISO text as a JSON string and the type name ('date' vs
        # 'datetime') is re-derived from that text at the refusal site.
        # The wire text is Python str()'s normalized form (not Crystal
        # Time#to_s "... UTC"), so the cause-Origin scan and message
        # markers see the spelling Python produces (issue #3626).
        Krikri.varname_key_marked(Krikri.python_yaml_time_text(raw), JSON::Any.new(Krikri.python_yaml_time_iso_text(raw)))
      when Int64, Int32, Float64, Bool, Nil
        Krikri.varname_key_marked(text, JSON::Any.new(raw))
      else
        text
      end
    end

    # set_stats' `data:` sub-keys' native YAML values, as the JSON
    # payload behind Krikri::DATA_KEY_TYPES_SUFFIX on the `data` param
    # value (issue #2673): set_stats' action validates every `data` key
    # with validate_variable_name, but the sub-keys travel inside the
    # param's NATIVE_TYPED_PREFIX JSON payload, whose keys can only be
    # strings - so a non-string sub-key's type records here, keyed by its
    # wire text. A YAML Time sub-key records as {"$time": iso} (JSON has
    # no date type); a container sub-key records its JSON shape, which
    # validate_variable_name reports by type alone.
    private def self.stats_data_key_types_json(data : YAML::Any) : String
      payload = Hash(String, JSON::Any).new
      data.as_h.each do |key, _|
        case raw = key.raw
        when String then next
        when Time
          # Keyed by the same Python iso text Vault's :iso Time-key mapping
          # writes into the `data` JSON document, and the payload records
          # that ISO text too (issue #3626).
          iso = Krikri.python_yaml_time_iso_text(raw)
          payload[iso] = JSON.parse({"$time" => iso}.to_json)
        when Int64, Int32, Float64, Bool, Nil
          payload[key.to_s] = JSON::Any.new(raw)
        else
          begin
            payload[key.to_s] = Vault.yaml_value_to_json(key, time_mode: :iso)
          rescue
            next
          end
        end
      end
      payload.to_json
    end

    # Per-(module, key) parameter wire strategies (issue #3417), keyed by
    # the normalized module short name and parameter key. A strategy returns
    # the wire text for a value shape it owns, or nil to fall through to the
    # next matching strategy / the generic value-shape wire below. Exact
    # (module, key) entries win over module-wide entries.
    private enum ParamWireStrategy
      AssertThat
      AssertMessage
      SetFact
      DebugMsg
      NonStringHashOrArray
      NonStringRawContainer
      NonStringArray
      SetStatsData
      MysqlDbName
      MarkedListJson
      MysqlQuery
      MysqlQueryBoundArgs
      SudoersCommands
      IniFileValues
      IniFileSectionHasValues
      DebconfValue
      DockerContainerList
      RawCommandArgv
      XmlChildren
      FindListOption
      FindMode
      DeployHelperAny
      JsonContainerStringAny
      PostgresqlQueryContainer
      AptListOrString
    end

    private PARAM_WIRE_DISPATCH = begin
      dispatch = Hash({String, String}, ParamWireStrategy).new
      {
        {"assert", "that"}                   => ParamWireStrategy::AssertThat,
        {"assert", "fail_msg"}               => ParamWireStrategy::AssertMessage,
        {"assert", "msg"}                    => ParamWireStrategy::AssertMessage,
        {"assert", "success_msg"}            => ParamWireStrategy::AssertMessage,
        {"debug", "msg"}                     => ParamWireStrategy::DebugMsg,
        {"fail", "msg"}                      => ParamWireStrategy::NonStringRawContainer,
        {"uri", "body"}                      => ParamWireStrategy::NonStringHashOrArray,
        {"copy", "content"}                  => ParamWireStrategy::NonStringHashOrArray,
        {"fetch", "src"}                     => ParamWireStrategy::NonStringHashOrArray,
        {"fetch", "dest"}                    => ParamWireStrategy::NonStringHashOrArray,
        {"set_stats", "data"}                => ParamWireStrategy::SetStatsData,
        {"mysql_db", "name"}                 => ParamWireStrategy::MysqlDbName,
        {"mysql_user", "priv"}               => ParamWireStrategy::NonStringHashOrArray,
        {"mysql_query", "query"}             => ParamWireStrategy::MysqlQuery,
        {"mysql_info", "filter"}             => ParamWireStrategy::MarkedListJson,
        {"mysql_info", "exclude_fields"}     => ParamWireStrategy::MarkedListJson,
        {"mysql_query", "positional_args"}   => ParamWireStrategy::MysqlQueryBoundArgs,
        {"mysql_query", "named_args"}        => ParamWireStrategy::MysqlQueryBoundArgs,
        {"mysql_query", "session_vars"}      => ParamWireStrategy::MysqlQueryBoundArgs,
        {"sudoers", "commands"}              => ParamWireStrategy::SudoersCommands,
        {"ini_file", "values"}               => ParamWireStrategy::IniFileValues,
        {"ini_file", "section_has_values"}   => ParamWireStrategy::IniFileSectionHasValues,
        {"debconf", "value"}                 => ParamWireStrategy::DebconfValue,
        {"debconf", "answer"}                => ParamWireStrategy::DebconfValue,
        {"dconf", "value"}                   => ParamWireStrategy::NonStringHashOrArray,
        {"xml", "set_children"}              => ParamWireStrategy::XmlChildren,
        {"xml", "add_children"}              => ParamWireStrategy::XmlChildren,
        {"find", "mode"}                     => ParamWireStrategy::FindMode,
        {"dnf_config_manager", "name"}       => ParamWireStrategy::NonStringHashOrArray,
        {"dnf_config_manager", "state"}      => ParamWireStrategy::NonStringHashOrArray,
        {"apt", "name"}                      => ParamWireStrategy::AptListOrString,
        {"apt", "package"}                   => ParamWireStrategy::AptListOrString,
        {"apt", "pkg"}                       => ParamWireStrategy::AptListOrString,
        {"yum_repository", "baseurl"}        => ParamWireStrategy::NonStringArray,
        {"yum_repository", "gpgkey"}         => ParamWireStrategy::NonStringArray,
        {"yum_repository", "exclude"}        => ParamWireStrategy::NonStringArray,
        {"yum_repository", "includepkgs"}    => ParamWireStrategy::NonStringArray,
        {"yum_repository", "password"}       => ParamWireStrategy::NonStringHashOrArray,
        {"yum_repository", "proxy_password"} => ParamWireStrategy::NonStringHashOrArray,
      }.each { |pair, strategy| dispatch[pair] = strategy }

      {"package", "zypper"}.each do |mod|
        {"name", "pkg"}.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringRawContainer }
      end
      {"dnf", "dnf5", "yum", "dnf_versionlock", "yum_versionlock"}.each do |mod|
        {"name", "pkg", "state"}.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringRawContainer }
      end
      {"name", "use"}.each { |key| dispatch[{"hostname", key}] = ParamWireStrategy::NonStringRawContainer }
      {"name", "hostname", "host"}.each { |key| dispatch[{"add_host", key}] = ParamWireStrategy::NonStringRawContainer }
      {"groupname", "groups", "group"}.each { |key| dispatch[{"add_host", key}] = ParamWireStrategy::NonStringArray }
      {"name", "remote", "method", "state", "executable", "no_dependencies"}.each do |key|
        dispatch[{"flatpak", key}] = ParamWireStrategy::NonStringRawContainer
      end
      {"paths", "name", "path", "patterns", "pattern", "excludes", "exclude"}.each do |key|
        dispatch[{"find", key}] = ParamWireStrategy::FindListOption
      end
      {"query", "positional_args", "named_args", "search_path"}.each do |key|
        dispatch[{"postgresql_query", key}] = ParamWireStrategy::PostgresqlQueryContainer
      end
      PODMAN_CONTAINER_LIST_PARAMS.each do |mod|
        PODMAN_CONTAINER_LIST_KEYS.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringArray }
      end
      DOCKER_CONTAINER_LIST_PARAMS.each do |mod|
        DOCKER_CONTAINER_LIST_KEYS.each { |key| dispatch[{mod, key}] = ParamWireStrategy::DockerContainerList }
      end
      RAW_COMMAND_MODULES.each do |mod|
        next if mod.includes?('.')
        dispatch[{mod, "argv"}] = ParamWireStrategy::RawCommandArgv
      end
      dispatch
    end

    private PARAM_WIRE_MODULE_DISPATCH = {
      "set_fact"           => ParamWireStrategy::SetFact,
      "deploy_helper"      => ParamWireStrategy::DeployHelperAny,
      "dnf_config_manager" => ParamWireStrategy::JsonContainerStringAny,
    }

    # Applies the table/strategy dispatch for one module parameter, returning
    # the wire text or nil when no module-specific strategy claims the value.
    private def self.module_param_wire(module_short : String, key_text : String, value : YAML::Any) : String?
      # copy's `content` option is written verbatim by the copy action plugin,
      # so a literal YAML timestamp keeps Python str(Time)'s space-separated
      # form ("2026-03-10 01:02:03"), unlike the ISO form module args JSON
      # serialization gives every other datetime (live-verified vs 2.21.6,
      # issue #3626).
      if module_short == "copy" && key_text == "content" && value.raw.is_a?(Time)
        return Krikri.python_yaml_time_text(value.as_time)
      end
      if strategy = PARAM_WIRE_DISPATCH[{module_short, key_text}]?
        wire = apply_param_wire_strategy(strategy, value)
        return wire if wire
      end
      if strategy = PARAM_WIRE_MODULE_DISPATCH[module_short]?
        wire = apply_param_wire_strategy(strategy, value)
        return wire if wire
      end
      nil
    end

    private def self.apply_param_wire_strategy(strategy : ParamWireStrategy, value : YAML::Any) : String?
      case strategy
      when ParamWireStrategy::AssertThat
        # `that:` is a list of independent condition strings (or, per
        # Ansible, a single bare string) - stringify_value's own Array
        # handling joins with a comma, which would corrupt any condition
        # that itself contains one (e.g. a list literal like `x in [1, 2,
        # 3]`), so this is JSON-encoded instead and decoded back into an
        # Array(String) on the plugin side. A non-string item keeps its
        # YAML type under the member marker (live-verified vs 2.21.6:
        # `that: [123]`, `[null]` and `[{a: 1}]` fail "Conditional
        # expressions must be strings."/the empty-conditional wording,
        # while a bare bool item is a real bool whose false form reports
        # assertion: false); a plain string item stays bare text, so a
        # quoted "123"/"false" keeps the string shape real keeps.
        conditions = value.as_a?.try(&.map { |item| assert_that_list_member(item) }) ||
                     [value.raw.is_a?(String) ? stringify_value(value) : Krikri::NON_STRING_MEMBER_PREFIX + native_wire_json(value)]
        conditions.to_json
      when ParamWireStrategy::AssertMessage
        # assert's fail_msg/msg/success_msg (spec type str_or_list_of_str)
        # keep a LIST native the same way debug's msg container does:
        # Ansible's assert action assigns `result['msg'] = fail_msg`
        # verbatim, so a list-valued one fails with {"msg": ["a", "b"]}
        # and the [ERROR] chain reprs it "['a', 'b']" (live-verified vs
        # 2.21.6 on linux-system-roles.mssql's own EULA assert, issue
        # #1184 - the generic comma-join fused the lines into one string).
        # NATIVE_TYPED_PREFIX rather than bare JSON text so a literal
        # STRING that merely looks like a list ('["a"]') stays the string
        # Ansible keeps. Templated WHOLE values are never marked here - the
        # executor's whole-span structural evaluation owns their type.
        if value.as_a? || value.as_h? || value.raw.nil?
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value, time_mode: :iso))
        end
      when ParamWireStrategy::SetFact
        # Literal list/dict set_fact values JSON-encode so SetFactPlugin#coerce keeps
        # them containers/scalars by type (a comma-join fuses a list into a string).
        # Nested keys keep Python types (issue #2801); typed_keys avoids to_json crashes.
        if value.as_a? || value.as_h?
          # Nested YAML dates/datetimes stay native markers in stored facts
          # (issue #3626), so the variable/Jinja layer sees a date/datetime.
          native_wire_json(value, typed_keys: true, time_mode: :marker)
        elsif fact_literal_scalar?(value)
          # Literal scalar set_fact values keep their YAML type via NATIVE_TYPED_PREFIX
          # JSON ("5" str vs 5 int vs 0644 octal 420 vs yes bool; live-verified vs
          # 2.19.11) - stringify+coerce re-inferred wrong types. Templated values excluded.
          fact_literal_wire_value(value)
        end
      when ParamWireStrategy::DebugMsg
        # debug: msg: 1 / true / 1.5 prints the native YAML scalar (real
        # templates msg through the native-typing Templar); the
        # strings-only wire would otherwise turn it into "1"/"true".
        if value.raw.is_a?(Int64) || value.raw.is_a?(Int32) || value.raw.is_a?(Float64) || value.raw.is_a?(Bool)
          fact_literal_wire_value(value)
        elsif value.raw.is_a?(Hash) || value.raw.is_a?(Array)
          # debug: msg: <list-or-dict> keeps the container native the same
          # way the scalar branch does: Ansible's debug action puts the
          # task arg into result['msg'] verbatim, so a YAML list msg
          # prints/registers as a real list (issue #7 - the generic
          # comma-join fused the items into one string). The
          # NATIVE_TYPED_PREFIX payload carries the leaves' `{{ }}`
          # templates intact; substitute_task_params renders them per-leaf
          # before the action plugin decodes the container. Templated
          # WHOLE values are never marked here.
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value, time_mode: :iso))
        end
      when ParamWireStrategy::NonStringHashOrArray
        # A YAML mapping/list under a container-aware option rides
        # NON_STRING_PARAM_PREFIX so the plugin can still tell it from a
        # user-authored string after demotion (issues #1489, #1959,
        # #2537, #2538, #2575, #2630, #2653).
        if value.as_h? || value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::NonStringRawContainer
        # Same NON_STRING_PARAM_PREFIX seam for the branches whose guard
        # tested raw Hash/Array (fail, package/zypper, dnf family,
        # hostname, add_host name, flatpak).
        if value.raw.is_a?(Hash) || value.raw.is_a?(Array)
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::NonStringArray
        # Same marker for options whose native shape matters only for a
        # YAML list (add_host groups, podman_container list options,
        # sudoers commands, yum_repository list options).
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::SetStatsData
        # set_stats is a controller-side ACTION plugin, and its `data` is
        # templated natively before the dict-shape check: a YAML mapping
        # succeeds while a STRING that merely looks like JSON fails with
        # "The 'data' option needs to be a dictionary/hash" (issue #1242).
        # The mapping rides NATIVE_TYPED_PREFIX, with non-string sub-key
        # types recorded in the suffix (issue #2673); the recursive
        # converter avoids to_json crashing on a bool/null sub-key.
        if value.as_h?
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value, time_mode: :iso)) + Krikri::DATA_KEY_TYPES_SUFFIX + stats_data_key_types_json(value)
        end
      when ParamWireStrategy::MysqlDbName
        # `name:` is `type='list', elements='str'` in Ansible's mysql_db
        # (a multi-database run is a single task), so the generic
        # comma-join would fuse the names into one string. JSON-encoded
        # here; MysqlDbPlugin#parse_name_list decodes it back.
        if list = value.as_a?
          list.map { |item| stringify_value(item) }.to_json
        end
      when ParamWireStrategy::MarkedListJson
        # mysql_query's list `query:` and mysql_info's filter lists:
        # JSON-encoded with non-string members keeping their YAML type
        # under the member marker so the plugin applies its own
        # elements='str' check.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        end
      when ParamWireStrategy::MysqlQuery
        # `query:` as a list of independent SQL statements avoids
        # comma-joining hazard; a mapping is rejected by mysql_query.py's
        # own type check, so it rides the whole-value marker instead.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        elsif value.as_h?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::MysqlQueryBoundArgs
        # `positional_args:` (list), `named_args:`/`session_vars:` (dict)
        # are pymysql's client-side bound parameters - the same JSON wire
        # as `query:` above, with members keeping native YAML types.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        elsif value.as_h?
          value.as_h.each_with_object(Hash(String, String).new) do |pair, encoded|
            encoded[pair[0].to_s] = marked_list_member(pair[1])
          end.to_json
        end
      when ParamWireStrategy::SudoersCommands
        # `commands:` is type=list, elements=str - keep the native list
        # JSON so the plugin can split only scalar strings; a scalar
        # string (even JSON-looking) stays a marked string instead of
        # being parsed as JSON.
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      when ParamWireStrategy::IniFileValues
        # `values:` list has the same comma-joining hazard (and an empty
        # string element would vanish into a leading comma), so it is
        # marked JSON; a scalar string is split on commas by Ansible's
        # type=list and must stay a marked string.
        if list = value.as_a?
          entries = list.map { |item| stringify_value(item) }
          Krikri::NON_STRING_PARAM_PREFIX + entries.to_json
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      when ParamWireStrategy::IniFileSectionHasValues
        # A list of string section conditions is a list of dicts to
        # Ansible's argspec (check_type_dict converts each member); the
        # generic comma-join would pass one bare string and reject it
        # before the module runs. JSON-encode only the nonempty all-string
        # list shape.
        if (list = value.as_a?) && !list.empty? && list.all? { |item| item.raw.is_a?(String) }
          list.map { |item| item.as_s }.to_json
        end
      when ParamWireStrategy::DebconfValue
        # debconf's `value:` is type raw and, after 2.17, a list under
        # `vtype: multiselect` reaches the module natively (sorted and
        # joined with ", "). JSON-encoded here; DebconfPlugin's
        # #value_array_param decodes it back.
        native_wire_json(value) if value.as_a?
      when ParamWireStrategy::DockerContainerList
        # community.docker's docker_container list-typed options (and the
        # list form of its dict-typed env/labels) travel JSON-encoded so
        # commas inside elements stay inside their element; nested members
        # keep their native JSON shape (issue #2529).
        if list = value.as_a?
          docker_container_list_wire(list)
        end
      when ParamWireStrategy::RawCommandArgv
        # `argv:` (command:'s list form) avoids shell quoting; JSON-encoded
        # so commas/spaces inside an argument stay one element.
        if list = value.as_a?
          list.map { |item| stringify_value(item) }.to_json
        end
      when ParamWireStrategy::XmlChildren
        # community.general.xml's set_children/add_children are
        # type=list, elements=raw: Ansible's check_type_list hands the
        # module a REAL list whose members keep their YAML types. The
        # native container rides the whole-value literal marker and
        # XmlPlugin#children_param decodes it back.
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::FindListOption
        # find's list options keep their native shape (a comma inside a
        # list member is one member; a quoted string that looks like a
        # bracketed list is still that literal string).
        if value.as_a? || value.as_h? || value.raw.is_a?(Int64 | Int32 | Float64 | Bool) ||
           ((str = value.as_s?) && str.strip.starts_with?('[') && str.strip.ends_with?(']'))
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::FindMode
        # find.py's mode guard rejects a truthy non-string (including an
        # unquoted YAML octal-looking int like 0644) and treats a falsy
        # non-string (0/false) as no mode; the permission modules'
        # int-to-octal rescue below must not turn that int into a string.
        if !value.raw.nil? && !value.as_s?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::DeployHelperAny
        # deploy_helper's keep_releases: is type:int; a literal empty list
        # is a list to check_type_int, so keep the empty container marked.
        if value.as_a?.try(&.empty?)
          Krikri::NON_STRING_PARAM_PREFIX + "[]"
        elsif (text = value.as_s?) && json_container_string?(text)
          # A quoted string that merely looks like a JSON object/array is
          # a Python str to check_type_str/list, not a container.
          Krikri::NON_STRING_PARAM_PREFIX + text.to_json
        end
      when ParamWireStrategy::JsonContainerStringAny
        # Same quoted-JSON-string guard for dnf_config_manager's options
        # whose argspec type is list/str rather than raw.
        if (text = value.as_s?) && json_container_string?(text)
          Krikri::NON_STRING_PARAM_PREFIX + text.to_json
        end
      when ParamWireStrategy::PostgresqlQueryContainer
        # postgresql_query's query/positional_args/named_args/search_path
        # are raw/list/dict options whose elements can contain SQL commas,
        # template text or native non-string members; keep the container
        # JSON behind the non-string marker (same wire as mysql_query).
        if value.as_a? || value.as_h?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        end
      when ParamWireStrategy::AptListOrString
        # apt's `name:` is type=list, elements=str: a YAML list stays a
        # native container, while a quoted string is a Python str that
        # check_type_list comma-splits - even one that looks like JSON
        # ("[]" is one package name, not an empty list).
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      end
    end

    # The value-shape fallback wire for parameters with no module-specific
    # strategy: generic empty lists, scalar-option containers, container vs
    # scalar lists, the YAML-octal mode rescue, null/scalar/native containers
    # and the plain stringified default.
    private def self.generic_param_wire(module_name : String, key_text : String, value : YAML::Any) : String
      if value.as_a?.try(&.empty?) && !native_container_option?(module_name, key_text)
        # A literal empty-list param value (any module, any key - Ansible
        # keeps a literal YAML `[]` a natively-typed empty container) must
        # stay distinguishable from an empty STRING on the strings-only
        # plugin wire. "[]" is the same wire text the templated whole-span
        # path already renders an empty container to.
        "[]"
      elsif (scalar_container_wire = scalar_option_container_wire(module_name, key_text, value))
        # A non-string YAML container given to an option whose argspec
        # type is scalar: str/path keep Python str() text, rejecting
        # types carry it natively under NON_STRING_PARAM_PREFIX.
        scalar_container_wire
      elsif (list = value.as_a?) && list.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
        # A literal list carrying dict or nested-list members keeps every
        # member natively typed under the whole-value marker (group_by,
        # add_host groups); the executor templates its leaves one by one.
        Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
      elsif value.as_a?
        # A literal non-empty flat scalar YAML list rides the lossless list
        # marker: a JSON array of its typed members, so comma-containing
        # string members and string members that look like ints/bools/JSON
        # keep their boundaries and types (issue #3623). BasePlugin still
        # demotes it to the legacy comma-joined text the plugins' own
        # split(',') readers expect.
        Krikri::LIST_PARAM_PREFIX + native_wire_json(value)
      elsif key_text.in?({"mode", "directory_mode"}) && (raw = value.raw).is_a?(Int64 | Int32) && mode_octal_rescue_applies?(module_name, key_text)
        # `mode: 0770` (unquoted) is ambiguous YAML: Crystal resolves it to
        # decimal 504, and file.cr's octal parser would corrupt it a second
        # time. Re-derive the original octal digit text and prepend "0" for
        # template.cr/copy.cr's octal-vs-decimal branch. Only permission-
        # style modules whose mode is type raw take this rescue.
        "0" + raw.to_s(8)
      elsif value.raw.nil?
        # A literal YAML null param value is Python None in ansible-core -
        # NOT an empty string. Ride NONE_SENTINEL like whole-span null.
        NONE_SENTINEL
      elsif value.raw.is_a?(Int64 | Int32 | Float64 | Bool)
        # A non-string scalar literal keeps its YAML type across the
        # strings-only wire under NON_STRING_PARAM_PREFIX; BasePlugin
        # demotes it back to Python str() text while retaining the native
        # value for type-checking plugins. Non-finite floats ride the
        # sentinel encoding rather than YAML::Any#to_json, which rejects them.
        Krikri::NON_STRING_PARAM_PREFIX + native_wire_json(value)
      elsif value.as_h?
        # A literal mapping arg with no special wire of its own travels as
        # the whole-value marker carrying its leaf-typed JSON so the
        # executor can render leaves and re-encode (issue #2882).
        Krikri::NON_STRING_PARAM_PREFIX + Vault.maybe_decrypt(native_wire_json(value))
      else
        text = stringify_value(value)
        if value.raw.is_a?(String) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#") &&
           (text == "true" || text == "false" || json_container_string?(text))
          Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        else
          Vault.maybe_decrypt(text)
        end
      end
    end

    private def self.parse_module_params(yaml : YAML::Any, module_name : String) : Hash(String, String)
      params = Hash(String, String).new
      module_short = module_name.rpartition('.')[2]

      if yaml.as_h?
        yaml.as_h.each do |key, value|
          # Keep every non-string YAML key's native type behind the marker
          # (see #param_wire_key): task-args finalization, controller-side
          # argspec validation and set_fact/set_stats key refusal all key
          # off it (issues #2673, #3627).
          param_key = param_wire_key(key)
          params[param_key] =
            module_param_wire(module_short, key.to_s, value) ||
              generic_param_wire(module_name, key.to_s, value)
        end
      elsif yaml.as_s?
        # String params: raw command modules keep the line verbatim; other modules
        # parse Ansible free-form k=v instead of dumping everything to _raw_params.
        if RAW_COMMAND_MODULES.includes?(module_short)
          # command:/shell: specials are extracted at any position (see
          # extract_command_special_params) after the line-continuation strip, so
          # `iptables -F creates=/x` does not run creates= literally.
          cmd, special = extract_command_special_params(strip_line_continuation_tokens(yaml.as_s))
          params["cmd"] = cmd
          special.each { |key, value| params[key] = value }
        else
          # Ansible's ModuleArgsParser runs parse_kv on the raw unrendered
          # string at parse time for non-freeform modules, scanning for the
          # first unescaped `=` regardless of quote/Jinja context. So a
          # template string containing `=` is split into ordinary k=v params
          # (never whole-args finalization) even when it is one whole `{{ }}`
          # span (issue #3627: `debug: "{{ 'msg=fromvar' }}"` fails as the
          # key `{{ 'msg`).
          stripped_once = strip_line_continuation_tokens(yaml.as_s)
          shell_tokens = split_shell_like(stripped_once)
          kv_params, raw_leftover = parse_inline_kv_params_tokens(shell_tokens)
          unless possibly_all_template?(yaml.as_s)
            # Starts+ends with any Jinja delimiters also warns as a whole-template
            # (live-verified vs 2.19.11) but deliberately does not widen _templated_args;
            # this marker only drives the executor's argsplat warning.
            if starts_and_ends_with_jinja_delimiters?(yaml.as_s)
              params["_argsplat_block_marker"] = "1"
            end
            # A free-form args token beginning unquoted {% is a whole-template shape in
            # split_args and finalizes as dict-or-error (issue #149): flagged here, the
            # executor re-renders and fails through Ansible's finalizer. Quoted/both-ends
            # delimiters stay on their existing paths.
            if !starts_and_ends_with_jinja_delimiters?(yaml.as_s) &&
               shell_tokens.any? { |token, _| token.starts_with?("{%") }
              # The raw text rides along (every plugin's validation ignores
              # `_`-prefixed keys) so the executor can render the whole
              # string the way Ansible's finalizer does.
              params["_jinja_block_args"] = yaml.as_s.strip
            end
          end
          if !kv_params.empty?
            # Free-form `set_fact: a=5` k=v values: a literal value is a
            # plain STRING in ansible-core (live-verified vs 2.19.11), so it
            # gets the same NATIVE_TYPED_PREFIX str-preservation as the dict
            # form above; templated values stay raw for the executor.
            if module_short == "set_fact"
              kv_params.each do |key, value|
                params[key] = value.includes?("{{") || value.includes?("{%") || value.includes?("{#") ? value : Krikri::NATIVE_TYPED_PREFIX + value.to_json
              end
            elsif module_short == "assert"
              kv_params.each do |key, value|
                # Ansible's parse_kv leaves a free-form `that=...` value a
                # single string, and assert treats a non-list `that` as one
                # condition (`that = [that]`; live-verified vs 2.21.6). The
                # plugin decodes the hash-form array wire, so JSON-wrap it.
                params[key] = key == "that" ? [value].to_json : value
              end
            else
              kv_params.each { |key, value| params[key] = value }
            end
            # Ansible's parse_kv only puts "_raw_params" in the result when
            # the string actually contained tokens with no "=" (leftover
            # free-form text); a fully key=value string produces NO
            # "_raw_params" at all (round-found: apt rejected it as
            # "Unsupported parameters ...: _raw_params").
            params["_raw_params"] = raw_leftover if raw_leftover
          elsif possibly_all_template?(yaml.as_s)
            # Only a whole-`{{ }}` string whose raw parse_kv leaves NO k=v
            # entries is Ansible's whole-template args layer: stash under
            # _templated_args for run-time resolution. Tested as written
            # (unstripped), as Ansible's is_possibly_all_template does.
            params["_templated_args"] = yaml.as_s.strip
            # Ansible only warns when its parse_kv split of the UNRENDERED
            # string leaves free-form text: `set_fact: "{{ k }}={{ 'a b' }}"`
            # is one key=value token and silent, while `debug: "{{ d }}"`
            # leaves "{{ d }}" and warns. Decided here, not in the executor,
            # because by then the value has been rendered and its spaces
            # can split a key=value token into a bare word.
            params["_argsplat_warn"] = "1" if raw_leftover
          else
            params["_raw_params"] = raw_leftover if raw_leftover
          end
        end
      else
        # Other types. A null args value (`ansible.builtin.package_facts:` with
        # nothing after the colon) is NO params in Ansible - a phantom
        # "value" key would read as an unsupported option to the argspec
        # validator (Ansible accepts the bare module call).
        params["value"] = stringify_value(yaml) unless yaml.raw.nil?
      end

      params
    end

    # LiteralParam entries for args whose type the flat wire loses: containers
    # (native JSON, or container-flag if templated), flat scalar lists (member
    # texts), non-string scalars, marker/JSON-looking strings. Plain strings
    # need no entry - the wire carries them verbatim (staleness guard: wire).
    def self.literal_param_values(yaml : YAML::Any, params : Hash(String, String)) : Hash(String, LiteralParam)?
      hash = yaml.as_h?
      return nil unless hash
      typed = nil
      hash.each do |key, value|
        name = key.to_s
        wire = params[name]?
        next unless wire
        literal = literal_param(value, wire)
        next unless literal
        (typed ||= Hash(String, LiteralParam).new)[name] = literal
      end
      typed
    end

    private def self.literal_param(value : YAML::Any, wire : String) : LiteralParam?
      case raw = value.raw
      when Array
        # Every list shape now rides a lossless JSON wire (the parse-time
        # branches above), so only a TEMPLATED list needs the container flag
        # (its leaves render in the executor) - any other list's native
        # value is its parse-time record.
        if raw.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
          return LiteralParam.new(wire, container: true) if templated_value?(value)
          return LiteralParam.new(wire, value: native_param_json(value))
        end
        if templated_value?(value)
          return LiteralParam.new(wire, container: true)
        end
        LiteralParam.new(wire, value: native_param_json(value))
      when Hash
        if templated_value?(value)
          LiteralParam.new(wire, container: true)
        else
          LiteralParam.new(wire, value: native_param_json(value))
        end
      when String
        return nil if templated_text?(raw)
        if raw.starts_with?("\u{E000}") || raw == NONE_SENTINEL
          LiteralParam.new(wire, value: JSON::Any.new(raw))
        else
          stripped = raw.lstrip
          json_looking = stripped.starts_with?('{') || stripped.starts_with?('[')
          json_looking ? LiteralParam.new(wire, value: JSON::Any.new(raw)) : nil
        end
      else
        # Every other scalar (bool/int/float/null, and a YAML timestamp,
        # which travels as text either way) keeps its own type.
        LiteralParam.new(wire, value: native_param_json(value))
      end
    end

    # The typed `args` copy is an extra, never a parse-time requirement: a
    # YAML shape Crystal's own conversion cannot put into JSON::Any (it is
    # already a string on the params wire) simply goes untyped.
    private def self.native_param_json(value : YAML::Any) : JSON::Any
      Vault.yaml_value_to_json(value, time_mode: :iso)
    rescue
      JSON::Any.new(value.to_s)
    end

    # Whether *value* holds a template delimiter anywhere - a leaf string
    # (or, for a mapping, a key). Such a container's type is only known
    # after rendering.
    private def self.templated_value?(value : YAML::Any) : Bool
      case raw = value.raw
      when String then templated_text?(raw)
      when Array  then raw.any? { |item| templated_value?(item) }
      when Hash   then raw.any? { |key, item| templated_text?(key.to_s) || templated_value?(item) }
      else             false
      end
    end

    private def self.templated_text?(text : String) : Bool
      text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
    end

    # ansible-core 2.21.6 Taggable._load_tags (issue #3625): a scalar string
    # splits on commas with each item stripped; a list keeps its items'
    # native scalar types (bool/int/float/date/datetime) as-is, with no comma
    # splitting inside list elements and no recursive flattening. Real
    # crashes on a list/dict item (unhashable type in _RESERVED.intersection)
    # and its effective-tag view drops None items; krikri deliberately
    # flattens nested lists and stringifies container items instead of
    # crashing (KNOWN_MISSING.md), and drops None like the effective view.
    def self.load_tag_list(yaml : YAML::Any, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String? = nil) : Array(Tag)
      tags = [] of Tag
      case raw = yaml.raw
      when Array
        yaml.as_a.each_with_index do |entry, index|
          item_prefix = prefix ? "#{prefix}/#{index}" : nil
          origin = TagValues.origin_at(source_file, source_map, item_prefix) ||
                   TagValues.origin_at(source_file, source_map, prefix)
          append_tag_entry(tags, entry, source_file, source_map, item_prefix, origin)
        end
      when String
        origin = TagValues.origin_at(source_file, source_map, prefix)
        raw.split(',', remove_empty: false).each do |piece|
          tags << Tag.new(piece.strip, origin)
        end
      else
        origin = TagValues.origin_at(source_file, source_map, prefix)
        tags << Tag.new(safe_yaml_to_string(yaml), origin)
      end
      tags
    end

    private def self.append_tag_entry(tags : Array(Tag), entry : YAML::Any, source_file : String?, source_map : YamlSourceMap?, prefix : String?, origin : {String, Int32, Int32}?) : Nil
      case raw = entry.raw
      when String
        tags << Tag.new(raw, origin)
      when Bool
        tags << Tag.new(raw, origin)
      when Int64
        tags << Tag.new(raw, origin)
      when Int32
        tags << Tag.new(raw.to_i64, origin)
      when Float64
        tags << Tag.new(raw, origin)
      when Time
        tags << Tag.new(raw, origin)
      when Nil
        # None items disappear through real's _extend_value on every read.
      when Array(YAML::Any)
        entry.as_a.each_with_index do |child, index|
          child_prefix = prefix ? "#{prefix}/#{index}" : nil
          child_origin = TagValues.origin_at(source_file, source_map, child_prefix) || origin
          append_tag_entry(tags, child, source_file, source_map, child_prefix, child_origin)
        end
      else
        tags << Tag.new(safe_yaml_to_string(entry), origin)
      end
    end

    # The first with_subelements: term when it is a list/dict literal, or nil
    # for anything else (which reaches the lookup as the literal text
    # written). See LoopKeywords#subelements_literal.
    private def self.subelements_literal_term(term : YAML::Any?) : JSON::Any?
      return nil unless term
      return nil unless term.as_a? || term.as_h?
      JSON.parse(term.to_json)
    end

    # The with_subelements: keyword's lookup terms, in the shapes real's
    # Task._get_loop_items builds from the value: one term per YAML sequence
    # element, or ONE term plus the scalar marker for any other value. The
    # scalar marker is what keeps `"{{ [parents, 'key'] }}"` (the plugin's
    # two terms once resolved) distinct from `"{{ parents }}"` (one list
    # term, which the plugin refuses) - see LoopKeywords#subelements_terms.
    private def self.parse_subelements_source(task : Task, value : YAML::Any) : Nil
      if seq = value.as_a?
        task.loop_kw.subelements_terms = seq.map { |term| JSON.parse(term.to_json) }
        # "" keeps the keyword recognizable as a loop source even when it
        # supplies no term at all (`with_subelements: []`), whose arity
        # refusal the plugin reports.
        task.loop_kw.subelements_list = seq[0]?.try { |term| safe_yaml_to_string(term) } || ""
        task.loop_kw.subelements_key = seq[1]?.try { |term| safe_yaml_to_string(term) }
        task.loop_kw.subelements_literal = subelements_literal_term(seq[0]?)
      else
        task.loop_kw.subelements_terms = [JSON.parse(value.to_json)]
        task.loop_kw.subelements_scalar = true
        task.loop_kw.subelements_list = safe_yaml_to_string(value)
        task.loop_kw.subelements_key = nil
        task.loop_kw.subelements_literal = nil
      end
    end

    private def self.safe_yaml_to_string(yaml : YAML::Any) : String
      case yaml.raw
      when String
        yaml.as_s
      when Bool
        # Python str(bool) spelling ("True"/"False"), matching
        # stringify_value and non_string_param_text (issue #3630).
        python_bool_text(yaml.as_bool)
      when Int64, Int32
        # as_i64, not as_i: Int32 overflow silently dropped whole tasks (uid: 2147483659,
        # robertdebock.cve_2018_19788); YAML integers are not 32-bit bounded.
        yaml.as_i64.to_s
      when Float64
        Krikri.python_float_text(yaml.as_f)
      when Slice(UInt8)
        # PyYAML !!binary is bytes, which ansible templates to its text
        # content; Slice#to_s would render "Bytes[...]" instead.
        String.new(yaml.raw.as(Slice(UInt8)))
      when Nil
        ""
      else
        yaml.to_s
      end
    end

    # Ansible's pct_to_int calls int() on each serial token, and a YAML
    # float or bool literal IS int-able - int(2.5) is 2 and int(True) is
    # 1, live-verified vs 2.21.6 (issue #1446) - so those literals have to
    # reach SerialBatches already reduced to that integer. Stringifying
    # them verbatim would instead hand it "2.5"/"true", which the same
    # conversion does crash on, but only when the playbook really wrote a
    # STRING (`serial: "2.5"` dies, `serial: 2.5` batches by two).
    private def self.serial_batch_token(entry : YAML::Any) : String
      case raw = entry.raw
      when Int64, Int32 then raw.to_s
      when Float64      then raw.finite? && raw.abs < Int64::MAX.to_f ? raw.to_i64.to_s : safe_yaml_to_string(entry)
      when Bool         then raw ? "1" : "0"
      else                   safe_yaml_to_string(entry)
      end
    end

    # A YAML scalar a set_fact value can carry a meaningful native type
    # for: any non-container whose raw parse produced String/Int/Float/
    # Bool/Nil. A String only counts when it is NOT a template - a quoted
    # `"{{ x }}"` is still a template (YAML quoting is YAML syntax, not
    # Jinja escaping), and templated values keep the executor's own
    # whole-span typing path. See the set_fact branch above for why.
    private def self.fact_literal_scalar?(value : YAML::Any) : Bool
      case raw = value.raw
      when String
        !(raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
      when Int64, Int32, Float64, Bool, Nil, Time
        true
      else
        false
      end
    end

    # The NATIVE_TYPED_PREFIX wire form of a literal scalar set_fact value:
    # the JSON encoding of the already-parsed YAML value, so the plugin's
    # existing prefix decode preserves the exact YAML type (see the set_fact
    # branch above). Strings go through Vault.maybe_decrypt first, matching
    # the generic stringify branch's own vault handling.
    private def self.fact_literal_wire_value(value : YAML::Any) : String
      json = case raw = value.raw
             when String
               Vault.maybe_decrypt(raw).to_json
             when Int64, Int32
               raw.to_s
             when Float64
               Krikri.encode_native_wire_json(JSON::Any.new(raw))
             when Bool
               raw.to_s
             when Time
               # A literal YAML timestamp becomes the temporal wire marker
               # string, which the variable/Jinja layer decodes back into a
               # native date/datetime host object (issue #3626).
               Krikri.temporal_wire_marker_for_time(raw).to_json
             else
               "null"
             end
      Krikri::NATIVE_TYPED_PREFIX + json
    end

    # One member of assert's `that:` LIST wire. Every member rides the
    # non-string member marker - even a plain string, encoded as a JSON
    # string - so the action plugin can tell `that: ["{{ var }}"]` (a list
    # item whose whole-template value keeps its type) apart from a bare
    # top-level `that: "{{ var }}"` (which real's finalize_task_arg may
    # resolve to a list before validation). The plugin decodes the marked
    # scalar back to its native value, so a plain string is still evaluated
    # as an expression.
    private def self.assert_that_list_member(item : YAML::Any) : String
      Krikri::NON_STRING_MEMBER_PREFIX + native_wire_json(item)
    end

    # One member of a parser comma-joined list param: every non-string YAML
    # value (scalars, sequences AND mappings) rides the
    # NON_STRING_MEMBER_PREFIX marker so its native type survives the
    # strings-only wire (see the list branch in #parse_module_params). A
    # plain string stays bare text - a string that merely looks like a JSON
    # container must remain an expression to the receiving plugin.
    private def self.marked_list_member(item : YAML::Any) : String
      if item.raw.is_a?(String)
        stringify_value(item)
      else
        Krikri::NON_STRING_MEMBER_PREFIX + native_wire_json(item)
      end
    end

    private def self.stringify_value(yaml : YAML::Any) : String
      case yaml.raw
      when String, Int64, Int32, Float64, Nil, Slice(UInt8)
        safe_yaml_to_string(yaml)
      when Bool
        # Python str() spelling ("True"/"False") - what the argspec
        # finalization puts on the wire for a str-typed option carrying a
        # native bool (see non_string_param_text's comment).
        begin
          python_bool_text(yaml.as_bool)
        rescue
          yaml.raw.to_s
        end
      when Array
        # A list of scalars (Ansible's `type: list, elements: str/int`)
        # stays comma-joined, the format every existing plugin's list
        # params already expect. A list of dicts (`elements: dict`, e.g.
        # docker_container's networks:) can't be represented that way at
        # all - comma-joining each element's own `yaml.to_json` Hash
        # output produces several JSON objects glued together with commas
        # and no wrapping brackets, which isn't valid JSON once there's
        # more than one element, and is indistinguishable from a single
        # scalar for exactly one - so it's emitted as a real JSON array
        # instead, decodable via `JSON.parse(json).as_a`.
        if yaml.as_a.any? { |item| item.raw.is_a?(Hash) }
          native_wire_json(yaml)
        else
          yaml.as_a.map { |item| stringify_value(item) }.join(",")
        end
      when Hash
        native_wire_json(yaml)
      when Time
        # A bare date/time scalar param (`lookup_url: 2026-03-10`) reaches
        # the strings-only wire through this fallback. Module args are
        # JSON-serialized via AnsibleJSONEncoder, whose isoformat() renders
        # a datetime as "2026-03-10T00:00:00" (issue #3626) - copy's
        # `content` option is the one place that keeps Python str()'s
        # space form, special-cased in module_param_wire above.
        Krikri.python_yaml_time_iso_text(yaml.as_time)
      else
        yaml.to_s
      end
    end
  end
end
