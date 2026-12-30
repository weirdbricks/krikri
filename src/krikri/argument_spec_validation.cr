require "json"
require "big"
require "./python_literal"
require "./py_dump"
require "./param_sentinels"
require "./py_set"
require "./variable_substitutor/filter_core"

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

    class ActionFailure < Exception
    end

    SIZE_RANGE_BITS = {
      'Y' => 80, 'Z' => 70, 'E' => 60, 'P' => 50,
      'T' => 40, 'G' => 30, 'M' => 20, 'K' => 10, 'B' => 0,
    }

    VALID_UNITS = {
      'B' => {"byte", "B", "bit", "b"},
      'K' => {"kilobyte", "KB", "kilobit", "Kb"},
      'M' => {"megabyte", "MB", "megabit", "Mb"},
      'G' => {"gigabyte", "GB", "gigabit", "Gb"},
      'T' => {"terabyte", "TB", "terabit", "Tb"},
      'P' => {"petabyte", "PB", "petabit", "Pb"},
      'E' => {"exabyte", "EB", "exabit", "Eb"},
      'Z' => {"zetabyte", "ZB", "zetabit", "Zb"},
      'Y' => {"yottabyte", "YB", "yottabit", "Yb"},
    }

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
    record UnsupportedEntry, name : String, path : String | Array(String), supported : Array(String), aliases : Array(String)

    # Every message ArgumentSpecValidator.validate would leave in
    # `error_messages`, in order. Neither input is mutated.
    def validate(argument_spec : Hash(String, JSON::Any), parameters : Hash(String, JSON::Any)) : Array(String)
      argument_spec.keys.sort!.each do |key|
        option = argument_spec[key]
        unless option.as_h?
          raise ActionFailure.new("'#{python_class_name(option)}' object has no attribute 'get'")
        end
      end
      errors = [] of String
      unsupported = [] of UnsupportedEntry
      # ValidationResult deep-copies the parameters and mutates that copy
      # (alias materialization, type coercion, defaults), so later checks
      # see converted values while the caller's hash stays untouched.
      params = deep_copy_hash(parameters)
      process_spec(argument_spec, params, errors, unsupported, [] of String, nil, "")
      unless unsupported.empty?
        entry = last_unsupported_entry(unsupported)
        supported = entry.supported.join(", ")
        supported += " (#{entry.aliases.join(", ")})" unless entry.aliases.empty?
        flattened = unsupported.map(&.name).sort!
        errors << "#{flattened.join(", ")}. Supported parameters include: #{supported}."
      end
      errors
    end

    # CPython's set iteration order for the unsupported-parameters set
    # (the final message reads result._supported_parameters with the loop
    # variable left at the set's last iterated element). Only reproducible
    # when PYTHONHASHSEED pins the string hash secret.
    private def last_unsupported_entry(entries : Array(UnsupportedEntry)) : UnsupportedEntry
      return entries.last unless PyHash.fixed_seed?
      table = UnsupportedSet.new
      entries.each do |entry|
        hash = case path = entry.path
               when String
                 PythonSetOrder.string_hash(path)
               when Array(String)
                 tuple_string_hash(path)
               else
                 0_u64
               end
        table.add(entry, hash)
      end
      table.last
    end

    private def tuple_string_hash(items : Array(String)) : UInt64
      acc = 2870177450012600261_u64
      items.each do |item|
        lane = PythonSetOrder.string_hash(item)
        acc &+= lane &* 14029467366897019727_u64
        acc = ((acc << 31) | (acc >> 33))
        acc &*= 11400714785074694791_u64
      end
      acc &+= (items.size.to_u64 ^ (2870177450012600261_u64 ^ 3527539_u64))
      acc == UInt64::MAX ? 1546275796_u64 : acc
    end

    private class UnsupportedSet
      MINSIZE       = 8
      LINEAR_PROBES = 9
      PERTURB_SHIFT = 5

      @slots : Array({UnsupportedEntry, UInt64}?)
      @fill = 0

      def initialize
        @slots = Array({UnsupportedEntry, UInt64}?).new(MINSIZE, nil)
      end

      def add(entry : UnsupportedEntry, hash : UInt64) : Nil
        return if @slots.any? { |slot| slot && slot[0].path == entry.path }
        insert(entry, hash)
        return if @fill * 5 < (@slots.size - 1) * 3
        resize(@fill > 50_000 ? @fill * 2 : @fill * 4)
      end

      def last : UnsupportedEntry
        found = @slots.compact
        found.last[0]
      end

      private def insert(entry : UnsupportedEntry, hash : UInt64) : Nil
        mask = (@slots.size - 1).to_u64
        index = hash & mask
        perturb = hash
        loop do
          window_end = index + LINEAR_PROBES <= mask ? index + LINEAR_PROBES : index
          (index..window_end).each do |slot|
            if @slots[slot.to_i].nil?
              @slots[slot.to_i] = {entry, hash}
              @fill += 1
              return
            end
          end
          perturb >>= PERTURB_SHIFT
          index = (index &* 5 &+ 1 &+ perturb) & mask
        end
      end

      private def resize(minused : Int32) : Nil
        size = MINSIZE
        while size <= minused
          size <<= 1
        end
        old = @slots.compact
        @slots = Array({UnsupportedEntry, UInt64}?).new(size, nil)
        @fill = 0
        old.each { |(entry, hash)| insert(entry, hash) }
      end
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
      spec.each_value do |option|
        unless option.as_h?
          raise ActionFailure.new("'#{python_class_name(option)}' object has no attribute 'get'")
        end
      end
      aliases, alias_error = handle_aliases(spec, params)
      errors << alias_error if alias_error
      legal_inputs = aliases.keys + spec.keys
      scan_no_log_walk(spec, params, errors)
      collect_unsupported(spec, params, legal_inputs, aliases, context, unsupported, alias_error, errors)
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
    private def handle_aliases(spec : Hash(String, JSON::Any), params : Hash(String, JSON::Any)) : {Hash(String, String), String?}
      result = Hash(String, String).new
      spec.each do |key, option|
        default = option["default"]?
        required_value = option["required"]?
        required = required_value ? truthy?(required_value) : false
        if default && !default.raw.nil? && required
          # ansible aborts the whole alias pass here; the map it would have
          # returned is discarded, so every alias spelling then counts as
          # unsupported.
          return {Hash(String, String).new, "internal error: required and default are mutually exclusive for #{key}"}
        end
        aliases = option["aliases"]?
        next if aliases.nil? || aliases.raw.nil?
        case raw = aliases.raw
        when Array
          raw.each do |alias_value|
            alias_name = alias_value.as_s?
            next unless alias_name
            result[alias_name] = key
            params[key] = params[alias_name] if params.has_key?(alias_name)
          end
        when Hash
          raw.each_key do |alias_name|
            result[alias_name] = key
            params[key] = params[alias_name] if params.has_key?(alias_name)
          end
        else
          return {Hash(String, String).new, "internal error: aliases must be a list or tuple"}
        end
      end
      {result, nil}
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
        scan_no_log_elements(arg_name, sub_spec, sub_parameters, wanted_type, errors)
      end
    end

    private def scan_no_log_elements(arg_name : String,
                                     sub_spec : Hash(String, JSON::Any),
                                     sub_parameters : JSON::Any,
                                     wanted_type : String?,
                                     errors : Array(String)) : Nil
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
          wanted_label = wanted_type || "dict"
          errors << "Value '#{python_str(sub_param)}' in the sub parameter field '#{arg_name}' must be a #{wanted_label}, not '#{python_class_name(sub_param)}'"
          return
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
                                    unsupported : Array(UnsupportedEntry),
                                    alias_error : String?,
                                    errors : Array(String)) : Nil
      params.each_key do |key|
        next if legal_inputs.includes?(key)
        if alias_error
          errors << alias_error
          return
        end
        supported = legal_inputs.reject { |option| aliases.has_key?(option) }.sort!
        aliases_sorted = aliases.keys.sort!
        path : String | Array(String) = context.empty? ? key : (context + [key])
        unsupported << UnsupportedEntry.new((context + [key]).join("."), path, supported, aliases_sorted)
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
      missing = spec.select do |name, option|
        required_value = option["required"]?
        (required_value ? truthy?(required_value) : false) && !params.has_key?(name)
      end.keys
      return if missing.empty?
      msg = "missing required arguments: #{missing.sort.join(", ")}"
      msg += " found in #{context.join(" -> ")}" unless context.empty?
      errors << msg
    end

    private def spec_type_value(option : JSON::Any) : JSON::Any
      type_value = option["type"]?
      return JSON::Any.new("str") if type_value.nil? || type_value.raw.nil?
      type_value
    end

    private def wanted_type_name(wanted : JSON::Any) : String
      wanted.as_s? || python_str(wanted)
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
        next if skip_null_value?(option, value)

        wanted = spec_type_value(option)
        wanted_name = wanted_type_name(wanted)
        converted, reason = convert(value, wanted)
        if reason
          location = context.empty? ? "" : " found in '#{context.join(" -> ")}'."
          errors << "argument '#{param}' is of type #{native_type_name(value)}" \
                    "#{location} and we were unable to convert to #{wanted_name}: #{reason}"
          next
        end
        params[param] = converted

        if (elements_value = option["elements"]?) && truthy?(elements_value)
          if updated = validate_option_elements(param, elements_value, value, converted, wanted_name, context, errors)
            params[param] = updated
          end
        end
      end
    end

    # `value is None and not required and default is None` - ansible never
    # converts a null that is not standing in for a required or defaulted
    # value.
    private def skip_null_value?(option : JSON::Any, value : JSON::Any) : Bool
      required_value = option["required"]?
      required_truthy = required_value ? truthy?(required_value) : false
      value.raw.nil? && !required_truthy &&
        (option["default"]?.try { |default_value| !default_value.raw.nil? } != true)
    end

    private def validate_option_elements(param : String,
                                         elements_value : JSON::Any,
                                         value : JSON::Any,
                                         converted : JSON::Any,
                                         wanted_name : String,
                                         context : Array(String),
                                         errors : Array(String)) : JSON::Any?
      unless converted.as_a?
        msg = "Invalid type #{wanted_name} for option '#{python_str(converted)}'"
        msg += " found in '#{context.join(" -> ")}'." unless context.empty?
        msg += ", elements value check is supported only with 'list' type"
        errors << msg
      end
      converted_iterable = converted.raw.is_a?(Array) ||
                           converted.raw.is_a?(Hash) ||
                           (converted.raw.is_a?(String) && Krikri.bigint_digits(converted).nil?)
      unless converted_iterable
        location = context.empty? ? "" : " found in '#{context.join(" -> ")}'."
        reason = "'#{runtime_class_name(value, converted)}' object is not iterable"
        errors << "argument '#{param}' is of type #{native_type_name(value)}" \
                  "#{location} and we were unable to convert to #{wanted_name}: #{reason}"
        return nil
      end
      if elements_value.raw.is_a?(Array) || elements_value.raw.is_a?(Hash)
        location = context.empty? ? "" : " found in '#{context.join(" -> ")}'."
        reason = "unhashable type: '#{python_class_name(elements_value)}'"
        errors << "argument '#{param}' is of type #{native_type_name(value)}" \
                  "#{location} and we were unable to convert to #{wanted_name}: #{reason}"
        return nil
      end
      JSON::Any.new(validate_elements(elements_value, param, converted, context, errors))
    end

    private def runtime_class_name(original : JSON::Any, converted : JSON::Any) : String
      if Krikri.bigint_digits(converted)
        return Krikri.bigint_digits(original) ? "_AnsibleTaggedInt" : "int"
      end
      case converted.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then tagged_or_plain(original, converted, "_AnsibleTaggedInt", "int")
      when Float64 then tagged_or_plain(original, converted, "_AnsibleTaggedFloat", "float")
      when Array   then tagged_or_plain(original, converted, "_AnsibleTaggedList", "list")
      when Hash    then tagged_or_plain(original, converted, "_AnsibleTaggedDict", "dict")
      when String  then tagged_or_plain(original, converted, "_AnsibleTaggedStr", "str")
      else              "str"
      end
    end

    private def tagged_or_plain(original : JSON::Any, converted : JSON::Any, tagged : String, plain : String) : String
      original.raw.class == converted.raw.class ? tagged : plain
    end

    # _validate_elements: each element through the declared element type
    # checker, failures reported with the option name and context.
    private def validate_elements(elements_wanted : JSON::Any,
                                  param : String,
                                  values : JSON::Any,
                                  context : Array(String),
                                  errors : Array(String)) : Array(JSON::Any)
      wanted_name = wanted_type_name(elements_wanted)
      validated = [] of JSON::Any
      iterable = case raw = values.raw
                 when Array  then raw
                 when String then raw.chars.map { |char| JSON::Any.new(char.to_s) }
                 when Hash   then raw.keys.map { |key| JSON::Any.new(key) }
                 else             return validated
                 end
      iterable.each do |value|
        converted, reason = convert(value, elements_wanted)
        if reason
          location = context.empty? ? "" : " found in '#{context.join(" -> ")}'"
          errors << "Elements value for option '#{param}'#{location} is of type #{native_type_name(value)}" \
                    " and we were unable to convert to #{wanted_name}: #{reason}"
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
    private def convert(value : JSON::Any, wanted : JSON::Any) : {JSON::Any, String?}
      raw = wanted.raw
      unless raw.is_a?(String)
        if raw.is_a?(Array) || raw.is_a?(Hash)
          raise ActionFailure.new("unhashable type: '#{python_class_name(wanted)}'")
        end
        return {value, "'NoneType' object is not callable"}
      end
      convert_typed(value, raw)
    end

    private def convert_typed(value : JSON::Any, type_name : String) : {JSON::Any, String?}
      case type_name
      when "str"  then {JSON::Any.new(to_native(value)), nil}
      when "path" then convert_path(value)
      when "raw"  then {value, nil}
      when "list" then convert_list(value)
      when "dict" then convert_dict(value)
      when "bool" then convert_bool(value)
      else             convert_extended_type(value, type_name)
      end
    end

    private def convert_extended_type(value : JSON::Any, type_name : String) : {JSON::Any, String?}
      case type_name
      when "int"             then convert_int(value)
      when "float"           then convert_float(value)
      when "bytes"           then convert_human_bytes(value, false)
      when "bits"            then convert_human_bytes(value, true)
      when "jsonarg", "json" then convert_jsonarg(value)
      else
        # DEFAULT_TYPE_VALIDATORS.get(wanted) is None; calling it raises.
        {value, "'NoneType' object is not callable"}
      end
    end

    private def convert_path(value : JSON::Any) : {JSON::Any, String?}
      expanded = VariableSubstitutor::FilterCore.expanduser(
        VariableSubstitutor::FilterCore.expandvars(to_native(value)))
      {JSON::Any.new(expanded), nil}
    end

    private def convert_human_bytes(value : JSON::Any, isbits : Bool) : {JSON::Any, String?}
      text = python_str(value)
      if match = /\A([0-9]*\.?[0-9]+)(?:\s*([A-Za-z]+))?\s*\z/.match(text)
        if num = match[1].to_f64?
          unit = match[2]?
          return {json_from_float_round(num), nil} if unit.nil?
          if result = convert_human_unit(num, unit, isbits)
            return {result, nil}
          end
        end
      end
      label = isbits ? "Bit" : "Byte"
      {value, "#{tagged_class_name(value)} cannot be converted to a #{label} value"}
    end

    private def convert_human_unit(num : Float64, unit : String, isbits : Bool) : JSON::Any?
      range_key = unit[0].upcase
      limit_bits = SIZE_RANGE_BITS[range_key]?
      return nil unless limit_bits
      return nil unless human_unit_valid?(unit, range_key, isbits)
      scaled = Math.ldexp(num, limit_bits)
      return nil if scaled.infinite? || scaled.nan?
      json_from_float_round(scaled)
    end

    private def human_unit_valid?(unit : String, range_key : Char, isbits : Bool) : Bool
      return true unless unit.size > 1
      units = VALID_UNITS[range_key]?
      return false unless units
      expected = isbits ? units[2] : units[1]
      full_name = isbits ? units[3] : units[0]
      unit == expected || unit.downcase == full_name
    end

    private def json_from_float_round(value : Float64) : JSON::Any
      rounded = value.round
      return JSON::Any.new(0_i64) unless rounded.finite?
      json_from_bigint(BigInt.new(rounded))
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
        # literal_eval's dict case: Python reprs use single quotes,
        # True/False/None keywords and trailing commas.
        if repaired = PythonLiteral.dict_json(text)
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
      if digits = Krikri.bigint_digits(value)
        return {JSON::Any.new(true), nil} if digits == "1"
        return {JSON::Any.new(false), nil} if digits == "0"
        return {value, "The value '#{digits}' is not a valid boolean. Valid booleans include: #{BOOLEANS_REPR.join(", ")}"}
      end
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
      return {value, nil} if Krikri.bigint_digits(value)
      case raw = value.raw
      when Int64
        {value, nil}
      when Bool
        # isinstance(True, int) is true - the checker returns it unchanged.
        {value, nil}
      when Float64
        raise ActionFailure.new("cannot convert Infinity to integer") if raw.infinite?
        if raw.finite? && raw == raw.trunc
          return {json_from_bigint(BigInt.new(raw)), nil}
        end
        {value, %("#{python_repr(value)}" cannot be converted to an int)}
      when String
        if digits = integral_digits(raw)
          {json_from_bigint(BigInt.new(digits)), nil}
        else
          {value, %("#{python_repr(value)}" cannot be converted to an int)}
        end
      else
        {value, %("#{python_repr(value)}" cannot be converted to an int)}
      end
    end

    # Python's Decimal(value) then int(): accepts underscores,
    # a decimal/exponent form whose value is integral ("3.0", "1e3"),
    # surrounding whitespace and a leading sign; NaN has no int, while
    # Infinity escapes check_type_int as an uncaught OverflowError.
    private def integral_digits(raw : String) : String?
      text = Krikri.python_decimal_text(raw)
      return nil if text.empty?
      s = text.downcase
      if s.in?("inf", "+inf", "-inf", "infinity", "+infinity", "-infinity")
        raise ActionFailure.new("cannot convert Infinity to integer")
      end
      return nil if s.in?("nan", "+nan", "-nan", "snan", "+snan", "-snan")
      begin
        bd = BigDecimal.new(text)
        big = bd.to_big_i
        return nil unless bd == BigDecimal.new(big)
        big.to_s
      rescue ArgumentError | InvalidBigDecimalException
        nil
      end
    end

    private def json_from_bigint(big : BigInt) : JSON::Any
      if big >= Int64::MIN && big <= Int64::MAX
        JSON::Any.new(big.to_i64)
      else
        JSON::Any.new(Krikri.bigint_sentinel(big.to_s))
      end
    end

    private def convert_float(value : JSON::Any) : {JSON::Any, String?}
      if digits = Krikri.bigint_digits(value)
        if float = digits.to_f64?
          return {JSON::Any.new(float), nil}
        end
      end
      case raw = value.raw
      when Float64
        {value, nil}
      when Int64
        {JSON::Any.new(raw.to_f), nil}
      when Bool
        {JSON::Any.new(raw ? 1.0 : 0.0), nil}
      when String
        if float = python_float_value(raw)
          {JSON::Any.new(float), nil}
        else
          {value, "#{tagged_class_name(value)} cannot be converted to a float"}
        end
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a float"}
      end
    end

    # Python float(str)'s grammar: surrounding whitespace, optional sign,
    # digits/decimal/exponent with single underscores only between digits,
    # or inf/infinity/nan. Crystal's to_f64 refuses the underscores.
    private def python_float_value(raw : String) : Float64?
      s = raw.strip
      return nil if s.empty?
      unless s.matches?(/\A[+-]?(?:(?:(?:[0-9](?:_?[0-9])*)(?:\.(?:[0-9](?:_?[0-9])*)?)?|\.(?:[0-9](?:_?[0-9])*))(?:[eE][+-]?[0-9](?:_?[0-9])*)?|inf(?:inity)?|nan)\z/i)
        return nil
      end
      s.delete('_').to_f64?
    rescue ArgumentError
      nil
    end

    private def convert_jsonarg(value : JSON::Any) : {JSON::Any, String?}
      case value.raw
      when String
        {JSON::Any.new(value.as_s.strip), nil}
      when Array, Hash
        {JSON::Any.new(PyDump.json(value)), nil}
      else
        {value, "#{tagged_class_name(value)} cannot be converted to a json string"}
      end
    end

    # --- Python value rendering -------------------------------------------

    # native_type_name(): the base Python type's __name__, matching what
    # ansible prints in "argument 'x' is of type ...".
    def native_type_name(value : JSON::Any) : String
      return "int" if Krikri.bigint_digits(value)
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
      return "_AnsibleTaggedInt" if Krikri.bigint_digits(value)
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
      return "<class '#{PRIVATE_TYPE_PREFIX}_AnsibleTaggedInt'>" if Krikri.bigint_digits(value)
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
      if digits = Krikri.bigint_digits(value)
        return digits
      end
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then PyDump.py_float_str(raw)
      when String  then raw
      else              python_repr(value)
      end
    end

    # Python's repr() for the shapes an argument-spec value can take.
    def python_repr(value : JSON::Any) : String
      if digits = Krikri.bigint_digits(value)
        return digits
      end
      case raw = value.raw
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when Int64
        raw.to_s
      when Float64
        PyDump.py_float_str(raw)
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
      if digits = Krikri.bigint_digits(left)
        return bigint_equal?(digits, right)
      end
      if digits = Krikri.bigint_digits(right)
        return bigint_equal?(digits, left)
      end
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

    private def bigint_equal?(digits : String, right : JSON::Any) : Bool
      if other = Krikri.bigint_digits(right)
        return Krikri.bigint_cmp(digits, other) == 0
      end
      case rraw = right.raw
      when Int64
        digits == rraw.to_s
      when Float64
        return false unless rraw.finite? && rraw == rraw.trunc
        Krikri.bigint_cmp(digits, BigInt.new(rraw).to_s) == 0
      when Bool
        digits == (rraw ? "1" : "0")
      else
        false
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
