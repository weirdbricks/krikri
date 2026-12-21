require "json"
require "./db_errors"

module Krikri
  module PluginHelpers
    # Python/psycopg2 formatting primitives the community.postgresql
    # modules expose in their results: psycopg2's client-side mogrified
    # SQL (returned as `query` and `executed_commands`/`queries`), Python
    # repr() of SQL arguments in error messages, and shlex.quote() in
    # db_dump/db_restore command strings.
    module PostgresqlPython
      # Python repr() of a value decoded from the JSON param wire.
      def self.repr(value : JSON::Any) : String
        case raw = value.raw
        when Nil     then "None"
        when Bool    then raw ? "True" : "False"
        when Int64   then raw.to_s
        when Float64 then python_float_repr(raw)
        when String  then DbErrors.python_str_repr(raw)
        when Array
          "[" + raw.map { |item| repr(item) }.join(", ") + "]"
        when Hash
          "{" + raw.map { |key, item| "#{DbErrors.python_str_repr(key)}: #{repr(item)}" }.join(", ") + "}"
        else
          value.to_s
        end
      end

      def self.python_float_repr(value : Float64) : String
        return "nan" if value.nan?
        return "inf" if value.infinite? == 1
        return "-inf" if value.infinite? == -1
        # Crystal's default float rendering matches Python's shortest
        # round-trip form for the ordinary SQL-bound numbers here.
        value.to_s
      end

      # Python str() of a list, which the module's
      # convert_elements_to_pg_arrays() applies before wrapping the
      # result in braces for a PostgreSQL array literal.
      def self.python_list_str(value : JSON::Any) : String
        list = value.as_a? || return repr(value)
        "[" + list.map { |item| python_repr_in_list(item) }.join(", ") + "]"
      end

      # Item repr inside Python's list str() is repr() (strings quoted).
      private def self.python_repr_in_list(item : JSON::Any) : String
        repr(item)
      end

      # psycopg2's module-level list_to_pg_array(): str(elem).strip('[]')
      # wrapped in braces.
      def self.list_to_pg_array(value : JSON::Any) : String
        "{#{python_list_str(value).strip("[]")}}"
      end

      # One SQL literal the way psycopg2's client-side adaptation renders
      # it inside mogrified SQL (the values the modules report as `query`
      # and executed_commands). Lists have already been converted by the
      # caller into PG-array strings; a JSON array here still follows the
      # module's own conversion for safety.
      def self.sql_literal(value : JSON::Any) : String
        case raw = value.raw
        when Nil   then "NULL"
        when Bool  then raw ? "true" : "false"
        when Int64 then raw.to_s
        when Float64
          if raw.nan?
            "'NaN'::float"
          elsif raw.infinite? == 1
            "'Infinity'::float"
          elsif raw.infinite? == -1
            "'-Infinity'::float"
          else
            raw.to_s
          end
        when String
          "'" + raw.gsub("'", "''") + "'"
        when Array
          sql_literal(JSON::Any.new(list_to_pg_array(value)))
        when Hash
          "'" + repr(value).gsub("'", "''") + "'"
        else
          "'" + value.to_s.gsub("'", "''") + "'"
        end
      end

      # Python shlex.quote() (3.8+): safe shell tokens stay bare, anything
      # else is single-quoted with embedded quotes rewritten '"'"'.
      def self.shlex_quote(text : String) : String
        return text if !text.empty? && text.matches?(/\A[A-Za-z0-9_@%+=:,.\/-]+\z/)
        "'" + text.gsub("'", "'\"'\"'") + "'"
      end
    end
  end
end
