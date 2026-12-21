require "json"

module Krikri
  module PluginHelpers
    # community.postgresql's check_input() (module_utils/database.py):
    # when trust_input is false, each module screens the SQL-injection-prone
    # options BEFORE ensuring libraries or connecting, failing with the
    # joined list of dangerous values. The patterns are verbatim from
    # the collection (a quote followed by --, UNION/INTERSECT/EXCEPT ...
    # SELECT, or ; followed by a statement keyword).
    module PostgresqlInputCheck
      PATTERN_1 = /(['"]).*--/
      PATTERN_2 = /(UNION|INTERSECT|EXCEPT).*SELECT/i
      PATTERN_3 = /;.*(SELECT|UPDATE|INSERT|DELETE|DROP|TRUNCATE|ALTER)/i

      def self.dangerous?(text : String) : Bool
        return false if text.empty?
        text.matches?(PATTERN_1) || text.matches?(PATTERN_2) || text.matches?(PATTERN_3)
      end

      # Recursively collects dangerous values in the same order the
      # Python helper walks its arguments: strings/lists/dicts keep their
      # order, dict keys precede their values, bools/None are skipped and
      # anything else is stringified.
      def self.dangerous_elements(value : JSON::Any, into : Array(String)) : Nil
        case raw = value.raw
        when Nil, Bool
          nil
        when String
          into << raw if dangerous?(raw)
        when Array
          raw.each { |item| dangerous_elements(item, into) }
        when Hash
          raw.each do |key, item|
            into << key if dangerous?(key)
            dangerous_elements(item, into)
          end
        else
          text = value.to_s
          into << text if dangerous?(text)
        end
      end

      def self.dangerous_elements(values : Array(JSON::Any)) : Array(String)
        found = [] of String
        values.each { |value| dangerous_elements(value, found) }
        found
      end

      # nil when every value is safe, otherwise real's fail_json wording.
      def self.error(values : Array(JSON::Any)) : String?
        found = dangerous_elements(values)
        return nil if found.empty?
        "Passed input '#{found.join(", ")}' is potentially dangerous"
      end
    end
  end
end
