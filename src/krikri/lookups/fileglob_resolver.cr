require "../needle_lookup"
require "../task_executor/result_display"

module Krikri
  # ansible-core's fileglob lookup (plugins/lookup/fileglob.py): the
  # resolution rule behind `lookup('fileglob', ...)` and
  # `query('fileglob', ...)`. Real treats a term carrying a directory
  # component differently from a bare filename, and the difference is
  # observable:
  #
  # - dir term (`sub/*.conf`): the dirname is dwimmed through
  #   find_file_in_search_path(variables, 'files', dirname), i.e.
  #   DataLoader#path_dwim_relative_stack's candidate order over the
  #   task's search stack, and the FIRST EXISTING candidate wins. The
  #   basename is then globbed inside that one directory. A later stack
  #   entry with matching files never gets a look once an earlier
  #   directory exists but holds no match, and no directory anywhere
  #   means the term contributes nothing plus a stderr warning.
  # - bare name: `<p>/files/<term>` then `<p>/<term>` for each p of
  #   ansible_search_path, in that order, and the first ROOT whose glob
  #   yields a file wins.
  #
  # A previous version probed `<root>/files/<whole term>` then
  # `<root>/<whole term>` for every root regardless of the term shape, so
  # a `files/sub` directory that exists but matches nothing still fell
  # through to `<root>/sub` (issue #2797), and the bare-name roots were
  # role-first rather than the ansible_search_path order real walks.
  module FileglobResolver
    def self.matches(term : String, search_path : Array(String), role_path : String?, basedir : String) : Array(String)
      paths = search_path.empty? ? [role_path || basedir] : search_path
      term_file = File.basename(term)
      found_paths = [] of String

      if term.includes?('/')
        dirname = File.dirname(term)
        if resolved = resolve_dir(dirname, paths, basedir)
          found_paths << resolved
        else
          # find_file_in_search_path warns (ignore_missing=False, which
          # fileglob never sets) - live-verified vs 2.21.6 for a relative
          # AND for an absolute term whose directory does not exist.
          ResultDisplay.emit_display_warning(
            "Unable to find '#{dirname}' in expected paths (use -vvvvv to see paths)"
          )
        end
      else
        paths.each do |path|
          found_paths << File.join(path, "files")
          found_paths << path
        end
      end

      found_paths.each do |dir|
        next if dir.empty?
        found = glob_files(File.join(dir, term_file))
        return found unless found.empty?
      end
      [] of String
    end

    # path_dwim_relative_stack's result for one `files/<dirname>` lookup:
    # the first existing candidate, or nil when the whole stack misses.
    private def self.resolve_dir(dirname : String, paths : Array(String), basedir : String) : String?
      if dirname.starts_with?('/') || dirname.starts_with?('~')
        # An absolute/tilde source bypasses the stack entirely: real only
        # checks whether it exists.
        expanded = expand_home(dirname)
        return File.exists?(expanded) ? expanded : nil
      end
      Krikri::NeedleLookup.candidates(paths, basedir, "files", dirname).find { |candidate| File.exists?(candidate) }
    end

    private def self.expand_home(path : String) : String
      return File.expand_path(path) unless path.starts_with?('~')
      home = ENV["HOME"]? || Path.home.to_s
      rest = path[1..].lchop("/")
      File.expand_path(rest.empty? ? home : File.join(home, rest))
    end

    private def self.glob_files(pattern : String) : Array(String)
      # No sort: real returns glob.glob()'s raw readdir order, and an
      # isfile filter because the plugin drops directory matches.
      Dir.glob(pattern).select { |path| File.file?(path) }
    end
  end
end
