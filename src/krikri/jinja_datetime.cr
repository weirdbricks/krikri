require "json"
require "krikri-jinja/krikri_jinja"
require "./plugin_failure"
require "./python_keyword_suggestion"
require "./param_sentinels"
require "./krikri_jinja_filters"

module Krikri
  # Python's naive `datetime.datetime` and `datetime.timedelta` as
  # krikri-jinja host objects, for `to_datetime`/`now()` and the arithmetic
  # Ansible templates do on them. Output formats follow CPython, pinned
  # against ansible-core 2.19 (str, repr, ISO JSON serialization, timedelta
  # normalization with negative days).
  module JinjaDateTime
    alias AnyValue = KrikriJinja::AnyValue

    MICROS_PER_SECOND = 1_000_000_i64
    MICROS_PER_DAY    = 86_400_i64 * MICROS_PER_SECOND

    SHORT_MONTHS = %w[jan feb mar apr may jun jul aug sep oct nov dec]
    LONG_MONTHS  = %w[january february march april may june july august september october november december]
    SHORT_DAYS   = %w[mon tue wed thu fri sat sun]
    LONG_DAYS    = %w[monday tuesday wednesday thursday friday saturday sunday]

    # A date: the UTC-midnight Time named by a YAML bare date (issue #3626).
    # Python's datetime.date has no time-of-day or zone; wrapping the
    # midnight Time lets the existing weekday/strftime helpers apply while
    # str/isoformat/repr/JSON all stay date-only.
    class Date < KrikriJinja::HostObject
      getter time : Time

      def initialize(@time : Time)
      end

      def to_s(io : IO) : Nil
        io << @time.to_s("%Y-%m-%d")
      end

      def to_text : String
        String.build { |io| to_s(io) }
      end

      def isoformat : String
        to_text
      end

      def repr : String
        "datetime.date(#{@time.year}, #{@time.month}, #{@time.day})"
      end

      # datetime.date JSON-serializes through its ISO "YYYY-MM-DD" text
      # (same as its str()).
      def to_json_any : JSON::Any
        JSON::Any.new(to_text)
      end

      def python_type_name : String
        "datetime.date"
      end

      def get_attr(name : String) : AnyValue?
        case name
        when "year"       then AnyValue.new(@time.year.to_i64)
        when "month"      then AnyValue.new(@time.month.to_i64)
        when "day"        then AnyValue.new(@time.day.to_i64)
        when "weekday"    then method(name) { |_args| AnyValue.new((@time.day_of_week.value - 1).to_i64) }
        when "isoweekday" then method(name) { |_args| AnyValue.new(@time.day_of_week.value.to_i64) }
        when "isoformat"  then method(name) { |_args| AnyValue.new(isoformat) }
        when "strftime"
          method(name) do |args|
            AnyValue.new(JinjaDateTime.strftime(@time, JinjaDateTime.text(args[0]? || AnyValue.new("")), nil))
          end
        end
      end

      def binary_op(op : String, other : AnyValue, reflected : Bool) : AnyValue?
        case {op, other.raw}
        when {"-", Date}
          return nil if reflected
          other_date = other.raw.as(Date)
          AnyValue.new(TimeDelta.new(JinjaDateTime.micros_between(other_date.time, @time)))
        when {"+", TimeDelta}
          # CPython's date.__add__ uses only the timedelta's normalized days
          # field (hours/microseconds are ignored for date arithmetic).
          AnyValue.new(Date.new(@time + Time::Span.new(days: other.raw.as(TimeDelta).days)))
        when {"-", TimeDelta}
          return nil if reflected
          AnyValue.new(Date.new(@time - Time::Span.new(days: other.raw.as(TimeDelta).days)))
        end
      end

      def compare(other : AnyValue) : Int32?
        other.raw.as?(Date).try { |date| date_cmp(date) }
      end

      private def date_cmp(other : Date) : Int32
        cmp = @time.year <=> other.time.year
        return cmp if cmp != 0
        cmp = @time.month <=> other.time.month
        return cmp if cmp != 0
        @time.day <=> other.time.day
      end

      private def method(name : String, &block : Array(AnyValue) -> AnyValue) : AnyValue
        AnyValue.new(KrikriJinja::SimpleCallable.new(name) { |args, _kwargs, _ctx| block.call(args) })
      end
    end

    # A datetime: wall-clock fields with an optional fixed UTC offset.
    # Naive datetimes have `offset_seconds == nil` and hold their wall
    # clock in UTC; aware ones (parsed `%z`) carry their location's offset.
    class DateTime < KrikriJinja::HostObject
      getter time : Time
      getter offset_seconds : Int32?

      def initialize(@time : Time, @offset_seconds : Int32? = nil)
      end

      def aware? : Bool
        !@offset_seconds.nil?
      end

      def python_type_name : String
        "datetime.datetime"
      end

      def to_s(io : IO) : Nil
        io << @time.to_s("%Y-%m-%d %H:%M:%S")
        io << '.' << microsecond.to_s.rjust(6, '0') if microsecond != 0
        if suffix = offset_suffix
          io << suffix
        end
      end

      def to_text : String
        String.build { |io| to_s(io) }
      end

      def repr : String
        fields = [@time.year, @time.month, @time.day, @time.hour, @time.minute]
        fields << @time.second if @time.second != 0 || microsecond != 0
        fields << microsecond if microsecond != 0
        text = "datetime.datetime(#{fields.join(", ")}"
        if offset = @offset_seconds
          tz = if offset == 0
                 "datetime.timezone.utc"
               else
                 "datetime.timezone(datetime.timedelta(seconds=#{offset}))"
               end
          text += ", tzinfo=#{tz}"
        end
        "#{text})"
      end

      def microsecond : Int32
        @time.nanosecond // 1000
      end

      def isoformat : String
        text = @time.to_s("%Y-%m-%dT%H:%M:%S")
        text += ".#{microsecond.to_s.rjust(6, '0')}" if microsecond != 0
        if suffix = offset_suffix
          text += suffix
        end
        text
      end

      # A whole-span task argument keeps isoformat (the value's JSON form),
      # while text-output interpolation (mixed literal text around a span)
      # renders Python's str(datetime); JSON serialization special-cases
      # isoformat in the filter layer.
      def to_json_any : JSON::Any
        JSON::Any.new(JinjaDateTime.str_output? ? to_text : isoformat)
      end

      def get_attr(name : String) : AnyValue?
        case name
        when "year"        then AnyValue.new(@time.year.to_i64)
        when "month"       then AnyValue.new(@time.month.to_i64)
        when "day"         then AnyValue.new(@time.day.to_i64)
        when "hour"        then AnyValue.new(@time.hour.to_i64)
        when "minute"      then AnyValue.new(@time.minute.to_i64)
        when "second"      then AnyValue.new(@time.second.to_i64)
        when "microsecond" then AnyValue.new(microsecond.to_i64)
        when "strftime"
          method(name) do |args|
            AnyValue.new(JinjaDateTime.strftime(@time, JinjaDateTime.text(args[0]? || AnyValue.new("")), @offset_seconds))
          end
        when "isoformat"  then method(name) { |_args| AnyValue.new(isoformat) }
        when "weekday"    then method(name) { |_args| AnyValue.new((@time.day_of_week.value - 1).to_i64) }
        when "isoweekday" then method(name) { |_args| AnyValue.new(@time.day_of_week.value.to_i64) }
        when "timestamp"
          method(name) do |_args|
            if offset = @offset_seconds
              # An aware datetime's timestamp is its wall clock interpreted
              # at its own UTC offset.
              wall = Time.utc(@time.year, @time.month, @time.day, @time.hour, @time.minute, @time.second,
                nanosecond: @time.nanosecond)
              AnyValue.new(wall.to_unix_f - offset)
            else
              # A naive datetime's timestamp() reads it in the controller's
              # local zone, as CPython does.
              local = Time.local(@time.year, @time.month, @time.day, @time.hour, @time.minute, @time.second,
                nanosecond: @time.nanosecond, location: Time::Location.local)
              AnyValue.new(local.to_unix_f)
            end
          end
        end
      end

      def binary_op(op : String, other : AnyValue, reflected : Bool) : AnyValue?
        case {op, other.raw}
        when {"-", DateTime}
          return nil if reflected
          AnyValue.new(TimeDelta.new(JinjaDateTime.micros_between(other.raw.as(DateTime).time, @time)))
        when {"-", TimeDelta}
          return nil if reflected
          AnyValue.new(DateTime.new(@time - Time::Span.new(nanoseconds: other.raw.as(TimeDelta).micros * 1000), @offset_seconds))
        when {"+", TimeDelta}
          AnyValue.new(DateTime.new(@time + Time::Span.new(nanoseconds: other.raw.as(TimeDelta).micros * 1000), @offset_seconds))
        end
      end

      def compare(other : AnyValue) : Int32?
        other.raw.as?(DateTime).try { |date| @time <=> date.time }
      end

      # +02:00 / -05:30 / +02:00:01 depending on the offset's precision.
      private def offset_suffix : String?
        offset = @offset_seconds
        return nil unless offset
        sign = offset < 0 ? "-" : "+"
        total = offset.abs
        hours = total // 3600
        minutes = (total % 3600) // 60
        seconds = total % 60
        text = "#{sign}#{hours.to_s.rjust(2, '0')}:#{minutes.to_s.rjust(2, '0')}"
        text += ":#{seconds.to_s.rjust(2, '0')}" if seconds != 0
        text
      end

      private def method(name : String, &block : Array(AnyValue) -> AnyValue) : AnyValue
        AnyValue.new(KrikriJinja::SimpleCallable.new(name) { |args, _kwargs, _ctx| block.call(args) })
      end
    end

    # A duration in microseconds, normalized like CPython's timedelta:
    # `days` carries the sign, `seconds` and `microseconds` never do.
    class TimeDelta < KrikriJinja::HostObject
      getter micros : Int64

      def initialize(@micros : Int64)
      end

      def days : Int64
        @micros // MICROS_PER_DAY
      end

      def seconds : Int64
        (@micros - days * MICROS_PER_DAY) // MICROS_PER_SECOND
      end

      def microseconds : Int64
        @micros - days * MICROS_PER_DAY - seconds * MICROS_PER_SECOND
      end

      def to_s(io : IO) : Nil
        if days != 0
          io << days << (days.abs == 1 ? " day, " : " days, ")
        end
        io << seconds // 3600 << ':' << ((seconds % 3600) // 60).to_s.rjust(2, '0') << ':' << (seconds % 60).to_s.rjust(2, '0')
        io << '.' << microseconds.to_s.rjust(6, '0') if microseconds != 0
      end

      def repr : String
        parts = [] of String
        parts << "days=#{days}" if days != 0
        parts << "seconds=#{seconds}" if seconds != 0
        parts << "microseconds=#{microseconds}" if microseconds != 0
        "datetime.timedelta(#{parts.join(", ")})"
      end

      # ansible-core refuses to store a timedelta as a variable value.
      def to_json_any : JSON::Any
        raise KrikriJinja::TemplateError.new("Type 'timedelta' is unsupported for variable storage.", 0)
      end

      def get_attr(name : String) : AnyValue?
        case name
        when "days"         then AnyValue.new(days)
        when "seconds"      then AnyValue.new(seconds)
        when "microseconds" then AnyValue.new(microseconds)
        when "total_seconds"
          total = @micros / MICROS_PER_SECOND
          AnyValue.new(KrikriJinja::SimpleCallable.new(name) { |_args, _kwargs, _ctx| AnyValue.new(total) })
        end
      end

      def binary_op(op : String, other : AnyValue, reflected : Bool) : AnyValue?
        other_raw = other.raw
        case op
        when "+"
          other_raw.is_a?(TimeDelta) ? delta(@micros + other_raw.micros) : nil
        when "-"
          return nil unless other_raw.is_a?(TimeDelta)
          delta(reflected ? other_raw.micros - @micros : @micros - other_raw.micros)
        when "*"
          case other_raw
          when Int64   then delta(@micros * other_raw)
          when Float64 then delta((@micros * other_raw).round(mode: :ties_even).to_i64)
          end
        when "/"
          return nil if reflected
          case other_raw
          when TimeDelta then AnyValue.new(@micros / other_raw.micros)
          when Int64     then delta((@micros / other_raw).round(mode: :ties_even).to_i64)
          when Float64   then delta((@micros / other_raw).round(mode: :ties_even).to_i64)
          end
        when "//"
          return nil if reflected
          case other_raw
          when TimeDelta then AnyValue.new(@micros // other_raw.micros)
          when Int64     then delta(@micros // other_raw)
          end
        end
      end

      def compare(other : AnyValue) : Int32?
        other.raw.as?(TimeDelta).try { |span| @micros <=> span.micros }
      end

      def truthy? : Bool
        @micros != 0
      end

      private def delta(micros : Int64) : AnyValue
        AnyValue.new(TimeDelta.new(micros))
      end
    end

    # Parse a Python date ISO string ("YYYY-MM-DD") into a Date. Raises
    # ArgumentError on malformed or impossible dates; host_value turns that
    # into nil so a malformed marker is never a template crash.
    def self.date_from_iso(iso : String) : Date
      match = /\A(\d{4})-(\d{2})-(\d{2})\z/.match(iso) ||
              raise ArgumentError.new("Invalid date: #{iso}")
      Date.new(Time.utc(match[1].to_i, match[2].to_i, match[3].to_i))
    end

    # Parse an isoformat datetime ("YYYY-MM-DDTHH:MM:SS[.ffffff][±HH:MM]")
    # back into the host DateTime, preserving both the wall clock and the
    # aware/naive distinction: a naive value holds its wall clock in UTC
    # with offset_seconds nil, an aware one carries its fixed offset
    # (offset 0 stays aware via offset_seconds 0).
    def self.datetime_from_iso(iso : String) : DateTime
      match = /\A(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z|[+-]\d{2}:\d{2})?\z/.match(iso) ||
              raise ArgumentError.new("Invalid datetime: #{iso}")
      year = match[1].to_i
      month = match[2].to_i
      day = match[3].to_i
      hour = match[4].to_i
      minute = match[5].to_i
      second = match[6].to_i
      microsecond = if fraction = match[7]?
                      fraction.ljust(6, '0')[0, 6].to_i
                    else
                      0
                    end
      offset : Int32? = nil
      if zone = match[8]?
        if zone == "Z"
          offset = 0
        else
          sign = zone[0] == '-' ? -1 : 1
          hours = zone[1, 2].to_i
          minutes = zone[4, 2].to_i
          parsed_offset = sign * (hours * 3600 + minutes * 60)
          if parsed_offset.abs >= 86_400
            raise ArgumentError.new("Invalid timezone offset: #{zone}")
          end
          offset = parsed_offset
        end
      end
      location = if off = offset
                   off == 0 ? Time::Location::UTC : Time::Location.fixed(off)
                 else
                   Time::Location::UTC
                 end
      time = Time.local(year, month, day, hour, minute, second,
        nanosecond: microsecond * 1000, location: location)
      DateTime.new(time, offset)
    end

    # Turn a temporal wire marker's kind+iso payload back into its native
    # host object (issue #3626), or nil when the kind/iso is unrecognized.
    def self.host_value(kind : String, iso : String) : KrikriJinja::AnyValue?
      if kind == "date"
        AnyValue.new(date_from_iso(iso))
      elsif kind == "datetime"
        AnyValue.new(datetime_from_iso(iso))
      end
    rescue ArgumentError | Time::Error
      nil
    end

    @@str_output_depth = {} of Fiber => Int32

    def self.enter_str_output : Nil
      fiber = Fiber.current
      @@str_output_depth[fiber] = (@@str_output_depth[fiber]? || 0) + 1
    end

    def self.exit_str_output : Nil
      fiber = Fiber.current
      depth = (@@str_output_depth[fiber]? || 1) - 1
      if depth <= 0
        @@str_output_depth.delete(fiber)
      else
        @@str_output_depth[fiber] = depth
      end
    end

    def self.str_output? : Bool
      (@@str_output_depth[Fiber.current]? || 0) > 0
    end

    def self.micros_between(from : Time, to : Time) : Int64
      (to - from).total_nanoseconds.to_i64 // 1000
    end

    def self.text(value : AnyValue) : String
      value.raw.as?(String) || KrikriJinja.stringify(value)
    end

    # Python's strftime over our host Time, with Python's %f microseconds
    # and a naive datetime's empty %z.
    def self.strftime(time : Time, format : String, offset_seconds : Int32?) : String
      transformed = String.build do |io|
        chars = format.chars
        i = 0
        while i < chars.size
          char = chars[i]
          if char == '%' && i + 1 < chars.size
            directive = chars[i + 1]
            if directive == '%'
              io << "%%"
              i += 2
              next
            elsif directive == 'f'
              io << "%6N"
              i += 2
              next
            elsif offset_seconds.nil? && directive == 'z'
              i += 2
              next
            elsif offset_seconds.nil? && directive == ':'
              j = i + 1
              while j < chars.size && chars[j] == ':'
                j += 1
              end
              if j < chars.size && chars[j] == 'z'
                i = j + 1
                next
              end
            end
          end
          io << char
          i += 1
        end
      end
      time.to_s(transformed)
    end

    def self.py_type_name(raw) : String
      case raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when KrikriJinja::Markup             then "str"
      when String                          then Krikri.bigint_digits(raw) ? "int" : "str"
      when Array                           then "list"
      when Hash                            then "dict"
      when KrikriJinja::TupleValue         then "tuple"
      else                                      raw.class.name.split("::").last
      end
    end

    # Python's `datetime.strptime`: the whole string must match the format,
    # %f holds microseconds, and %z attaches a fixed UTC offset.
    def self.strptime(text : String, format : String) : DateTime
      pattern = build_strptime_pattern(format)
      match = Regex.new(pattern, Regex::Options::IGNORE_CASE).match(text)
      unless match
        raise KrikriJinja::TemplateError.new("time data '#{text}' does not match format '#{format}'", 0)
      end
      if match.end(0) < text.size
        rest = text[match.end(0)..]
        raise KrikriJinja::TemplateError.new("unconverted data remains: #{rest}", 0)
      end

      year = if value = match["Y"]?
               value.to_i
             elsif value = match["y"]?
               short = value.to_i
               short < 69 ? 2000 + short : 1900 + short
             else
               1900
             end
      month = 1
      if value = match["m"]?
        month = value.to_i
      elsif name = match["b"]?
        month = SHORT_MONTHS.index!(name.downcase) + 1
      elsif name = match["B"]?
        month = LONG_MONTHS.index!(name.downcase) + 1
      end
      day = if value = match["d"]?
              value.to_i
            else
              1
            end
      if value = match["j"]?
        day_of_year = value.to_i
        if day_of_year > Time.days_in_year(year)
          raise KrikriJinja::TemplateError.new("day is out of range for month", 0)
        end
        month = 1
        day = day_of_year
        while day > Time.days_in_month(year, month)
          day -= Time.days_in_month(year, month)
          month += 1
        end
      end
      hour = if value = match["H"]?
               value.to_i
             elsif value = match["I"]?
               h = value.to_i % 12
               if ampm = match["p"]?
                 h += 12 if ampm.downcase == "pm"
               end
               h
             else
               0
             end
      minute = match["M"]?.try(&.to_i) || 0
      second = match["S"]?.try(&.to_i) || 0
      microsecond = if value = match["f"]?
                      value.ljust(6, '0')[0, 6].to_i
                    else
                      0
                    end

      offset : Int32? = nil
      if zone = match["z"]?
        if zone == "Z"
          offset = 0
        elsif zone_match = /\A([+-])(\d{2}):?(\d{2})(?::?(\d{2})(?:\.\d{1,6})?)?\z/.match(zone)
          sign = zone_match[1] == "-" ? -1 : 1
          hours = zone_match[2].to_i
          minutes = zone_match[3].to_i
          seconds = zone_match[4]?.try(&.to_i) || 0
          parsed_offset = sign * (hours * 3600 + minutes * 60 + seconds)
          if parsed_offset.abs >= 86_400
            raise KrikriJinja::TemplateError.new(
              "offset must be a timedelta strictly between -timedelta(hours=24) and timedelta(hours=24)", 0)
          end
          offset = parsed_offset
        end
      end

      if year < 1 || year > 9999
        raise KrikriJinja::TemplateError.new("year #{year} is out of range", 0)
      end
      if month < 1 || month > 12
        raise KrikriJinja::TemplateError.new("month must be in 1..12", 0)
      end
      if day < 1 || day > Time.days_in_month(year, month)
        raise KrikriJinja::TemplateError.new("day is out of range for month", 0)
      end

      location = if off = offset
                   Time::Location.fixed(off)
                 else
                   Time::Location::UTC
                 end
      time = Time.local(year, month, day, hour, minute, second,
        nanosecond: microsecond * 1000, location: location)
      DateTime.new(time, offset)
    end

    private def self.build_strptime_pattern(format : String) : String
      String.build do |io|
        io << "\\A"
        chars = format.chars
        i = 0
        while i < chars.size
          char = chars[i]
          if char == '%' && i + 1 < chars.size
            directive = chars[i + 1]
            i += 2
            case directive
            when '%'
              io << "%"
            when 'Y'
              io << "(?<Y>[0-9]{4})"
            when 'y'
              io << "(?<y>[0-9]{2})"
            when 'm'
              io << "(?<m>1[0-2]|0[1-9]|[1-9])"
            when 'd'
              io << "(?<d>3[01]|[12][0-9]|0[1-9]|[1-9])"
            when 'H'
              io << "(?<H>2[0-3]|[01][0-9]|[0-9])"
            when 'I'
              io << "(?<I>1[0-2]|0[1-9]|[1-9])"
            when 'M'
              io << "(?<M>[0-5][0-9]|[0-9])"
            when 'S'
              io << "(?<S>[0-5][0-9]|[0-9])"
            when 'f'
              io << "(?<f>[0-9]{1,6})"
            when 'z'
              io << "(?<z>Z|[+-][0-9]{2}:?[0-9]{2}(?::?[0-9]{2}(?:\\.[0-9]{1,6})?)?)"
            when 'b', 'h'
              io << "(?<b>#{SHORT_MONTHS.join("|")})"
            when 'B'
              io << "(?<B>#{LONG_MONTHS.join("|")})"
            when 'a'
              io << "(?<a>#{SHORT_DAYS.join("|")})"
            when 'A'
              io << "(?<A>#{LONG_DAYS.join("|")})"
            when 'p'
              io << "(?<p>[AaPp][Mm])"
            when 'j'
              io << "(?<j>36[0-6]|3[0-5][0-9]|[12][0-9]{2}|0[1-9][0-9]|00[1-9]|[1-9][0-9]|0[1-9]|[1-9])"
            when 'n', 't'
              io << "\\s+"
            when 'F'
              io << "(?<Y>[0-9]{4})-(?<m>1[0-2]|0[1-9]|[1-9])-(?<d>3[01]|[12][0-9]|0[1-9]|[1-9])"
            when 'T'
              io << "(?<H>2[0-3]|[01][0-9]|[0-9]):(?<M>[0-5][0-9]|[0-9]):(?<S>[0-5][0-9]|[0-9])"
            when 'R'
              io << "(?<H>2[0-3]|[01][0-9]|[0-9]):(?<M>[0-5][0-9]|[0-9])"
            when 'D', 'x'
              io << "(?<m>1[0-2]|0[1-9]|[1-9])/(?<d>3[01]|[12][0-9]|0[1-9]|[1-9])/(?<y>[0-9]{2})"
            else
              raise KrikriJinja::TemplateError.new(
                "'#{directive}' is a bad directive in format '#{format}'", 0)
            end
          elsif char == '%'
            raise KrikriJinja::TemplateError.new(
              "'%' is a bad directive in format '#{format}'", 0)
          elsif char.ascii_whitespace?
            io << "\\s+"
            i += 1
          else
            io << Regex.escape(char.to_s)
            i += 1
          end
        end
      end
    end

    def self.register : Nil
      KrikriJinja.register_default_filter("to_datetime") do |value, args, kwargs, _ctx|
        if unknown = kwargs.keys.find { |key| key != "format" }
          Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
            Krikri::PythonKeywordSuggestion.unexpected_keyword("to_datetime", unknown,
              ["string", "format"]))
        end
        if args.size > 1
          Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
            "to_datetime() takes from 1 to 2 positional arguments but #{args.size + 1} were given")
        end
        if !args.empty? && kwargs.has_key?("format")
          Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
            "to_datetime() got multiple values for argument 'format'")
        end
        format_arg = args[0]? || kwargs["format"]?
        format = if fa = format_arg
                   raw = fa.raw
                   if raw.is_a?(KrikriJinja::Markup)
                     raw.value
                   elsif raw.is_a?(String) && !Krikri.bigint_digits(raw)
                     raw
                   else
                     Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
                       "strptime() argument 2 must be str, not #{py_type_name(raw)}")
                   end
                 else
                   "%Y-%m-%d %H:%M:%S"
                 end
        input = case raw = value.raw
                when KrikriJinja::Markup
                  raw.value
                when String
                  if Krikri.bigint_digits(raw)
                    Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
                      "strptime() argument 1 must be str, not int")
                  end
                  raw
                else
                  nothing = raw.nil? ? "None" : py_type_name(raw)
                  Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime",
                    "strptime() argument 1 must be str, not #{nothing}")
                end
        begin
          AnyValue.new(strptime(input, format))
        rescue ex : KrikriJinja::TemplateError
          raise ex if ex.raw_message.starts_with?("The filter plugin ")
          # Real reports a strptime ValueError through the filter-plugin
          # wrapper, not as a bare templating error (issue #2766).
          Krikri::KrikriJinjaFilters.raise_plugin_failure("filter", "ansible.builtin.to_datetime", ex.raw_message)
        end
      end

      # Ansible's `now(utc=False, fmt=None)` global.
      KrikriJinja.register_default_function("now") do |args, kwargs, _ctx|
        utc = KrikriJinja.truthy?(args[0]? || kwargs["utc"]? || AnyValue.new(false))
        current = utc ? Time.utc : Time.local
        naive = Time.utc(current.year, current.month, current.day, current.hour, current.minute, current.second,
          nanosecond: (current.nanosecond // 1000) * 1000)
        fmt = args[1]? || kwargs["fmt"]?
        if fmt && !fmt.raw.nil?
          AnyValue.new(naive.to_s(text(fmt)))
        else
          AnyValue.new(DateTime.new(naive))
        end
      end
    end
  end
end

Krikri::JinjaDateTime.register
