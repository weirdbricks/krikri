require "./config_parser"
require "./text_decoding"

module Krikri
  module Lookups
    # The controller-side file parsers behind `lookup('csvfile', ...)` and
    # `lookup('ini', ...)`, shared by both template engines. Each mirrors
    # the real plugin in ansible-core 2.21.6: the same option names,
    # defaults, per-term inline `name=value` overrides (which persist into
    # later terms, as set_option does), one value per term, and the
    # plugin's own error wording.
    module FileParseLookups
      # How Python's csv.csvfile/ini lookups say a term names no file: the
      # find-file probe answered None, and the plugin handed it to open().
      class CsvMissingFileError < Exception
        getter name : String

        def initialize(@name : String)
          super()
        end
      end

      class IniMissingFileError < Exception
        getter name : String

        def initialize(@name : String)
          super()
        end
      end

      class Error < Exception
      end

      # ini.py validates `type` through set_option: real's msg keeps the
      # first sentence and the innermost chain stanza adds the choices.
      class InvalidTypeError < Error
        getter detail : String

        def initialize(message : String, @detail : String)
          super(message)
        end
      end

      # Ansible's parse_kv(): whitespace tokens, quotes and jinja blocks
      # kept whole, key=value pairs unquoted, and everything else joined
      # into `_raw_params` (the csvfile lookup's search key).
      module KvTerm
        extend self

        def parse(term : String) : Hash(String, String)
          options = {} of String => String
          raw = [] of String
          split_args(term).each do |orig|
            token = decode_escapes(orig)
            if separator = unescaped_equals(token)
              options[token[0...separator].strip] = unquote(token[(separator + 1)..].strip)
            else
              raw << orig
            end
          end
          options["_raw_params"] = raw.join(' ') unless raw.empty?
          options
        end

        # ansible.parsing.splitter.split_args, compacted: split on
        # whitespace, reassemble what a space inside quotes or a jinja2
        # block broke apart.
        def split_args(text : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
          tokens = [] of String
          field = [] of Char
          quote : Char? = nil
          jinja_depth = 0
          started = false
          chars = text.chars
          index = 0
          while index < chars.size
            char = chars[index]
            if current_quote = quote
              field << char
              quote = nil if char == current_quote
              started = true
            elsif char == '\'' || char == '"'
              quote = char
              field << char
              started = true
            elsif char == '{' && (chars[index + 1]? || ' ').in?('{', '%', '#')
              jinja_depth += 1
              field << char
              started = true
            elsif char == '}' && jinja_depth > 0 && index > 0 && chars[index - 1].in?('}', '%', '#')
              jinja_depth -= 1
              field << char
              started = true
            elsif char.whitespace? && jinja_depth == 0
              if started
                tokens << field.join
                field.clear
                started = false
              end
            else
              field << char
              started = true
            end
            index += 1
          end
          tokens << field.join if started
          tokens
        end

        private def unescaped_equals(token : String) : Int32?
          index = token.index('=')
          while index
            return index if index > 0 && token[index - 1] != '\\'
            index = token.index('=', index + 1)
          end
          nil
        end

        private def unquote(value : String) : String
          return value if value.size < 2
          first = value[0]
          return value unless (first == '\'' || first == '"') && value[-1] == first
          value[1..-2]
        end

        # ansible.parsing.splitter._decode_escapes, limited to the
        # sequences the plugins' documented options use (\\t for a TAB).
        private def decode_escapes(token : String) : String
          return token unless token.includes?('\\')
          result = String.build do |io|
            index = 0
            while index < token.size
              char = token[index]
              if char == '\\'
                case token[index + 1]?
                when 't'  then io << '\t'
                when 'n'  then io << '\n'
                when 'r'  then io << '\r'
                when '\\' then io << '\\'
                when '='  then io << '='
                else
                  io << char
                  index += 1
                  next
                end
                index += 2
              else
                io << char
                index += 1
              end
            end
          end
          result
        end
      end

      module Csvfile
        extend self

        VALID_OPTIONS = {"col", "keycol", "default", "delimiter", "file", "encoding"}

        # lookup('csvfile', 'key file=data.csv delimiter=, col=1'): one
        # value per term, the term's first non-kv words being the search
        # key (which may be several words). A term with no matching row
        # contributes `default` only when the option was actually given.
        def run(terms : Array(String), kwargs : Hash(String, String?),
                &resolve : String -> String) : Array(String)
          raise Error.new("Search key is required but was not found") if terms.empty?

          options = {
            "col"       => "1",
            "keycol"    => "0",
            "delimiter" => "TAB",
            "file"      => "ansible.csv",
            "encoding"  => "utf-8",
          } of String => String?
          kwargs.each do |key, value|
            options[key] = value if VALID_OPTIONS.includes?(key)
          end

          values = [] of String
          terms.each do |term|
            parsed = KvTerm.parse(term)
            key = parsed["_raw_params"]?
            raise Error.new("Search key is required but was not found") unless key

            parsed.each do |name, value|
              next if name == "_raw_params"
              raise Error.new("'#{name}' is not a valid option") unless VALID_OPTIONS.includes?(name)
              options[name] = value
            end

            col = int_option(options, "col")
            keycol = int_option(options, "keycol")
            delimiter = options["delimiter"].to_s == "TAB" ? "\t" : options["delimiter"].to_s
            unless delimiter.size == 1
              raise Error.new("\"delimiter\" must be a 1-character string")
            end
            file = options["file"].to_s
            path = resolve.call(file)
            raise CsvMissingFileError.new(file) unless File.exists?(path)

            default = options["default"]?
            content = FileParseLookups.decode_csv_text(File.read(path), options["encoding"]?)
            if value = read_csv(content, key, delimiter, col, keycol)
              values << value
            elsif !default.nil?
              values << default
            end
          end
          values
        end

        private def int_option(options : Hash(String, String?), name : String) : Int32
          value = options[name].to_s
          unless number = value.to_i32?
            # Ansible's own config-type coercion failure, live-verified.
            raise Error.new(
              "Config '#{name}' for 'csvfile' lookup plugin from 'Direct' has an invalid value: " \
              "Invalid value provided for 'int': '#{value}'")
          end
          number
        end

        # csv.reader(dialect='excel') over the whole body (a quoted field
        # may span lines). A matched row's out-of-range col raises
        # IndexError, as real's read_csv does.
        private def read_csv(content : String, key : String, delimiter : String,
                             col : Int32, keycol : Int32) : String?
          parse_csv(content, delimiter).each do |row|
            next if row.empty?
            key_index = row_index(row, keycol) || raise Error.new("list index out of range")
            next unless row[key_index] == key
            value_index = row_index(row, col) || raise Error.new("list index out of range")
            return row[value_index]
          end
          nil
        end

        private def row_index(row : Array(String), index : Int32) : Int32?
          resolved = index < 0 ? row.size + index : index
          return nil if resolved < 0 || resolved >= row.size
          resolved
        end

        private def parse_csv(content : String, delimiter : String) : Array(Array(String)) # ameba:disable Metrics/CyclomaticComplexity
          delimiter_char = delimiter.chars.first?
          rows = [] of Array(String)
          row = [] of String
          field = [] of Char
          field_started = false
          in_quotes = false
          chars = content.gsub("\r\n", "\n").gsub('\r', "\n").chars
          index = 0
          while index < chars.size
            char = chars[index]
            if in_quotes
              if char == '"'
                if chars[index + 1]? == '"'
                  field << '"'
                  index += 2
                  next
                end
                in_quotes = false
                index += 1
                next
              end
              field << char
              index += 1
              next
            end

            if char == delimiter_char
              row << field.join
              field.clear
              field_started = false
              index += 1
            elsif char == '\n'
              if row.empty? && !field_started && field.empty?
                rows << [] of String
              else
                row << field.join
                rows << row
              end
              row = [] of String
              field.clear
              field_started = false
              index += 1
            elsif char == '"' && !field_started
              in_quotes = true
              field_started = true
              index += 1
            else
              field << char
              field_started = true
              index += 1
            end
          end
          unless !field_started && row.empty? && field.empty?
            row << field.join
            rows << row
          end
          rows
        end
      end

      module Ini
        extend self

        VALID_OPTIONS = {
          "type", "file", "section", "re", "encoding", "default",
          "case_sensitive", "allow_no_value", "allow_none", "interpolation",
        }

        # get_options() keys: the canonical names, so an inline
        # allow_none= (a docs ALIAS, not a real option key) is not
        # recognised by the plugin's own _parse_params - real hands it to
        # the preceding option's value instead, which then fails its
        # split('=').
        PARAM_KEYS = {
          "type", "file", "section", "re", "encoding", "default",
          "case_sensitive", "allow_no_value", "interpolation",
        }

        DEFAULTS = {
          "type"           => "ini",
          "file"           => "ansible.ini",
          "section"        => "global",
          "re"             => "False",
          "encoding"       => "utf-8",
          "default"        => "",
          "case_sensitive" => "False",
          "allow_no_value" => "False",
          "interpolation"  => "True",
        } of String => String?

        # lookup('ini', 'value section=section1 file=file.ini'): configparser
        # parses every file, every term contributes the option's value
        # (the `default` option when absent), and a vanished section or a
        # broken file fails the task with the parser's own message.
        def run(terms : Array(String), kwargs : Hash(String, String?), # ameba:disable Metrics/CyclomaticComplexity
                &resolve : String -> String) : Array(String?)
          options = DEFAULTS.dup
          kwargs.each do |key, value|
            if key == "allow_none"
              options["allow_no_value"] = value
            elsif VALID_OPTIONS.includes?(key)
              options[key] = value
            end
          end

          # configparser is built ONCE, before the term loop, from the
          # kwargs only: an inline allow_no_value= does NOT reach it (real
          # 2.21.6 quirk, live-verified), and the same parser keeps the
          # sections read by earlier terms.
          parser = ConfigParser.new(
            allow_no_value: boolean_option(options, "allow_no_value"),
            case_sensitive: boolean_option(options, "case_sensitive"),
            interpolation: boolean_option(options, "interpolation"))

          values = [] of String?
          terms.each do |term|
            key = term
            if term.includes?('=') || term.strip.includes?(' ')
              key = nil
              params = parse_term_params(term)
              params.each do |param|
                if param.includes?('=')
                  pieces = param.split('=')
                  if pieces.size != 2
                    raise Error.new(
                      "Could not use '#{param}' from #{FileParseLookups.python_list_repr(params)}: " \
                      "too many values to unpack (expected 2)")
                  end
                  name, value = pieces
                  unless PARAM_KEYS.includes?(name)
                    raise Error.new("'#{name}' is not a valid option.")
                  end
                  options[name] = value
                elsif key.nil?
                  key = param
                end
              end
              if key.nil?
                raise Error.new("No key to look up was provided as first term within string inline options: #{term}")
              end
            end

            type = options["type"].to_s
            unless type.in?("ini", "properties")
              raise InvalidTypeError.new(
                "Invalid value '#{type}' for config 'type' for 'ini' lookup plugin.",
                "Invalid value '#{type}' for config 'type' for 'ini' lookup plugin. " \
                "Valid values are: ini, properties")
            end
            section = options["section"].to_s
            prefix = ""
            if type == "properties"
              prefix = "[java_properties]\n"
              section = "java_properties"
              options["section"] = section
            end

            file = options["file"].to_s
            path = resolve.call(file)
            raise IniMissingFileError.new(file) unless File.exists?(path)

            # Real's loader is handed find_file_in_search_path's DWIM
            # result, which is absolute even for a playbook-level bare
            # filename, and its decode deprecation prints that path.
            content = prefix + FileParseLookups.decode_ini_text(
              File.read(path), options["encoding"]?, File.expand_path(path))
            begin
              parser.read(content)
            rescue ex : ConfigParser::DuplicateOptionError
              raise Error.new("Duplicate option in '#{file}': #{ex.message}")
            rescue ex : ConfigParser::Error
              raise Error.new(ex.message.to_s)
            end

            begin
              values.concat(get_value(parser, key, section, options))
            rescue ConfigParser::NoSectionError
              raise Error.new("No section '#{section}' in '#{file}'.")
            end
          end
          values
        end

        private def get_value(parser : ConfigParser, key : String, section : String,
                              options : Hash(String, String?)) : Array(String?)
          if boolean_option(options, "re")
            matcher = Regex.new(key)
            selected = [] of String?
            parser.items(section).each do |(option, value)|
              match = matcher.match(option)
              next unless match && match.begin(0) == 0
              selected << value
            end
            return selected
          end

          begin
            value = parser.get(section, key)
          rescue ConfigParser::NoOptionError
            # A None default is not appended either (real's caller only
            # appends a non-None value).
            default = options["default"]?
            return [] of String? if default.nil?
            return [default] of String?
          end
          return [] of String? if value.nil?
          [value] of String?
        end

        # The plugin's own _parse_params(): whitespace tokens, with any
        # token after an option belonging to it (multi-word values), and
        # the first plain token being the key to look up.
        private def parse_term_params(term : String) : Array(String)
          params = Hash(String, String).new("")
          keys = [] of String
          current_key = "key"
          term.split(/\s+/, remove_empty: true).each_with_index do |phrase, index|
            if phrase.includes?('=')
              PARAM_KEYS.each do |name|
                current_key = name if phrase.includes?("#{name}=")
              end
            end
            if index == 0 || params[current_key].empty?
              params[current_key] = phrase
              keys << current_key
            else
              params[current_key] += " " + phrase
            end
          end
          keys.map { |key| params[key] }
        end

        private def boolean_option(options : Hash(String, String?), name : String) : Bool
          case options[name]?.to_s.strip.downcase
          when "true", "yes", "1", "on", "t" then true
          else                                    false
          end
        end
      end

      # Python's repr() for a list of strings, which the plugin's
      # too-many-values error embeds.
      def self.python_list_repr(values : Array(String)) : String
        "[" + values.map { |value| ConfigParser.python_repr(value) }.join(", ") + "]"
      end

      # csvfile's `open(file, encoding=..., errors='strict')`: one
      # undecodable byte fails the task with CPython's own message.
      def self.decode_csv_text(bytes : String, encoding : String?) : String
        TextDecoding.decode_open_text(bytes.to_slice, encoding || "utf-8")
      rescue ex : TextDecoding::Error
        raise Error.new(ex.message.to_s)
      end

      # ini's DataLoader.get_text_file_contents: undecodable content is
      # escaped behind a deprecation instead of failing the task, and
      # utf-16 without a BOM falls back to the native byte order. The
      # deprecation names the RESOLVED path, as real's loader does.
      def self.decode_ini_text(bytes : String, encoding : String?, path : String) : String
        TextDecoding.decode_loader_text(bytes.to_slice, encoding || "utf-8", path)
      rescue ex : TextDecoding::Error
        raise Error.new(ex.message.to_s)
      end
    end
  end
end
