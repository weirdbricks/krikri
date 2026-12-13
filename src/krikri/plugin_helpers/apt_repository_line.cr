module Krikri
  module PluginHelpers
    # AptRepositoryLine - pure logic for normalizing an apt_repository
    # `repo:` line and deriving its default sources.list.d filename. No
    # I/O here - the plugin itself does the actual file reads/writes.
    module AptRepositoryLine
      VALID_SOURCE_TYPES = {"deb", "deb-src"}

      # One parsed sources.list line, in Ansible's own _parse terms:
      # `source` is the whitespace-collapsed deb/deb-src spec ("" for a
      # non-source line), `comment` the text after an inline '#', and
      # `enabled` false for a leading-'#' line.
      record ParsedLine, source : String, comment : String, enabled : Bool

      # Ansible's SourcesList#_parse: a leading '#' disables the line,
      # a later '#' (at index > 0) starts an inline comment that is cut
      # from the source, and the remainder validates only when its first
      # chunk is deb/deb-src.
      def self.parse_line(raw : String) : ParsedLine
        line = raw.strip
        enabled = true
        if line.starts_with?('#')
          enabled = false
          line = line[1..]
        end
        comment = ""
        if (hash = line.index('#')) && hash > 0
          comment = line[(hash + 1)..].strip
          line = line[0...hash]
        end
        source = line.strip
        unless source.empty?
          chunks = source.split
          source = chunks[0].in?(VALID_SOURCE_TYPES) ? chunks.join(' ') : ""
        end
        ParsedLine.new(source, comment, enabled)
      end

      # The stored form of a repo line, or nil when it is not a valid
      # deb/deb-src spec: real's _parse cuts an inline comment before
      # validating, so `deb ... # mine` is stored (and matched) without
      # its comment.
      def self.normalize(repo : String) : String?
        parsed = parse_line(repo)
        return nil unless parsed.enabled
        parsed.source.empty? ? nil : parsed.source
      end

      # The line text real's InvalidSource carries: the stripped input
      # with a single leading '#' removed but nothing else normalized
      # (`# deb ...` raises with a leading space, trailing comment
      # kept) - live-verified against 2.21.6.
      def self.invalid_line_text(repo : String) : String
        stripped = repo.strip
        stripped.starts_with?('#') ? stripped[1..] : stripped
      end

      # Replicates Ansible's own `_suggest_filename` exactly
      # (verified by reading apt_repository.py's actual source and
      # cross-checking output against a real Python re-implementation of
      # it, not assumed from docs): strip `[options]` and the
      # `scheme://` prefix, drop the deb/deb-src keyword(s), strip any
      # user:pass@ prefix from the first remaining token, then replace
      # every non-alphanumeric character with a space and join the words
      # with underscores.
      # Real's _suggest_filename indexes parts[0] unconditionally, so a
      # line with nothing left after the keyword is dropped (`deb`
      # alone) raises IndexError there; the plugin reproduces that
      # crash instead of inventing a ".list" name.
      def self.suggested_filename(normalized : String) : String
        line = normalize(normalized) || normalized
        line = line.gsub(/\[[^\]]+\]/, "")
        line = line.gsub(/\w+:\/\//, "")

        parts = line.split.reject { |part| VALID_SOURCE_TYPES.includes?(part) }
        raise IndexError.new("list index out of range") if parts.empty?

        first = strip_username_password(parts[0])
        cleanup_filename(first)
      end

      def self.strip_username_password(part : String) : String
        part.includes?('@') ? part.split('@', 2).last : part
      end

      # Resolves the actual sources.list.d file path an added repo line
      # lands in, replicating Ansible's own flow exactly
      # (apt_repository.py: an explicit `filename:` param goes through
      # `_suggest_filename` - which returns it VERBATIM and then
      # unconditionally appends `.list` - followed by `_expand_path`,
      # which passes anything containing '/' through as-is instead of
      # joining sources_dir). So `filename: keydb` ->
      # <sources_list_d>/keydb.list, but a full path like
      # `filename: /etc/apt/sources.list.d/keydb.list` (v0112358.
      # keydb_active_replication) intentionally lands at
      # /etc/apt/sources.list.d/keydb.list.LIST.LIST - i.e.
      # /etc/apt/sources.list.d/keydb.list.list: quirky, but exactly
      # what Ansible writes, and apt reads any *.list under
      # sources.list.d, so the repo IS live for apt. Found via
      # v0112358.keydb_active_replication, where joining the full-path
      # param under sources_list_d instead produced a nested
      # apt-never-reads path: `apt-get update` then exits 0 with no GPG
      # warning (the repo file is simply invisible to apt), the task
      # still reported changed/success, and the later
      # `apt: name=keydb` failed with "Unable to locate package keydb"
      # where Ansible's identical sequence installed it.
      def self.target_sources_path(filename_param : String?, filename_source : String, sources_list_d : String) : String
        if filename_param
          candidate = "#{filename_param}.list"
          return candidate if candidate.includes?('/')

          return File.join(sources_list_d, candidate)
        end

        File.join(sources_list_d, "#{suggested_filename(filename_source)}.list")
      end

      def self.cleanup_filename(source : String) : String
        source.gsub(/[^a-zA-Z0-9]/, " ").split.reject(&.empty?).join("_")
      end
    end
  end
end
