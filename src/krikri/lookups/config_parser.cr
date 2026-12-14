require "set"

module Krikri
  module Lookups
    # Python's configparser.ConfigParser as ansible.builtin.ini drives it
    # (strict=True, delimiters '='/':', comment prefixes '#'/';', empty
    # lines in values, BasicInterpolation on by default, allow_no_value
    # and optionxform configurable). Only what the ini lookup reads is
    # modelled: sections, options, DEFAULT inheritance, interpolation and
    # the parser's own exception texts. The plugin reuses ONE parser
    # across every lookup term, so a second read of the same section is
    # legal (configparser resets its per-read duplicate bookkeeping).
    class ConfigParser
      class Error < Exception
      end

      class MissingSectionHeaderError < Error
      end

      class ParsingError < Error
      end

      class DuplicateSectionError < Error
      end

      class DuplicateOptionError < Error
      end

      class NoSectionError < Error
      end

      class NoOptionError < Error
      end

      class InterpolationSyntaxError < Error
      end

      class InterpolationMissingOptionError < Error
      end

      class MultilineContinuationError < Error
      end

      DEFAULT_SECTION         = "DEFAULT"
      MAX_INTERPOLATION_DEPTH = 10
      KEYCRE                  = /%\(([^)]+)\)s/

      getter defaults : Hash(String, String?)
      getter sections : Hash(String, Hash(String, String?))

      def initialize(@allow_no_value = false, @case_sensitive = false, @interpolation = true)
        @defaults = {} of String => String?
        @sections = {} of String => Hash(String, String?)
      end

      def optionxform(name : String) : String
        @case_sensitive ? name : name.downcase
      end

      def has_section?(section : String) : Bool
        section == DEFAULT_SECTION || @sections.has_key?(section)
      end

      # configparser's read_file(): parse one source into this parser.
      # *source* is what its exceptions print, '<???>' for the StringIO
      # the lookup plugin hands it.
      def read(content : String, source : String = "<???>") : Nil # ameba:disable Metrics/CyclomaticComplexity
        current : Hash(String, String?)? = nil
        current_name : String? = nil
        optname : String? = nil
        pending : Array(String)? = nil
        indent_level = 0
        errors = [] of {Int32, String}
        seen = Set({String, String}).new
        sections_added = Set(String).new

        commit = -> {
          if (name = optname) && (values = pending) && (section = current)
            section[name] = values.join('\n').rstrip
          end
          pending = nil
        }

        lineno = 0
        content.gsub("\r\n", "\n").gsub('\r', "\n").each_line(chomp: false) do |raw_line|
          lineno += 1
          stripped = raw_line.strip
          comment = stripped.starts_with?('#') || stripped.starts_with?(';')
          clean = comment ? "" : stripped

          if clean.empty?
            # An empty line inside a value is part of it; a comment line
            # is not (configparser's has_comments check). A valueless
            # option has no pending list, so it collects none.
            if !comment && current && optname && (values = pending)
              values << ""
            end
            next
          end

          indent = first_nonspace(raw_line)
          if current && optname && indent > indent_level
            if values = pending
              values << clean
            else
              raise MultilineContinuationError.new(
                "Unexpected indent at line #{lineno} in #{ConfigParser.python_repr(source)}, " \
                "which has no value in the previous line."
              )
            end
            next
          end

          indent_level = indent
          if header = clean.match(/\A\[(.+)\]/)
            commit.call
            section_name = header[1]
            if section_name == DEFAULT_SECTION
              current = @defaults
              current_name = DEFAULT_SECTION
            elsif existing = @sections[section_name]?
              if sections_added.includes?(section_name)
                raise DuplicateSectionError.new(
                  "While reading from #{ConfigParser.python_repr(source)} " \
                  "[line #{lineno.to_s.rjust(2)}]: section #{ConfigParser.python_repr(section_name)} already exists")
              end
              current = existing
              current_name = section_name
              sections_added << section_name
            else
              created = {} of String => String?
              @sections[section_name] = created
              current = created
              current_name = section_name
              sections_added << section_name
            end
            optname = nil
            next
          end

          section = current
          if section.nil?
            raise MissingSectionHeaderError.new(
              "File contains no section headers.\n" \
              "file: #{ConfigParser.python_repr(source)}, line: #{lineno}\n" \
              "#{ConfigParser.python_repr(raw_line)}")
          end

          option_match = option_pattern.match(clean)
          unless option_match
            errors << {lineno, raw_line}
            next
          end

          option = option_match[1]
          value = option_match[2]?
          if option.empty?
            errors << {lineno, raw_line}
            next
          end

          key = optionxform(option.rstrip)
          section_name = current_name || DEFAULT_SECTION
          if seen.includes?({section_name, key})
            raise DuplicateOptionError.new(
              "While reading from #{ConfigParser.python_repr(source)} " \
              "[line #{lineno.to_s.rjust(2)}]: option #{ConfigParser.python_repr(key)} " \
              "in section #{ConfigParser.python_repr(section_name)} already exists")
          end
          seen << {section_name, key}

          commit.call
          optname = key
          if value.nil?
            # allow_no_value's valueless option.
            section[key] = nil
          else
            pending = [value.strip]
          end
        end

        commit.call
        raise ParsingError.new(parsing_errors(errors, source)) unless errors.empty?
      end

      # configparser's get(): DEFAULT options are inherited by every
      # section; a valueless option reads as None.
      def get(section : String, option : String) : String?
        options = unified_options(section)
        key = optionxform(option)
        unless options.has_key?(key)
          raise NoOptionError.new("No option #{ConfigParser.python_repr(key)} in section: #{ConfigParser.python_repr(section)}")
        end
        value = options[key]
        return nil if value.nil?
        @interpolation ? interpolate(section, key, value, options) : value
      end

      # configparser's items(): DEFAULT options first, then the section's,
      # values interpolated (an explicit None value is left as nil).
      def items(section : String) : Array(Tuple(String, String?))
        return merged_options({} of String => String?, interpolate_section: section) if section == DEFAULT_SECTION
        unless options = @sections[section]?
          raise NoSectionError.new("No section: #{ConfigParser.python_repr(section)}")
        end
        merged_options(options, interpolate_section: section)
      end

      private def merged_options(section_options : Hash(String, String?), *,
                                 interpolate_section : String) : Array(Tuple(String, String?))
        merged = @defaults.dup
        section_options.each { |key, value| merged[key] = value }
        merged.map do |key, value|
          rendered = if value.nil? || !@interpolation
                       value
                     else
                       interpolate(interpolate_section, key, value, merged)
                     end
          {key, rendered}
        end
      end

      private def unified_options(section : String) : Hash(String, String?)
        merged = @defaults.dup
        if section == DEFAULT_SECTION
          return merged
        end
        unless options = @sections[section]?
          raise NoSectionError.new("No section: #{ConfigParser.python_repr(section)}")
        end
        options.each { |key, value| merged[key] = value }
        merged
      end

      private def option_pattern : Regex
        @allow_no_value ? /\A(.*?)\s*(?:(?:=|:)\s*(.*))?\z/ : /\A(.*?)\s*(?:=|:)\s*(.*)\z/
      end

      private def first_nonspace(line : String) : Int32
        line.each_char_with_index do |char, index|
          return index unless char.whitespace?
        end
        line.size
      end

      private def parsing_errors(errors : Array({Int32, String}), source : String) : String
        String.build do |io|
          io << "Source contains parsing errors: " << ConfigParser.python_repr(source)
          errors.each do |(lineno, line)|
            io << "\n\t[line " << lineno.to_s.rjust(2) << "]: " << ConfigParser.python_repr(line)
          end
        end
      end

      # BasicInterpolation.before_get.
      private def interpolate(section : String, option : String, value : String,
                              options : Hash(String, String?)) : String
        accum = [] of String
        interpolate_some(accum, section, option, value, options, 1)
        accum.join
      end

      private def interpolate_some(accum : Array(String), section : String, option : String,
                                   rest : String, options : Hash(String, String?), depth : Int32) : Nil
        if depth > MAX_INTERPOLATION_DEPTH
          raise InterpolationSyntaxError.new(
            "Value interpolation too deeply recursive: option #{ConfigParser.python_repr(option)} " \
            "in section #{ConfigParser.python_repr(section)}.")
        end
        while !rest.empty?
          percent = rest.index('%')
          if percent.nil?
            accum << rest
            return
          end
          accum << rest[0...percent] if percent > 0
          rest = rest[percent..]

          case rest[1]?
          when '%'
            accum << "%"
            rest = rest[2..]
          when '('
            match = KEYCRE.match(rest)
            if match.nil? || match.begin(0) != 0
              raise InterpolationSyntaxError.new(
                "bad interpolation variable reference #{ConfigParser.python_repr(rest)}")
            end
            variable = optionxform(match[1])
            rest = rest[match.end(0)..]
            unless options.has_key?(variable)
              raise InterpolationMissingOptionError.new(
                "Bad value substitution: option #{ConfigParser.python_repr(option)} " \
                "in section #{ConfigParser.python_repr(section)} contains an interpolation key " \
                "#{ConfigParser.python_repr(variable)} which is not a valid option name.")
            end
            referenced = options[variable]
            if referenced.nil?
              raise InterpolationMissingOptionError.new(
                "argument of type 'NoneType' is not iterable")
            end
            if referenced.includes?('%')
              interpolate_some(accum, section, option, referenced, options, depth + 1)
            else
              accum << referenced
            end
          else
            raise InterpolationSyntaxError.new(
              "'%' must be followed by '%' or '(', found: #{ConfigParser.python_repr(rest)}")
          end
        end
      end

      # Python's repr() for a str: the parser puts it in every message.
      def self.python_repr(text : String) : String
        quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
        String.build do |io|
          io << quote
          text.each_char do |char|
            case char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            when quote then io << '\\' << quote
            else
              if char.ord < 0x20 || char.ord == 0x7f
                io << "\\x" << char.ord.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
          io << quote
        end
      end
    end
  end
end
