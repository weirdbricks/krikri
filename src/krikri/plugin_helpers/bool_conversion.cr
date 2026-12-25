require "json"
require "../param_sentinels"
require "../py_dump"
require "../python_repr"
require "../py_set"

module Krikri
  module PluginHelpers
    # ansible-core's check_type_bool + boolean() + parameters.py failure
    # wrapper, owned ONCE.
    #
    # Every "argument 'x' is of type str and we were unable to convert to
    # bool: ..." krikri emits comes out of here: the controller-side
    # ArgspecValidator (data/argspecs.json's type pass), BasePlugin's
    # strict bool pass, AnsibleArgValidation's plugin-side helper, and the
    # plugins that hand-roll a type gate (docker_image_build, xml, seport).
    # Before this existed each of those carried its own copy of the
    # BOOLEANS list and its own spelling of the wrapper, so a fix to one
    # could not reach the others and the wrappers drifted between
    # ansible-core eras.
    module BoolConversion
      # convert_bool.py's BOOLEANS_TRUE / BOOLEANS_FALSE string members
      # (boolean() lowercases and strips first; the int/bool members ride
      # along as these string spellings on krikri's strings-only param
      # wire).
      TRUE_STRINGS  = %w[y yes on 1 true t]
      FALSE_STRINGS = %w[n no off 0 false f]

      # convert_bool.py's BOOLEANS as Ansible's error message reprs them.
      # It is a frozenset, so equal members collapse before printing: 1,
      # 1.0 and True are one element (repr'd 1) and 0, 0.0 and False
      # another (repr'd 0), leaving 14 entries. Ansible iterates the set,
      # so its order differs between module processes (PYTHONHASHSEED);
      # this fixed order is one of the orders real emits and only the
      # membership is stable.
      BOOLEANS_REPR = %w['off' 1 'true' 'y' 0 'false' 'on' 'no' '1' 'yes' '0' 'n' 'f' 't']

      # The same enumeration in CPython's frozenset order under the zeroed
      # string-hash secret PYTHONHASHSEED=0 pins (the seed the benchmark
      # harness and divergence cases export); any other seed randomizes the
      # order per process, where BOOLEANS_REPR stays the fixed fallback.
      SEED0_BOOLEANS_REPR = ["0", "'y'", "'true'", "1", "'f'", "'n'", "'off'", "'t'", "'0'", "'no'", "'false'", "'1'", "'on'", "'yes'"]

      def self.booleans_repr : Array(String)
        Krikri::PyHash.fixed_seed? ? SEED0_BOOLEANS_REPR : BOOLEANS_REPR
      end

      def self.convertible?(text : String) : Bool
        normalized = text.downcase.strip
        TRUE_STRINGS.includes?(normalized) || FALSE_STRINGS.includes?(normalized)
      end

      # check_type_bool's TypeError detail for a value Ansible saw as a
      # string: boolean() rejected the text.
      def self.detail(value : String) : String
        "The value '#{value}' is not a valid boolean. Valid booleans include: #{booleans_repr.join(", ")}"
      end

      # parameters.py's wrapper, whose type slot is native_type_name(value)
      # - the Python class's bare __name__ in ansible-core 2.21.6, not the
      # "<class 'str'>" class repr an earlier core printed. Callers that
      # still target the older core pass its class repr themselves.
      def self.error(param : String, type_name : String, detail : String) : String
        "argument '#{param}' is of type #{type_name} and we were unable to convert to bool: #{detail}"
      end

      # The sub-spec variant: _validate_sub_spec collects a nested
      # option's conversion error and splices the parent name in right
      # after the type - "argument 'push' is of type str found in
      # 'outputs'. and we were unable to convert to bool: ..."
      # (live-verified against ansible-core 2.21.6 through
      # docker_image_build's outputs.push).
      def self.sub_error(param : String, name : String, value : String) : String
        error(name, "str found in '#{param}'.", detail(value))
      end

      # ---- native-value strict conversion (issue #3443) ------------------
      # convert_bool.boolean(strict=True) over a value's NATIVE type, shared
      # by the two controller-side callers that used to each carry a copy:
      # SetFactActionPlugin (`cacheable:`) and TaskExecutor's gather_facts
      # `parallel:` pre-check. Both live in the krikri-playbook binary, but
      # this helper also compiles into plugin binaries via BasePlugin, so it
      # must stay leaf-level (param_sentinels/py_dump/python_repr only) and
      # never reach for ResultDisplay or ArgspecValidator.
      #
      # Valid exactly when strict_value can convert it: Bool always;
      # Int64/Float64 only 1/0 resp. 1.0/0.0 (Ansible's BOOLEANS set holds
      # them as numbers; strict_value would map any other number to false
      # via `raw == 1`, so reject those by type here); String only via the
      # TRUE_STRINGS/FALSE_STRINGS sets above (downcase+strip first - a
      # quoted "1.0" STRING is NOT valid, but a native-demoted literal is
      # indistinguishable on some wires and arrives as a Float64 instead).
      # Returns the strict_value_error text, or nil when convertible.
      def self.strict_value_error(native : JSON::Any) : String?
        case raw = native.raw
        when Bool
          nil
        when Int64
          (raw == 1 || raw == 0) ? nil : strict_detail(native)
        when Float64
          (raw == 1.0 || raw == 0.0) ? nil : strict_detail(native)
        when String
          strict_string_value(raw).nil? ? strict_detail(native) : nil
        else
          strict_detail(native)
        end
      end

      # boolean(strict=True)'s VALUE for a value strict_value_error
      # accepted - nil when the value is not in Ansible's BOOLEANS sets
      # after all. Note Int64/Float64 other than 1 map to false here (the
      # `raw == 1` test), which is why strict_value_error rejects them
      # by type instead of trusting this.
      def self.strict_value(native : JSON::Any) : Bool?
        case raw = native.raw
        when Bool    then raw
        when Int64   then raw == 1
        when Float64 then raw == 1.0
        when String  then strict_string_value(raw)
        end
      end

      def self.strict_string_value(raw : String) : Bool?
        normalized = raw.downcase.strip
        return true if TRUE_STRINGS.includes?(normalized)
        return false if FALSE_STRINGS.includes?(normalized)
        nil
      end

      # The "The value '<x>' is not a valid boolean..." detail for a NATIVE
      # value: '<x>' is Ansible's to_text(value) - Python str() at the top
      # level (a float via PyDump.py_float_str, so 1e-05 not Crystal's
      # 1.0e-5; a bigint-marked string as bare digits), and str() of a
      # container is its repr(), so members recurse through strict_repr
      # (issue #3443, live-verified vs ansible-core 2.21.6: a list
      # [1e-05, "a'b", 1.0] renders "['1e-05', \"a'b\", 1.0]" and a nested
      # [[1e-05], {k: 1e-05}] renders recursively - the former copies
      # rendered nested members via JSON#to_s and quoted every string
      # with plain single quotes, so both drifted).
      def self.strict_detail(native : JSON::Any) : String
        "The value '#{strict_text(native)}' is not a valid boolean. " \
        "Valid booleans include: #{booleans_repr.join(", ")}"
      end

      # Python str() of a native value (scalars as themselves, containers
      # as their repr()).
      def self.strict_text(native : JSON::Any) : String
        case raw = native.raw
        when Nil     then "None"
        when Bool    then raw ? "True" : "False"
        when Int64   then raw.to_s
        when Float64 then PyDump.py_float_str(raw)
        when String  then Krikri.bigint_digits(raw) || raw
        when Array   then strict_repr(native)
        when Hash    then strict_repr(native)
        else              native.as_s
        end
      end

      # Python repr() of any native value, recursing into containers.
      # Deliberately NOT ResultDisplay.python_repr: BoolConversion compiles
      # into plugin binaries that never link ResultDisplay, and real's
      # repr() has no PluginInfo-marker shape. The float/bigint/string
      # spellings match ResultDisplay's (PyDump.py_float_str,
      # bigint_digits, PythonRepr.string); dict keys keep plain-string
      # quoting here - a key_marker-encoded key cannot arise inside a
      # cacheable/parallel value real hands boolean().
      def self.strict_repr(value : JSON::Any) : String
        case raw = value.raw
        when Nil     then "None"
        when Bool    then raw ? "True" : "False"
        when Int64   then raw.to_s
        when Float64 then PyDump.py_float_str(raw)
        when String  then Krikri.bigint_digits(raw) || PythonRepr.string(raw)
        when Array   then "[" + value.as_a.map { |item| strict_repr(item) }.join(", ") + "]"
        when Hash    then "{" + value.as_h.map { |key, item| "#{Krikri.bigint_digits(key) || PythonRepr.string(key)}: #{strict_repr(item)}" }.join(", ") + "}"
        else              value.to_s
        end
      end
    end
  end
end
