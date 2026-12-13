require "json"

module Krikri
  module PluginHelpers
    # Pure logic for community.general.zypper_repository (see
    # plugins/zypper_repository.cr for the module itself): the pieces that are
    # transcribed from a Python library rather than from the module's own flow,
    # so they can be pinned by a unit test instead of only through a live run.
    #
    # Three things live here, each mirroring a CPython behaviour the module
    # depends on:
    #   * distutils' LooseVersion comparison (get_zypper_version) - the module
    #     gates --priority and --gpgcheck on it;
    #   * configparser's read_file/items for the `.repo` half of the module, a
    #     subset covering every shape a zypper .repo file takes in practice;
    #   * Python's str() of a list of dicts, which is what the module's
    #     "More than one repo matched" failure interpolates.
    module ZypperRepository
      extend self

      # get_zypper_version falls back to LooseVersion("1.0") whenever
      # `zypper --version` cannot be believed; both flags the module gates on
      # are far above it, so that fallback simply disables them (with the
      # module's own warnings).
      FALLBACK_VERSION = "1.0"

      # The two version floors addmodify_repo checks (community.general
      # 12.5.0, comments quoting zypper's own changelog).
      PRIORITY_VERSION = "1.12.25"
      GPGCHECK_VERSION = "1.6.2"

      # distutils.version.LooseVersion's `>=`. LooseVersion splits on runs of
      # digits and on '.', drops the dots and compares the remaining parts
      # elementwise, so "1.14.42" > "1.12.25" (numeric) while "1.0" reports
      # below both floors. Python 3 raises TypeError when a numeric part meets
      # an alphabetic one; no zypper release is spelled that way, and raising
      # from a plugin would invent a crash real never prints, so those compare
      # as text instead.
      def version_at_least?(version : String, floor : String) : Bool
        compare_versions(version, floor) >= 0
      end

      # :nodoc:
      def compare_versions(left : String, right : String) : Int32
        a = loose_parts(left)
        b = loose_parts(right)
        a.size.times do |i|
          break if i >= b.size
          cmp = compare_part(a[i], b[i])
          return cmp unless cmp == 0
        end
        a.size <=> b.size
      end

      private def loose_parts(version : String) : Array(String)
        version.scan(/\d+|[a-zA-Z]+/).map(&.to_s)
      end

      private def compare_part(a : String, b : String) : Int32
        a_num = a.matches?(/\A\d+\z/)
        b_num = b.matches?(/\A\d+\z/)
        if a_num && b_num
          return a.to_big_i <=> b.to_big_i
        end
        a <=> b
      end

      # A .repo file, as the module's configparser reads it: the section names
      # in file order plus the merged items of each section.
      record RepoFile, sections : Array(String), items : Hash(String, Hash(String, String))

      # configparser.Error in all its flavours - the module answers every one
      # of them with the same "Invalid format, .repo file could not be parsed".
      class RepoFileParseError < Exception
      end

      # configparser.ConfigParser().read_file(StringIO(text)) followed by
      # .sections()/.items(section), for the shapes a zypper .repo file uses:
      # `[section]` headers, `key = value` or `key: value` entries, keys
      # lowercased (optionxform), `#`/`;` comment lines, blank lines, and
      # indented continuation lines. Inline comments are NOT stripped, matching
      # configparser's default. Raises RepoFileParseError where configparser
      # raises (strict duplicates, a key before any section, a line with no
      # delimiter).
      def parse_repo_file(text : String) : RepoFile # ameba:disable Metrics/CyclomaticComplexity
        items = Hash(String, Hash(String, String)).new
        sections = [] of String
        current = nil.as(String?)
        current_key = nil.as(String?)

        text.each_line(chomp: true) do |raw|
          line = raw.strip
          if line.empty? || line.starts_with?('#') || line.starts_with?(';')
            current_key = nil
            next
          end

          # An indented line continues the previous value (configparser joins
          # the continuation with "\n").
          if raw[0].whitespace? && !line.starts_with?('[')
            if (key = current_key) && (section = current)
              items[section][key] = "#{items[section][key]}\n#{line}"
              next
            end
          end

          if line.starts_with?('[') && line.ends_with?(']')
            header = line[1..-2].strip
            raise RepoFileParseError.new("duplicate section: #{header}") if items.has_key?(header)
            items[header] = Hash(String, String).new
            sections << header
            current = header
            current_key = nil
            next
          end

          index = delimiter_index(line)
          raise RepoFileParseError.new("source contains parsing errors") if index.nil?

          section = current
          raise RepoFileParseError.new("missing section header") if section.nil?

          key = line[0...index].strip.downcase
          value = line[(index + 1)..].strip
          items[section][key] = value
          current_key = key
        end

        RepoFile.new(sections, items)
      end

      # configparser's `delimiters` search: the first '=' or ':' in the line.
      private def delimiter_index(line : String) : Int32?
        eq = line.index('=')
        colon = line.index(':')
        return colon if eq.nil?
        return eq if colon.nil?
        eq < colon ? eq : colon
      end

      # Python's `str(list_of_dicts)`, which the multi-match failure message
      # interpolates: single-quoted keys and values, ", " separators, None for
      # a null URL attribute. Keys keep the dict's own order (the module builds
      # each repo dict from REPO_OPTS and appends "url" last).
      def python_list_of_dicts(repos : Array(Array({String, String?}))) : String
        rendered = repos.map do |repo|
          pairs = repo.map do |(key, value)|
            "#{python_str(key)}: #{value.nil? ? "None" : python_str(value)}"
          end
          "{#{pairs.join(", ")}}"
        end
        "[#{rendered.join(", ")}]"
      end

      # Python's repr() of a str, for this module's ASCII-ish values.
      def python_str(value : String) : String
        escaped = value.gsub('\\', "\\\\").gsub('\'', "\\'")
        "'#{escaped}'"
      end
    end
  end
end
