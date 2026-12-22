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
    end
  end
end
