require "json"

# Ansible's ArgumentSpecValidator as the validate_argument_spec action
# plugin drives it: `validator = ArgumentSpecValidator(argument_spec);
# validator.validate(combine_vars(args_from_task_vars,
# provided_arguments))` (ansible-core 2.21.6
# plugins/action/validate_argument_spec.py). The action reports EVERY error
# the validator collected (`validation_result.error_messages`), in the order
# ansible-core's module_utils/common/arg_spec.py#validate appends them:
#
#   alias errors, no-log walk errors, unsupported-parameter bookkeeping,
#   defaults, required, type conversion, choices, sub-spec walk (recursing
#   with the same order), and the unsupported-parameters message LAST.
#
# The role form and the inline form both go through this: the synthesized
# task's options dict and a user-written task's `argument_spec:` carry the
# same shape. Values are JSON::Any (YAML/JSON natives; the datatag subclasses
# ansible's controller uses are represented by their untagged equivalents,
# so the Python class names in messages are reconstructed here).
module Krikri
  module ArgumentSpecValidation
    extend self

    # ansible.module_utils.parsing.convert_bool's sets, lower-cased.
    BOOLEANS_TRUE  = %w[y yes on 1 true t]
    BOOLEANS_FALSE = %w[n no off 0 false f]

    # What a real process prints for the invalid-boolean enumeration when
    # PYTHONHASHSEED=0 (the seed Krikri::DivergenceCase.env pins): CPython's
    # frozenset iteration order for that seed. Real iterates an unordered
    # set, so its order is otherwise per-process random; the corpus's own
    # normalizer additionally sorts the members on both sides.
    BOOLEANS_REPR = ["0", "'y'", "'true'", "1", "'f'", "'n'", "'off'", "'t'", "'0'", "'no'", "'false'", "'1'", "'on'", "'yes'"]

    PRIVATE_TYPE_PREFIX = "ansible.module_utils._internal._datatag."

    # One unsupported provided key (its dotted context path) plus the
    # supported/alias sets ansible stored when it found the key. The final
    # message prints the LAST stored set, matching
    # `result._supported_parameters.get(item)`'s reading of the set's last
    # iterated element.
    record UnsupportedEntry, name : String, supported : Array(String), aliases : Array(String)

    # Every message ArgumentSpecValidator.validate would leave in
    # `error_messages`, in order. Neither input is mutated.
    def validate(argument_spec : Hash(String, JSON::Any), parameters : Hash(String, JSON::Any)) : Array(String)
      errors = [] of String
      unsupported = [] of UnsupportedEntry
      # ValidationResult deep-copies the parameters and mutates that copy
      # (alias materialization, type coercion, defaults), so later checks
      # see converted values while the caller's hash stays untouched.
      params = deep_copy_hash(parameters)
      process_spec(argument_spec, params, errors, unsupported, [] of String, nil, "")
      unless unsupported.empty?
        entry = unsupported.last
        supported = entry.supported.join(", ")
        supported += " (#{entry.aliases.join(", ")})" unless entry.aliases.empty?
        flattened = unsupported.map(&.name).sort!
        errors << "#{flattened.join(", ")}. Supported parameters include: #{supported}."
      end
      errors
    end

    private def deep_copy_hash(hash : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      copied = Hash(String, JSON::Any).new
      hash.each { |key, value| copied[key] = deep_copy(value) }
      copied
    end

    private def deep_copy(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Hash
        JSON::Any.new(deep_copy_hash(raw))
      when Array
        JSON::Any.new(raw.map { |item| deep_copy(item) })
      else
        value
      end
    end

    # One level of the recursive walk. `parent_option` is the spec entry that
    # owns this level when it is a sub-spec (its mutually_exclusive /
    # required_* groups apply to THIS level's parameters); nil at the top,
    # where the action passes no such groups.
    private def process_spec(spec : Hash(String, JSON::Any),
                             params : Hash(String, JSON::Any),
                             errors : Array(String),
                             unsupported : Array(UnsupportedEntry),
                             context : Array(String),
                             parent_option : JSON::Any?,
                             prefix : String) : Nil
      aliases = handle_aliases(spec, params, errors)
      legal_inputs = aliases.keys + spec.keys
      scan_no_log_walk(spec, params, errors)
      collect_unsupported(spec, params, legal_inputs, aliases, context, unsupported)
      check_mutually_exclusive(parent_option, params, context, errors) if parent_option
      set_defaults(spec, params, false)
      check_required(spec, params, context, errors)
      validate_types(spec, params, prefix, context, errors)
      validate_values(spec, params, context, errors)
      if parent_option
        check_required_together(parent_option, params, context, errors)
        check_required_one_of(parent_option, params, context, errors)
        check_required_if(parent_option, params, context, errors)
        check_required_by(parent_option, params, context, errors)
      end
      set_defaults(spec, params, true)
      validate_sub_spec(spec, params, prefix, context, errors, unsupported)
    end

    # _handle_aliases: materialize every alias spelling under its canonical
    # name, return the alias->canonical map `_get_legal_inputs` uses. Raises
    # (in ansible) on `required:` + non-null `default:` - which surfaces as
    # the FIRST error, before any other check runs - and on an `aliases:`
    # that is not a list.
    private def handle_aliases(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any), errors : Array(String)) : Hash(String, String)
      result = Hash(String, String).new
      spec.each do |key, option|
        default = option["default"]?
        required = option["required"]?.try(&.as_bool?) == true
        if default && !default.raw.nil? && required
          # ansible aborts the whole alias pass here; the map it would have
          # returned is discarded, so every alias spelling then counts as
          # unsupported.
          errors << "internal error: required and default are mutually exclusive for #{key}"
          return Hash(String, String).new
        end
        aliases = option["aliases"]?
        next unless aliases
        alias_list = aliases.as_a?
        unless alias_list
          errors << "internal error: aliases must be a list or tuple"
          return Hash(String, String).new
        end
        alias_list.each do |alias_value|
          alias_name = alias_value.as_s?
          next unless alias_name
          result[alias_name] = key
          params[key] = params[alias_name] if params.has_key?(alias_name)
        end
      end
      result
    end

    # _list_no_log_values' structural walk. It runs before the
    # unsupported/required/type checks and parses a string element of a
    # dict-shaped option's sub-spec through check_type_dict; the first
    # parse failure aborts the walk and its bare reason becomes an error
    # (ansible wraps it as NoLogError). A non-mapping element also aborts.
    private def scan_no_log_walk(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any), errors : Array(String)) : Nil
      spec.each do |arg_name, option|
        sub_spec = option["options"]?.try(&.as_h?)
        next unless sub_spec
        wanted_type = option["type"]?.try(&.as_s?)
        is_dict_shaped = wanted_type == "dict" ||
                         (wanted_type == "list" && option["elements"]?.try(&.as_s?) == "dict")
        next unless is_dict_shaped
        sub_parameters = params[arg_name]?
        next if sub_parameters.nil? || sub_parameters.raw.nil?
        elements = sub_parameters.as_a? || [sub_parameters]
        elements.each do |element|
          sub_param = element
          if (text = element.as_s?)
            converted, reason = convert_dict(text)
            return errors << (reason || "") if reason
            sub_param = converted
          end
          if hash = sub_param.as_h?
            scan_no_log_walk(sub_spec, hash, errors)
          else
            errors << "Value '#{python_str(sub_param)}' in the sub parameter field '#{arg_name}' must be a dict, not '#{python_class_name(sub_param)}'"
            return
          end
        end
      end
    end

    # _get_unsupported_parameters: any parameter key outside the legal
    # inputs. Each entry records the supported/alias sets ansible stores for
    # its context.
    private def collect_unsupported(spec : Hash(String, JSON::Any),
                                    params : Hash(String, JSON::Any),
                                    legal_inputs : Array(String),
                                    aliases : Hash(String, String),
                                    context : Array(String),
                                    unsupported : Array(UnsupportedEntry)) : Nil
      params.each_key do |key|
        next if legal_inputs.includes?(key)
        supported = legal_inputs.reject { |option| aliases.has_key?(option) }.sort!
        aliases_sorted = aliases.keys.sort!
        unsupported << UnsupportedEntry.new((context + [key]).join("."), supported, aliases_sorted)
      end
    end

    # _set_defaults. The first pass (set_default false) only fills non-null
    # defaults; the second (true) also fills null for still-missing options.
    private def set_defaults(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any), set_default : Bool) : Nil
      spec.each do |param, option|
        default = option["default"]?
        next if params.has_key?(param)
        next unless (default && !default.raw.nil?) || set_default
        params[param] = default || JSON::Any.new(nil)
      end
    end

    # check_required_arguments: ONE combined message, names sorted.
    private def check_required(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      missing = spec.select { |name, option| option["required"]?.try(&.as_bool?) == true && !params.has_key?(name) }.keys
      return if missing.empty?
      msg = "missing required arguments: #{missing.sort.join(", ")}"
      msg += " found in #{context.join(" -> ")}" unless context.empty?
      errors << msg
    end

    # _validate_argument_types, including the elements pass that runs after a
    # successful conversion.
    private def validate_types(spec : Hash(String, JSON::Any),
                               params : Hash(String, JSON::Any),
                               prefix : String,
                               context : Array(String),
                               errors : Array(String)) : Nil
      spec.each do |param, option|
        next unless params.has_key?(param)
        value = params[param]
        # `value is None and not required and default is None` - ansible
        # never converts a null that is not standing in for a required or
        # defaulted value.
        if value.raw.nil? && option["required"]?.try(&.as_bool?) != true &&
           (option["default"]?.try { |default_value| !default_value.raw.nil? } != true)
          next
        end

        wanted_type = option["type"]?.try(&.as_s?)
        wanted_name = wanted_type || "str"
        converted, reason = convert(value, wanted_name)
        if reason
          location = context.empty? ? "" : " found in '#{context.join(" -> ")}'."
          errors << "argument '#{param}' is of type #{native_type_name(value)}" \
                    "#{location} and we were unable to convert to #{wanted_name}: #{reason}"
          next
        end
        params[param] = converted

        if (elements_value = option["elements"]?) && !elements_value.raw.nil?
          elements_wanted = elements_value.as_s?
          unless converted.as_a?
            msg = "Invalid type #{wanted_name} for option '#{python_str(converted)}'"
            msg += " found in '#{context.join(" -> ")}'." unless context.empty?
            msg += ", elements value check is supported only with 'list' type"
            errors << msg
          end
          params[param] = JSON::Any.new(validate_elements(elements_wanted, param, converted, context, errors))
        end
      end
    end

    # _validate_elements: each element through the declared element type
    # checker, failures reported with the option name and context.
    private def validate_elements(elements_wanted : String?,
                                  param : String,
                                  values : JSON::Any,
                                  context : Array(String),
                                  errors : Array(String)) : Array(JSON::Any)
      wanted = elements_wanted || "str"
      validated = [] of JSON::Any
      iterable = values.as_a?
      if text = values.as_s?
        iterable = text.chars.map { |char| JSON::Any.new(char.to_s) }
      end
      return validated unless iterable
      iterable.each do |value|
        converted, reason = convert(value, wanted)
        if reason
          location = context.empty? ? "" : " found in '#{context.join(" -> ")}'"
          errors << "Elements value for option '#{param}'#{location} is of type #{native_type_name(value)}" \
                    " and we were unable to convert to #{wanted}: #{reason}"
        else
          validated << converted
        end
      end
      validated
    end

    # _validate_argument_values: `choices`, including ansible's
    # 'True'/'False' un-booleanizing fallback and the list form's
    # one-or-more wording.
    private def validate_values(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      spec.each do |param, option|
        choices_value = option["choices"]?
        next if choices_value.nil?
        choices = choices_value.as_a?
        unless choices
          errors << "internal error: choices for argument #{param} are not iterable: #{python_str(choices_value)}"
          next
        end
        next unless params.has_key?(param)
        check_choices(param, params[param], choices, context, errors)
      end
    end

    private def check_choices(param : String, value : JSON::Any, choices : Array(JSON::Any),
                              context : Array(String), errors : Array(String)) : Nil
      location = context.empty? ? "" : " found in #{context.join(" -> ")}"
      if items = value.as_a?
        check_list_choices(param, items, choices, location, errors)
      else
        check_scalar_choice(param, value, choices, location, errors)
      end
    end

    private def check_list_choices(param : String, items : Array(JSON::Any), choices : Array(JSON::Any),
                                   location : String, errors : Array(String)) : Nil
      diff = items.reject { |item| choices.any? { |choice| python_equal?(item, choice) } }
      return if diff.empty?
      errors << "value of #{param} must be one or more of: #{choices_text(choices)}. " \
                "Got no match for: #{diff.map { |item| python_str(item) }.join(", ")}#{location}"
    end

    private def check_scalar_choice(param : String, value : JSON::Any, choices : Array(JSON::Any),
                                    location : String, errors : Array(String)) : Nil
      converted = unbooleanized_choice(value, choices, false)
      converted = unbooleanized_choice(converted, choices, true)
      return if choices.any? { |choice| python_equal?(converted, choice) }
      errors << "value of #{param} must be one of: #{choices_text(choices)}, got: #{python_str(converted)}#{location}"
    end

    # ansible's PyYAML-era fallback: the STRING 'False'/'True' standing in
    # for a boolean is un-booleanized when exactly one of the choices is
    # that boolean (its spelling, 0/1, or the bool itself).
    private def unbooleanized_choice(value : JSON::Any, choices : Array(JSON::Any), boolean : Bool) : JSON::Any
      return value unless value.as_s? == (boolean ? "True" : "False")
      overlap = choices.select { |choice| boolean_choice?(choice, boolean) }
      overlap.size == 1 ? overlap.first : value
    end

    # Membership in convert_bool's BOOLEANS_TRUE/FALSE sets.
    private def boolean_choice?(choice : JSON::Any, boolean : Bool) : Bool
      case raw = choice.raw
      when String  then (boolean ? BOOLEANS_TRUE : BOOLEANS_FALSE).includes?(raw)
      when Bool    then raw == boolean
      when Int64   then raw == (boolean ? 1 : 0)
      when Float64 then raw == (boolean ? 1.0 : 0.0)
      else              false
      end
    end

    private def choices_text(choices : Array(JSON::Any)) : String
      choices.map { |choice| python_str(choice) }.join(", ")
    end

    # _validate_sub_spec: every option whose type is dict (or a list of
    # elements=dict) and that declares `options:` walks each provided
    # element through the sub-spec's checks, recursively.
    private def validate_sub_spec(spec : Hash(String, JSON::Any),
                                  params : Hash(String, JSON::Any),
                                  prefix : String,
                                  context : Array(String),
                                  errors : Array(String),
                                  unsupported : Array(UnsupportedEntry)) : Nil
      spec.each do |param, option|
        wanted = option["type"]?.try(&.as_s?)
        next unless wanted
        next unless wanted == "dict" ||
                    (wanted == "list" && option["elements"]?.try(&.as_s?) == "dict")
        sub_spec = effective_sub_spec(option, params, param) || next
        elements = params[param].as_a? || [params[param]]
        elements.each_with_index do |element, index|
          validate_sub_spec_element(param, wanted, option, sub_spec, element, index, prefix, context, errors, unsupported)
        end
      end
    end

    # The sub-spec a dict-shaped option contributes, or nil when ansible
    # skips the walk (`_validate_sub_spec`'s apply_defaults/None branches).
    private def effective_sub_spec(option : JSON::Any, params : Hash(String, JSON::Any), param : String) : Hash(String, JSON::Any)?
      sub_spec = option["options"]?.try(&.as_h?)
      return nil unless sub_spec
      if option["apply_defaults"]?.try { |flag| truthy?(flag) } == true
        if !params.has_key?(param) || params[param].raw.nil?
          params[param] = JSON::Any.new(Hash(String, JSON::Any).new)
        end
      else
        return nil unless params.has_key?(param)
        return nil if params[param].raw.nil?
      end
      sub_spec
    end

    private def validate_sub_spec_element(param : String, wanted : String, option : JSON::Any,
                                          sub_spec : Hash(String, JSON::Any), element : JSON::Any, index : Int32,
                                          prefix : String, context : Array(String), errors : Array(String),
                                          unsupported : Array(UnsupportedEntry)) : Nil
      hash = element.as_h?
      unless hash
        errors << "value of '#{param}' must be of type dict or list of dicts"
        return
      end
      new_prefix = prefix + param
      new_prefix += "[#{index}]" if wanted == "list"
      new_prefix += "."
      process_spec(sub_spec, hash, errors, unsupported, context + [param], option, new_prefix)
    end

    # check_mutually_exclusive over one sub-spec element dict. Groups are
    # reported in spec order, members joined by "|".
    private def check_mutually_exclusive(parent_option : JSON::Any?, params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      groups = parent_option.try { |option| option["mutually_exclusive"]? }.try(&.as_a?) || return
      failing = groups.select do |group|
        names = group.as_a?
        next false unless names
        names.count { |name| name.as_s? && params.has_key?(name.as_s) } > 1
      end
      return if failing.empty?
      msg = "parameters are mutually exclusive: " +
            failing.map { |group| group.as_a.map(&.as_s).join("|") }.join(", ")
      msg += " found in #{context.join(" -> ")}" unless context.empty?
      errors << msg
    end

    private def check_required_together(parent_option : JSON::Any?, params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      terms = parent_option.try { |option| option["required_together"]? }.try(&.as_a?) || return
      terms.each do |term|
        names = term.as_a?.try(&.map(&.as_s)) || next
        counts = names.map { |name| params.has_key?(name) ? 1 : 0 }
        next if counts.all?(&.zero?)
        next unless counts.includes?(0)
        msg = "parameters are required together: #{names.join(", ")}"
        msg += " found in #{context.join(" -> ")}" unless context.empty?
        errors << msg
        return
      end
    end

    private def check_required_one_of(parent_option : JSON::Any?, params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      terms = parent_option.try { |option| option["required_one_of"]? }.try(&.as_a?) || return
      terms.each do |term|
        names = term.as_a?.try(&.map(&.as_s)) || next
        next if names.any? { |name| params.has_key?(name) }
        msg = "one of the following is required: #{names.join(", ")}"
        msg += " found in #{context.join(" -> ")}" unless context.empty?
        errors << msg
        return
      end
    end

    private def check_required_if(parent_option : JSON::Any?, params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      requirements = parent_option.try { |option| option["required_if"]? }.try(&.as_a?) || return
      requirements.each do |requirement|
        msg = required_if_failure(requirement, params)
        next unless msg
        msg += " found in #{context.join(" -> ")}" unless context.empty?
        errors << msg
        return
      end
    end

    # One [key, value, requirements, any|all] entry's failure message.
    private def required_if_failure(requirement : JSON::Any, params : Hash(String, JSON::Any)) : String?
      parts = requirement.as_a? || return nil
      return nil if parts.size < 3
      key = parts[0].as_s? || return nil
      return nil unless params.has_key?(key)
      return nil unless python_equal?(params[key], parts[1])
      required_if_message(key, parts, params)
    end

    private def required_if_message(key : String, parts : Array(JSON::Any), params : Hash(String, JSON::Any)) : String?
      is_one_of = parts.size == 4 && truthy?(parts[3])
      required = parts[2].as_a?.try(&.map(&.as_s)) || [parts[2].as_s || ""]
      missing = required.reject { |check| params.has_key?(check) }
      return nil if missing.empty?
      return nil if is_one_of && missing.size < required.size
      requires = is_one_of ? "any" : "all"
      "#{key} is #{python_str(parts[1])} but #{requires} of the following are missing: #{missing.join(", ")}"
    end

    private def check_required_by(parent_option : JSON::Any?, params : Hash(String, JSON::Any), context : Array(String), errors : Array(String)) : Nil
      requirements = parent_option.try { |option| option["required_by"]? }.try(&.as_h?) || return
      requirements.each do |key, value|
        next unless params.has_key?(key)
        next if params[key].raw.nil?
        required = value.as_a?.try(&.map(&.as_s)) || [value.as_s || ""]
        missing = required.reject { |check| params.has_key?(check) && !params[check].raw.nil? }
        next if missing.empty?
        msg = "missing parameter(s) required by '#{key}': #{missing.join(", ")}"
        msg += " found in #{context.join(" -> ")}" unless context.empty?
        errors << msg
        return
      end
    end

    # --- type conversion (module_utils/common/validation.py) --------------

    # Returns {converted value, nil} or {original value, reason} where
    # reason is the TypeError text ansible's checker would have raised.
    private def convert(value : JSON::Any, wanted : String) : {JSON::Any, String?}
      case wanted
      when "str"             then {JSON::Any.new(to_native(value)), nil}
      when "path"            then {JSON::Any.new(to_native(value)), nil}
      when "raw"             then {value, nil}
      when "list"            then convert_list(value)
      when "dict"            then convert_dict(value)
      when "bool"            then convert_bool(value)
      when "int"             then convert_int(value)
      when "float"           then convert_float(value)
      when "jsonarg", "json" then convert_jsonarg(value)
      else
        # DEFAULT_TYPE_VALIDATORS.get(wanted) is None; calling it raises.
        {value, "'NoneType' object is not callable"}
      end
    end

    private def convert_list(value : JSON::Any) : {JSON::Any, String?}
      case raw = value.raw
      when Array
        {value, nil}
      when String
        {JSON::Any.new(raw.split(",").map { |item| JSON::Any.new(item) }), nil}
      when Int64, Float64
        {JSON::Any.new([JSON::Any.new(python_str(value))]), nil}
      when Bool
        # bool is an int subclass in Python, so check_type_list takes the
        # int branch and str()s it.
        {JSON::Any.new([JSON::Any.new(raw ? "True" : "False")]), nil}
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a list"}
      end
    end

    private def convert_dict(value : JSON::Any) : {JSON::Any, String?}
      case raw = value.raw
      when Hash
        {value, nil}
      when String
        convert_dict(raw)
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a dict"}
      end
    end

    private def convert_dict(text : String) : {JSON::Any, String?}
      if text.starts_with?("{")
        if parsed = (JSON.parse(text) rescue nil)
          return {parsed, nil} if parsed.as_h?
        end
        # literal_eval's dict case: Python reprs use single quotes.
        if repaired = (JSON.parse(text.gsub('\'', '"')) rescue nil)
          return {repaired, nil} if repaired.as_h?
        end
        return {JSON::Any.new(text), "unable to evaluate string as dictionary"}
      elsif text.includes?('=')
        fields = parse_key_value_fields(text)
        unless fields.all? { |field| field.includes?('=') }
          return {JSON::Any.new(text), %(unable to evaluate string in the "key=value" format as dictionary)}
        end
        hash = Hash(String, JSON::Any).new
        fields.each do |field|
          key, _, val = field.partition('=')
          hash[key] = JSON::Any.new(val)
        end
        {JSON::Any.new(hash), nil}
      else
        {JSON::Any.new(text), "dictionary requested, could not parse JSON or key=value"}
      end
    end

    # check_type_dict's field splitter: commas and spaces separate fields
    # outside quotes, backslash escapes the next character.
    private def parse_key_value_fields(text : String) : Array(String)
      fields = [] of String
      buffer = String::Builder.new
      quote = nil
      escaped = false
      text.strip.each_char do |char|
        if escaped
          buffer << char
          escaped = false
        elsif char == '\\'
          escaped = true
        elsif !quote && (char == '\'' || char == '"')
          quote = char
        elsif quote == char
          quote = nil
        elsif !quote && (char == ',' || char == ' ')
          field = buffer.to_s
          fields << field unless field.empty?
          buffer = String::Builder.new
        else
          buffer << char
        end
      end
      field = buffer.to_s
      fields << field unless field.empty?
      fields
    end

    private def convert_bool(value : JSON::Any) : {JSON::Any, String?}
      return {value, nil} if value.raw.is_a?(Bool)
      case raw = value.raw
      when String
        normalized = raw.downcase.strip
        return {JSON::Any.new(true), nil} if BOOLEANS_TRUE.includes?(normalized)
        return {JSON::Any.new(false), nil} if BOOLEANS_FALSE.includes?(normalized)
        {value, "The value '#{raw}' is not a valid boolean. Valid booleans include: #{BOOLEANS_REPR.join(", ")}"}
      when Int64, Float64
        return {JSON::Any.new(true), nil} if raw == 1
        return {JSON::Any.new(false), nil} if raw == 0
        {value, "The value '#{python_str(value)}' is not a valid boolean. Valid booleans include: #{BOOLEANS_REPR.join(", ")}"}
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a bool"}
      end
    end

    private def convert_int(value : JSON::Any) : {JSON::Any, String?}
      case raw = value.raw
      when Int64
        {value, nil}
      when Bool
        # isinstance(True, int) is true - the checker returns it unchanged.
        {value, nil}
      when Float64
        return {JSON::Any.new(raw.to_i64), nil} if raw.finite? && raw == raw.to_i64.to_f
        {value, %("#{python_repr(value)}" cannot be converted to an int)}
      when String
        if int = integral_string(raw)
          {JSON::Any.new(int), nil}
        else
          {value, %("#{python_repr(value)}" cannot be converted to an int)}
        end
      else
        {value, %("#{python_repr(value)}" cannot be converted to an int)}
      end
    end

    # Python's Decimal(value) then int(): accepts underscores between digits
    # ("1_000"), a decimal/exponent form whose value is integral ("3.0",
    # "1e3"), surrounding whitespace and a leading sign; NaN/inf have no int.
    private def integral_string(raw : String) : Int64?
      text = raw.strip
      if int = text.to_i64?
        return int
      end
      if (stripped = underscore_stripped_integer(text)) && (int = stripped.to_i64?)
        return int
      end
      return nil unless float = text.to_f64?
      return nil unless float.finite?
      float == float.to_i64.to_f ? float.to_i64 : nil
    end

    private def underscore_stripped_integer(text : String) : String?
      return nil unless text.includes?('_')
      signed = text.starts_with?('+') || text.starts_with?('-')
      digits = signed ? text[1..] : text
      return nil unless digits.matches?(/\A\d(?:_?\d)*\z/)
      "#{signed ? text[0] : ""}#{digits.delete('_')}"
    end

    private def convert_float(value : JSON::Any) : {JSON::Any, String?}
      case raw = value.raw
      when Float64
        {value, nil}
      when Int64
        {JSON::Any.new(raw.to_f), nil}
      when Bool
        {JSON::Any.new(raw ? 1.0 : 0.0), nil}
      when String
        if float = raw.strip.to_f64?
          {JSON::Any.new(float), nil}
        else
          {value, "#{tagged_class_name(value)} cannot be converted to a float"}
        end
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a float"}
      end
    end

    private def convert_jsonarg(value : JSON::Any) : {JSON::Any, String?}
      case value.raw
      when String
        {JSON::Any.new(value.as_s.strip), nil}
      when Array, Hash
        {JSON::Any.new(value.to_json), nil}
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a json string"}
      end
    end

    # --- Python value rendering -------------------------------------------

    # native_type_name(): the base Python type's __name__, matching what
    # ansible prints in "argument 'x' is of type ...".
    def native_type_name(value : JSON::Any) : String
      case value.raw
      when Nil              then "NoneType"
      when Bool             then "bool"
      when Int64            then "int"
      when Float64          then "float"
      when Array(JSON::Any) then "list"
      when Hash             then "dict"
      else                       "str"
      end
    end

    # type(value).__name__ - the class name without Python's repr wrapper
    # (check_type_str's "not '<class>'" slot).
    def python_class_name(value : JSON::Any) : String
      case value.raw
      when Nil              then "NoneType"
      when Bool             then "bool"
      when Int64            then "_AnsibleTaggedInt"
      when Float64          then "_AnsibleTaggedFloat"
      when Array(JSON::Any) then "_AnsibleTaggedList"
      when Hash             then "_AnsibleTaggedDict"
      else                       "_AnsibleTaggedStr"
      end
    end

    # str(type(value)) - the datatag subclasses the controller would carry.
    def tagged_class_name(value : JSON::Any) : String
      case value.raw
      when Nil              then "<class 'NoneType'>"
      when Bool             then "<class 'bool'>"
      when Int64            then "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedInt'>"
      when Float64          then "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedFloat'>"
      when Array(JSON::Any) then "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedList'>"
      when Hash             then "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedDict'>"
      else                       "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedStr'>"
      end
    end

    # Python's str(): strings unchanged, containers through repr(). This is
    # to_native()'s simplerepr (so "got: True"/"got: ['a']" in messages).
    def python_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when String  then raw
      else              python_repr(value)
      end
    end

    # Python's repr() for the shapes an argument-spec value can take.
    def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when Int64, Float64
        raw.to_s
      when String
        python_repr_string(raw)
      when Array
        "[" + value.as_a.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash
        "{" + value.as_h.map { |key, item| "#{python_repr(JSON::Any.new(key))}: #{python_repr(item)}" }.join(", ") + "}"
      else
        raw.to_s
      end
    end

    # CPython's repr() quoting for str: single quotes preferred, double when
    # the text holds a single quote and no double, backslash escapes.
    def python_repr_string(raw : String) : String
      quote = raw.includes?('\'') && !raw.includes?('"') ? "\"" : "'"
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'     then io << "\\\\"
          when '\n'     then io << "\\n"
          when '\r'     then io << "\\r"
          when '\t'     then io << "\\t"
          when quote[0] then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # to_native(): check_type_str's conversion result (None becomes "").
    private def to_native(value : JSON::Any) : String
      return "" if value.raw.nil?
      python_str(value)
    end

    # Python `==` for the value shapes choices hold: bools equal 0/1, ints
    # and floats compare numerically, containers structurally.
    def python_equal?(left : JSON::Any, right : JSON::Any) : Bool
      case lraw = left.raw
      when Nil     then right.raw.nil?
      when Bool    then bool_equal?(lraw, right)
      when Int64   then int_equal?(lraw, right)
      when Float64 then float_equal?(lraw, right)
      when String  then right.as_s? == lraw
      when Array   then array_equal?(lraw, right)
      when Hash    then hash_equal?(lraw, right)
      else              false
      end
    end

    private def bool_equal?(left : Bool, right : JSON::Any) : Bool
      case rraw = right.raw
      when Bool    then left == rraw
      when Int64   then (left ? 1 : 0) == rraw
      when Float64 then (left ? 1.0 : 0.0) == rraw
      else              false
      end
    end

    private def int_equal?(left : Int64, right : JSON::Any) : Bool
      case rraw = right.raw
      when Int64   then left == rraw
      when Float64 then left.to_f64 == rraw
      when Bool    then left == (rraw ? 1 : 0)
      else              false
      end
    end

    private def float_equal?(left : Float64, right : JSON::Any) : Bool
      case rraw = right.raw
      when Float64 then left == rraw
      when Int64   then left == rraw.to_f64
      when Bool    then left == (rraw ? 1.0 : 0.0)
      else              false
      end
    end

    private def array_equal?(left : Array(JSON::Any), right : JSON::Any) : Bool
      right_items = right.as_a?
      return false unless right_items && right_items.size == left.size
      left.each_with_index.all? { |item, index| python_equal?(item, right_items[index]) }
    end

    private def hash_equal?(left : Hash(String, JSON::Any), right : JSON::Any) : Bool
      right_hash = right.as_h?
      return false unless right_hash && right_hash.size == left.size
      left.all? { |key, item| (other = right_hash[key]?) && python_equal?(item, other) }
    end

    # Python truthiness for the spec flags ansible reads with `if`.
    private def truthy?(value : JSON::Any) : Bool
      case raw = value.raw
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
  end
end
