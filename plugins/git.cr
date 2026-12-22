#!/usr/bin/env crystal

require "json"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  # Git plugin - clones/updates a git repository
  # Compatible with Ansible's ansible.builtin.git module
  #
  # Parameters:
  #   repo (required): repository URL (or local path / file:// URL)
  #   dest (required unless clone: no): where to clone/update it
  #   version (default "HEAD"): branch, tag, or commit sha to check out
  #   update (default yes): fetch + update an already-cloned repo
  #   force (default no): discard local changes when checking out
  #   depth: shallow-clone depth
  #   remote (default "origin"): remote name used for clone/fetch
  #   refspec: extra refspec fetched before checkout
  #   key_file: SSH private key used via GIT_SSH_COMMAND
  #   ssh_opts: extra ssh options passed via GIT_SSH_COMMAND
  #   accept_hostkey (default no): StrictHostKeyChecking=no in the ssh options
  #   accept_newhostkey (default no): StrictHostKeyChecking=accept-new variant
  #   executable: path to the git binary to use
  #   clone (default yes): clone when dest has no repo yet; when no, only
  #     reports the remote head (ls-remote) and never clones
  #   recursive (default yes): clone/update submodules
  #   single_branch (default no): --single-branch clone
  #   bare (default no): clone as a bare repo
  #   separate_git_dir: place the git dir outside the working tree
  #   umask: octal umask applied around git operations
  #   reference: local reference/alternate repo passed to clone --reference
  #   track_submodules (default no): submodule update --remote
  #   verify_commit (default no): GPG-verify the checked-out commit/tag
  #   gpg_allowlist (list, alias gpg_whitelist): acceptable signing key
  #     fingerprints for verify_commit
  #   archive: create a tar/zip archive of the checked-out tree
  #   archive_prefix: path prefix inside the archive (requires archive)
  #
  # Validation mirrors AnsibleModule: separate_git_dir/bare and
  # accept_hostkey/accept_newhostkey are mutually exclusive; archive_prefix
  # requires archive.
  class GitPlugin < BasePlugin
    # ansible.builtin.git's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.git). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[accept_hostkey accept_newhostkey bare clone force recursive single_branch
        track_submodules update verify_commit]
    end

    # git.py's argument_spec declares repo: with aliases=['name'], and
    # AnsibleModule's _handle_aliases copies a `name:` spelling over the
    # canonical key before the module body reads a single param - so a task
    # that spells it `name:` clones (live-verified vs 2.21.6; krikri
    # answered "Missing required parameter: repo").
    PARAM_ALIASES = {"repo" => ["name"]}

    def initialize(config : JSON::Any)
      super(config)
      resolve_param_aliases!(PARAM_ALIASES)
    end

    @git_path : String = "git"
    @cmd_prefix : String = ""
    @repo : String = ""
    @version : String = "HEAD"
    @remote : String = "origin"
    @bare : Bool = false
    @force : Bool = false
    @depth : String?
    @refspec : String?
    @reference : String?
    @separate_git_dir : String?
    @gpg_allowlist : Array(String) = [] of String
    # git.py's clone() module.warn()s (BEFORE running the clone) when a
    # depth: comes with a version only a full fetch can reach (commit
    # sha), and AnsibleModule appends collected warnings to whichever
    # payload the module finally exits with - a failure included (issue
    # #279, baztian.git: real ansible prints the [WARNING] line, krikri
    # printed nothing). git.py's fetch() itself warns nothing under
    # depth: - it just falls back to a full fetch - so the update path
    # must never add it, leaving the second run silent. The
    # accept_newhostkey warning below is collected the same way.
    @warnings : Array(String) = [] of String
    # ssh_supports_acceptnewhostkey()'s answer, probed once in main()'s
    # order (see #preflight_ssh).
    @ssh_acceptnew : Bool = true

    # run_command(..., check_rc=True) in git.py: a non-zero exit from the
    # ls-remote branch/tag probes ends the module with basic.py's own
    # {cmd, rc, stdout, stderr, msg=stderr.rstrip()} failure.
    class CheckRcFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super("check_rc failure")
      end
    end

    # git.py's get_head_branch() ends with `branch.startswith('-')` on
    # head_splitter()'s return, which is None whenever the head ref file
    # is missing or empty. A `git clone --depth 1 --branch <tag>` leaves
    # a detached HEAD and no refs/remotes/<remote>/HEAD, so the module's
    # next run over that checkout dies inside the uncaught AttributeError
    # - before the fetch/checkout it was computing the refspec for.
    # Issue #1828 (tobias_richter.netdata, mrlesmithjr.netdata
    # install.yml's clone task on the warm re-run) had krikri skip the
    # refspec and report "Already up to date" where ansible failed.
    class HeadBranchUnreadable < Exception
    end

    def execute : PluginResult
      result = begin
        execute_checked
      rescue ex : CheckRcFailure
        ex.result
      rescue HeadBranchUnreadable
        head_branch_crash
      rescue ex : RepoPathInvalid
        repo_path_failure(ex.details)
      end
      # AnsibleModule collects module.warn() texts and appends them to
      # whichever payload the module exits with, so a failure after a warn
      # carries them too.
      attach_warnings(result)
    end

    # get_repo_path()'s ValueError, which both main() and get_head_branch()
    # turn into this fail_json: a dest whose .git is a pointer file that
    # does not name an existing directory. krikri used to fall through to a
    # clone, so the task failed with git's own "destination path already
    # exists" instead (live-verified vs 2.21.6).
    class RepoPathInvalid < Exception
      getter details : String

      def initialize(@details : String)
        super("invalid repo path")
      end
    end

    # fail_json(msg=..., details=str(ex), exception=ex): the exception's
    # own text is what ansible-core 2.21 appends to the msg in the [ERROR]
    # block ("<msg>: <exception>"), so it rides the `exception` key too -
    # PluginManager projects the registered `exception` back to real's
    # placeholder and hands the text to the display.
    private def repo_path_failure(details : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: REPO_PATH_INVALID_MSG,
        details: details, exception: details)
    end

    REPO_PATH_INVALID_MSG = "Current repo does not have a valid reference to a separate Git dir or it refers to the invalid path"

    # Ansible's module loader catches the AttributeError and hands the
    # controller ansible-core 2.21's module-crash result: the fatal dump
    # repeats the "Task failed: Module failed: ..." brief py_module's
    # recovered uncaught exceptions use.
    private def head_branch_crash : PluginResult
      detail = "'NoneType' object has no attribute 'startswith'"
      result = PluginResult.module_crash(detail)
      result.extra["_ansible_module_exception"] = JSON::Any.new(true)
      result
    end

    private def raise_check_rc(argv : Array(String), r) : NoReturn
      raise CheckRcFailure.new(check_rc_result(argv, r))
    end

    # run_command(..., check_rc=True): basic.py's own failure - msg is the
    # bare rstripped stderr, never a "Failed to ..." label, and cmd/rc/
    # stdout/stderr (plus the *_lines the controller derives from them)
    # all ride along. git.py hands run_command an argv LIST, so the
    # reported cmd is basic.py's _clean_args: every element through
    # Python's shlex.quote, joined by single spaces.
    private def check_rc_result(argv : Array(String), r) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: r[:stderr].rstrip,
        cmd: reported_cmd(argv), rc: r[:exit_code],
        stdout: r[:stdout], stdout_lines: r[:stdout].lines.map(&.chomp),
        stderr: r[:stderr], stderr_lines: r[:stderr].lines.map(&.chomp))
    end

    # basic.py's _clean_args: shlex.quote per argv element, space-joined.
    private def reported_cmd(argv : Array(String)) : String
      ([git_bin] + argv).map { |arg| python_quote(arg) }.join(" ")
    end

    # Python's shlex.quote (posix). A safe token stays bare; anything else
    # is single-quoted with `'"'"'` for an embedded quote - NOT the
    # equivalent `'\''` shell spelling, because this text is only ever
    # REPORTED (real renders it through Python, so the bytes have to
    # match).
    private def python_quote(value : String) : String
      return "''" if value.empty?
      return value unless value.matches?(/[^A-Za-z0-9_@%+=:,.\/-]/)

      "'#{value.gsub("'", %('"'"'))}'"
    end

    # git.py's own `module.fail_json(msg=..., stdout=out, stderr=err,
    # rc=rc)` failure sites: the msg is the module's own wording and the
    # command's output travels in the sibling keys, never appended to the
    # message. `cmd` is emitted only by the sites that pass one in
    # git.py; those hand fail_json the argv LIST they built, so it comes
    # out as a JSON array, NOT basic.py's _clean_args joined string.
    private def fail_with_output(msg : String, r, cmd : Array(String)? = nil) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: msg,
        rc: r[:exit_code], stdout: r[:stdout], stdout_lines: r[:stdout].lines.map(&.chomp),
        stderr: r[:stderr], stderr_lines: r[:stderr].lines.map(&.chomp))
      result.extra["cmd"] = JSON::Any.new(cmd.map { |a| JSON::Any.new(a) }) if cmd
      result
    end

    # git.py's `fail_json(msg="Failed to %s: %s %s" % (label, out, err))`
    # with no other kwargs - set_remote_url()'s shape: out and err are
    # concatenated INTO the message, and nothing else rides along (no
    # cmd, no rc, no stdout/stderr siblings).
    private def fail_msg_only(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # The argv Ansible reports in `cmd` for a switch_version() command:
    # git resolved to its absolute path (module.get_bin_path('git', True)
    # / the executable: value) followed by the argv exactly as git.py
    # built it as a LIST. krikri's own execution goes through `-C <dest>`,
    # which real instead expresses as run_command's cwd=, so that never
    # appears here.
    private def reported_argv(argv : Array(String)) : Array(String)
      [git_bin] + argv
    end

    # The single-quoted text krikri actually executes for an argv git.py
    # built as a LIST. The REPORTED `cmd` is not this: basic.py's
    # _clean_args renders the same argv through Python's shlex.quote (see
    # #reported_cmd), whose embedded-quote spelling differs, so the two
    # renderings are kept apart.
    private def render_argv(argv : Array(String)) : String
      argv.map { |arg| sq(arg) }.join(" ")
    end

    # Ansible resolves the git binary up front
    # (`module.params['executable'] or module.get_bin_path('git', True)`)
    # at the very top of main(), BEFORE the dest/separate_git_dir
    # checks. With no `executable:` given and no git anywhere on PATH
    # (plus the sbin dirs get_bin_path also searches) it fails with
    # get_bin_path's own ValueError text - and that failure wins over
    # the dest-required failure which follows it.
    private def preflight_git_path : PluginResult?
      return nil if @params["executable"]?
      return nil if git_on_path?

      PluginResult.new(changed: false, failed: true,
        msg: "Failed to find required executable \"git\" in paths: #{search_paths.join(":")}")
    end

    # git.py's main() then probes the binary with git_version()'s
    # `<git> --version`, right after the dest checks and before any repo
    # work. Two consequences this mirrors:
    #
    #  * A missing/unusable `executable:` never reaches a real git
    #    command at all - basic.py's run_command Popen raises OSError
    #    and its handler fail_jsons with rc=ex.errno (2 ENOENT, 13
    #    EACCES), msg "Error executing command." and the `<git>
    #    --version` cmd. Reported here as the module failure it is,
    #    rather than as the downstream ls-remote/clone fallout.
    #  * git_version() yields None when the probe fails or its banner
    #    does not parse, which clone() then hard-fails on for
    #    single_branch: and separate_git_dir:.
    #
    # Verified against ansible-playbook 2.19.11 (missing path, a
    # non-executable file, a directory, a bare name not on PATH, a PATH
    # without git at all, and a working non-git binary as executable:).
    private def preflight_git_version : PluginResult?
      path = @git_path
      return nil unless @params["executable"]?

      # Popen raises for a name it cannot exec at all; a bare name that
      # is not on PATH raises the same ENOENT as a missing path.
      if errno = exec_errno(path)
        return PluginHelpers::RunCommandFailure.exec_failure_detail(path, errno, "#{path} --version")
      end

      r = remote_exec("#{Shell.single_quote(path)} --version")
      version = nil.as(Regex::MatchData?)
      if r[:exit_code] == 0
        version = /git version (?<version>.+)$/.match(r[:stdout])
      end
      return nil if version && version["version"]?

      # git_version() came back None (non-zero rc, or a banner that does
      # not parse). Only clone()'s single_branch:/separate_git_dir: paths
      # treat that as fatal.
      if true?(@params["single_branch"]?) || @params["separate_git_dir"]?
        return PluginResult.new(changed: false, failed: true,
          msg: "Cannot find git executable at #{path}")
      end
      nil
    end

    # PATH entries get_bin_path searches, in its own order: PATH first,
    # then the sbin dirs (only those that exist).
    #
    # The PATH is the MODULE process's, which a task's `environment:`
    # replaces before the module starts (issue #1992, the same reading
    # BasePlugin#missing_executable_search_paths does): the plugin process's
    # own ENV is the pre-environment one, so a task that prepends a directory
    # - lfit.python-install's `PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'`
    # - must report that directory too (issue #2249).
    private def search_paths : Array(String)
      paths = (task_environment.try(&.["PATH"]?) || ENV["PATH"]? || "").split(':').reject(&.empty?)
      ["/sbin", "/usr/sbin", "/usr/local/sbin"].each do |dir|
        paths << dir if Dir.exists?(dir) && !paths.includes?(dir)
      end
      paths
    end

    private def git_on_path? : Bool
      search_paths.any? { |dir| File::Info.executable?(File.join(dir, "git")) && !File.directory?(File.join(dir, "git")) }
    end

    # The errno Popen would raise for *path*, or nil when it is
    # executable. Mirrors POSIX exec semantics: a name with no slash is
    # searched on PATH; a directory or a non-executable file is EACCES.
    private def exec_errno(path : String) : Int32?
      candidates = path.includes?("/") ? [path] : search_paths.map { |dir| File.join(dir, path) }
      return 2 if candidates.none? { |candidate| File.exists?(candidate) }
      return 13 if candidates.all? { |candidate| File.directory?(candidate) || !File::Info.executable?(candidate) }
      nil
    end

    private def execute_checked : PluginResult
      validate_bool_params!
      if violation = validate_param_rules
        return violation
      end

      repo = @params["repo"]?
      return missing_param("repo") unless repo
      repo = expand_tilde(repo)
      # Ansible force-converts path-based repos to file:// so depth:
      # (which requires a protocol) works on local clones.
      repo = "file://#{repo}" if repo.starts_with?("/")
      @repo = repo

      # git.py resolves the git binary (executable: or get_bin_path) before
      # its umask check and the dest checks - see #preflight_git_path and
      # #validate_umask.
      if preflight = preflight_git_path
        return preflight
      end

      # main() registers the accept_newhostkey ssh options (and probes ssh)
      # right after resolving git_path, before its umask check.
      if preflight = preflight_ssh
        return preflight
      end

      if violation = validate_umask
        return violation
      end

      # type=path options reach the module expanduser/expandvars'd, and
      # main() then takes os.path.abspath(dest) - everything dest appears
      # in (the local-modifications messages, the archive details) is the
      # absolute path. An empty dest is falsy in Ansible, i.e. absent.
      dest = @params["dest"]?.try { |path| path_param(path).presence }.try { |path| File.expand_path(path) }
      allow_clone = @params["clone"]?.nil? || true?(@params["clone"]?)
      if dest.nil? && allow_clone
        return PluginResult.new(changed: false, failed: true,
          msg: "the destination directory must be specified unless clone=no")
      end

      @version = @params["version"]? || "HEAD"
      @remote = @params["remote"]? || "origin"
      update = @params["update"]?.nil? || true?(@params["update"]?)
      @force = true?(@params["force"]?)
      @bare = true?(@params["bare"]?)
      recursive = @params["recursive"]?.nil? || true?(@params["recursive"]?)
      single_branch = true?(@params["single_branch"]?)
      track_submodules = true?(@params["track_submodules"]?)
      verify_commit = true?(@params["verify_commit"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)
      @depth = normalized_depth
      @refspec = @params["refspec"]?
      @reference = @params["reference"]?
      @separate_git_dir = @params["separate_git_dir"]?.try { |path| File.expand_path(path_param(path)) }
      archive = @params["archive"]?.try { |path| path_param(path) }
      archive_prefix = @params["archive_prefix"]?
      @gpg_allowlist = parse_string_list(@params["gpg_allowlist"]? || @params["gpg_whitelist"]?)
      @git_path = @params["executable"]?.try { |path| path_param(path) } || "git"
      @cmd_prefix = build_command_prefix

      # main()'s dest block: get_repo_path() rejects a .git pointer file
      # naming no directory (raising RepoPathInvalid), then
      # relocate_repo() moves the git dir when separate_git_dir: points
      # somewhere else. Both run BEFORE git_version()'s probe.
      repo_path = dest.try { |dest_path| repo_path_of(dest_path) }
      relocated_from = nil.as(String?)
      if (known_path = repo_path) && (sep = @separate_git_dir) && !@bare && dir_exists?(known_path) && sep != known_path
        return PluginResult.new(changed: false, failed: true,
          msg: "Separate-git-dir path #{sep} already exists.") if File.exists?(sep)
        # Check mode still books changed=True here, though the later
        # check-mode update branch recomputes it; the move itself only
        # happens in a real run, and the module carries on either way
        # (krikri used to exit with a "Would relocate" result).
        relocated_from = known_path
        unless check_mode
          FileUtils.mv(known_path, sep)
          File.write(File.join(dest.to_s, ".git"), "gitdir: #{sep}")
          repo_path = sep
        end
      end

      # git.py's git_version() probe runs right after the dest checks and
      # before any repo work - see #preflight_git_version.
      if preflight = preflight_git_version
        return preflight
      end

      existing = repo_path.try { |git_dir| path_exists?(File.join(git_dir, "config")) } || false

      before : String? = nil
      local_mods = false
      remote_url_changed : Bool? = nil
      local_mods_msg = nil.as(String?)

      if !existing
        if check_mode || !allow_clone
          # Ansible does an ls-remote here instead of touching dest.
          # The cloning context (dest is nil) makes get_remote_head use the
          # repo URL directly instead of trying to read a local HEAD.
          head = get_remote_head(nil, @repo, @version)
          # result.update(before=None) ran in main() before any branch, so
          # this exit carries before: null.
          result = PluginResult.new(changed: true, failed: false, before: nil, after: head,
            key_order: RESULT_KEY_ORDER)
          # A clone reports no `before`, so git.py's get_diff only names the
          # commit it would check out (issue #2083).
          result.diff = get_diff(nil, head, nil)
          return result
        end
        return missing_param("dest") unless dest
        if fail = do_clone(dest, single_branch)
          return fail
        end
      elsif !update
        d = dest || return missing_param("dest")
        before = current_commit(d)
        if archive
          if check_mode
            return PluginResult.new(changed: true, failed: false, before: before, after: before,
              key_order: RESULT_KEY_ORDER)
          end
          ar = create_archive(d, archive, archive_prefix)
          return ar if ar.failed?
          return PluginResult.new(changed: (relocated_from.nil? ? false : true) || ar.changed?, failed: false,
            before: before, after: before, key_order: RESULT_KEY_ORDER)
        end
        return PluginResult.new(changed: !relocated_from.nil?, failed: false,
          before: before, after: before, key_order: RESULT_KEY_ORDER)
      else
        d = dest || return missing_param("dest")
        before = current_commit(d)
        local_mods = has_local_mods(d)
        if local_mods
          unless @force
            return PluginResult.new(changed: false, failed: true,
              msg: "Local modifications exist in the destination: #{d} (force=no).", before: before)
          end
          unless check_mode
            r = run_git("reset --hard HEAD", d)
            # reset() is run_command(..., check_rc=True) in git.py.
            return check_rc_result(["reset", "--hard", "HEAD"], r) unless r[:exit_code] == 0
            # main() books this message on the reset it actually ran, and
            # it is the result's ONLY msg - no "Repository updated" rides
            # after it.
            local_mods_msg = "Local modifications exist in the destination: #{d}"
          end
        end

        if check_mode
          remote_url = get_remote_url(d)
          remote_url_changed = remote_url.try { |url| !same_repo_location?(url, @repo) }
          head = get_remote_head(d, @remote, @version)
          result = PluginResult.new(changed: before != head || (remote_url_changed == true), failed: false,
            before: before, remote_url_changed: remote_url_changed, after: head,
            key_order: RESULT_KEY_ORDER)
          result.diff = get_diff(before, head, d)
          return result
        end

        sur = set_remote_url(d)
        if fail = sur[:fail]
          return fail
        end
        remote_url_changed = sur[:changed]

        if fail = fetch_repo(d)
          return fail
        end
      end

      d = dest || return missing_param("dest")

      unless @bare
        if fail = switch_version(d, verify_commit)
          return fail
        end
      end

      submodules_changed = false
      if recursive && !@bare
        changed, probe_fail = submodules_probe(d, track_submodules)
        if probe_fail
          return probe_fail
        end
        submodules_changed = changed
        if submodules_changed
          if fail = submodule_update(d, track_submodules)
            return fail
          end
        end
      end

      archive_changed = false
      if archive
        ar = create_archive(d, archive, archive_prefix)
        return ar if ar.failed?
        archive_changed = ar.changed?
      end

      after = current_commit(d)
      changed = (before != after) || local_mods || submodules_changed ||
                (remote_url_changed == true) || !relocated_from.nil? || archive_changed
      # git.py's success result carries no msg at all except the one main()
      # books on a local-modifications reset - krikri used to append its
      # own "Cloned repository"/"Repository updated"/"Already up to date".
      result = PluginResult.new(changed: changed, failed: false, msg: local_mods_msg || "",
        before: before, after: after, key_order: RESULT_KEY_ORDER)
      # Only the update branches set it (main() seeds no such key), and the
      # check-mode branch can leave it None when git cannot report the URL.
      unless remote_url_changed.nil?
        result.extra["remote_url_changed"] = JSON::Any.new(remote_url_changed)
      end
      if from = relocated_from
        result.extra["git_dir_before"] = JSON::Any.new(from)
        result.extra["git_dir_now"] = JSON::Any.new(@separate_git_dir.to_s)
      end
      result.extra["submodules_changed"] = JSON::Any.new(true) if submodules_changed
      result.diff = get_diff(before, after, d)
      result
    end

    # git.py's success result dict, in main()'s insertion order: changed is
    # seeded first, relocate_repo() adds the git_dir pair, result.update(
    # before=None) then before, the update branch adds remote_url_changed,
    # the submodule block adds submodules_changed, and after is set last
    # (before the diff, which #to_json appends as an unlisted key). Absent
    # keys are skipped, so one list serves every success path.
    RESULT_KEY_ORDER = ["changed", "git_dir_before", "git_dir_now", "before",
                        "remote_url_changed", "submodules_changed", "after"]

    # AnsibleModule argument validation: mutually_exclusive pairs and
    # required_by (both presence-based, not truthiness-based - and
    # required_by alone reads a None value as absent, the shared rule in
    # Krikri.required_by_error).
    private def validate_param_rules : PluginResult?
      if @params["separate_git_dir"]? && @params["bare"]?
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: separate_git_dir|bare")
      end
      if @params["accept_hostkey"]? && @params["accept_newhostkey"]?
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: accept_hostkey|accept_newhostkey")
      end
      if msg = required_by_error({"archive_prefix" => ["archive"]})
        return PluginResult.new(changed: false, failed: true, msg: msg)
      end
      nil
    end

    # git.py validates umask: in main() AFTER the git binary is resolved
    # (so a task whose umask is bad AND whose git is missing reports the
    # missing binary first) and BEFORE the dest checks.
    private def validate_umask : PluginResult?
      if params_any = @config["params"]?
        if raw_umask = params_any["umask"]?
          # A parser-marked non-string YAML literal (NON_STRING_PARAM_PREFIX)
          # rides the raw wire as a prefixed STRING - Ansible's
          # isinstance(umask, string_types) sees the native int/float and
          # fails "umask must be defined as a quoted octal integer", so the
          # marker must decode to its native value before the str check,
          # never pass as the marker text.
          marked_native = raw_umask.as_s?.try { |text| Krikri.non_string_scalar(text) }
          if marked_native || !raw_umask.raw.is_a?(String)
            return PluginResult.new(changed: false, failed: true,
              msg: "umask must be defined as a quoted octal integer")
          end
          if @params["umask"]?.try { |value| value.to_i?(8).nil? }
            # git.py: fail_json(msg="umask must be an octal integer",
            # details=to_text(e)) - Python's int(x, 8) ValueError text
            return PluginResult.new(changed: false, failed: true,
              msg: "umask must be an octal integer",
              details: "invalid literal for int() with base 8: '#{@params["umask"]?}'")
          end
        end
      end
      nil
    end

    # git.py reads depth: as an int and tests `if depth:`, so a literal 0
    # (or -0) is Python-falsy: no --depth is passed anywhere and the clone
    # is a full one. krikri used to hand git "--depth 0", which git
    # rejects ("depth 0 is not a positive number") where real succeeds.
    private def normalized_depth : String?
      raw = @params["depth"]?
      return nil unless raw
      return nil if raw.to_i?(10) == 0

      raw
    end

    # Builds the shell prefix applied to every git command: the umask for
    # operations that create files, plus the GIT_SSH_COMMAND export used by
    # git for ssh:// repos (Ansible's set_git_ssh_env).
    private def build_command_prefix : String
      prefix = ""
      if u = @params["umask"]?
        prefix = "umask #{sq(u.strip)}; "
      end

      accept_hostkey = true?(@params["accept_hostkey"]?)
      accept_newhostkey = true?(@params["accept_newhostkey"]?)
      key_file = @params["key_file"]?.try { |k| path_param(k) }

      opts = @params["ssh_opts"]?
      if accept_hostkey && !opts.try(&.includes?("StrictHostKeyChecking=no")) &&
         !opts.try(&.includes?("StrictHostKeyChecking=accept-new"))
        opts = opts ? "#{opts} -o StrictHostKeyChecking=no" : "-o StrictHostKeyChecking=no"
      end
      if accept_newhostkey && @ssh_acceptnew
        if !opts.try(&.includes?("StrictHostKeyChecking=no")) &&
           !opts.try(&.includes?("StrictHostKeyChecking=accept-new"))
          opts = opts ? "#{opts} -o StrictHostKeyChecking=accept-new" : "-o StrictHostKeyChecking=accept-new"
        end
      end
      # git.py's set_git_ssh_env starts from $GIT_SSH_OPTS + the task's
      # ssh_opts and always sets GIT_SSH_COMMAND, even with no ssh options:
      # BatchMode=yes is what keeps ssh from trying ssh-askpass on a
      # host-key/passphrase prompt and adding an extra stderr line.
      env_opts = ENV["GIT_SSH_OPTS"]?
      merged = if opts && env_opts
                 "#{env_opts} #{opts}"
               else
                 opts || env_opts || ""
               end
      merged += " -o BatchMode=yes" unless merged.includes?("BatchMode=yes")
      if key_file
        merged += " -i #{key_file}"
        merged += " -o IdentitiesOnly=yes" unless merged.includes?("IdentitiesOnly=yes")
      end
      full_cmd = ENV["GIT_SSH"]? || ENV["GIT_SSH_COMMAND"]? || "ssh"
      full_cmd += " #{merged}" unless merged.empty?
      "#{prefix}export GIT_SSH_COMMAND=#{sq(full_cmd)}; "
    end

    # Ansible proves `ssh -o StrictHostKeyChecking=accept-new -V` before
    # using accept_newhostkey (warns and skips it on old ssh clients).
    private def ssh_supports_acceptnew? : Bool
      r = remote_exec("ssh -o StrictHostKeyChecking=accept-new -V")
      r[:exit_code] == 0
    end

    # ssh_supports_acceptnewhostkey() as main() runs it: get_bin_path('ssh')
    # fails the task when no ssh is anywhere on the module's PATH, and the
    # probe itself only collects the warning. It runs BEFORE the umask and
    # dest checks.
    private def preflight_ssh : PluginResult?
      return nil unless true?(@params["accept_newhostkey"]?)

      unless ssh_on_path?
        return PluginResult.new(changed: false, failed: true,
          msg: "Remote host is missing ssh command, so you cannot use acceptnewhostkey option.",
          details: "Failed to find required executable \"ssh\" in paths: #{search_paths.join(":")}")
      end
      @ssh_acceptnew = ssh_supports_acceptnew?
      unless @ssh_acceptnew
        @warnings << "Your ssh client does not support accept_newhostkey option, therefore it cannot be used."
      end
      nil
    end

    private def ssh_on_path? : Bool
      search_paths.any? { |dir| File::Info.executable?(File.join(dir, "ssh")) && !File.directory?(File.join(dir, "ssh")) }
    end

    # The extra["warnings"] channel ResultDisplay prints `[WARNING]: <text>`
    # lines from.
    private def attach_warnings(result : PluginResult) : PluginResult
      unless @warnings.empty?
        result.extra["warnings"] = JSON.parse(@warnings.to_json)
      end
      result
    end

    private def do_clone(dest : String, single_branch : Bool) : PluginResult?
      parent = File.dirname(dest)
      # ansible never pre-creates the parent; git clone does and its own
      # "could not create leading directories" failure is what users see.
      begin
        Dir.mkdir_p(parent) unless Dir.exists?(parent)
      rescue File::Error
      end

      argv = ["clone"]
      argv << "--bare" if @bare
      argv += ["--origin", @remote] unless @bare

      is_branch_or_tag = remote_branch?(nil, @repo, @version) || remote_tag?(nil, @repo, @version)
      if dep = @depth
        if @version == "HEAD" || @refspec
          argv += ["--depth", dep]
        elsif is_branch_or_tag
          argv += ["--depth", dep, "--branch", @version]
        else
          # git.py's clone() warns with exactly this text and ignores depth
          # for refs that cannot be fetched directly (commit shas) - a full
          # clone follows instead; the collected text still has to ride
          # the module's final payload (see @warnings).
          @warnings << "Ignoring depth argument. Shallow clones are only available for HEAD, branches, tags or in combination with refspec."
        end
      end
      if reference = @reference
        argv += ["--reference", reference]
      end
      if single_branch
        argv << "--single-branch"
        # git.py appends --branch without checking whether the depth block
        # above already did, so a depth:+single_branch:+branch clone really
        # carries it twice (and the reported cmd says so).
        argv += ["--branch", @version] if is_branch_or_tag
      end
      if sep_dir = @separate_git_dir
        argv << "--separate-git-dir=#{sep_dir}"
      end
      argv += [@repo, dest]

      # clone() runs its command with run_command(cwd=dest_dirname), so a
      # RELATIVE repo: path resolves against dest's parent directory - not
      # against the module's own cwd, where the branch/tag probes above run
      # (they pass the not-yet-created dest as cwd and basic.py falls back
      # to None). run_command likewise drops the cwd when makedirs could
      # not create it.
      clone_cmd = "#{sq(@git_path)} #{render_argv(argv)}"
      if dir_exists?(parent)
        clone_cmd = "cd #{sq(parent)} && #{clone_cmd}"
      end
      r = remote_exec(@cmd_prefix + clone_cmd)
      # clone()'s clone command is run_command(..., check_rc=True): basic.py's
      # own failure - the rstripped stderr as msg, never a "Failed to clone"
      # label (git.py has no such string).
      return check_rc_result(argv, r) unless r[:exit_code] == 0

      if @bare && @remote != "origin"
        r = run_git("remote add #{sq(@remote)} #{sq(@repo)}", dest)
        return check_rc_result(["remote", "add", @remote, @repo], r) unless r[:exit_code] == 0
      end

      if rs = @refspec
        depth_argv = (dep = @depth) ? ["--depth", dep] : [] of String
        depth_flag = depth_argv.empty? ? "" : "--depth #{depth_argv[1]} "
        r = run_git("fetch #{depth_flag}#{sq(@remote)} #{sq(rs)}", dest)
        # Also check_rc=True in clone().
        return check_rc_result(["fetch"] + depth_argv + [@remote, rs], r) unless r[:exit_code] == 0
      end

      nil
    end

    # Ansible's fetch(): a minimal targeted refspec set under depth:,
    # a full --tags fetch otherwise.
    private def fetch_repo(d : String) : PluginResult?
      refspecs = [] of String
      depth_flag = ""
      if dep = @depth
        # fetch() is the one get_head_branch() call site that never passes
        # bare=, so a bare checkout makes it read <dest>/.git/HEAD, which a
        # bare clone never creates: the module dies on head_splitter()'s
        # None instead of fetching (#2084 - the warm re-run over a bare
        # clone with depth: failed in ansible where krikri read the bare
        # HEAD at <dest>/HEAD and reported "Already up to date").
        currenthead = get_head_branch(d, bare: false)
        if rs = @refspec
          refspecs << rs
        elsif @version == "HEAD"
          refspecs << currenthead if currenthead
        elsif remote_branch?(d, @repo, @version)
          if currenthead != @version
            refspecs << "+refs/heads/#{@version}:refs/heads/#{@version}"
          end
          refspecs << "+refs/heads/#{@version}:refs/remotes/#{@remote}/#{@version}"
        elsif remote_tag?(d, @repo, @version)
          refspecs << "+refs/tags/#{@version}:refs/tags/#{@version}"
        end
        depth_flag = "--depth #{Shell.quote_arg(dep)} " unless refspecs.empty?
      end

      tags_flag = ""
      if depth_flag.empty?
        if @bare
          refspecs = ["+refs/heads/*:refs/heads/*", "+refs/tags/*:refs/tags/*"]
        else
          tags_flag = "--tags "
        end
        if rs = @refspec
          refspecs << rs
        end
      end

      # Ansible's arg order: git fetch [flags] <remote> [refspecs...]
      force_flag = @force ? "--force " : ""
      args = "fetch #{depth_flag}#{tags_flag}#{force_flag}#{sq(@remote)}"
      refspecs.each { |refspec| args += " #{sq(refspec)}" }

      r = run_git(args, d)
      return nil if r[:exit_code] == 0

      # fetch()'s own failure: msg is "Failed to <label>: <out> <err>" with
      # the command as a LIST (git.py passes the argv, not a joined string)
      # and no rc/stdout/stderr siblings.
      cmd_argv = [git_bin, "fetch"]
      cmd_argv.concat(depth_flag.split(' ').reject(&.empty?)) unless depth_flag.empty?
      cmd_argv << "--tags" unless tags_flag.empty?
      cmd_argv << "--force" if @force
      cmd_argv << @remote
      cmd_argv.concat(refspecs)
      result = PluginResult.new(changed: false, failed: true,
        msg: "Failed to download remote objects and refs: #{r[:stdout]} #{r[:stderr]}")
      result.extra["cmd"] = JSON::Any.new(cmd_argv.map { |a| JSON::Any.new(a) })
      result
    end

    # git.py's get_diff(): the module builds its own diff payload and hands
    # it back under `prepared`, which Ansible's default callback prints
    # verbatim - no ---/+++ headers. Live-verified against 2.21.6 for issue
    # #2083: a --diff check-mode clone prints ">> Newly checked out <sha>"
    # between the TASK banner and the changed: line, and an update prints the
    # `git diff` text there. git.py only builds it in --diff mode, and an
    # unchanged before/after pair yields no diff key at all.
    private def get_diff(before : String?, after : String?, dest : String?) : JSON::Any?
      return nil unless @diff_mode
      return nil unless after
      return nil if before == after

      text = if before.nil?
               ">> Newly checked out #{after}"
             elsif d = dest
               update_diff(before, after, d)
             end
      return nil unless text
      JSON.parse({"prepared" => text}.to_json)
    end

    # The before != after half of git.py's get_diff(): the four shapes its
    # `git diff` result turns into.
    private def update_diff(before : String, after : String, dest : String) : String
      fetch_for_diff(dest)
      r = run_git("diff #{sq(before)} #{sq(after)}", dest)
      if r[:exit_code] == 0
        return r[:stdout] unless r[:stdout].empty?
        return ">> No visual differences between #{before} and #{after}"
      end
      return ">> Failed to get proper diff between #{before} and #{after}" if r[:stderr].empty?
      ">> Failed to get proper diff between #{before} and #{after}:\n>> #{r[:stderr]}"
    end

    # git.py's get_diff fetches the target commit first ("Ensure we have the
    # object we are referring to during git diff") - a real fetch even in
    # check mode, which is how a check-mode update can print a diff of a
    # commit the destination does not have yet. It passes the target SHA
    # rather than the play's version:, so neither the depth refspec set nor
    # the branch/tag probes apply and fetch()'s full-fetch fallback is the
    # one that always runs (--tags outside a bare repo).
    private def fetch_for_diff(dest : String) : Nil
      args = "fetch "
      args += "--tags " unless @bare
      args += "--force " if @force
      args += sq(@remote)
      if rs = @refspec
        args += " #{sq(rs)}"
      end
      run_git(args, dest)
    end

    # Ansible's git_path as it appears in a reported cmd: git.py runs
    # `module.params['executable'] or module.get_bin_path('git', True)`,
    # so an `executable:` value is used VERBATIM (a bare `git` stays `git`
    # in the reported argv) and only the default is resolved to an
    # absolute path.
    private def git_bin : String
      return @git_path if @params["executable"]?

      Process.find_executable(@git_path) || @git_path
    end

    # Ansible's switch_version(): branch-aware checkout + hard reset
    # against the remote-tracking ref.
    private def switch_version(d : String, verify_commit : Bool) : PluginResult?
      if @version == "HEAD"
        branch = get_head_branch(d)
        return git_failure("determine HEAD branch",
          {exit_code: 1, stdout: "", stderr: "could not determine HEAD branch"}) unless branch

        # switch_version()'s per-command failures: the message is git.py's
        # own wording and the command output rides in stdout/stderr/rc.
        # Only the checkout's own fail_json carries the " HEAD" suffix
        # ("Failed to checkout branch {branch} HEAD", live-verified); the
        # reset goes through the shared tail, whose 2.21 wording drops it
        # ("Failed to checkout branch {branch}") and reports the argv list.
        r = run_git("checkout --force #{sq(branch)}", d)
        unless r[:exit_code] == 0
          return fail_with_output("Failed to checkout branch #{branch} HEAD", r)
        end
        # No trailing `--`: git parses it as the pathspec separator, which
        # both changes the reset's semantics and words a failure as
        # "Failed to resolve '<ref>' as a valid revision" where real's
        # plain `reset --hard origin/<branch>` says "ambiguous argument
        # ..." (live-verified vs 2.21.6).
        r = run_git("reset --hard #{sq(@remote)}/#{sq(branch)}", d)
        unless r[:exit_code] == 0
          return fail_with_output("Failed to checkout branch #{branch}", r,
            cmd: reported_argv(["reset", "--hard", "#{@remote}/#{branch}"]))
        end
      else
        if remote_branch?(d, @remote, @version)
          if (dep = @depth) && !local_branch?(d, @version)
            # git clone --depth implies --single-branch; fetch the requested
            # branch explicitly so the checkout below can succeed (Ansible's set_remote_branch).
            r = run_git("fetch --depth=#{Shell.quote_arg(dep)} #{sq(@remote)} " \
                        "+refs/heads/#{sq(@version)}:refs/heads/#{sq(@version)} " \
                        "+refs/heads/#{sq(@version)}:refs/remotes/#{sq(@remote)}/#{sq(@version)}", d)
            unless r[:exit_code] == 0
              # set_remote_branch()'s fail_json carries no cmd=, only the
              # msg plus the command's rc/stdout/stderr siblings.
              return fail_with_output("Failed to fetch branch from remote: #{@version}", r)
            end
          end
          if !local_branch?(d, @version)
            r = run_git("checkout --track -b #{sq(@version)} #{sq(@remote)}/#{sq(@version)}", d)
            unless r[:exit_code] == 0
              return fail_with_output("Failed to checkout #{@version}", r,
                cmd: reported_argv(["checkout", "--track", "-b", @version, "#{@remote}/#{@version}"]))
            end
          else
            r = run_git("checkout --force #{sq(@version)}", d)
            unless r[:exit_code] == 0
              return fail_with_output("Failed to checkout branch #{@version}", r)
            end
            r = run_git("reset --hard #{sq(@remote)}/#{sq(@version)}", d)
            unless r[:exit_code] == 0
              return fail_with_output("Failed to checkout branch #{@version}", r,
                cmd: reported_argv(["reset", "--hard", "#{@remote}/#{@version}"]))
            end
          end
        else
          r = run_git("checkout --force #{sq(@version)}", d)
          unless r[:exit_code] == 0
            return fail_with_output("Failed to checkout #{@version}", r,
              cmd: reported_argv(["checkout", "--force", @version]))
          end
        end
      end

      if verify_commit
        if fail = verify_commit_sign(d)
          return fail
        end
      end
      nil
    end

    # Ansible's verify_commit_sign: verify-tag for annotated tags,
    # verify-commit otherwise; --raw + fingerprint comparison when a
    # gpg_allowlist is given.
    private def verify_commit_sign(d : String) : PluginResult?
      sub = annotated_tags(d).includes?(@version) ? "verify-tag" : "verify-commit"
      raw_flag = @gpg_allowlist.empty? ? "" : " --raw"
      r = run_git("#{sub}#{raw_flag} #{sq(@version)}", d)
      # Both fail_json sites pass stdout=/stderr=/rc= alongside the msg, so
      # the registered result carries the verify command's whole output (a
      # plain fail_json here dropped rc/stdout/stderr; live-verified vs
      # 2.21.6 on an unsigned commit and on a non-allowlisted signature).
      if r[:exit_code] != 0
        return plain_fail("Failed to verify GPG signature of commit/tag \"#{@version}\"", r)
      end
      unless @gpg_allowlist.empty?
        fingerprint = gpg_fingerprint(r[:stderr].empty? ? r[:stdout] : r[:stderr])
        if fingerprint.nil? || !@gpg_allowlist.includes?(fingerprint)
          return plain_fail("The gpg_allowlist does not include the public key \"#{fingerprint}\" for this commit", r)
        end
      end
      nil
    end

    private def annotated_tags(d : String) : Array(String)
      r = run_git("for-each-ref refs/tags/ --format #{sq("%(objecttype):%(refname:short)")}", d)
      return [] of String unless r[:exit_code] == 0
      r[:stdout].lines.compact_map do |line|
        type, _, name = line.strip.partition(":")
        name if type == "tag"
      end
    end

    # Ansible's get_gpg_fingerprint: the primary key fingerprint from
    # gpg's VALIDSIG line (index 11 for subkey-signed commits, else 2).
    private def gpg_fingerprint(output : String) : String?
      output.each_line do |line|
        data = line.split
        next unless data.size > 2 && data[1] == "VALIDSIG"
        return data.size == 11 ? data[11]? : data[2]
      end
      nil
    end

    # Ansible's submodules_fetch change detection: a new submodule
    # without a checked-out .git, or submodule state that moved after a
    # submodule-level fetch.
    private def submodules_probe(d : String, track_submodules : Bool) : {Bool, PluginResult?}
      gitmodules = File.join(d, ".gitmodules")
      return {false, nil} unless File.exists?(gitmodules)

      File.read(gitmodules).each_line do |line|
        next unless line.strip.starts_with?("path")
        path = line.split("=", 2)[1]?.try(&.strip)
        next unless path
        return {true, nil} unless File.exists?(File.join(d, path, ".git"))
      end

      before = submodule_versions(d, "HEAD")
      if before.nil?
        r = run_git("submodule foreach #{@git_path} rev-parse HEAD", d)
        return {false, plain_fail("Unable to determine hashes of submodules", r)}
      end
      r = run_git("submodule foreach #{@git_path} fetch", d)
      # git.py runs these with check_rc=True, so the failure is basic.py's
      # (bare rstripped stderr), not git.py's own message.
      return {false, check_rc_result(["submodule", "foreach", @git_path, "fetch"], r)} unless r[:exit_code] == 0

      if track_submodules
        # 2.21 delta: each submodule is compared against its own
        # configured remote branch (from .gitmodules, falling back to the
        # remote's HEAD) instead of a hardcoded 'master' ref.
        after = {} of String => String
        before.each_key do |submodule|
          branch = submodule_branch(d, submodule)
          version_ref = branch == "HEAD" ? "HEAD" : "#{@remote}/#{branch}"
          r2 = run_git("rev-parse #{sq(version_ref)}", File.join(d, submodule))
          if r2[:exit_code] != 0
            return {false, plain_fail("Unable to determine hash of submodule #{submodule} at #{version_ref}", r2)}
          end
          after[submodule] = r2[:stdout].strip
        end
        return {before != after, nil}
      end

      st = run_git("submodule status", d)
      return {false, check_rc_result(["submodule", "status"], st)} unless st[:exit_code] == 0
      moved = st[:stdout].each_line.any? do |line|
        line.starts_with?('+') || line.starts_with?('-')
      end
      {moved, nil}
    end

    private def submodule_revs(d : String, ref : String) : String
      r = run_git("submodule foreach #{@git_path} rev-parse #{sq(ref)}", d)
      r[:exit_code] == 0 ? r[:stdout] : ""
    end

    # get_submodule_versions: name→rev map parsed from the
    # `submodule foreach git rev-parse <ref>` output ("Entering 'name'"
    # headers followed by 40-hex hash lines). nil when the command
    # itself failed (caller turns that into Ansible's own failure msg).
    private def submodule_versions(d : String, ref : String) : Hash(String, String)?
      r = run_git("submodule foreach #{@git_path} rev-parse #{sq(ref)}", d)
      return nil unless r[:exit_code] == 0

      submodules = {} of String => String
      subm_name : String? = nil
      r[:stdout].each_line do |line|
        if line.starts_with?("Entering '") && line.rstrip.ends_with?("'")
          subm_name = line.rstrip[10..-2]
        elsif line.strip.size == 40 && line.strip =~ /\A[0-9a-f]{40}\z/
          name = subm_name
          return nil unless name
          submodules[name] = line.strip
          subm_name = nil
        end
      end
      subm_name.nil? ? submodules : nil
    end

    # get_submodule_branch: the branch configured in .gitmodules for
    # this submodule, else the submodule's remote HEAD (its
    # refs/remotes/origin/HEAD symbolic ref, remote prefix stripped),
    # else the literal "HEAD".
    private def submodule_branch(d : String, submodule : String) : String
      r = run_git("config -f .gitmodules submodule.#{submodule}.branch", d)
      return r[:stdout].strip if r[:exit_code] == 0 && !r[:stdout].strip.empty?

      r2 = run_git("symbolic-ref --short refs/remotes/origin/HEAD", File.join(d, submodule))
      if r2[:exit_code] == 0 && !(head = r2[:stdout].strip).empty?
        return head.split('/', 2)[-1]
      end
      "HEAD"
    end

    # fail_json(msg=..., stdout=..., stderr=..., rc=...) without a cmd.
    private def plain_fail(msg : String, r) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg,
        stdout: r[:stdout], stdout_lines: r[:stdout].lines.map(&.chomp),
        stderr: r[:stderr], stderr_lines: r[:stderr].lines.map(&.chomp),
        rc: r[:exit_code])
    end

    # Ansible's submodule_update: sync, then update --init --recursive
    # (with --remote for track_submodules and --force with force).
    private def submodule_update(d : String, track_submodules : Bool) : PluginResult?
      # The sync is check_rc=True in git.py; the update is NOT, and gets
      # git.py's own "Failed to init/update submodules: <out><err>" (no
      # space between the two, no rc, no cmd).
      r = run_git("submodule sync", d)
      return check_rc_result(["submodule", "sync"], r) unless r[:exit_code] == 0

      args = "submodule update --init --recursive"
      args += " --remote" if track_submodules
      args += " --force" if @force
      r = run_git(args, d)
      return nil if r[:exit_code] == 0

      PluginResult.new(changed: false, failed: true,
        msg: "Failed to init/update submodules: #{r[:stdout]}#{r[:stderr]}")
    end

    # Ansible's create_archive: idempotent via byte comparison against
    # the existing archive when one is already present. It books no msg at
    # all - only result.update(changed=...) - and its two failure sites are
    # fail_json(msg=..., details=...) (krikri used to fold the details into
    # the msg and to invent "Archive created"/"Archive up to date" texts;
    # live-verified vs 2.21.6).
    private def create_archive(d : String, archive : String, archive_prefix : String?) : PluginResult
      fmt = {".zip" => "zip", ".gz" => "tar.gz", ".tar" => "tar", ".tgz" => "tgz"}[File.extname(archive)]?
      unless fmt
        return PluginResult.new(changed: false, failed: true,
          msg: "Unable to get file extension from archive file name : #{archive}",
          details: "Please specify archive as filename with extension. File extension can be one of " \
                   "['tar', 'tar.gz', 'zip', 'tgz']")
      end
      prefix_args = archive_prefix ? " --prefix #{sq(archive_prefix)}" : ""
      version_arg = sq(@version)

      if File.exists?(archive)
        tmpdir = File.join(Dir.tempdir, "krikri-git-archive-#{Random::Secure.hex(8)}")
        Dir.mkdir_p(tmpdir)
        begin
          repo_name = @repo.split("/")[-1].gsub(".git", "")
          tmp_archive = File.join(tmpdir, "#{repo_name}.#{fmt}")
          r = run_git("archive --format #{fmt} --output #{sq(tmp_archive)}#{prefix_args} #{version_arg}", d)
          if r[:exit_code] != 0
            return archive_failure(tmp_archive, d, r)
          end
          changed = File.read(tmp_archive) != File.read(archive)
          FileUtils.mv(tmp_archive, archive) if changed
          PluginResult.new(changed: changed, failed: false)
        ensure
          FileUtils.rm_rf(tmpdir)
        end
      else
        r = run_git("archive --format #{fmt} --output #{sq(archive)}#{prefix_args} #{version_arg}", d)
        return archive_failure(archive, d, r) if r[:exit_code] != 0

        PluginResult.new(changed: true, failed: false)
      end
    end

    # git_archive()'s failure: the msg names the operation and `details`
    # repeats the archive/dest/err text, including the missing space
    # between "directory." and "Error:" .
    private def archive_failure(archive : String, dest : String, r) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "Failed to perform archive operation",
        details: "Git archive command failed to create archive #{archive} using #{dest} directory.Error: #{r[:stderr]}")
    end

    # Ansible's has_local_mods: any non-untracked entry in
    # `git status --porcelain`.
    private def has_local_mods(d : String) : Bool
      return false if @bare
      r = run_git("status --porcelain", d)
      return false unless r[:exit_code] == 0
      r[:stdout].each_line.any? { |line| !line.strip.empty? && !line.starts_with?("??") }
    end

    # Ansible's get_remote_url: nil when git cannot answer (old git).
    private def get_remote_url(d : String) : String?
      r = run_git("ls-remote --get-url #{sq(@remote)}", d)
      r[:exit_code] == 0 ? r[:stdout].strip : nil
    end

    # Ansible's set_remote_url: only rewrites when the URL actually
    # changed; reports changed only when the old URL was readable.
    private def set_remote_url(d : String) : NamedTuple(changed: Bool, fail: PluginResult?)
      url = get_remote_url(d)
      if url.nil? || !same_repo_location?(url, @repo)
        r = run_git("remote set-url #{sq(@remote)} #{sq(@repo)}", d)
        if r[:exit_code] != 0
          # set_remote_url()'s own failure: out/err concatenated into the
          # msg, and git.py passes nothing else alongside it.
          return {changed: false, fail: fail_msg_only(
            "Failed to set a new url #{@repo} for #{@remote}: #{r[:stdout]} #{r[:stderr]}")}
        end
        return {changed: !url.nil?, fail: nil}
      end
      {changed: false, fail: nil}
    end

    # Ansible's get_remote_head: resolves the remote SHA for version
    # without any local clone. target is the repo URL when cloning, the
    # remote name otherwise; dest is nil in the cloning case.
    #
    # Every ls-remote here runs with check_rc=True in git.py, so an
    # unreachable remote fails the task with basic.py's own
    # cmd/rc/stdout/stderr payload instead of a "Could not determine"
    # message (#1431: check-mode cloning of an ssh repo whose host key
    # is unknown reported only the latter).
    private def get_remote_head(dest : String?, target : String, version : String) : String
      tag = false
      if version == "HEAD"
        if dest.nil?
          r = run_git("ls-remote #{sq(target)} -h HEAD", nil)
          raise_check_rc(["ls-remote", target, "-h", "HEAD"], r) unless r[:exit_code] == 0
        else
          # git.py formats the branch into the f-string before quoting, so
          # a repo whose HEAD carries no branch probes refs/heads/None.
          arg = "refs/heads/#{get_head_branch(dest) || "None"}"
          r = run_git("ls-remote #{sq(target)} -h -- #{sq(arg)}", dest)
          raise_check_rc(["ls-remote", target, "-h", "--", arg], r) unless r[:exit_code] == 0
        end
      elsif remote_branch?(dest, target, version)
        r = run_git("ls-remote #{sq(target)} -h refs/heads/#{sq(version)}", dest)
        raise_check_rc(["ls-remote", target, "-h", "refs/heads/#{version}"], r) unless r[:exit_code] == 0
      elsif remote_tag?(dest, target, version)
        tag = true
        r = run_git("ls-remote #{sq(target)} -t refs/tags/#{sq(version)}*", dest)
        raise_check_rc(["ls-remote", target, "-t", "refs/tags/#{version}*"], r) unless r[:exit_code] == 0
      else
        # 2.21 delta: a value that is neither branch nor tag is no longer
        # returned as-is - it is validated against the remote with a
        # `git fetch --dry-run` (check_rc=True), which fails the task
        # with git's own stderr when the revision does not exist there.
        # When there is no usable cwd (cloning), real prepares a
        # throwaway repo under the module tmpdir to run the fetch in.
        validate_sha_on_remote(dest, target, version)
        return version
      end

      out = r[:stdout]
      if out.strip.empty?
        raise CheckRcFailure.new(fail_with_output(
          "Could not determine remote revision for #{version}", r))
      end

      if tag
        # Prefer the dereferenced line for annotated tags (Ansible).
        out.each_line do |line|
          if line.strip.ends_with?("#{version}^{}")
            out = line
            break
          elsif line.strip.ends_with?(version)
            out = line
          end
        end
      end

      out.strip.split[0]
    end

    # get_sha_hash: `git fetch --dry-run <remote> <version>` with
    # check_rc=True, run inside dest when there is one, else inside a
    # freshly-initialized throwaway repo (<module tmpdir>/tmp_repo with
    # origin added). Succeeding only proves the revision exists on the
    # remote; the version is returned unchanged either way.
    private def validate_sha_on_remote(dest : String?, target : String, version : String) : Nil
      workdir = dest
      if workdir.nil? || !Dir.exists?(workdir)
        base = "#{Dir.tempdir}/krikri-git-tmp_repo-#{Random::Secure.hex(4)}"
        Dir.mkdir_p(base)
        workdir = "#{base}/tmp_repo"
        Dir.mkdir_p(workdir)
        run_git("init", workdir)
        run_git("remote add origin #{sq(target)}", workdir)
      end
      r = run_git("fetch --dry-run #{sq(target)} #{sq(version)}", workdir)
      raise_check_rc(["fetch", "--dry-run", target, version], r) unless r[:exit_code] == 0
    end

    private def remote_branch?(dest : String?, target : String, version : String) : Bool
      r = run_git("ls-remote #{sq(target)} -h refs/heads/#{sq(version)}", dest)
      raise_check_rc(["ls-remote", target, "-h", "refs/heads/#{version}"], r) unless r[:exit_code] == 0
      r[:stdout].includes?(version)
    end

    private def remote_tag?(dest : String?, target : String, version : String) : Bool
      r = run_git("ls-remote #{sq(target)} -t refs/tags/#{sq(version)}", dest)
      raise_check_rc(["ls-remote", target, "-t", "refs/tags/#{version}"], r) unless r[:exit_code] == 0
      r[:stdout].includes?(version)
    end

    private def local_branch?(d : String, branch : String) : Bool
      r = run_git("branch --no-color -a", d)
      return false unless r[:exit_code] == 0
      lines = r[:stdout].lines.map(&.strip)
      lines.includes?(branch) || lines.includes?("* #{branch}")
    end

    private def detached_head?(d : String) : Bool
      r = run_git("branch --no-color -a", d)
      return false unless r[:exit_code] == 0
      r[:stdout].lines.any? do |line|
        stripped = line.strip
        stripped.starts_with?("* ") &&
          (stripped.includes?("no branch") || stripped.includes?("detached"))
      end
    end

    # Ansible's get_head_branch: HEAD's branch, falling back to
    # refs/remotes/<remote>/HEAD while in a detached-HEAD state. A head
    # ref that head_splitter() cannot read is real's crash point, not a
    # nil to fall back from - see HeadBranchUnreadable.
    private def get_head_branch(d : String, bare : Bool = @bare) : String?
      rp = repo_path_of(d, bare) || return nil
      head_file = File.join(rp, "HEAD")
      head_file = File.join(rp, "refs", "remotes", @remote, "HEAD") if detached_head?(d)
      raise HeadBranchUnreadable.new unless File.exists?(head_file)

      raw = File.read(head_file).lines.first? || ""
      raise HeadBranchUnreadable.new if raw.empty?
      raw = raw.sub("refs/remotes/#{@remote}", "")
      newref = raw.split(" ").last? || ""
      # head_splitter() splits the ref into THREE parts
      # (`newref.split('/', 2)`) and keeps the last, so every component
      # after refs/heads survives: a `release/1.x` HEAD answers
      # `release/1.x`. Splitting on every slash answered `1.x`, which the
      # checkout then could not resolve (live-verified vs 2.21.6: krikri
      # failed "Failed to checkout branch 1.x HEAD" where real cloned).
      newref.split("/", 3).last?
    end

    # Ansible's get_repo_path: dest itself for bare repos, dest/.git
    # otherwise, following a "gitdir:" pointer file (separate_git_dir).
    # The path comes back even when nothing exists at it - an unbuilt
    # checkout still answers <dest>/.git - because get_head_branch()
    # probes that missing file. A pointer file that does not name an
    # existing directory is get_repo_path()'s ValueError: main() (and
    # get_head_branch()) then fail the task with
    # REPO_PATH_INVALID_MSG instead of falling through to a clone.
    private def repo_path_of(dest : String, bare : Bool = @bare) : String?
      return dest if bare
      dotgit = File.join(dest, ".git")
      # An unreadable parent makes Crystal's stat helpers raise where
      # ansible's os.path.exists just says no - treat that entry as absent.
      is_file = begin
        File.file?(dotgit)
      rescue File::Error
        false
      end
      if is_file
        return gitdir_pointer_path(dest, File.read(dotgit))
      end
      dotgit
    end

    # get_repo_path()'s .git-file branch: `data.rstrip().split('gitdir: ', 1)`
    # unpacked into ref_prefix/gitdir, then the directory check.
    private def gitdir_pointer_path(dest : String, data : String) : String
      ref_prefix, separator, gitdir = data.rstrip.partition("gitdir: ")
      unless separator == "gitdir: "
        raise RepoPathInvalid.new("not enough values to unpack (expected 2, got 1)")
      end
      unless ref_prefix.empty?
        raise RepoPathInvalid.new(".git file has invalid git dir reference format")
      end

      gitdir = File.join(dest, gitdir) unless gitdir.starts_with?("/")
      raise RepoPathInvalid.new("#{gitdir} is not a directory") unless Dir.exists?(gitdir)

      gitdir
    end

    # Ansible's unfrackgitpath comparison: exact match, or equal
    # expanded local paths.
    private def same_repo_location?(a : String, b : String) : Bool
      return true if a == b
      return File.expand_path(a) == File.expand_path(b) if a.starts_with?("/") && b.starts_with?("/")
      false
    end

    private def run_git(args : String, dest : String?)
      cwd_part = dest ? "#{sq(@git_path)} -C #{sq(dest)}" : sq(@git_path)
      remote_exec("#{@cmd_prefix}#{cwd_part} #{args}")
    end

    private def sq(str : String) : String
      Shell.single_quote(str)
    end

    # AnsibleModule's type=path conversion - os.path.expanduser(os.path.
    # expandvars(value)) - which every path-typed git option gets before the
    # module body sees it (repo: is type str and only expanduser'd for the
    # file:// conversion).
    private def path_param(value : String) : String
      expand_tilde(expand_dollar_vars(value))
    end

    # os.path.exists: a stat that cannot even reach the entry (EACCES on a
    # parent directory) answers False rather than raising like Crystal's
    # helpers do. main() makes the same "is there a repo here" decision.
    private def path_exists?(path : String) : Bool
      File.exists?(path)
    rescue File::Error
      false
    end

    private def dir_exists?(path : String) : Bool
      Dir.exists?(path)
    rescue File::Error
      false
    end

    private def parse_string_list(value : String?) : Array(String)
      return [] of String unless value
      v = value.strip
      return [] of String if v.empty?
      parsed = JSON.parse(v) rescue nil
      if parsed && (arr = parsed.as_a?)
        strings = arr.compact_map(&.as_s?)
        return strings unless strings.empty?
      end
      v.split(",").map(&.strip).reject(&.empty?)
    end

    # get_version(): `git rev-parse HEAD`'s stdout rstripped, whatever the
    # exit code - real ignores rc here, so an empty repository's before/
    # after is the literal "HEAD" git prints before failing (live-verified
    # vs 2.21.6; krikri answered null).
    private def current_commit(dest : String) : String
      run_git("rev-parse HEAD", dest)[:stdout].rstrip('\n')
    end

    private def git_failure(action : String, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Failed to #{action}: #{result[:stderr].empty? ? result[:stdout] : result[:stderr]}")
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Missing required parameter: #{name}")
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::GitPlugin.new(config)
plugin.run
