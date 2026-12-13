require "big"
require "json"
require "../base_plugin"
require "./bool_conversion"

module Krikri
  module PluginHelpers
    # AnsibleArgValidation - reusable fragments of AnsibleModule's
    # argument-validation surface (ansible-core's parameters.py /
    # validation.py / arg_spec.py wordings), for the plugins that
    # hand-roll their own argument-spec checks the way the Ansible module's
    # AnsibleModule setup does. Each plugin owns its own merged-spec
    # ORDER (real iterates the merged argument_spec in declaration
    # order and only ever surfaces errors[0]); this module only owns
    # the per-check wording so the copies can't drift apart.
    module AnsibleArgValidation
      # Module-level too: the shared docker spec groups decide through these
      # same wording helpers without having to include the module.
      extend self

      # convert_bool.py's boolean literals and BOOLEANS repr - the one
      # owner is BoolConversion (see that module's block comment), exposed
      # here under the names this module's callers already use.
      REAL_TRUE     = BoolConversion::TRUE_STRINGS
      REAL_FALSE    = BoolConversion::FALSE_STRINGS
      BOOLEANS_REPR = BoolConversion::BOOLEANS_REPR

      # parameters.py's _check_type_int conversion parses the text with
      # decimal.Decimal and requires it to equal its own integer truncation,
      # so "1_000" is 1000 (and so are the looser "_1"/"1__0"/"1.0"
      # spellings) where a bare /[+-]?\d+/ spelling check rejects it
      # (issue #1977).
      def int_convertible?(raw : String) : Bool
        # A BIGINT_SENTINEL_PREFIX-marked string stands for a YAML int too
        # wide for Int64, which Decimal has no trouble with (issue #1979).
        return true if Krikri.bigint_digits(raw)
        bd = BigDecimal.new(raw.strip)
        bd == BigDecimal.new(bd.to_big_i)
      rescue
        false
      end

      def bool_convertible?(raw : String) : Bool
        BoolConversion.convertible?(raw)
      end

      # parameters.py's _validate_argument_values rewrite: a value that
      # reached a str+choices option stringified to exactly 'True'/
      # 'False' (a YAML native bool through check_type_str) is rewritten
      # to the choice itself when the choices overlap convert_bool.py's
      # BOOLEANS_TRUE/BOOLEANS_FALSE in exactly ONE member, and left
      # alone (failing the check with the original text) otherwise.
      # krikri's wire can also carry the lowercase demotion ("true"/
      # "false") of a non-string YAML literal, so both spellings rewrite
      # (round 5460395, rolehippie.firewall's ufw logging: true).
      def bool_choice_rewrite?(raw : String, allowed : Array(String)) : String?
        normalized = raw.downcase
        return nil unless normalized == "true" || normalized == "false"
        members = normalized == "true" ? REAL_TRUE : REAL_FALSE
        overlap = allowed.select { |choice| members.includes?(choice) }
        overlap.size == 1 ? overlap.first : nil
      end

      # parameters.py fills the "is of type" slot with native_type_name(value),
      # the Python class's bare __name__, not the "<class 'str'>" class repr an
      # earlier core printed. ansible-core 2.21.6 says "is of type str"
      # (live-verified through a bool-typed module option on 2.21.6).
      def bool_type_error(param : String, raw : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: BoolConversion.error(param, "str", BoolConversion.detail(raw)))
      end

      # Same native_type_name slot as bool_type_error; check_type_int's own
      # detail is f'"{value!r}" cannot be converted to an int', because the
      # Decimal conversion raises the TypeError ansible-core 2.21.6 reports.
      def int_type_error(param : String, raw : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{param}' is of type str and we were unable to convert to int: " \
               "\"'#{raw}'\" cannot be converted to an int")
      end

      # Both slots are native names in ansible-core 2.21.6: the wrapper says
      # "is of type str" (see bool_type_error) while check_type_float's detail
      # keeps the class repr. Live-verified through community.docker
      # docker_container's healthy_wait_timeout: bogus.
      def float_type_error(param : String, raw : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{param}' is of type str and we were unable to convert to float: " \
               "<class 'str'> cannot be converted to a float")
      end

      # parameters.py's type validators are still run over an explicitly
      # null value when the option HAS a default (None is only skipped for
      # default-less options), so `reauthorize: ~` fails with this
      # NoneType wording rather than a bad boolean literal.
      def bool_none_type_error(param : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{param}' is of type NoneType and we were unable to convert to bool: " \
               "<class 'NoneType'> cannot be converted to a bool")
      end

      def int_none_type_error(param : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{param}' is of type NoneType and we were unable to convert to int: " \
               "\"None\" cannot be converted to an int")
      end

      def choices_error(param : String, allowed : Array(String), value : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "value of #{param} must be one of: #{allowed.join(", ")}, got: #{value}")
      end

      # parameters.py's check_required_one_of wording, members in the
      # spec's own declaration order.
      def required_one_of_error(names : Array(String)) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "one of the following is required: #{names.join(", ")}")
      end

      def missing_required_error(missing : Array(String)) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: #{missing.sort.join(", ")}")
      end

      def required_together_error(group : Array(String)) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "parameters are required together: #{group.join(", ")}")
      end

      # validation.py's check_mutually_exclusive collects EVERY group whose
      # members are all supplied into ONE message, in the merged spec's group
      # order (live-verified against 2.21.6: docker_compose_v2 given
      # docker_host+cli_context+definition+project_src+files reports all
      # three groups, comma-joined).
      def mutually_exclusive_error(failing : Array(Array(String))) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: #{failing.map { |group| group.join("|") }.join(", ")}")
      end

      # validation.py's count_terms: it intersects the group's names with
      # the parameter KEYS, it never looks at values - so an explicitly
      # null member counts exactly like a valued one (live-verified vs
      # 2.21.6: docker_compose_v2_pull with cli_context: plus
      # docker_host: null fails docker_host|cli_context, issue #2676).
      # The caller must hand in the parameters as real's
      # ArgumentSpecValidator sees them at the ME check: aliases resolved
      # and env_fallbacks applied (both run before the check), but spec
      # DEFAULTS not yet applied (_set_defaults only runs after it) - a
      # default therefore never counts, which is why e.g. git's
      # bare-default does not make separate_git_dir: fail, and why the
      # old "default counts unless unset" reading of #2676 was wrong
      # for its own docker_host, whose CLI-client spec carries a
      # fallback, not a default. DockerCommonArgs builds that view for
      # the docker_host|cli_context pair.
      def mutually_exclusive_failure(params : Hash(String, String), groups : Array(Array(String))) : PluginResult?
        failing = groups.select do |group|
          group.all? { |name| params.has_key?(name) }
        end
        return nil if failing.empty?
        mutually_exclusive_error(failing)
      end

      # Real UnsupportedError tail - the live-verified format (bookworm
      # ansible-core 2.14's basic.py, observed via the podman-diff
      # docker_login/docker_network/docker_network_info cases): spec
      # keys sorted, then ONE trailing parenthetical holding ALL the
      # spec's aliases, sorted together, attached to the last name.
      def unsupported_params_error(module_name : String, unsupported : Array(String), spec : Hash(String, Array(String))) : PluginResult
        names = spec.keys.sort!
        aliases = spec.values.flatten.sort!
        supported = aliases.empty? ? names.join(", ") : "#{names.join(", ")} (#{aliases.join(", ")})"
        PluginResult.new(changed: false, failed: true,
          msg: "Unsupported parameters for (#{module_name}) module: " \
               "#{unsupported.sort.join(", ")}. Supported parameters include: #{supported}.")
      end

      # Real _get_unsupported_parameters: any param key outside the spec
      # names and their aliases. Engine-internal executor keys never
      # reach the Ansible module's params - real strips the _ansible_*
      # internal-args namespace generically before argspec validation
      # (check_mode/diff_mode ride in there), while a user-supplied
      # check_mode is NOT in that namespace and fails validation like
      # any other unsupported param.
      def unsupported_param_keys(params : Hash(String, String), spec : Hash(String, Array(String)), sub_spec_keys : Hash(String, Array(String)) = {} of String => Array(String)) : Array(String)
        unsupported = params.keys.reject do |key|
          spec.has_key?(key) || spec.values.any?(&.includes?(key)) ||
            sub_spec_keys.has_key?(key) || INTERNAL.includes?(key) ||
            key.starts_with?("_ansible_")
        end
        sub_spec_keys.each do |param, suboptions|
          raw = params[param]?
          next unless raw
          parse_sub_list(raw).each do |element|
            next unless element.as_h?
            element.as_h.each_key do |key|
              unsupported << "#{param}.#{key}" unless suboptions.includes?(key)
            end
          end
        end
        unsupported
      end

      # check_type_list semantics (ansible-core 2.14: a plain string is
      # comma-split, no JSON probing). The wire JSON round-trip is
      # undone first, since every krikri param arrives as a string.
      def parse_sub_list(raw : String) : Array(JSON::Any)
        case value = (JSON.parse(raw) rescue nil).try(&.raw)
        when Array
          value
        when String
          value.split(",").map { |entry| JSON::Any.new(entry) }
        when Nil
          raw.split(",").map { |entry| JSON::Any.new(entry) }
        else
          [JSON::Any.new(value)]
        end
      end

      # __raw_pty_merge/__raw_pty_term ride in with remote raw (which
      # aliases to the shell plugin) and __script_pty_term with remote
      # script (issue #862): without them here the plugin's own
      # unsupported-param check would reject the executor's pty markers
      # as user params. __krikri_remote_tty rides with every remote
      # dispatch and only decides whether the spawn plugins manufacture a
      # controlling terminal (issue #1728).
      private INTERNAL = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment", "__raw_pty_merge", "__raw_pty_term", "__script_pty_term", "__krikri_remote_tty"}

      # community.crypto's _time.py get_relative_time_option: a timespec
      # is either sshd_config(5)-relative (a leading +/-, then
      # weeks/days/hours/minutes/seconds components in that exact order)
      # or one of four absolute ASN.1/generalized-time shapes. Anything
      # else fails the module with 'The time spec "..." for ... is
      # invalid'.
      RELATIVE_TIME_RE = /^[+-](\d+[wW])?(\d+[dD])?(\d+[hH])?(\d+[mM])?(\d+[sS]?)?$/

      def crypto_time_spec_valid?(value : String) : Bool
        if value.starts_with?('+') || value.starts_with?('-')
          return value.size > 1 && value.matches?(RELATIVE_TIME_RE)
        end

        case value.size
        when 15
          parse_utc(value, "%Y%m%d%H%M%SZ")
        when 13
          parse_utc(value, "%Y%m%d%H%MZ")
        when 19
          parse_utc(value, "%Y%m%d%H%M%S%z")
        when 17
          parse_utc(value, "%Y%m%d%H%M%z")
        else
          false
        end
      rescue
        false
      end

      private def parse_utc(value : String, format : String) : Bool
        Time.parse_utc(value, format)
        true
      rescue Time::Format::Error
        false
      end
    end
  end
end
