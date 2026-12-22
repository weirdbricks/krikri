require "set"

module Krikri
  module PluginHelpers
    # Python's configparser.RawConfigParser as ansible.builtin.yum_repository
    # uses it (strict=True, empty_lines_in_values=True, delimiters '='/':',
    # comment prefixes '#'/';', no inline comments, no interpolation).
    #
    # yum_repository reads the whole .repo file through it, mutates one
    # section, and then writes the file back out with the parser's own
    # writer - so byte parity needs BOTH of the parser's two views of the
    # same data, which differ on purpose:
    #
    # - #dump is the module's own diff payload (YumRepo.dump): sections and
    #   keys SORTED, values rendered raw (an embedded newline stays a bare
    #   newline), one blank line after each section. It is also what the
    #   module compares before/after to decide `changed`, which is why a
    #   hand-written file whose values already match reports changed: false
    #   even though a rewrite would normalize it.
    # - #content is configparser's write(): sections in INSERTION order
    #   (add_section appends, so a touched section moves to the end), keys in
    #   insertion order, comments/blank lines dropped, keys lowercased,
    #   `key = value` normalized, and an embedded newline rendered as a
    #   tab-indented continuation line.
    #
    # Not modelled: interpolation (RawConfigParser's is the identity),
    # allow_no_value (off, so a line without a delimiter is a parse error)
    # and non-UTF-8 files (Python decodes with the locale encoding and would
    # crash first).
    class YumRepoIni
      record Option, key : String, value : String

      # The parser's own exception surfaced to the module as an uncaught
      # crash; the message is configparser's exception text verbatim.
      class Error < Exception
      end

      DEFAULT_SECTION = "DEFAULT"

      class Section
        getter name : String
        getter options : Array(Option)

        def initialize(@name : String)
          @options = [] of Option
        end

        def set(key : String, value : String) : Nil
          if index = @options.index { |option| option.key == key }
            @options[index] = Option.new(key, value)
          else
            @options << Option.new(key, value)
          end
        end

        # configparser's public items(section): the DEFAULT keys first, then
        # this section's own, with the section's value winning.
        def merged_options(defaults : Array(Option)) : Array(Option)
          merged = defaults.dup
          @options.each do |option|
            if index = merged.index { |existing| existing.key == option.key }
              merged[index] = option
            else
              merged << option
            end
          end
          merged
        end
      end

      getter path : String
      getter sections : Array(Section)
      getter defaults : Array(Option)
      @defaults_section : Section

      def initialize(@path : String)
        @sections = [] of Section
        @defaults = [] of Option
        @defaults_section = Section.new(DEFAULT_SECTION)
      end

      def self.parse(content : String, path : String) : YumRepoIni
        ini = new(path)
        ini.parse_content(content)
        ini
      end

      def add_section(name : String) : Nil
        raise Error.new("Invalid section name: #{YumRepoIni.python_repr(name)}") if name == DEFAULT_SECTION
        return if @sections.any? { |section| section.name == name }

        @sections << Section.new(name)
      end

      def remove_section(name : String) : Nil
        @sections.reject! { |section| section.name == name }
      end

      def set(section_name : String, key : String, value : String) : Nil
        # configparser's `if not section or section == DEFAULT` - the empty
        # name lands in the defaults dict even though a `[]` section object
        # exists (that is the `name: ~` shape real writes as a [DEFAULT]
        # block plus an empty `[]` section).
        if section_name.empty? || section_name == DEFAULT_SECTION
          set_option(@defaults, key, value)
        elsif section = @sections.find { |candidate| candidate.name == section_name }
          section.set(key, value)
        end
      end

      # YumRepo.dump(): the module's diff payload and changed comparison.
      def dump : String
        String.build do |io|
          @sections.sort_by(&.name).each do |section|
            io << '[' << section.name << "]\n"
            section.merged_options(@defaults).sort_by(&.key).each do |option|
              io << option.key << " = " << option.value << '\n'
            end
            io << '\n'
          end
        end
      end

      # configparser.RawConfigParser.write(), the file's on-disk bytes.
      def content : String
        String.build do |io|
          unless @defaults.empty?
            io << "[DEFAULT]\n"
            @defaults.each { |option| write_option(io, option) }
            io << '\n'
          end
          @sections.each do |section|
            io << '[' << section.name << "]\n"
            section.options.each { |option| write_option(io, option) }
            io << '\n'
          end
        end
      end

      private def write_option(io : IO, option : Option) : Nil
        value = option.value.gsub("\r\n", "\n").gsub('\r', '\n').gsub('\n', "\n\t")
        io << option.key << " = " << value << '\n'
      end

      private def set_option(options : Array(Option), key : String, value : String) : Nil
        if index = options.index { |option| option.key == key }
          options[index] = Option.new(key, value)
        else
          options << Option.new(key, value)
        end
      end

      # One parse in progress: configparser's _ReadState (the open section,
      # the option whose value lines are still being collected, that option
      # line's indent, the strict-duplicate bookkeeping and the collected
      # ParsingErrors).
      private class ParseState
        getter errors = [] of {Int32, String}
        getter seen = Set({String, String}).new
        property current : Section?
        property option_key : String?
        property values : Array(String)?
        property indent_level : Int32 = 0
      end

      def parse_content(content : String) : Nil
        state = ParseState.new
        lineno = 0
        content.gsub("\r\n", "\n").gsub('\r', '\n').each_line(chomp: false) do |line|
          lineno += 1
          consume_line(state, line, lineno)
        end

        commit(state)
        raise Error.new(parsing_errors(state.errors)) unless state.errors.empty?
      end

      private def consume_line(state : ParseState, line : String, lineno : Int32) : Nil
        stripped = line.strip
        comment = stripped.starts_with?('#') || stripped.starts_with?(';')
        clean = comment ? "" : stripped

        if clean.empty?
          # A blank line inside a multi-line value becomes an empty line
          # (empty_lines_in_values); a comment line does not.
          state.values.try &.<<("") unless comment
          return
        end

        indent = line.size - line.lstrip.size
        if (pending = state.values) && indent > state.indent_level
          pending << clean
          return
        end

        state.indent_level = indent
        if header = clean.match(/\A\[(.+)\]/)
          commit(state)
          state.option_key = nil
          state.values = nil
          state.current = open_section(header[1], lineno)
        elsif (section = state.current).nil?
          raise Error.new(missing_section_header(lineno, line))
        else
          parse_option(state, section, clean, line, lineno)
        end
      end

      private def parse_option(state : ParseState, section : Section, clean : String, line : String,
                               lineno : Int32) : Nil
        unless match = clean.match(/\A(.*?)\s*(?:=|:)\s*(.*)\z/)
          # configparser keeps reading after a bogus line and raises every
          # collected ParsingError at the end of the file.
          state.errors << {lineno, line}
          return
        end

        key = match[1].rstrip.downcase
        if key.empty?
          state.errors << {lineno, line}
          return
        end

        if state.seen.includes?({section.name, key})
          raise Error.new(duplicate_option_message(section.name, key, lineno))
        end
        state.seen << {section.name, key}

        commit(state)
        state.option_key = key
        state.values = [match[2].strip]
      end

      private def commit(state : ParseState) : Nil
        key = state.option_key
        values = state.values
        section = state.current
        return unless key && values && section

        # configparser's _join_multiline_values: newline-joined, then the
        # whole value rstripped (trailing blank continuation lines vanish).
        set(section.name, key, values.join('\n').rstrip)
      end

      private def open_section(name : String, lineno : Int32) : Section
        return @defaults_section if name == DEFAULT_SECTION

        if @sections.any? { |section| section.name == name }
          raise Error.new(duplicate_section_message(name, lineno))
        end

        section = Section.new(name)
        @sections << section
        section
      end

      private def duplicate_section_message(name : String, lineno : Int32) : String
        "While reading from #{YumRepoIni.python_repr(@path)} [line #{lineno.to_s.rjust(2)}]: " \
        "section #{YumRepoIni.python_repr(name)} already exists"
      end

      private def duplicate_option_message(section : String, key : String, lineno : Int32) : String
        "While reading from #{YumRepoIni.python_repr(@path)} [line #{lineno.to_s.rjust(2)}]: " \
        "option #{YumRepoIni.python_repr(key)} in section #{YumRepoIni.python_repr(section)} already exists"
      end

      private def missing_section_header(lineno : Int32, line : String) : String
        "File contains no section headers.\nfile: #{YumRepoIni.python_repr(@path)}, line: #{lineno}\n" \
        "#{YumRepoIni.python_repr(line)}"
      end

      private def parsing_errors(errors : Array({Int32, String})) : String
        String.build do |io|
          io << "Source contains parsing errors: " << YumRepoIni.python_repr(@path)
          errors.each do |(lineno, line)|
            io << "\n\t[line " << lineno.to_s.rjust(2) << "]: " << YumRepoIni.python_repr(line)
          end
        end
      end

      # Python's repr() for a str, which configparser puts in every one of
      # its error messages: single quotes unless that would need escaping,
      # with \n/\r/\t/\\ and other control characters escaped.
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
              if char.printable?
                io << char
              else
                code = char.ord
                if code < 0x100
                  io << "\\x" << code.to_s(16).rjust(2, '0')
                elsif code < 0x10000
                  io << "\\u" << code.to_s(16).rjust(4, '0')
                else
                  io << "\\U" << code.to_s(16).rjust(8, '0')
                end
              end
            end
          end
          io << quote
        end
      end
    end
  end
end
