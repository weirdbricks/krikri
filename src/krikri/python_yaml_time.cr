require "yaml"
require "json"

module Krikri
  # PyYAML resolves an unquoted date-like YAML scalar the way YAML 1.1's
  # core schema says (`X-GitHub-Api-Version: 2026-03-10` arrives as a real
  # Python datetime.date, round 5460281), and every place Python then turns
  # one into text - a templated render, an HTTP header value, a JSON dump -
  # produces str(date)/str(datetime): "2026-03-10" for a date-only scalar,
  # "%Y-%m-%d %H:%M:%S" (microseconds only when nonzero, "+HH:MM" only when
  # tz-aware) for a full timestamp. Crystal's YAML parser resolves the same
  # scalars to a Time, whose own to_json/to_s render ISO-Z forms
  # ("2026-03-10T00:00:00Z") Python never produces - the exact divergence
  # that made krikri's GitHub API request fail HTTP 400 where real
  # ansible-playbook succeeded.
  #
  # A date-only scalar and a naive midnight datetime both arrive here as a
  # zero-offset UTC-midnight Time and are indistinguishable after the parse,
  # so the date-only form is chosen for that shape (the overwhelmingly
  # common YAML usage; a literal `2026-03-10 00:00:00` is vanishingly rare
  # and only its seconds text diverges).
  #
  # An explicit `+00:00` timestamp is tz-aware to PyYAML (str() keeps the
  # suffix) even though Crystal parses it with offset 0; its location is the
  # fixed "+00:00" zone rather than UTC, which is how the awareness check
  # tells the two apart (issue #3626).

  # Whether a YAML Time is a tz-aware Python datetime: a nonzero offset, or
  # an explicit offset-0 zone (Crystal's fixed "+00:00" location) that is not
  # the naive/UTC marker. A parsed `Z` or naive scalar uses Time::Location::UTC.
  def self.python_yaml_time_aware?(time : Time) : Bool
    time.offset != 0 || time.location != Time::Location::UTC
  end

  # True for a naive midnight Time - the shape both a bare YAML date and a
  # literal midnight timestamp parse to (see the date-only choice above).
  def self.python_yaml_time_date_only?(time : Time) : Bool
    !python_yaml_time_aware?(time) &&
      time.hour == 0 && time.minute == 0 && time.second == 0 && time.nanosecond == 0
  end

  # Python str(date)/str(datetime): date-only as "YYYY-MM-DD", otherwise
  # space-separated with microseconds only when nonzero and the "+HH:MM"
  # suffix for an aware datetime (including "+00:00" for explicit UTC).
  def self.python_yaml_time_text(time : Time) : String
    return time.to_s("%Y-%m-%d") if python_yaml_time_date_only?(time)
    python_yaml_time_body(time, " ")
  end

  # Python datetime.isoformat()/date.isoformat(): the same fields as
  # #python_yaml_time_text with the ISO 'T' separator, which is how
  # ansible-core's AnsibleJSONEncoder serializes a raw YAML date/datetime
  # value on a module-result/Jinja-variable JSON wire (issue #3626).
  def self.python_yaml_time_iso_text(time : Time) : String
    return time.to_s("%Y-%m-%d") if python_yaml_time_date_only?(time)
    python_yaml_time_body(time, "T")
  end

  # The Python type name of the YAML scalar: "date" for the date-only shape,
  # "datetime" for every timestamp (issue #3626).
  def self.python_yaml_time_kind(time : Time) : String
    python_yaml_time_date_only?(time) ? "date" : "datetime"
  end

  # Python repr(): `datetime.date(Y, M, D)` for a bare date, otherwise
  # `datetime.datetime(...)` mirroring JinjaDateTime::DateTime#repr (seconds
  # omitted only when zero with no microseconds, micros as the last
  # positional, and tzinfo for an aware datetime - explicit UTC included).
  def self.python_yaml_time_repr(time : Time) : String
    if python_yaml_time_date_only?(time)
      return "datetime.date(#{time.year}, #{time.month}, #{time.day})"
    end

    micros = time.nanosecond // 1_000
    fields = [time.year, time.month, time.day, time.hour, time.minute]
    fields << time.second if time.second != 0 || micros != 0
    fields << micros if micros != 0
    text = "datetime.datetime(#{fields.join(", ")}"
    if python_yaml_time_aware?(time)
      offset = time.offset
      tz = if offset == 0
             "datetime.timezone.utc"
           else
             "datetime.timezone(datetime.timedelta(seconds=#{offset}))"
           end
      text += ", tzinfo=#{tz}"
    end
    "#{text})"
  end

  private def self.python_yaml_time_body(time : Time, separator : String) : String
    String.build do |io|
      io << time.to_s("%Y-%m-%d") << separator << time.to_s("%H:%M:%S")
      micros = time.nanosecond // 1_000
      io << '.' << micros.to_s.rjust(6, '0') if micros != 0
      if python_yaml_time_aware?(time)
        offset = time.offset
        sign = offset >= 0 ? "+" : "-"
        abs = offset.abs
        io << sign << (abs // 3600).to_s.rjust(2, '0') << ':' << ((abs % 3600) // 60).to_s.rjust(2, '0')
      end
    end
  end
end

# The parser (and every other main-binary YAML -> JSON hop: vars, loops,
# from_yaml/to_json filters) converts YAML::Any trees with a plain
# `to_json`, so redefining the one scalar case that diverges - Time, which
# stdlib renders through Time's ISO-8601 JSON form - makes every converted
# date/time scalar carry Python's str() text instead. previous_def keeps
# the stdlib body for every non-Time value.
struct YAML::Any
  def to_json(builder : JSON::Builder) : Nil
    if (raw = @raw).is_a?(Time)
      Krikri.python_yaml_time_text(raw).to_json(builder)
    else
      previous_def
    end
  end
end
