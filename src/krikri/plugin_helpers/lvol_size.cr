module Krikri
  module PluginHelpers
    # LvolSize - parses community.general.lvol's `size:` parameter into
    # the pieces the lvcreate/lvextend/lvreduce command lines need,
    # mirroring real lvol.py's own parsing loop (the section between
    # `if size:` and the `Bad size specification` fail_json).
    #
    # Kept as a pure, side-effect-free helper so the whole grammar can be
    # unit-tested without an LVM stack (the plugin itself shells out to
    # vgs/lvs, which need real volume groups to exercise).
    #
    # Grammar (lvcreate(8)/lvextend(8)/lvreduce(8) -L/-l):
    #   [+-]N[bBsSkKmMgGtTpPeE]   absolute size, default unit MiB
    #   [+-]N%VG|PVS|FREE|ORIGIN  extents as a percentage
    # The +/- operator only applies when resizing (an existing LV);
    # lvcreate itself never takes it.
    module LvolSize
      PERCENT_TARGETS     = ["VG", "PVS", "FREE", "ORIGIN"]
      UNIT_SUFFIXES       = "bskmgtpe"
      DEFAULT_SIZE_UNIT   = "m"
      DEFAULT_EXTENT_UNIT = "m"

      # A parsing rejection. `crash` marks the inputs where real lvol.py
      # raises an uncaught Python exception (int()/indexing before the
      # module can call fail_json), which reaches AnsibleModule's crash
      # handler instead of a normal fail_json message.
      record ParseError, msg : String, crash : Bool

      record Parsed,
        # "+", "-" or nil - the resize direction prefix
        operator : String?,
        # the N of N%WHOLE, nil for absolute sizes
        percent : Int32?,
        # "VG"/"PVS"/"FREE"/"ORIGIN", nil for absolute sizes
        whole : String?,
        # the remaining size text lvol.py keeps in its `size` variable
        value : String,
        # lvol.py's own `size` variable at the point it formats a message:
        # the +/- operator is already gone and, for absolute sizes, so is
        # the unit suffix, so its errors quote the remainder rather than
        # what the playbook typed
        stripped : String,
        # "L" (absolute/`--size`) or "l" (extents/`--extents`)
        opt : String,
        # unit letter appended to the -L/-l value: "" for extents, the
        # (possibly implicit) unit letter otherwise
        value_unit : String,
        # the --units flag value vgs/lvs are queried with: Ansible module's
        # `unit` variable - always "m" for extents, else value_unit
        units_flag : String,
        # Python float() of the absolute size, used for the resize
        # comparisons; nil for percentages
        numeric : Float64?

      # Python bool()/float() accept surrounding whitespace and digit-
      # separating underscores; Crystal's to_f? does neither consistently,
      # and real lvol.py reaches Python's ValueError wording for bad values.
      def self.python_float(text : String) : Float64?
        body = text.strip
        return nil if body.empty?
        sign = 1.0
        if body.starts_with?('+') || body.starts_with?('-')
          sign = -1.0 if body.starts_with?('-')
          body = body[1..]
        end
        case body.downcase
        when "inf", "infinity" then return sign * Float64::INFINITY
        when "nan"             then return Float64::NAN
        end
        return nil unless body.matches?(/\A(?:\d(?:_?\d)*(?:\.(?:\d(?:_?\d)*)?)?|\.\d(?:_?\d)*)(?:[eE][+-]?\d(?:_?\d)*)?\z/)
        sign * body.delete('_').to_f
      end

      # Python int() over the percentage prefix; nil means int() raised
      # ValueError. Huge magnitudes are clamped after the >100 check has
      # already decided the positive overflow case.
      def self.python_int(text : String) : Int32?
        body = text.strip
        return nil unless body.matches?(/\A[+-]?\d(?:_?\d)*\z/)
        clean = body.delete('_')
        if value = clean.to_i32?
          return value
        end
        clean.starts_with?('-') ? Int32::MIN : Int32::MAX
      end

      # Returns {Parsed, nil} on success or {nil, ParseError} - either the
      # exact error strings real lvol.py's fail_json calls produce, or the
      # uncaught Python exception text where it crashes before fail_json.
      def self.parse(size : String?) : {Parsed?, ParseError?}
        return {nil, nil} if size.nil? || size.empty?

        operator = nil
        rest = size
        if rest.starts_with?('+')
          operator = "+"
          rest = rest[1..]
        elsif rest.starts_with?('-')
          operator = "-"
          rest = rest[1..]
        end

        percent = nil
        whole = nil
        opt = "L"
        unit = DEFAULT_SIZE_UNIT
        numeric : Float64? = nil

        if rest.includes?('%')
          size_parts = rest.split('%', 2)
          percent_text = size_parts[0]
          percent_val = python_int(percent_text)
          unless percent_val
            return {nil, ParseError.new("invalid literal for int() with base 10: '#{percent_text}'", true)}
          end
          if percent_val > 100
            return {nil, ParseError.new("Size percentage cannot be larger than 100%", false)}
          end
          percent = percent_val

          whole = size_parts[1]
          if whole == "ORIGIN"
            # ORIGIN's snapshot requirement is checked by the plugin (it
            # needs the snapshot param), not by the parser.
          elsif !PERCENT_TARGETS.includes?(whole)
            return {nil, ParseError.new("Specify extents as a percentage of VG|PVS|FREE|ORIGIN", false)}
          end
          opt = "l"
          unit = ""
        else
          # lvol.py indexes size[-1] before its try block: an operator with
          # nothing after it raises IndexError instead of a fail_json.
          if rest.empty?
            return {nil, ParseError.new("string index out of range", true)}
          end
          if UNIT_SUFFIXES.includes?(rest[-1].downcase)
            unit = rest[-1].to_s
            rest = rest[0..-2]
          end

          # Ansible module: float(size) must succeed AND the first char must
          # be a digit (so ".5" is rejected even though Python's float()
          # would parse it; "1e3" IS accepted - first char is a digit and
          # float() handles the exponent).
          value = python_float(rest)
          if value.nil? || rest.empty? || !rest[0].ascii_number?
            return {nil, ParseError.new("Bad size specification of '#{rest}'", false)}
          end
          numeric = value
        end

        {Parsed.new(operator, percent, whole, rest, rest, opt, unit, opt == "l" ? DEFAULT_EXTENT_UNIT : unit, numeric), nil}
      end
    end
  end
end
