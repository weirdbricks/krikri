#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/stat_fields"
require "../src/krikri/plugin_helpers/find_mode_filter"
require "../src/krikri/plugin_helpers/python_path"
require "../src/krikri/plugin_helpers/python_fnmatch"
require "../src/krikri/plugin_helpers/python_pattern"
require "../src/krikri/plugin_helpers/python_codecs"
require "../src/krikri/plugin_helpers/text_file_io"

module Krikri
  # Find plugin - recursively searches for files/directories matching
  # criteria. Compatible with Ansible's ansible.builtin.find module.
  #
  # Supported parameters:
  # - paths: comma-separated list of directories to search (required)
  # - patterns: comma-separated shell globs (or regexes with use_regex)
  #   matched against the basename (default: match everything)
  # - excludes: comma-separated shell globs matched against the basename,
  #   filtered out even if a pattern matched
  # - use_regex: treat patterns/excludes as regexes instead of shell globs
  #   (default: false)
  # - file_type: file (default) | directory | link | any
  # - recurse: descend into subdirectories (default: false)
  # - depth: max levels to descend when recurse: true (default: unlimited)
  # - hidden: include dotfiles (default: false) - only an entry whose own
  #   basename starts with "." is filtered, so a hidden directory's
  #   contents are still matched (find.py's os.path.basename check)
  # - size: minimum size in bytes (or negative for "at most"); accepts a
  #   b/k/m/g/t unit suffix
  # - age: minimum age (or negative for "at most"), same sign convention
  #   as size; accepts an s/m/h/d/w unit suffix (default seconds)
  # - age_stamp: which timestamp age compares against - atime/ctime/mtime
  #   (default mtime)
  # - contains: a regex matched against a regular file's content -
  #   line-by-line, anchored at the start of each line (default), or
  #   anywhere in the whole file when read_whole_file: true. Only applies
  #   when file_type: file (Ansible's own restriction, not a scope
  #   cut here - verified against its actual source)
  # - read_whole_file: search the whole file for contains: instead of
  #   matching line-by-line (default: false)
  # - get_checksum / checksum_algorithm: as in the stat plugin (default:
  #   get_checksum false, matching Ansible's find default)
  #
  # - mode / exact_mode: filters matched files by permission bits -
  #   octal ("0644") or the chmod symbolic form - see
  #   `PluginHelpers::FindModeFilter`'s own doc comment for the full
  #   implementation (verified against the Ansible module's own
  #   `mode_filter`/`_symbolic_mode_to_octal` source, including its
  #   non-obvious non-exact "ANY requested bit present" semantics).
  # - limit: stops once this many matches are found. The walk reproduces
  #   os.walk's own ordering (see walk): per directory, its files then
  #   its subdirectories, descending depth-first only after the whole
  #   level has been emitted - Ansible's "shallowest directory first"
  #   match order, so a limit: cutoff picks the same matches real find
  #   does.
  #
  # - follow: descend into symlinked directories when recursing (default:
  #   false). Classification still uses lstat() regardless of follow (Ansible's own os.lstat() in its main loop), so a symlink-to-file
  #   still only matches file_type: link/any even with follow: true -
  #   follow only changes which directories are walked into (os.walk's
  #   own followlinks flag).
  # - encoding: the text encoding used when `contains:` reads a file's
  #   content for matching (e.g. latin-1; Ansible 2.17+'s
  #   contentfilter opens the file with `open(..., encoding=encoding)`).
  #   When not given, content is decoded with Python's default codec
  #   (UTF-8) strictly: an undecodable byte abandons the whole search
  #   path with real's "Failed to decode the file ..." encoding-error
  #   skip - it does not fall back to byte-wise matching. Encoding does
  #   NOT affect get_checksum - Ansible's digest_from_file hashes raw
  #   bytes regardless of encoding.
  #
  # Directory walk via Dir.each_child + native lstat()/hashlib-equivalent
  # checksums (BasePlugin#native_stat/#native_checksum) rather than
  # shelling to `find`/`stat`/`md5sum`/`sha1sum`/`sha256sum`/`readlink`
  # once per matched entry - matches Ansible's own find module,
  # which walks via Python's os.walk() and hashes via hashlib rather than
  # shelling out too. Measured ~150x faster over a 320-file tree with
  # checksums enabled than the previous shell-per-entry implementation.
  #
  # Read-only, never-`changed`, like stat.
  class FindPlugin < BasePlugin
    # Ansible's registered find result order (live-verified vs 2.19.11).
    private FIND_KEY_ORDER = %w[files changed msg matched examined skipped_paths]

    # A walked entry's upfront lstat outcome: the stat hash on success,
    # the failing errno otherwise. Real find lstats every entry before
    # filtering and turns a failure into a skipped entry (see match).
    private alias EntryStat = Hash(String, JSON::Any)? | Errno

    # An error raised while matching one entry that real find catches at
    # the search-path level and turns into a skipped path plus warning:
    # an unknown/undecodable encoding, an invalid regex or mode, or a
    # checksum read failure. collect_matches records the exception's
    # str() verbatim in skipped_paths and warns about the TOP search path.
    class SkipPathError < Exception; end

    # A contains: decode failure (see raise_decode_error).
    class UnknownEncoding < SkipPathError; end

    # A directory-listing error Ansible's handle_walk_errors does NOT swallow
    # (anything but EPERM/EACCES/ENOENT): real re-raises it out of
    # os.walk into the per-search-path handler, which records the TOP
    # search path (not the failing subdirectory) and warns about it.
    class WalkError < SkipPathError; end

    # ansible.builtin.find's argument_spec aliases, in declaration order.
    # Resolved at construction by BasePlugin#resolve_param_aliases!, so a
    # singular path:/pattern:/exclude: or checksum alias reaches every
    # read below as its canonical key.
    PARAM_ALIASES = {
      "paths"              => ["name", "path"],
      "patterns"           => ["pattern"],
      "excludes"           => ["exclude"],
      "checksum_algorithm" => ["checksum", "checksum_algo"],
    }

    def initialize(config : JSON::Any)
      super(config)
      @alias_warnings = compute_alias_warnings
      resolve_param_aliases!(PARAM_ALIASES)
    end

    @alias_warnings : Array(String)

    # ansible.builtin.find's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.find). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[read_whole_file recurse hidden follow get_checksum use_regex exact_mode]
    end

    # Bundles every filter/output option parsed from @params once, rather
    # than threading a dozen separate arguments through execute/mch -
    # what pushed execute's own cyclomatic complexity over ameba's
    # threshold once age/contains joined the existing pattern/size/type
    # filters.
    private record Options,
      patterns : Array(String),
      excludes : Array(String),
      use_regex : Bool,
      file_type : String,
      recurse : Bool,
      depth : Int32?,
      hidden : Bool,
      size_filter : String?,
      age_filter : String?,
      age_stamp : String,
      contains : String?,
      read_whole_file : Bool,
      get_checksum : Bool,
      algorithm : String,
      now : Float64,
      mode : String?,
      exact_mode : Bool,
      limit : Int32?,
      follow : Bool,
      encoding : String?,
      umask : Int32

    def execute : PluginResult
      attach_alias_warnings(execute_impl)
    end

    # AnsibleModule's _handle_aliases warn()s "Both option <canonical> and
    # its alias <alias> are set." for each alias key that sees the canonical
    # key already present - including a canonical key an EARLIER alias in
    # the same list just populated (paths: + path: + name: warns name then
    # path). The warnings ride every result: success, fail_json and the
    # module's own body failures alike.
    private def compute_alias_warnings : Array(String)
      warnings = [] of String
      PARAM_ALIASES.each do |canonical, aliases|
        canonical_seen = @params.has_key?(canonical)
        aliases.each do |alias_name|
          next unless @params.has_key?(alias_name)
          warnings << "Both option #{canonical} and its alias #{alias_name} are set." if canonical_seen
          canonical_seen = true
        end
      end
      warnings
    end

    private def attach_alias_warnings(result : PluginResult) : PluginResult
      return result if @alias_warnings.empty?

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = existing.map { |entry| entry.as_s? || entry.to_s }
      merged = @alias_warnings + texts
      result.extra["warnings"] = JSON::Any.new(merged.map { |text| JSON::Any.new(text) })
      result
    end

    private def execute_impl : PluginResult
      validate_bool_params!
      paths_param = @params["paths"]?
      unless paths_param
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: paths")
      end

      # find.py's one module-body type guard (after AnsibleModule setup):
      # `if params['mode'] and not isinstance(params['mode'], str)`. A
      # falsy non-string (0, false, None, empty container) passes and later
      # behaves as "no mode"; a truthy one fails before any path is walked.
      if failure = mode_non_string_failure
        return failure
      end

      # paths are type='list', elements='path': check_type_path runs
      # expanduser(expandvars(value)) on every element before os.path.isdir.
      paths = parse_list_param("paths", paths_param, keep_empty: true).map do |path|
        expand_tilde(expand_dollar_vars(path))
      end

      patterns = if raw = @params["patterns"]?
                   parse_list_param("patterns", raw, keep_empty: true)
                 else
                   [] of String
                 end
      excludes = if raw = @params["excludes"]?
                   parse_list_param("excludes", raw, keep_empty: true)
                 else
                   [] of String
                 end
      mode_param = @params["mode"]?
      native_mode = non_string_param("mode")
      mode = if native_mode && native_falsy?(native_mode)
               nil
             elsif mode_param.nil? || mode_param.empty? || explicit_null_param?("mode")
               nil
             else
               mode_param
             end
      options = Options.new(
        patterns: patterns,
        excludes: excludes,
        use_regex: true?(@params["use_regex"]?, default: false),
        file_type: @params["file_type"]? || "file",
        recurse: true?(@params["recurse"]?, default: false),
        depth: @params["depth"]?.try(&.to_i?),
        hidden: true?(@params["hidden"]?, default: false),
        size_filter: @params["size"]?,
        age_filter: @params["age"]?,
        age_stamp: @params["age_stamp"]? || "mtime",
        contains: @params["contains"]?,
        read_whole_file: true?(@params["read_whole_file"]?, default: false),
        get_checksum: true?(@params["get_checksum"]?, default: false),
        algorithm: @params["checksum_algorithm"]? || "sha1",
        now: Time.utc.to_unix_f,
        mode: mode,
        exact_mode: true?(@params["exact_mode"]?, default: true),
        limit: @params["limit"]?.try(&.to_i?),
        follow: true?(@params["follow"]?, default: false),
        encoding: @params["encoding"]?,
        umask: mode ? PluginHelpers::FindModeFilter.current_umask : 0o022,
      )

      if error = checksum_algorithm_choice_error(options.algorithm)
        return PluginResult.new(changed: false, failed: true, msg: error)
      end

      # Ansible's find fails the whole module when `age:` or `size:`
      # doesn't parse ("banana" etc.); it does NOT silently drop the
      # filter and return unfiltered matches.
      if (age = options.age_filter) && parse_age(age).nil?
        return PluginResult.new(changed: false, failed: true, msg: "failed to process age", age: age)
      end
      if (size = options.size_filter) && parse_size(size).nil?
        return PluginResult.new(changed: false, failed: true, msg: "failed to process size", size: size)
      end
      if (limit = options.limit) && limit <= 0
        return PluginResult.new(changed: false, failed: true, msg: "limit cannot be #{limit} (use None for unlimited)")
      end

      files, examined, skipped_paths, warnings, limited = collect_matches(paths, options)

      extra = warnings.empty? ? nil : warnings
      msg = if extra
              "Not all paths examined, check warnings for details"
            elsif limited
              "Limit of matches reached"
            else
              "All paths examined"
            end

      if extra
        return PluginResult.new(
          changed: false,
          failed: false,
          msg: msg,
          examined: examined,
          matched: files.size,
          files: files,
          skipped_paths: skipped_paths,
          warnings: extra,
          key_order: FIND_KEY_ORDER
        )
      end

      PluginResult.new(
        changed: false,
        failed: false,
        msg: msg,
        examined: examined,
        matched: files.size,
        files: files,
        skipped_paths: skipped_paths,
        key_order: FIND_KEY_ORDER
      )
    end

    private def native_falsy?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil     then true
      when Bool    then !raw
      when Int64   then raw == 0
      when Float64 then raw == 0.0
      when String  then raw.empty?
      when Array   then raw.empty?
      when Hash    then raw.empty?
      else              false
      end
    end

    # A truthy natively-typed mode: parameter fails find.py's
    # isinstance(str) guard with Python's class name in the message.
    private def mode_non_string_failure : PluginResult?
      native = non_string_param("mode")
      return nil unless native
      type_name = case raw = native.raw
                  when Bool
                    return nil unless raw
                    "bool"
                  when Int64
                    return nil if raw == 0
                    "int"
                  when Float64
                    return nil if raw == 0.0
                    "float"
                  when Array
                    return nil if raw.empty?
                    "list"
                  when Hash
                    return nil if raw.empty?
                    "dict"
                  else
                    return nil
                  end
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'mode' is not a string and conversion is not allowed, value is of type #{type_name}")
    end

    private def collect_matches(paths : Array(String), options : Options) : {Array(JSON::Any), Int32, Hash(String, JSON::Any), Array(String), Bool}
      files = [] of JSON::Any
      examined = 0
      skipped_paths = {} of String => JSON::Any
      warnings = [] of String
      limited = false

      paths.each do |search_path|
        unless Dir.exists?(search_path)
          why = "'#{search_path}' is not a directory"
          skipped_paths[search_path] = JSON::Any.new(why)
          warnings << "Skipped '#{search_path}' path due to this access issue: #{why}\n"
          next
        end

        begin
          stopped = false
          walk_each(search_path, search_path, options, skipped_paths) do |listing|
            examined += listing.entries.size
            listing.entries.each do |entry_path, stat_or_errno|
              fsname = PluginHelpers::PythonPath.normpath(entry_path)
              next if depth_excluded?(real_depth(fsname, search_path), options)
              next if !options.hidden && hidden_path?(fsname)
              if stat_or_errno.is_a?(Errno)
                text = errno_text(fsname, stat_or_errno)
                skipped_paths[fsname] = JSON::Any.new(text)
                warnings << "Skipped entry '#{fsname}' due to access issue: #{text}"
                next
              end
              stat_hash = stat_or_errno.as?(Hash(String, JSON::Any)) || next
              if matched = match(fsname, stat_hash, options)
                files << JSON::Any.new(matched)
              end
              # Real find.py checks len(filelist) == limit after EVERY
              # object that passed depth/hidden/lstat (matched or not) and
              # breaks the walk for this search path, setting the msg. On
              # the next search path the check fires again after its first
              # such entry, so a first non-match stops immediately while a
              # first match can overshoot the limit (live-verified vs
              # 2.21.6).
              if (limit = options.limit) && files.size == limit
                limited = true
                stopped = true
                break
              end
            end
            !stopped
          end
        rescue ex : SkipPathError | PluginHelpers::FindModeFilter::SymbolicModeError
          message = ex.message.to_s
          skipped_paths[search_path] = JSON::Any.new(message)
          warnings << "Skipped '#{search_path}' path due to this access issue: #{message}\n"
          next
        end
      end

      {files, examined, skipped_paths, warnings, limited}
    end

    # `paths:`/`patterns:`/`excludes:` accept Ansible's comma-separated
    # string idiom, while a real list (a YAML list or a whole-value
    # `{{ list_var }}` template) arrives natively marked. Real's
    # check_type_list only comma-splits a STRING; a JSON-looking string
    # such as `["/tmp"]` is one literal path, never a decoded array. It
    # also does NOT strip whitespace or drop blank entries from either
    # form - `patterns: ""` is [""] (matches nothing) while an omitted
    # patterns is [] (defaults to *), and `patterns: "*.txt, *.log"` keeps
    # the leading space on the second pattern (live-verified vs 2.21.6).
    private def parse_list_param(key : String, raw : String, keep_empty : Bool = true) : Array(String)
      if native = non_string_param(key)
        return list_from_native(native)
      end

      unless quoted_string_param?(key)
        # Legacy string-only wire (direct plugin callers): a bracketed
        # JSON array still decodes to its members. A playbook value that
        # was a quoted/templated string carries the quoted marker instead.
        trimmed = raw.strip
        if trimmed.starts_with?('[') && trimmed.ends_with?(']')
          parsed = begin
            Array(String).from_json(trimmed)
          rescue
            nil
          end
          return parsed if parsed
        end
      end

      entries = raw.split(",")
      keep_empty ? entries : entries.reject(&.empty?)
    end

    # check_type_list + elements='str'/'path' applied to a native value:
    # a list keeps its members (no comma split, no strip), a scalar is one
    # member, None stringifies to '' like check_type_str.
    private def list_from_native(native : JSON::Any) : Array(String)
      case raw = native.raw
      when Array
        raw.map { |item| list_scalar_text(item) }
      when String
        raw.split(",")
      when Nil
        [""]
      else
        [list_scalar_text(native)]
      end
    end

    private def list_scalar_text(value : JSON::Any) : String
      case raw = value.raw
      when String then raw
      when Bool   then raw ? "True" : "False"
      when Nil    then ""
      else             raw.to_s
      end
    end

    # Returns the stat hash for entry_path if it passes every filter, nil
    # otherwise. stat_or_errno is the entry's upfront lstat outcome (see
    # EntryStat).
    private def match(fsname : String, stat_hash : Hash(String, JSON::Any), options : Options) : Hash(String, JSON::Any)?
      # os.path.normpath's result is what real find reports (and what its
      # depth arithmetic/checksum/contains calls use), not the raw walk path.
      stat_hash["path"] = JSON::Any.new(fsname)
      basename = File.basename(fsname)
      case options.file_type
      when "any"
        return nil unless matches_patterns?(basename, options.patterns, options.use_regex)
        return nil if excluded?(basename, options)
        return nil unless matches_age?(stat_hash, options)
        return nil unless matches_mode?(stat_hash, options)
        if stat_hash["isreg"].as_bool && options.get_checksum
          add_checksum(stat_hash, fsname, options.algorithm)
        end
        return nil unless matches_size?(stat_hash, options.size_filter)
      when "directory"
        return nil unless stat_hash["isdir"].as_bool
        return nil unless matches_patterns?(basename, options.patterns, options.use_regex)
        return nil if excluded?(basename, options)
        return nil unless matches_age?(stat_hash, options)
        return nil unless matches_mode?(stat_hash, options)
      when "file"
        return nil unless stat_hash["isreg"].as_bool
        return nil unless matches_patterns?(basename, options.patterns, options.use_regex)
        return nil if excluded?(basename, options)
        return nil unless matches_age?(stat_hash, options)
        return nil unless matches_size?(stat_hash, options.size_filter)
        return nil unless matches_contains?(fsname, options.contains, options.read_whole_file, options.encoding)
        return nil unless matches_mode?(stat_hash, options)
        add_checksum(stat_hash, fsname, options.algorithm) if options.get_checksum
      when "link"
        return nil unless stat_hash["islnk"].as_bool
        return nil unless matches_patterns?(basename, options.patterns, options.use_regex)
        return nil if excluded?(basename, options)
        return nil unless matches_age?(stat_hash, options)
        return nil unless matches_mode?(stat_hash, options)
      else
        return nil
      end

      stat_hash.delete("exists")
      stat_hash.delete("block_size")
      stat_hash.delete("device_type")

      reorder_stat_owners_after_ctime(stat_hash)
    end

    private def excluded?(basename : String, options : Options) : Bool
      !options.excludes.empty? && matches_patterns?(basename, options.excludes, options.use_regex)
    end

    private def matches_mode?(stat_hash : Hash(String, JSON::Any), options : Options) : Bool
      mode = options.mode
      return true if mode.nil? || mode.empty?
      PluginHelpers::FindModeFilter.matches?(stat_hash["mode"].as_s.to_i(8), mode, options.exact_mode, options.umask)
    end

    # The stat field table is shared with the stat module, whose shape keeps
    # gr_name/pw_name at the tail; real find's per-file dicts instead place
    # them immediately after ctime, so find alone reorders rather than
    # disturbing the shared table's own order.
    private def reorder_stat_owners_after_ctime(stat_hash : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      gr_name = stat_hash["gr_name"]?
      pw_name = stat_hash["pw_name"]?
      return stat_hash unless stat_hash["ctime"]? && gr_name && pw_name

      ordered = Hash(String, JSON::Any).new
      stat_hash.each do |key, value|
        next if key == "gr_name" || key == "pw_name"
        ordered[key] = value
        if key == "ctime"
          ordered["gr_name"] = gr_name
          ordered["pw_name"] = pw_name
        end
      end
      ordered
    end

    # One os.walk yield: a root's listing (its files then its dirs, the
    # order real find iterates).
    private record Listing, entries : Array(Tuple(String, EntryStat))

    # find's own `if params['depth']:` gate: an unset OR ZERO depth is no
    # limit at all (Python's falsiness), a negative one excludes every
    # entry.
    private def depth_filter(options : Options) : Int32?
      depth = options.depth
      return nil if depth.nil? || depth.zero?
      depth
    end

    private def depth_excluded?(depth : Int32, options : Options) : Bool
      limit = depth_filter(options)
      !limit.nil? && depth > limit
    end

    # find.py's exact depth arithmetic, on the NORMALIZED fsname against
    # the raw search path: `int(fsname.count('/')) - int(wpath.count('/')) + 1`
    # where wpath = npath.rstrip('/') + '/'. Relative/odd search paths
    # therefore shift the numbering the way real does (a "." search path
    # puts top-level entries at depth 0).
    private def real_depth(fsname : String, search_path : String) : Int32
      wpath = search_path.rstrip('/') + "/"
      fsname.count('/') - wpath.count('/') + 1
    end

    # Walks search_path yielding one Listing per directory in os.walk's
    # top-down depth-first order. The block returns false to stop the walk
    # (limit reached). Lazy rather than building the whole array first:
    # real os.walk does not visit directories past a limit/mid-path error,
    # and an eager walk would record/deepen through skipped paths real
    # never reaches. Unreadable directories are recorded silently via
    # handle_walk_errors (only EPERM/EACCES/ENOENT; others re-raise as the
    # per-search-path WalkError).
    private def walk_each(dir : String, search_path : String, options : Options, skipped_paths : Hash(String, JSON::Any), &block : Listing -> Bool) : Bool
      files = [] of Tuple(String, EntryStat)
      dirs = [] of Tuple(String, EntryStat)

      Dir.each_child(dir) do |child|
        child_path = File.join(dir, child)
        stat_or_errno = native_stat_ex(child_path, false)
        if walk_dir_group?(stat_or_errno, child_path)
          dirs << {child_path, stat_or_errno}
        else
          files << {child_path, stat_or_errno}
        end
      end

      return false unless block.call(Listing.new(files + dirs))

      return true unless options.recurse
      limit = depth_filter(options)
      dirs.each do |child_path, stat_or_errno|
        stat = stat_or_errno.as?(Hash(String, JSON::Any)) || next
        next unless stat["isdir"].as_bool || options.follow
        if limit
          child_depth = real_depth(PluginHelpers::PythonPath.normpath(child_path), search_path)
          next if child_depth > limit
        end
        return false unless walk_each(child_path, search_path, options, skipped_paths, &block)
      end
      true
    rescue ex : File::Error
      case ex.os_error
      when Errno::EACCES, Errno::EPERM, Errno::ENOENT
        skipped_paths[dir] = JSON::Any.new(os_error_text(dir, ex))
        true
      else
        raise WalkError.new(os_error_text(dir, ex))
      end
    end

    # os.walk sorts every listed entry into its `dirs` or `files` bucket
    # via entry.is_dir(), which FOLLOWS symlinks (see walk: real find
    # iterates files + dirs), so a symlink pointing at a directory belongs
    # in the dirs group even when follow: false stops it being walked
    # into. An entry whose lstat failed has no type at all and scandir
    # leaves it in the files bucket, so it keeps its position there.
    private def walk_dir_group?(stat_or_errno : EntryStat, path : String) : Bool
      stat = stat_or_errno.as?(Hash(String, JSON::Any)) || return false
      stat["isdir"].as_bool || (stat["islnk"].as_bool && File.directory?(path))
    end

    # Python's OSError str(): "[Errno 13] Permission denied: '/path'".
    private def errno_text(path : String, errno : Errno) : String
      "[Errno #{errno.value}] #{errno.message}: '#{path}'"
    end

    private def os_error_text(path : String, ex : File::Error) : String
      if errno = ex.os_error
        "[Errno #{errno.value}] #{errno.message}: '#{path}'"
      else
        "[Errno 0] #{ex.message}: '#{path}'"
      end
    end

    # find.py's own filter is `os.path.basename(fsname).startswith('.')`:
    # only the entry's OWN name counts, so a hidden directory is dropped as
    # a match while its contents (/a/.git/config) are still walked and
    # matched.
    private def hidden_path?(entry_path : String) : Bool
      File.basename(entry_path).starts_with?(".")
    end

    private def matches_patterns?(basename : String, patterns : Array(String), use_regex : Bool) : Bool
      return true if patterns.empty?

      if use_regex
        patterns.any? do |pattern|
          compile_python_regex(pattern, anchored: true).matches?(basename)
        end
      else
        patterns.any? { |pattern| PluginHelpers::PythonFnmatch.matches?(basename, pattern) }
      end
    end

    # Compiles a pattern the way Python's re would, turning an invalid
    # pattern into find's per-search-path skip with re.error's wording.
    private def compile_python_regex(pattern : String, anchored : Bool) : Regex
      scan = PythonPattern.scan(pattern)
      if err = scan.error
        raise SkipPathError.new(err)
      end
      begin
        Regex.new(scan.translated)
      rescue ex : Regex::Error | ArgumentError
        raise SkipPathError.new(PythonPattern.python_pcre_error(ex.message || "", scan))
      end
      source = anchored ? "\\A(?:#{scan.translated})" : scan.translated
      begin
        Regex.new(source)
      rescue ex : Regex::Error | ArgumentError
        raise SkipPathError.new(PythonPattern.python_pcre_error(ex.message || "", scan))
      end
    end

    private def matches_size?(stat_hash : Hash(String, JSON::Any), size_filter : String?) : Bool
      return true unless size_filter
      # sizefilter only ever runs on a REGULAR file: find.py's file_type=any
      # branch gates it on S_ISREG, and the directory/link branches never
      # call it at all.
      return true unless stat_hash["isreg"].as_bool

      threshold = parse_size(size_filter)
      return true unless threshold

      actual = stat_hash["size"].as_i64
      threshold < 0 ? actual <= threshold.abs : actual >= threshold
    end

    # Parses Ansible's size syntax: optional leading '-' (meaning "at most"
    # instead of "at least"), digits, optional b/k/m/g/t unit suffix.
    private def parse_size(spec : String) : Int64?
      match = spec.match(/^(-?\d+)([bkmgt]?)$/i)
      return nil unless match

      value = match[1].to_i64
      multiplier = case match[2].downcase
                   when "k" then 1024_i64
                   when "m" then 1024_i64 ** 2
                   when "g" then 1024_i64 ** 3
                   when "t" then 1024_i64 ** 4
                   else          1_i64
                   end
      value * multiplier
    end

    # Same sign convention as size: positive age means "at least this old"
    # (now - timestamp >= age), negative means "at most this old"
    # (now - timestamp <= abs(age)) - verified against Ansible's own
    # find.py agefilter() source, not guessed from the docs' prose.
    private def matches_age?(stat_hash : Hash(String, JSON::Any), options : Options) : Bool
      age_filter = options.age_filter
      return true unless age_filter

      age = parse_age(age_filter)
      return true unless age

      timestamp = stat_hash[options.age_stamp]?.try(&.as_f) || stat_hash["mtime"].as_f
      elapsed = options.now - timestamp
      age >= 0 ? elapsed >= age.abs : elapsed <= age.abs
    end

    # Parses Ansible's age syntax: optional leading '-' (meaning "at most"
    # instead of "at least"), digits, optional s/m/h/d/w unit suffix
    # (default seconds) - verified against find.py's own
    # `^(-?\d+)(s|m|h|d|w)?$` regex and seconds_per_unit table.
    private def parse_age(spec : String) : Int64?
      match = spec.downcase.match(/^(-?\d+)(s|m|h|d|w)?$/)
      return nil unless match

      value = match[1].to_i64
      multiplier = case match[2]?
                   when "m" then 60_i64
                   when "h" then 3600_i64
                   when "d" then 86400_i64
                   when "w" then 604800_i64
                   else          1_i64
                   end
      value * multiplier
    end

    # contains: only applies to regular files (Ansible's own
    # restriction: "Works only when file_type is file" - the caller
    # already gates this on file_type == "file"). read_whole_file: false
    # (the default) matches line-by-line, anchored at the start of each
    # line - Python's re.match() semantics, which \A (not multiline ^)
    # replicates in Crystal's PCRE-based Regex; read_whole_file: true
    # searches anywhere in the whole file content (Python's re.search()).
    # A read failure (permission denied, a regex that can't compile, etc.)
    # is treated as no match, same as Ansible's own broad `except
    # Exception: pass` around this - but a DECODE failure is not one:
    # real opens the file as text (see read_decoded) and lets the decode
    # error abandon the whole search path, so it propagates out of here.
    private def matches_contains?(path : String, contains : String?, read_whole_file : Bool, encoding : String?) : Bool
      return true if contains.nil?

      if read_whole_file
        regex = compile_python_regex(contains, anchored: false)
        !!(read_decoded(path, encoding) =~ regex)
      else
        anchored = compile_python_regex(contains, anchored: true)
        any_line_matches?(path, encoding, anchored)
      end
    rescue File::Error
      false
    end

    # `contains:`'s own file reading. Real find.py opens the file as
    # text (`open(fsname, encoding=encoding)`) - with no explicit
    # encoding: that is Python's default codec (UTF-8 on every Linux
    # environment ansible-core's modules run in) at its default strict
    # error handling, so an undecodable byte raises UnicodeDecodeError,
    # which contentfilter converts into the per-search-path skip
    # (raise_decode_error below). krikri previously read such files as
    # raw bytes and matched latin-1-style instead, silently matching
    # through files real refuses to read at all (issue #893: a git
    # object file warned on real's stderr while krikri stayed silent).
    #
    # Encoding affects ONLY this path: get_checksum hashes raw bytes
    # via digest_from_file regardless of encoding.
    private def read_decoded(path : String, encoding : String?) : String
      raw = File.read(path)
      unless encoding
        raise_decode_error(path, encoding) unless raw.valid_encoding?
        return raw
      end
      unless PythonCodecs.known?(encoding)
        raise UnknownEncoding.new("unknown encoding: #{encoding}")
      end

      case normalize_encoding(encoding)
      when "UTF-8"
        raise_decode_error(path, encoding) unless raw.valid_encoding?
        raw
      when "ASCII"
        raise_decode_error(path, encoding) unless raw.ascii_only?
        raw
      when "ISO-8859-1"
        raw.bytes.map(&.chr).join
      else
        text, failure = PluginHelpers::TextFileIO.decode(raw.to_slice, encoding)
        raise_decode_error(path, encoding) if failure
        text
      end
    end

    # Line-by-line contains: matching. The strict codecs (default/UTF-8,
    # ASCII) reproduce real's decode timing below; latin-1 and the exotic
    # codecs cannot produce a decode error here (latin-1 accepts every
    # byte, the exotic path skips invalid ones), so they simply iterate
    # the decoded text's lines.
    private def any_line_matches?(path : String, encoding : String?, anchored : Regex) : Bool
      if encoding.nil? || {"UTF-8", "ASCII"}.includes?(normalize_encoding(encoding))
        return any_strict_line_matches?(path, encoding, anchored)
      end
      read_decoded(path, encoding).each_line(chomp: false).any?(&.matches?(anchored))
    end

    # Real's TextIOWrapper decodes the file in 8192-byte chunks
    # (io.TextIOWrapper._CHUNK_SIZE) and yields lines only from chunks
    # that decoded whole: an undecodable byte anywhere in a chunk makes
    # the whole chunk fail before ANY of its lines is yielded, while a
    # match from an earlier, fully-decoded chunk is returned before the
    # bad chunk is ever read. Reproduced closed-form: the first
    # undecodable byte pins the first bad chunk; only lines terminating
    # before that chunk's start may match; reaching the bad chunk raises
    # the per-search-path skip (a sequence truncated at EOF errors the
    # same way - its start byte sits in the final chunk).
    private CHUNK_SIZE = 8192

    private def any_strict_line_matches?(path : String, encoding : String?, anchored : Regex) : Bool
      content = File.read(path)
      ascii = !encoding.nil? && normalize_encoding(encoding) == "ASCII"
      if bad = first_decode_error(content, ascii)
        limit = (bad // CHUNK_SIZE) * CHUNK_SIZE
        unless limit.zero?
          # Every byte before the first undecodable one decoded clean,
          # and a sequence cut at the boundary holds only continuation
          # bytes (all >= 0x80), so the terminated lines inside the
          # prefix are clean text; the unterminated tail is not yielded
          # by real either - its newline needs the bad chunk decoded
          # first.
          content.byte_slice(0, limit).each_line(chomp: false) do |line|
            next unless line.ends_with?('\n') || line.ends_with?('\r')
            return true if line.matches?(anchored)
          end
        end
        raise_decode_error(path, encoding)
      end
      content.each_line(chomp: false).any?(&.matches?(anchored))
    end

    # The byte offset of the first byte Python's strict decoder rejects -
    # the UTF-8 codec's rules (stray continuation bytes, overlong forms,
    # surrogate halves and > U+10FFFF sequences are all errors), or plain
    # 7-bit ASCII bounds for encoding: ascii - nil when everything
    # decodes.
    private def first_decode_error(content : String, ascii : Bool) : Int32?
      size = content.bytesize
      if ascii
        i = 0
        while i < size
          return i if content.byte_at(i) >= 0x80
          i += 1
        end
        return nil
      end

      i = 0
      while i < size
        lead = content.byte_at(i)
        if lead < 0x80
          i += 1
          next
        end
        span, lo, hi = case lead
                       when 0xC2..0xDF then {2, 0x80, 0xBF}
                       when 0xE0       then {3, 0xA0, 0xBF}
                       when 0xE1..0xEC then {3, 0x80, 0xBF}
                       when 0xED       then {3, 0x80, 0x9F}
                       when 0xEE..0xEF then {3, 0x80, 0xBF}
                       when 0xF0       then {4, 0x90, 0xBF}
                       when 0xF1..0xF3 then {4, 0x80, 0xBF}
                       when 0xF4       then {4, 0x80, 0x8F}
                       else                 return i
                       end
        return i if i + span > size
        return i unless lo <= content.byte_at(i + 1) <= hi
        (2...span).each do |offset|
          return i unless 0x80 <= content.byte_at(i + offset) <= 0xBF
        end
        i += span
      end
      nil
    end

    # contentfilter's UnicodeDecodeError conversion (ansible-core 2.21.6):
    # 'Failed to decode the file <repr(fsname)> with encoding: <encoding>',
    # where the default encoding is named "<locale codec> (Python default)".
    private def raise_decode_error(path : String, encoding : String?) : NoReturn
      shown = encoding || "#{preferred_encoding} (Python default)"
      raise UnknownEncoding.new("Failed to decode the file #{python_str_repr(path)} with encoding: #{shown}")
    end

    # locale.getpreferredencoding(False).lower(). Linux Python runs in
    # UTF-8 mode for the C/POSIX/unset locales, and any *.UTF-8 locale
    # resolves to the same codec.
    private def preferred_encoding : String
      locale = ENV["LC_ALL"]? || ENV["LC_CTYPE"]? || ENV["LANG"]?
      return "utf-8" if locale.nil? || locale.empty? || locale == "C" || locale == "POSIX"
      code = if dot = locale.index('.')
               locale[(dot + 1)..]
             else
               locale
             end
      code = code.downcase
      code.in?("utf-8", "utf8") ? "utf-8" : code
    end

    # CPython's repr() of a str (single quotes preferred, double when the
    # text holds a single quote and no double quote).
    private def python_str_repr(text : String) : String
      quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
      escaped = String.build do |io|
        text.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # Accepts Python's codec alias spellings ("latin-1", "utf8", "us-ascii")
    # as Ansible's `open(encoding=...)` does - Crystal's iconv-based
    # set_encoding only knows the canonical names ("ISO-8859-1", "UTF-8",
    # "ASCII"), so the common lowercase aliases are mapped across.
    private def normalize_encoding(name : String) : String
      case name.downcase
      when "latin-1", "latin1", "iso8859-1", "iso_8859-1" then "ISO-8859-1"
      when "utf-8", "utf8"                                then "UTF-8"
      when "us-ascii", "ascii"                            then "ASCII"
      else                                                     name
      end
    end

    private def add_checksum(stat_hash : Hash(String, JSON::Any), path : String, algorithm : String) : Nil
      stat_hash["checksum"] = JSON::Any.new(native_checksum(path, algorithm))
    rescue ex : File::Error
      # digest_from_file returns None for a path that vanished between
      # lstat and open (result checksum: null); any other OSError (e.g.
      # permission denied) escapes contentfilter's loop in real find and
      # abandons the whole search path. The filename in that OSError is
      # the bytes object open() was handed (os.path.realpath(b_filename)),
      # hence the b'...' repr.
      resolved = begin
        File.realpath(path)
      rescue
        path
      end
      unless File.exists?(resolved)
        stat_hash["checksum"] = JSON::Any.new(nil)
        return
      end
      errno = ex.os_error
      detail = if e = errno
                 "[Errno #{e.value}] #{e.message}: b#{python_str_repr(resolved)}"
               else
                 "[Errno 0] #{ex.message}: b#{python_str_repr(resolved)}"
               end
      raise SkipPathError.new(detail)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::FindPlugin.new(config)
plugin.run
