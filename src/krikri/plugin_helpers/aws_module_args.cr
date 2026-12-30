require "big"
require "json"
require "../base_plugin"
require "../python_literal"
require "./ansible_arg_validation"
require "./internal_params"
require "./python_lib_gate"

module Krikri
  module PluginHelpers
    # AwsModuleArgs - the argument-validation surface shared by the
    # amazon.aws modules krikri reimplements natively (ec2_key,
    # ec2_ami_info, ec2_instance, ec2_security_group, ec2_vpc_net_info,
    # ec2_vpc_subnet_info, iam_user_info).
    #
    # Real amazon.aws modules wrap AnsibleModule in AnsibleAWSModule
    # Observed behavior: the AnsibleModule argument-spec
    # validation runs FIRST, then the boto3 check fails any invocation
    # whose args were VALID with "Failed to import the required Python
    # library (botocore and boto3) ...". Every wording below is
    # therefore reachable without any AWS connectivity, and the boto3
    # gate is the last thing that fires before the module's own logic -
    # which for krikri is the native EC2/IAM Query-API helpers (no
    # boto3 anywhere).
    #
    # The gate probes the host's python3 the same way the Ansible module's
    # import check would: if boto3+botocore import cleanly the module
    # (and krikri) proceed to the API work; if not, both fail with the
    # same missing-library message shape (hostname and interpreter path
    # included, exactly like missing_required_lib builds it).
    #
    # Validation order mirrors ansible-core 2.14's
    # ArgumentSpecValidator.validate() (arg_spec.py) + basic.py failing
    # on errors[0] (live-verified against amazon.aws 11.4.0 under
    # ansible-core 2.14 via the podman-diff probe container):
    #   1. _list_no_log_values: for a dict / elements-dict param WITH an
    #      options= sub-spec, a scalar string (or list elements) value is
    #      converted through check_type_dict directly, so the bare
    #      TypeError wording ("dictionary requested, could not parse JSON
    #      or key=value") is errors[0] - the "argument 'x' is of type ..."
    #      wrapper from _validate_argument_types never fires (e.g.
    #      ec2_instance's image). Dict params WITHOUT options (tags,
    #      filters, aws_config) skip this and keep the prefix.
    #   2. mutually_exclusive
    #   3. missing required arguments
    #   4. type conversion failures (merged spec declaration order)
    #   5. choices failures (merged spec declaration order)
    #   6. required_one_of / required_if
    #   7. sub-spec (options=) checks per param
    #   8. unsupported parameters (top level, then suboption keys)
    #   9. the boto3 gate
    module AwsModuleArgs
      # A single argument in the merged argument spec. type is the real
      # spec's type= value ("str" for untyped entries - Ansible
      # defaults untyped params to str).
      record Arg,
        type : String = "str",
        aliases : Array(String) = [] of String,
        choices : Array(String)? = nil,
        required : Bool = false

      record SubArg,
        type : String = "str",
        choices : Array(String)? = nil,
        required : Bool = false

      record SubSpec,
        args : Hash(String, SubArg),
        mutually_exclusive : Array(Array(String)) = [] of Array(String),
        required_one_of : Array(Array(String)) = [] of Array(String),
        required_by : Hash(String, Array(String)) = {} of String => Array(String),
        required_if : Array(Tuple(String, String, Array(String))) = [] of Tuple(String, String, Array(String))

      record Spec,
        module_name : String,
        args : Hash(String, Arg),
        mutually_exclusive : Array(Array(String)) = [] of Array(String),
        required_one_of : Array(Array(String)) = [] of Array(String),
        required_if : Array(Tuple(String, String, Array(String))) = [] of Tuple(String, String, Array(String)),
        sub : Hash(String, SubSpec) = {} of String => SubSpec

      # the Ansible module _aws_common_argument_spec() + region, in
      # declaration order; every module's merged spec is this plus its
      # own params.
      BASE_ARGS = {
        "access_key"                   => Arg.new(aliases: ["aws_access_key_id", "aws_access_key"]),
        "secret_key"                   => Arg.new(aliases: ["aws_secret_access_key", "aws_secret_key"]),
        "session_token"                => Arg.new(aliases: ["aws_session_token"]),
        "profile"                      => Arg.new(aliases: ["aws_profile"]),
        "endpoint_url"                 => Arg.new(aliases: ["aws_endpoint_url"]),
        "validate_certs"               => Arg.new(type: "bool"),
        "aws_ca_bundle"                => Arg.new(type: "path"),
        "aws_config"                   => Arg.new(type: "dict"),
        "debug_botocore_endpoint_logs" => Arg.new(type: "bool"),
        "region"                       => Arg.new(aliases: ["aws_region"]),
      }

      def self.base_args : Hash(String, Arg)
        BASE_ARGS.dup
      end

      # -- entry points -------------------------------------------------

      # Returns the failed PluginResult for the FIRST argument-spec
      # violation (Ansible fails on errors[0]), or nil when validation
      # passes and the module would move on to the boto3 check.
      def self.validate(spec : Spec, params : Hash(String, String)) : Krikri::PluginResult?
        given = resolve_given(spec.args, params)

        check_no_log_values(spec, given) ||
          check_mutually_exclusive(spec.mutually_exclusive, given) ||
          check_required_arguments(spec.args, given) ||
          check_types(spec.args, given) ||
          check_choices(spec.args, given) ||
          check_required_one_of(spec.required_one_of, given) ||
          check_required_if(spec.required_if, given) ||
          check_sub_specs(spec, given, params) ||
          check_unsupported(spec, params)
      end

      # The AnsibleAWSModule boto3-check step: with valid args, the
      # module's next act is importing boto3/botocore, and a host
      # without them fails here. krikri probes the interpreter
      # Ansible's discovery would hand the module (python_lib_gate's
      # INTERPRETER_FALLBACK walk - the same probe every other
      # missing-library gate uses): probing a bare `python3` instead
      # named the /usr/bin/python3 symlink in the failure message
      # where real named the versioned interpreter it discovered
      # (/usr/bin/python3.10 on the Ubuntu 22.04 target, issue #397),
      # and it probed for the libs under an interpreter the module
      # itself might never run under. A task that pins
      # ansible_python_interpreter runs the module - and its import
      # check - under THAT interpreter (issue #3118's missing-botocore
      # shape), so the pin wins over discovery here exactly like the
      # other gates.
      def self.boto3_gate(params : Hash(String, String), vars : Hash(String, JSON::Any)? = nil) : Krikri::PluginResult?
        return nil unless python = Krikri.interpreter_from_vars(vars) || Krikri.discovered_target_python

        probe = Process.run(python, {"-c", "import botocore, boto3"}, error: Process::Redirect::Close)
        return nil if probe.success?

        # The message names sys.executable of the interpreter the module
        # would have run under - what Ansible's missing_required_lib()
        # builds it from - not the path discovery resolved.
        reported = Krikri.python_executable(python)
        PluginResult.new(
          changed: false,
          failed: true,
          msg: Krikri.missing_required_lib_message("botocore and boto3", reported),
        )
      end

      # -- spec-level checks ------------------------------------------------

      # Resolves aliases to canonical names: AnsibleModule replaces
      # an alias's value with the canonical key before validation.
      private def self.resolve_given(args : Hash(String, Arg), params : Hash(String, String)) : Hash(String, String)
        given = Hash(String, String).new
        params.each do |key, raw|
          next if InternalParams.key?(key)
          canonical = args.find { |name, arg| name == key || arg.aliases.includes?(key) }
          if canonical
            name, _arg = canonical
            given[name] = raw unless given.has_key?(name)
          end
        end
        given
      end

      private def self.check_mutually_exclusive(groups : Array(Array(String)), given : Hash(String, String)) : Krikri::PluginResult?
        groups.each do |group|
          next unless group.count { |name| given.has_key?(name) } > 1
          return PluginResult.new(changed: false, failed: true,
            msg: "parameters are mutually exclusive: #{group.join("|")}")
        end
        nil
      end

      private def self.check_required_arguments(args : Hash(String, Arg), given : Hash(String, String)) : Krikri::PluginResult?
        missing = args.select { |name, arg| arg.required && !given.has_key?(name) }.keys
        return nil if missing.empty?
        PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: #{missing.sort.join(", ")}")
      end

      private def self.check_types(args : Hash(String, Arg), given : Hash(String, String)) : Krikri::PluginResult?
        args.each do |name, arg|
          raw = given[name]?
          next unless raw
          if result = type_error(name, arg.type, raw)
            return result
          end
        end
        nil
      end

      private def self.check_choices(args : Hash(String, Arg), given : Hash(String, String)) : Krikri::PluginResult?
        args.each do |name, arg|
          choices = arg.choices
          next unless choices
          raw = given[name]?
          next unless raw
          value = scalar_text(raw)
          next if choices.includes?(value)
          return PluginResult.new(changed: false, failed: true,
            msg: "value of #{name} must be one of: #{choices.join(", ")}, got: #{value}")
        end
        nil
      end

      private def self.check_required_one_of(groups : Array(Array(String)), given : Hash(String, String)) : Krikri::PluginResult?
        groups.each do |group|
          next if group.any? { |name| given.has_key?(name) }
          return PluginResult.new(changed: false, failed: true,
            msg: "one of the following is required: #{group.join(", ")}")
        end
        nil
      end

      private def self.check_required_if(groups : Array(Tuple(String, String, Array(String))), given : Hash(String, String)) : Krikri::PluginResult?
        groups.each do |param, value, required|
          next unless given[param]? == value
          missing = required.reject { |name| given.has_key?(name) }
          next if missing.empty?
          return PluginResult.new(changed: false, failed: true,
            msg: "#{param} is #{value} but all of the following are missing: #{missing.join(", ")}")
        end
        nil
      end

      private def self.check_unsupported(spec : Spec, params : Hash(String, String)) : Krikri::PluginResult?
        legal = spec.args.flat_map { |name, arg| arg.aliases + [name] }.to_set
        unsupported = params.keys.reject { |key| legal.includes?(key) || InternalParams.key?(key) }.sort!
        return nil if unsupported.empty?

        names = spec.args.keys.sort!
        aliases = spec.args.values.flat_map(&.aliases).sort!
        supported = aliases.empty? ? names.join(", ") : "#{names.join(", ")} (#{aliases.join(", ")})"
        PluginResult.new(changed: false, failed: true,
          msg: "Unsupported parameters for (#{print_name(spec, params)}) module: #{unsupported.join(", ")}. " \
               "Supported parameters include: #{supported}.")
      end

      # Real renders the AS-WRITTEN name in its messages (module._name
      # echoes the task's spelling - `ec2_key` vs `amazon.aws.ec2_key`,
      # issue #3118), never the resolved FQCN.
      def self.print_name(spec : Spec, params : Hash(String, String)) : String
        params["_module_name"]? || spec.module_name
      end

      # -- _list_no_log_values step ------------------------------------------

      # Ansible runs _list_no_log_values before every other fatal check,
      # and for a dict / elements-dict param that HAS an options=
      # sub-spec it runs the value's string elements through
      # check_type_dict directly: a string that fails both JSON and k=v
      # parsing surfaces check_type_dict's bare TypeError as errors[0],
      # and a non-string non-dict element surfaces the Mapping-check
      # wording (with Ansible's "must by a" typo preserved). Params without
      # options are untouched here - they keep the prefixed wording
      # check_types builds later.
      private def self.check_no_log_values(spec : Spec, given : Hash(String, String)) : Krikri::PluginResult?
        spec.sub.each do |param, sub|
          raw = given[param]?
          next unless raw

          value = parse_json_value(raw)
          case raw_value = value.raw
          when String
            if tail = check_type_dict_error(raw_value)
              return dict_parse_error(param, !sub.args.empty?, tail)
            end
          when Array
            raw_value.each do |element|
              case element.raw
              when String
                if tail = check_type_dict_error(element.as_s)
                  return dict_parse_error(param, !sub.args.empty?, tail)
                end
              when Hash
                next
              else
                return PluginResult.new(changed: false, failed: true,
                  msg: "Value '#{sub_scalar_text(element)}' in the sub parameter field '#{param}' " \
                       "must by a dict, not '#{python_class(element)}'")
              end
            end
          end
        end
        nil
      end

      # -- sub-spec (options=) checks ---------------------------------------

      # Mirrors real _validate_sub_spec: per param (spec order), per
      # element; a scalar string where a dict is required fails the
      # whole param first.
      private def self.check_sub_specs(spec : Spec, given : Hash(String, String), params : Hash(String, String)) : Krikri::PluginResult?
        spec.sub.each do |param, sub|
          raw = given[param]?
          next unless raw

          parent_arg = spec.args[param]?
          next unless parent_arg

          parsed = dict_value(raw)
          unless parsed
            return dict_parse_error(param, !sub.args.empty?)
          end

          if parent_arg.type == "list"
            parsed.each do |element|
              if result = sub_element_error(spec, param, sub, element, !sub.args.empty?, params)
                return result
              end
            end
          else
            if result = sub_element_error(spec, param, sub, parsed[0], !sub.args.empty?, params)
              return result
            end
          end
        end
        nil
      end

      # A dict-typed value: an object passes through; a string only if
      # Ansible's k=v fallback parses it; anything else (list, bool, int)
      # fails dict conversion. Returns the ELEMENT list (for elements=
      # dict parents, one entry per element; for dict parents, the one
      # dict).
      private def self.dict_value(raw : String) : Array(JSON::Any)?
        value = parse_json_value(raw)
        case raw_value = value.raw
        when Hash
          [value]
        when Array
          elements = [] of JSON::Any
          raw_value.each do |element|
            if element.as_h?
              elements << element
            elsif text = element.as_s?
              parsed = parse_check_type_dict(text) || return nil
              elements << parsed
            else
              return nil
            end
          end
          elements
        when String
          parsed = parse_check_type_dict(raw_value) || return nil
          [parsed]
        end
      end

      # elements=dict entries WITH an options= spec (network_interfaces)
      # surface the bare dict-parse failure via the _list_no_log_values
      # step above; the ones without (volumes:) only fail in
      # _validate_elements and get Ansible's "Elements value for option"
      # wording.
      private def self.dict_parse_error(param : String, has_options : Bool,
                                        tail : String = "dictionary requested, could not parse JSON or key=value") : Krikri::PluginResult
        if has_options
          PluginResult.new(changed: false, failed: true, msg: tail)
        else
          PluginResult.new(changed: false, failed: true,
            msg: "Elements value for option '#{param}' is of type <class 'str'> and we were unable to convert to dict: #{tail}")
        end
      end

      private def self.sub_element_error(spec : Spec, param : String, sub : SubSpec, element : JSON::Any, has_options : Bool, params : Hash(String, String)) : Krikri::PluginResult?
        unless element.as_h?
          return dict_parse_error(param, has_options)
        end

        options = element.as_h
        given_sub = resolve_sub_given(sub.args, options)

        sub_missing_required(param, sub, given_sub) ||
          sub_types(param, sub, given_sub) ||
          sub_choices(param, sub, given_sub) ||
          sub_mutually_exclusive(param, sub, given_sub) ||
          sub_required_one_of(param, sub, given_sub) ||
          sub_required_by(param, sub, given_sub) ||
          sub_unsupported(spec, param, sub, options, params)
      end

      private def self.resolve_sub_given(args : Hash(String, SubArg), options : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
        given = Hash(String, JSON::Any).new
        args.each do |name, _arg|
          given[name] = options[name] if options.has_key?(name)
        end
        given
      end

      private def self.sub_missing_required(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        missing = sub.args.select { |name, arg| arg.required && !given.has_key?(name) }.keys
        return nil if missing.empty?
        PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: #{missing.sort.join(", ")} found in #{param}")
      end

      private def self.sub_types(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        sub.args.each do |name, arg|
          raw = given[name]?
          next unless raw
          result = sub_type_error(param, name, arg.type, raw)
          return result if result
        end
        nil
      end

      private def self.sub_choices(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        sub.args.each do |name, arg|
          choices = arg.choices
          next unless choices
          raw = given[name]?
          next unless raw
          value = sub_scalar_text(raw)
          next if choices.includes?(value)
          return PluginResult.new(changed: false, failed: true,
            msg: "value of #{name} must be one of: #{choices.join(", ")}, got: #{value} found in #{param}")
        end
        nil
      end

      private def self.sub_mutually_exclusive(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        sub.mutually_exclusive.each do |group|
          next unless group.count { |name| given.has_key?(name) } > 1
          return PluginResult.new(changed: false, failed: true,
            msg: "parameters are mutually exclusive: #{group.join("|")} found in #{param}")
        end
        nil
      end

      private def self.sub_required_one_of(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        sub.required_one_of.each do |group|
          next if group.any? { |name| given.has_key?(name) }
          return PluginResult.new(changed: false, failed: true,
            msg: "one of the following is required: #{group.join(", ")} found in #{param}")
        end
        nil
      end

      private def self.sub_required_by(param : String, sub : SubSpec, given : Hash(String, JSON::Any)) : Krikri::PluginResult?
        # A nested option that is a JSON null is None here, and required_by
        # alone reads None as absent (Krikri.required_by_error owns the
        # decision and the "found in <sub>" wording).
        if msg = Krikri.required_by_error(sub.required_by,
             ->(name : String) { (value = given[name]?) ? !value.raw.nil? : false },
             param)
          return PluginResult.new(changed: false, failed: true, msg: msg)
        end
        nil
      end

      private def self.sub_unsupported(spec : Spec, param : String, sub : SubSpec, options : Hash(String, JSON::Any), params : Hash(String, String)) : Krikri::PluginResult?
        legal = sub.args.keys.to_set
        unsupported = options.keys.reject { |key| legal.includes?(key) }.sort!
        return nil if unsupported.empty?

        unsupported = unsupported.map { |key| "#{param}.#{key}" }
        supported = sub.args.keys.sort!.join(", ")
        PluginResult.new(changed: false, failed: true,
          msg: "Unsupported parameters for (#{print_name(spec, params)}) module: #{unsupported.join(", ")}. " \
               "Supported parameters include: #{supported}.")
      end

      # -- value-shaping helpers ---------------------------------------------

      private def self.parse_json_value(raw : String) : JSON::Any
        JSON.parse(raw)
      rescue
        JSON::Any.new(raw)
      end

      # The Python type name Ansible's conversion errors quote: what the
      # YAML value arrived as.
      private def self.python_class(value : JSON::Any) : String
        case value.raw
        when Nil          then "NoneType"
        when Bool         then "bool"
        when Int64, Int32 then "int"
        when Float64      then "float"
        when Array        then "list"
        when Hash         then "dict"
        else                   "str"
        end
      end

      # Scalar rendering used in "got: X" and required_if messages -
      # real renders Python literals (False, True) for non-strings.
      private def self.sub_scalar_text(value : JSON::Any) : String
        BoolConversion.strict_text(value)
      end

      private def self.scalar_text(raw : String) : String
        sub_scalar_text(parse_json_value(raw))
      end

      # -- per-type conversion errors (AnsibleModule check_type_* wordings) ----

      def self.type_error(name : String, type : String, raw : String) : Krikri::PluginResult?
        value = parse_json_value(raw)
        pyclass = python_class(value)

        case type
        when "bool" then bool_type_check(name, value, pyclass)
        when "int"  then int_type_check(name, value, pyclass)
        when "dict" then dict_type_check(name, value, pyclass)
        when "list" then list_type_check(name, value)
        end
      end

      private def self.bool_type_check(name : String, value : JSON::Any, pyclass : String) : Krikri::PluginResult?
        return nil if bool_value_valid?(value)
        bool_type_error(name, value)
      end

      private def self.bool_value_valid?(value : JSON::Any) : Bool
        case raw = value.raw
        when Bool
          true
        when Int64, Int32
          raw == 0 || raw == 1
        when Float64
          raw == 0.0 || raw == 1.0
        when String
          bool_convertible?(raw)
        else
          false
        end
      end

      private def self.int_type_check(name : String, value : JSON::Any, pyclass : String) : Krikri::PluginResult?
        case raw = value.raw
        when Bool, Int64, Int32
          nil
        when Float64
          return infinity_int_error if raw.infinite?
          return nil if raw.finite? && raw == raw.trunc
          int_type_error(name, value)
        when String
          return infinity_int_error if decimal_infinity?(raw)
          return nil if int_convertible_string?(raw)
          int_type_error(name, value)
        else
          int_type_error(name, value)
        end
      end

      private def self.infinity_int_error : Krikri::PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: ModuleCrashWording.brief("cannot convert Infinity to integer"))
      end

      private def self.int_convertible_string?(raw : String) : Bool
        return true if Krikri.bigint_digits(raw)
        bd = BigDecimal.new(Krikri.python_decimal_text(raw))
        bd == BigDecimal.new(bd.to_big_i)
      rescue ArgumentError | InvalidBigDecimalException
        false
      end

      private def self.decimal_infinity?(raw : String) : Bool
        case Krikri.python_decimal_text(raw).downcase
        when "inf", "infinity", "+inf", "+infinity", "-inf", "-infinity"
          true
        else
          false
        end
      end

      private def self.dict_type_check(name : String, value : JSON::Any, pyclass : String) : Krikri::PluginResult?
        case raw = value.raw
        when Hash
          nil
        when String
          if tail = check_type_dict_error(raw)
            dict_type_error(name, pyclass, tail)
          end
        else
          dict_type_error(name, pyclass, "#{class_repr(pyclass)} cannot be converted to a dict")
        end
      end

      private def self.dict_type_error(name : String, pyclass : String, detail : String) : Krikri::PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{class_repr(pyclass)} and we were unable to convert to dict: #{detail}")
      end

      private def self.list_type_check(name : String, value : JSON::Any) : Krikri::PluginResult?
        case value.raw
        when Array, String
          nil
        else
          pyclass = python_class(value)
          PluginResult.new(changed: false, failed: true,
            msg: "argument '#{name}' is of type #{class_repr(pyclass)} and we were unable to convert to list: " \
                 "#{class_repr(pyclass)} cannot be converted to a list")
        end
      end

      private def self.sub_type_error(param : String, name : String, type : String, value : JSON::Any) : Krikri::PluginResult?
        case type
        when "bool" then sub_bool_type_check(param, name, value)
        when "int"  then sub_int_type_check(param, name, value)
        when "dict" then sub_dict_type_check(param, name, value)
        when "list" then sub_list_type_check(param, name, value)
        end
      end

      private def self.sub_bool_type_check(param : String, name : String, value : JSON::Any) : Krikri::PluginResult?
        return nil if bool_value_valid?(value)
        sub_bool_type_error(param, name, value)
      end

      private def self.sub_int_type_check(param : String, name : String, value : JSON::Any) : Krikri::PluginResult?
        case raw = value.raw
        when Bool, Int64, Int32
          nil
        when Float64
          return infinity_int_error if raw.infinite?
          return nil if raw.finite? && raw == raw.trunc
          sub_int_type_error(param, name, value)
        when String
          return infinity_int_error if decimal_infinity?(raw)
          return nil if int_convertible_string?(raw)
          sub_int_type_error(param, name, value)
        else
          sub_int_type_error(param, name, value)
        end
      end

      private def self.sub_dict_type_check(param : String, name : String, value : JSON::Any) : Krikri::PluginResult?
        case raw = value.raw
        when Hash
          nil
        when String
          if tail = check_type_dict_error(raw)
            sub_dict_type_error(param, name, value, tail)
          end
        else
          sub_dict_type_error(param, name, value, "#{class_repr(python_class(value))} cannot be converted to a dict")
        end
      end

      private def self.sub_list_type_check(param : String, name : String, value : JSON::Any) : Krikri::PluginResult?
        case value.raw
        when Array, String
          nil
        else
          detail = class_repr(python_class(value))
          PluginResult.new(changed: false, failed: true,
            msg: "argument '#{name}' is of type #{python_class(value)} found in '#{param}'. and we were unable to convert to list: " \
                 "#{detail} cannot be converted to a list")
        end
      end

      private def self.bool_convertible?(text : String) : Bool
        BoolConversion.convertible?(text)
      end

      private def self.class_repr(pyclass : String) : String
        "<class '#{pyclass}'>"
      end

      def self.bool_type_error(name : String, value : JSON::Any) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: BoolConversion.error(name, class_repr(python_class(value)), bool_error_detail(value)))
      end

      private def self.bool_error_detail(value : JSON::Any) : String
        case value.raw
        when Array then "<class 'list'> cannot be converted to a bool"
        when Hash  then "<class 'dict'> cannot be converted to a bool"
        when Nil   then "<class 'NoneType'> cannot be converted to a bool"
        else            BoolConversion.detail(BoolConversion.strict_text(value))
        end
      end

      def self.int_type_error(name : String, value : JSON::Any) : PluginResult
        pyclass = python_class(value)
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{class_repr(pyclass)} and we were unable to convert to int: " \
               "\"#{BoolConversion.strict_repr(value)}\" cannot be converted to an int")
      end

      def self.int_type_error(name : String, pyclass : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{class_repr(pyclass)} and we were unable to convert to int: " \
               "#{class_repr(pyclass)} cannot be converted to an int")
      end

      private def self.sub_bool_type_error(param : String, name : String, value : JSON::Any) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{python_class(value)} found in '#{param}'. " \
               "and we were unable to convert to bool: #{bool_error_detail(value)}")
      end

      private def self.sub_int_type_error(param : String, name : String, value : JSON::Any) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{python_class(value)} found in '#{param}'. and we were unable to convert to int: " \
               "\"#{BoolConversion.strict_repr(value)}\" cannot be converted to an int")
      end

      private def self.sub_dict_type_error(param : String, name : String, value : JSON::Any, detail : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{name}' is of type #{python_class(value)} found in '#{param}'. and we were unable to convert to dict: #{detail}")
      end

      # check_type_dict's string branch, returning its exact TypeError text
      # (or nil when the string converts): JSON/Python-literal objects, then
      # the quote-aware key=value splitter, then Ansible's own three tails.
      private def self.check_type_dict_error(raw : String) : String?
        if raw.starts_with?("{")
          if parsed = (JSON.parse(raw) rescue nil)
            return nil if parsed.as_h?
          end
          if PythonLiteral.dict_json(raw).try(&.as_h?)
            return nil
          end
          "unable to evaluate string as dictionary"
        elsif raw.includes?("=")
          fields = kv_fields(raw)
          return "unable to evaluate string in the \"key=value\" format as dictionary" unless fields.all?(&.includes?('='))
          nil
        else
          "dictionary requested, could not parse JSON or key=value"
        end
      end

      private def self.parse_check_type_dict(raw : String) : JSON::Any?
        if raw.starts_with?("{")
          if parsed = (JSON.parse(raw) rescue nil)
            return parsed if parsed.as_h?
          end
          if parsed = PythonLiteral.dict_json(raw)
            return parsed if parsed.as_h?
          end
          nil
        elsif raw.includes?("=")
          parse_kv_dict(raw)
        end
      end

      private def self.parse_kv_dict(raw : String) : JSON::Any?
        fields = kv_fields(raw)
        hash = Hash(String, JSON::Any).new
        fields.each do |field|
          key, sep, value = field.partition('=')
          return nil if sep.empty?
          hash[key] = JSON::Any.new(value)
        end
        JSON::Any.new(hash)
      end

      # validation.py's check_type_dict key=value field splitter: quotes and
      # backslash escapes keep separators inside a field.
      private def self.kv_fields(raw : String) : Array(String)
        fields = [] of String
        field_buffer = String::Builder.new
        in_quote : Char? = nil
        in_escape = false
        raw.strip.each_char do |char|
          if in_escape
            field_buffer << char
            in_escape = false
          elsif char == '\\'
            in_escape = true
          elsif in_quote.nil? && (char == '\'' || char == '"')
            in_quote = char
          elsif char == in_quote
            in_quote = nil
          elsif in_quote.nil? && (char == ',' || char == ' ')
            field = field_buffer.to_s
            fields << field unless field.empty?
            field_buffer = String::Builder.new
          else
            field_buffer << char
          end
        end
        field = field_buffer.to_s
        fields << field unless field.empty?
        fields
      end
    end
  end
end
