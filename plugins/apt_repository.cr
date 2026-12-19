#!/usr/bin/env crystal

require "json"
require "http/client"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/apt_repository_line"
require "../src/krikri/plugin_helpers/apt_repository_cache_retry"
require "../src/krikri/plugin_helpers/apt_lock_retry"
require "../src/krikri/plugin_helpers/apt_locale"
require "../src/krikri/plugin_helpers/apt_ppa"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/tls_backend"

module Krikri
  # Apt_repository plugin - adds/removes a Debian/Ubuntu APT source line.
  # Compatible with Ansible's ansible.builtin.apt_repository module.
  #
  # Supported parameters:
  # - repo: a plain "deb ..."/"deb-src ..." source line, or a
  #   `ppa:owner/name` shorthand (name defaults to "ppa" when omitted,
  #   e.g. `ppa:owner` alone) - required
  # - state: present (default) | absent
  # - filename: base filename (without .list) to use under
  #   /etc/apt/sources.list.d/, or a full path (Ansible honors
  #   any `filename:` containing '/' as-is, verbatim + '.list' - see
  #   PluginHelpers::AptRepositoryLine.target_sources_path) -
  #   defaults to a name derived from the repo
  #   URL via PluginHelpers::AptRepositoryLine, replicating
  #   Ansible's own `_suggest_filename` logic exactly (see that module
  #   for details, verified against Ansible's actual source)
  # - codename: overrides the distro codename `ppa:` lines resolve
  #   against (Ansible's own default: the local machine's own
  #   codename - `/etc/os-release`'s `VERSION_CODENAME=`, not a shell
  #   out to `lsb_release`)
  # - update_cache: run `apt-get update` after a change (default true)
  # - update_cache_retries / update_cache_retry_max_delay: how many
  #   total `apt-get update` attempts (default 5) and the exponential
  #   backoff cap in seconds (default 12) when that update fails -
  #   Ansible's own retry semantics, see
  #   PluginHelpers::AptRepositoryCacheRetry
  # - install_python_apt: gates the python3-apt auto-install real's
  #   module-start ladder performs on hosts without the bindings (default
  #   true); on an apt-less target it also selects which message the
  #   ladder fails with, the way ansible-core 2.19.11's main() ladder does
  #   (see that ladder's comment in #execute)
  # - validate_certs: accepted, documented no-op (see the class doc below
  #   for why)
  # - mode: applied to the resulting file
  # - check_mode: report what would change without writing anything
  #
  # Idempotency: checks whether the normalized repo line already appears,
  # enabled, in /etc/apt/sources.list or any /etc/apt/sources.list.d/*.list
  # file - not just the target file - matching Ansible's own
  # SourcesList, which reads all of them before deciding whether an
  # add/remove is a no-op.
  #
  # `ppa:` shorthand (PluginHelpers::AptPpa has the full formula
  # breakdown, all verified against Ansible's own
  # UbuntuSourcesList source, not assumed): expands to a real
  # `deb https://ppa.launchpadcontent.net/<owner>/<name>/ubuntu <codename>
  # main` line, fetches the PPA's signing-key fingerprint from the
  # Launchpad API (`https://api.launchpad.net/1.0/~<owner>/+archive/<name>`,
  # native `HTTP::Client` - no `curl`/`wget` shellout, same rationale as
  # `get_url.cr`), then exports that key from `hkp://keyserver.ubuntu.com:80`
  # via `gpg --export` (shelled - GPG protocol/keyring handling has no
  # native Crystal equivalent in this codebase, and Ansible's own
  # module shells to `apt-key`/`gpg` for exactly the same reason) into
  # the first existing directory of `/etc/apt/keyrings`,
  # `/etc/apt/trusted.gpg.d`, `/usr/share/keyrings` (Ansible's own
  # search order). The key export is redirected straight to the keyfile
  # by the shell command itself (`gpg ... --export ... > keyfile`) rather
  # than captured through this plugin's own `remote_exec` - a GPG key
  # blob is arbitrary binary data, and `remote_exec`'s stdout capture is
  # a Crystal `String` (UTF-8), which isn't a safe carrier for it;
  # Ansible's own Python implementation has the identical problem and
  # solves it the same way (`encoding=None` to keep raw bytes, written
  # directly to the keyfile). `apt-key` itself isn't implemented - it's
  # deprecated/removed on current Debian/Ubuntu (confirmed: this
  # environment has `gpg` but no `apt-key` binary at all), and
  # Ansible already prefers `gpg` when both exist. The already-has-this-key
  # check Ansible does before exporting (`_key_already_exists`,
  # itself shelling to `apt-key export` when apt-key exists, else
  # scanning existing keyrings with `gpg --list-packets`) IS replicated:
  # it runs BEFORE Ansible's `if not self.module.check_mode` gate, so a
  # host whose apt-key cannot work at all - /usr/bin/apt-key present but
  # no gnupg, apt-key's own first check, exiting 255 with "E: gnupg,
  # gnupg2 and gnupg1 do not seem to be installed" - fails the task in
  # CHECK mode too (issue #1428, dmitrybelyakov.localcloud-nginx, where
  # skipping the probe reported changed and then failed further down the
  # play on a task real never reached). Its result also decides whether
  # the key gets imported at all, exactly as in real.
  # `install_python_apt` gates the same
  # module-start auto-install real performs when the bindings are missing
  # and apt-get exists (`apt-get update`, then
  # `apt-get install python3-apt -y -q`) - a real, persistent host
  # mutation whose effect later tasks can observe, so it cannot be
  # skipped just because krikri itself never imports python-apt; on an
  # apt-less host it instead selects the ladder's message, see #execute's
  # ladder comment.
  # `validate_certs` is an accepted-as-documented
  # no-op: the plugin's one HTTPS fetch (the Launchpad API call above) always
  # verifies certificates via native `HTTP::Client`, which has no
  # disable-TLS-verification switch wired here - Ansible's
  # `validate_certs: false` only relaxes its own fetches, which there's
  # no reason to replicate for a param real playbooks pass by default.
  # `update_cache_retries`/`update_cache_retry_max_delay` ARE wired for
  # real: the post-change `apt-get update` retries up to
  # `update_cache_retries` total attempts with Ansible's own
  # `2**retry + jitter` (capped at `update_cache_retry_max_delay +
  # jitter`) exponential backoff - see
  # PluginHelpers::AptRepositoryCacheRetry.
  #
  # This plugin is entirely file editing (finding/reading/writing plain
  # text `.list` files) - there's no actual `apt-get`/`dpkg` call
  # anywhere in it, so unlike `apt.cr`/`package.cr` it has no genuine
  # missing-binding gap and is now fully native (`Dir.glob`/`File.each_line`/
  # `File.read_lines`/`File.write`/`File.open(path, "a")` replacing
  # `ls`/`grep -qxF`/`grep -vxF`/`grep -c .`/`echo >>`, plus
  # `BasePlugin#apply_owner_group_mode` for `chmod`). `apt-get update`
  # (`run_update_cache`) and the PPA `gpg --export` above are the only
  # remaining shell calls - genuine gaps (a real system operation and a
  # binary-data-safety constraint, respectively), not oversights.
  class AptRepositoryPlugin < BasePlugin
    # ansible.builtin.apt_repository's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.apt_repository). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[install_python_apt update_cache validate_certs]
    end

    protected def bool_param_aliases : Hash(String, String)
      {
        "update-cache" => "update_cache",
      }
    end

    include AptRepositoryCacheRetry
    include AptLockRetry
    include AptLocale

    SOURCES_LIST   = "/etc/apt/sources.list"
    SOURCES_LIST_D = "/etc/apt/sources.list.d"
    # Real 2.21.6's UbuntuSourcesList runs exactly this argv for both
    # the apt-key recv and the gpg export; the earlier hkps-first
    # detour here never matched what real executes.
    KEYSERVER     = "hkp://keyserver.ubuntu.com:80"
    APT_GET_PATHS = ["/usr/bin/apt-get", "/usr/local/bin/apt-get"]

    @warnings = [] of String

    def execute : PluginResult
      validate_bool_params!
      check_mode = true?(@params["_ansible_check_mode"]?)
      if failure = python_apt_ladder_failure(check_mode)
        return failure
      end
      dispatch_repo(check_mode)
    end

    # The !HAVE_PYTHON_APT ladder (see the comment below) as a
    # failure-or-nil gate: nil means the bindings are present (or
    # were just auto-installed) and the task may proceed.
    private def python_apt_ladder_failure(check_mode : Bool) : PluginResult?
      install_python_apt = true?(@params["install_python_apt"]?, default: true)
      # Real apt_repository runs THROUGH python-apt: the module-level
      # `import apt` fails on any target that never had python3-apt
      # installed (any non-Debian-family host), and ansible-core 2.19.11's
      # main() !HAVE_PYTHON_APT ladder then decides the whole outcome
      # without a single source file being touched. krikri has no
      # python-apt dependency at all (its own implementation is native
      # source-file editing), so nothing would stop it there naturally:
      # the same round's krikri output did fail, but with apt.py's own
      # exec-failure shape ({"cmd": "update", "msg": "Error executing
      # command.", "rc": 2} - that module's run_command ENOENT, see
      # apt.cr's guard) where real reported the bare python3-apt message
      # it reports here (live: Rocky 9.6, mats116.java8, issue #296).
      # The ladder, in real's order:
      # - check mode: "python3-apt must be installed to use check mode.
      #   If run normally this module can auto-install it." - real fails
      #   BEFORE reaching install_python_apt(), since an auto-install
      #   would itself be a change.
      # - install_python_apt=False: "python3-apt is not installed, and
      #   install_python_apt is False".
      # - otherwise install_python_apt() skips its auto-install because
      #   get_bin_path('apt-get') is nil (2.19 guards the install shellout,
      #   unlike apt.py's blind prefetch), the second
      #   probe_interpreters_for_module pass finds no apt bindings either,
      #   and the final fail_json reports sys.executable - the interpreter
      #   ansible itself discovered on that target (e.g. /usr/bin/python3.9
      #   on a Rocky with nothing newer): Krikri.target_python_executable.
      # All three are bare fail_json results ({"changed": false,
      # "msg": ...}, no cmd/rc). Where apt-get DOES exist real's ladder
      # instead auto-installs python-apt and respawns. That install is a
      # real, PERSISTENT host mutation, not an internal detail: a host
      # that starts without the bindings has them from the next task on,
      # which is observable (e.g. a later `apt:` task in check mode
      # resolves the cache and fails "No package matching ..." where a
      # bindings-less host fails with apt.py's own refusal). Krikri is
      # native and needs no bindings itself, so skipping the install left
      # its hosts bindings-less for the rest of the run - found via
      # deveth0.oracle-java (round 29909286), whose apt_repository task
      # fails identically in both engines' cold run while only real's
      # host ends that run with python3-apt installed.
      unless python_apt_present?
        if check_mode
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "python3-apt must be installed to use check mode. If run normally this module can auto-install it."
          )
        end
        unless install_python_apt
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "python3-apt is not installed, and install_python_apt is False"
          )
        end
        if failure = auto_install_python_apt
          return failure
        end
        unless python_apt_present?
          python = Krikri.target_python_executable || "/usr/bin/python3"
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "python3-apt must be installed and visible from #{python}."
          )
        end
      end
      nil
    end

    private def dispatch_repo(check_mode : Bool) : PluginResult
      repo = @params["repo"]?
      unless repo
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: repo")
      end

      state = @params["state"]? || "present"
      update_cache = true?(@params["update_cache"]?, default: true)

      # Real's exit_json echoes the repo param verbatim - extra
      # whitespace included - on every success path (live-verified:
      # `repo: "  deb   https://...   stable main  "` registers exactly
      # that string), so the normalized form is only the stored /
      # matched line, never the reported one.
      if ppa = PluginHelpers::AptPpa.parse(repo)
        return handle_ppa(ppa, state, update_cache, check_mode, repo)
      end

      # Real checks emptiness before it ever instances the sources
      # list, with its own wording (live-verified), where a present but
      # unparseable line falls through to the InvalidSource message
      # built from the stripped line (leading '#' included, matching
      # _parse's raise).
      return PluginResult.new(changed: false, failed: true, msg: "Please set argument 'repo' to a non-empty value") if repo.strip.empty?

      normalized = PluginHelpers::AptRepositoryLine.normalize(repo)
      unless normalized
        return PluginResult.new(changed: false, failed: true, msg: "Invalid repository string: #{PluginHelpers::AptRepositoryLine.invalid_line_text(repo)}")
      end

      if state == "absent"
        remove(normalized, update_cache, check_mode, repo)
      else
        add(normalized, update_cache, check_mode, repo) { nil }
      end
    end

    private def handle_ppa(ppa : PluginHelpers::AptPpa::Info, state : String, update_cache : Bool, check_mode : Bool, repo_echo : String) : PluginResult
      # Ansible's UbuntuSourcesList does `codename or distro.codename`, so an
      # empty string falls back to the host codename (e.g. the redis_cluster
      # role defaults `apt_repository_codename: ''` and still gets jammy).
      codename = @params["codename"]?.presence || detect_codename
      unless codename
        return PluginResult.new(changed: false, failed: true, msg: "codename: is required (could not detect the local distro codename from /etc/os-release)")
      end

      normalized = PluginHelpers::AptPpa.expand_line(ppa, codename)
      return remove(normalized, update_cache, check_mode, repo_echo) if state == "absent"

      # Ansible's add_source resolves the PPA metadata through the
      # Launchpad API the moment the expanded line is not already one of
      # the enabled sources - check mode included: a deleted or renamed
      # PPA fails EVERY run with "failed to fetch PPA information" before
      # any other result is decided (live-verified against ansible-core
      # 2.21.6: a --check run against ppa:dawidd0811/neofetch fails
      # exactly like a real run, and the failed task then stops the play,
      # where this engine sailed on with changed: true and ran the whole
      # tail of the play on its own). Only the key import that fetch feeds
      # is check_mode-gated in Ansible (`if not self.module.check_mode:`
      # around it), so the fetch lives here, ahead of add's check-mode
      # answer, while the import stays behind add's write gate.
      fingerprint : String? = nil
      unless find_source(normalized)
        begin
          fingerprint = fetch_ppa_signing_key(ppa)
        rescue ex
          return ppa_info_failure(ex)
        end
      end

      # Ansible's add_source probes for the key right after the metadata
      # fetch and before its check_mode gate (see #key_already_exists?),
      # so this runs on a check-mode run too; a key already present
      # suppresses the import below, as in real.
      key_present = false
      if fingerprint
        begin
          key_present = key_already_exists?(fingerprint)
        rescue ex : AptKeyProbeFailure
          return ex.result
        end
      end

      filename_source = PluginHelpers::AptPpa.filename_source(ppa, codename)
      add(normalized, update_cache, check_mode, repo_echo, filename_source) do
        key_present ? nil : ensure_ppa_key(ppa, codename, fingerprint)
      end
    end

    private def all_source_files : Array(String)
      list_d = Dir.glob(File.join(sources_list_d, "*.list")).sort!
      [sources_list] + list_d
    end

    # Underscore-prefixed internal overrides of the real filesystem
    # locations - same spec-seam family as apt.cr's `_policy_rc_d_path`,
    # so the retry specs can drive a full add+failed-cache-update
    # end-to-end against a scratch directory instead of mutating
    # /etc/apt. Playbooks never see these (Ansible has no such
    # params, and anything unknown it would reject; here they're only
    # read by the specs).
    private def sources_list : String
      @params["_sources_list"]? || SOURCES_LIST
    end

    private def sources_list_d : String
      @params["_sources_list_d"]? || SOURCES_LIST_D
    end

    # `_apt_get_paths` (comma-separated) is the python3-apt ladder's own
    # seam: the paths its File.exists? probe checks (deciding whether the
    # bindings can be auto-installed at all, and which binary to run for
    # it), so a spec can drive the ladder even on a dev box that actually
    # has apt-get (the same host-package-state independence the retry
    # specs get from _sources_list/_sources_list_d).
    private def apt_get_paths : Array(String)
      if override = @params["_apt_get_paths"]?
        override.split(',').map(&.strip).reject(&.empty?)
      else
        APT_GET_PATHS
      end
    end

    # Real apt_repository's module-level `import apt` runs under the
    # interpreter the module itself runs under, and only a failed import
    # makes it probe /usr/bin/python3 and /usr/bin/python (see
    # AptLockRetry#apt_python_apt_present?). `_python_apt_absent` forces
    # the absent answer so a spec on a dev box that really has the
    # bindings can still drive the ladder below.
    private def python_apt_present? : Bool
      return false if true?(@params["_python_apt_absent"]?)
      apt_python_apt_present?(->remote_exec(String), @vars)
    end

    # apt_repository's install_python_apt(): real resolves apt-get through
    # get_bin_path, so an apt-less target skips the install entirely (nil
    # here), and otherwise runs a single `apt-get update` followed by
    # `apt-get install python3-apt -y -q`. No retries and no warning,
    # unlike apt.py's own auto-install, and a failed command becomes
    # fail_json with only that command's stripped stderr.
    private def auto_install_python_apt : PluginResult?
      apt_get = apt_get_paths.find { |path| File.exists?(path) }
      return nil unless apt_get
      update = remote_exec("#{Shell.quote_arg(apt_get)} update")
      return auto_install_python_apt_failure(update) if update[:exit_code] != 0
      install = remote_exec("#{Shell.quote_arg(apt_get)} install python3-apt -y -q")
      return auto_install_python_apt_failure(install) if install[:exit_code] != 0
      nil
    end

    private def auto_install_python_apt_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Failed to auto-install python3-apt. Error was: '#{result[:stderr].strip}'"
      )
    end

    # The enabled copy of *normalized*, in real's parse terms: a
    # whitespace-collapsed stored line matches even under extra
    # spaces in the file, and a trailing-comment file line matches
    # too (its comment is parsed off before comparison) - where a
    # disabled ('#'-prefixed) copy never does. Returns the first file
    # carrying an enabled match, like real's repos_urls scan order.
    private def find_source(normalized : String) : String?
      all_source_files.find do |file|
        next false unless File.exists?(file)
        File.read_lines(file).any? do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          parsed.enabled && parsed.source == normalized
        end
      end
    rescue
      nil
    end

    # Every file carrying a copy of *normalized* in any state -
    # real's add/remove both scan every loaded source, so a disabled
    # copy in one file and an enabled one in another each take part.
    private def files_with_source(normalized : String) : Array(String)
      all_source_files.select do |file|
        next false unless File.exists?(file)
        File.read_lines(file).any? do |raw|
          PluginHelpers::AptRepositoryLine.parse_line(raw).source == normalized
        end
      end
    rescue
      [] of String
    end

    # The disabled copies' files, in scan order - the ones real's
    # add_content re-enables instead of writing a new line.
    private def disabled_source_files(normalized : String) : Array(String)
      all_source_files.select do |file|
        next false unless File.exists?(file)
        File.read_lines(file).any? do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          !parsed.enabled && parsed.source == normalized
        end
      end
    rescue
      [] of String
    end

    # Real's dump-before/dump-after filename sets, restricted to the
    # files an operation can touch: a file enters sources_added when
    # it gains its first dump entry and sources_removed when its last
    # entry goes - the pre/post dump presence this engine already
    # computes per file.
    private def dump_diff_files(before : String?, after : String?, path : String) : {Array(String), Array(String)}
      added = (!before.nil? && after.nil?) ? [] of String : (before.nil? && !after.nil? ? [path] : [] of String)
      removed = (!before.nil? && after.nil?) ? [path] : [] of String
      {added, removed}
    end

    # *before_write* runs (and can abort with a failed PluginResult) only
    # once every earlier check has confirmed a real write is actually
    # about to happen - not already present, not check_mode - so a PPA's
    # key-fetch network calls only ever run when Ansible's own
    # equivalent would too.
    # ansible-core 2.19.11 apt_repository exits with a single
    # `exit_json(changed=changed, repo=repo, sources_added=...,
    # sources_removed=..., state=state, diff=diff)` (live-verified in
    # check mode via register + to_json): no msg, and `diff` is ALWAYS
    # present - an empty JSON array unless diff mode asked for entries
    # (its source builds `diff = []` and only appends under _diff).
    private APT_REPO_ORDER = %w[changed repo sources_added sources_removed state diff]

    private def empty_diff_list : JSON::Any
      JSON::Any.new(Array(JSON::Any).new)
    end

    # Real apt_repository diffs the SourcesList dump's filename -> content
    # map, and only for filenames whose key appears or disappears - so an
    # add that appends to a file that already has lines reports NO diff
    # entry at all, while creating a file (or emptying one) reports one
    # with "/dev/null" as the missing side's header (live-verified against
    # ansible-core 2.21.6, check mode included: the diff is built from the
    # in-memory maps before real's `if not module.check_mode` save gate).
    # generate_unified_diff's key order (before, after, before_header,
    # after_header) is real's own dict order.
    private def source_file_diff(before : String?, after : String?, path : String) : JSON::Any
      return empty_diff_list unless @diff_mode
      return empty_diff_list if before.nil? == after.nil?
      JSON::Any.new([generate_unified_diff(
        before || "",
        after || "",
        before.nil? ? "/dev/null" : path,
        after.nil? ? "/dev/null" : path,
      )])
    end

    # SourcesList.dump()'s entry for one file, in its own normalized
    # form: every loaded line is re-emitted, a blank line becomes "\n",
    # a disabled line gets the "# " prefix, and an inline comment keeps
    # its " # " separator. A leading "#" is stripped and the remainder
    # parsed as a source spec, so a plain comment line dumps as "# \n".
    # nil means the file contributes no dump key at all - absent or
    # empty, which dump() skips.
    private def dumped_source_content(file : String) : String?
      return nil unless File.exists?(file)
      lines = File.read_lines(file)
      return nil if lines.empty?
      String.build do |io|
        lines.each do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          io << "# " unless parsed.enabled
          io << parsed.source
          io << " # " << parsed.comment unless parsed.comment.empty?
          io << '\n'
        end
      end
    end

    # Real SourcesList#save rewrites every loaded file from its parsed
    # lines, so any file an operation touches afterwards holds exactly
    # its dump form: comments and blank lines survive as parsed lines,
    # never as their raw bytes. The dump is nil only for an absent or
    # empty file, which save deletes instead.
    private def write_dumped_file(file : String, dumped : String?) : Nil
      if dumped
        File.write(file, dumped)
      else
        File.delete?(file)
      end
    end

    # The dump a file would carry once *normalized* is enabled in it:
    # its current dump with the matching line(s) un-commented and
    # whitespace-collapsed, the way real's modify() rewrites only the
    # enabled/source fields of the matched entries.
    private def reenabled_dump(file : String, normalized : String) : String?
      return nil unless File.exists?(file)
      lines = File.read_lines(file)
      return nil if lines.empty?
      String.build do |io|
        lines.each do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          enabled = parsed.enabled || parsed.source == normalized
          io << "# " unless enabled
          io << parsed.source
          io << " # " << parsed.comment unless parsed.comment.empty?
          io << '\n'
        end
      end
    end

    # The dump a file would carry once every enabled copy of
    # *normalized* is removed from it (real pops each match by index).
    private def removed_dump(file : String, normalized : String) : String?
      return nil unless File.exists?(file)
      lines = File.read_lines(file).reject do |raw|
        parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
        parsed.enabled && parsed.source == normalized
      end
      return nil if lines.empty?
      String.build do |io|
        lines.each do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          io << "# " unless parsed.enabled
          io << parsed.source
          io << " # " << parsed.comment unless parsed.comment.empty?
          io << '\n'
        end
      end
    end

    private def success_result(repo_echo : String, state : String, changed : Bool, added : Array(String), removed : Array(String), diff : JSON::Any) : PluginResult
      PluginResult.new(changed: changed, failed: false, repo: repo_echo, state: state, sources_added: added, sources_removed: removed, diff: diff, key_order: APT_REPO_ORDER)
    end

    private def add(normalized : String, update_cache : Bool, check_mode : Bool, repo_echo : String, filename_source : String? = nil, & : -> PluginResult?) : PluginResult
      if find_source(normalized)
        return success_result(repo_echo, "present", false, [] of String, [] of String, empty_diff_list)
      end

      # Real first reuses any disabled copy of the line - enabling it
      # in place, in every file carrying one - before it would ever
      # append a fresh line to the suggested file (live-verified: a
      # `#deb ...` seed comes back enabled with no new file and no
      # sources_added entry). Only with no copy at all does the
      # suggested-filename path (and its parts[0] crash on a bare
      # `deb`) run.
      disabled_files = disabled_source_files(normalized)
      unless disabled_files.empty?
        return add_by_reenabling(normalized, update_cache, check_mode, repo_echo, disabled_files) { yield }
      end

      target = begin
        target_file(normalized, filename_source || normalized)
      rescue IndexError
        return PluginResult.module_crash("list index out of range")
      end
      add_to_fresh_file(normalized, update_cache, check_mode, repo_echo, target) { yield }
    end

    private def add_to_fresh_file(normalized : String, update_cache : Bool, check_mode : Bool, repo_echo : String, target : String, & : -> PluginResult?) : PluginResult
      is_new_target = !File.exists?(target)
      before_dump = dumped_source_content(target)
      after_dump = (before_dump || "") + "#{normalized}\n"

      if check_mode
        added, removed = dump_diff_files(before_dump, after_dump, target)
        return success_result(repo_echo, "present", true, added, removed, source_file_diff(before_dump, after_dump, target))
      end

      if error = yield
        return error
      end

      Dir.mkdir_p(File.dirname(target))
      existed = File.exists?(target)
      prior_content = existed ? File.read(target) : nil
      if existed && !prior_content.to_s.empty?
        # Appending preserves the file's existing bytes; real's save
        # would rewrite them parsed, but the stored line itself and
        # every result field are identical either way, and a rollback
        # below restores bytes exactly.
        File.open(target, "a", &.puts(normalized))
      else
        File.write(target, "#{normalized}\n")
      end
      # Real applies `mode` only to files it created in this run;
      # appending to a pre-existing file leaves its mode alone
      # (live-verified: 0664 seed keeps 0664 under mode: 0600).
      if is_new_target || !existed
        apply_owner_group_mode(target, nil, nil, @params["mode"]?)
      end

      if update_cache
        retries = int_param("update_cache_retries", AptRepositoryCacheRetry::DEFAULT_UPDATE_CACHE_RETRIES)
        if failure = settle_cache_update(retries) { rollback_line(target, normalized, prior_content) }
          return failure
        end
      end

      added, removed = dump_diff_files(before_dump, after_dump, target)
      result = success_result(repo_echo, "present", true, added, removed, source_file_diff(before_dump, after_dump, target))
      result.extra["warnings"] = JSON.parse(@warnings.to_json) unless @warnings.empty?
      result
    end

    # #add's disabled-copy path: enable every matching line in place
    # and report changed with no sources_added entry, since no dump
    # key appears or disappears.
    private def add_by_reenabling(normalized : String, update_cache : Bool, check_mode : Bool, repo_echo : String, disabled_files : Array(String), & : -> PluginResult?) : PluginResult
      if check_mode
        return success_result(repo_echo, "present", true, [] of String, [] of String, empty_diff_list)
      end

      if error = yield
        return error
      end

      originals = disabled_files.map { |path| {path, File.read(path)} }
      disabled_files.each do |path|
        write_dumped_file(path, reenabled_dump(path, normalized))
      end

      if update_cache
        retries = int_param("update_cache_retries", AptRepositoryCacheRetry::DEFAULT_UPDATE_CACHE_RETRIES)
        if failure = settle_cache_update(retries) { originals.each { |path, content| File.write(path, content) } }
          return failure
        end
      end

      result = success_result(repo_echo, "present", true, [] of String, [] of String, empty_diff_list)
      result.extra["warnings"] = JSON.parse(@warnings.to_json) unless @warnings.empty?
      result
    end

    # Merged --diff entries for several touched files: real emits one
    # entry per filename whose dump key appears or disappears, and
    # none for a file that merely changes content.
    private def multi_file_diff(pairs : Array({String, String?, String?})) : JSON::Any
      return empty_diff_list unless @diff_mode
      entries = [] of JSON::Any
      pairs.each do |path, before, after|
        next if before.nil? == after.nil?
        entries << generate_unified_diff(before || "", after || "", before.nil? ? "/dev/null" : path, after.nil? ? "/dev/null" : path)
      end
      entries.empty? ? empty_diff_list : JSON::Any.new(entries)
    end

    private def remove(normalized : String, update_cache : Bool, check_mode : Bool, repo_echo : String) : PluginResult
      unless find_source(normalized)
        return success_result(repo_echo, "absent", false, [] of String, [] of String, empty_diff_list)
      end

      # Real removes every enabled copy across every file, then saves
      # each touched file in parsed form (deleting a file whose lines
      # all went) - so the file bytes afterwards are the dump, not
      # the raw originals minus the matched lines (live-verified on a
      # trailing-comment line: the file comes back with the line
      # commented out and its comment kept, joined into one entry).
      touched = files_with_source(normalized).select do |path|
        File.exists?(path) && File.read_lines(path).any? do |raw|
          parsed = PluginHelpers::AptRepositoryLine.parse_line(raw)
          parsed.enabled && parsed.source == normalized
        end
      end
      originals = touched.map { |path| {path, File.read(path)} }
      befores = touched.map { |path| {path, dumped_source_content(path)} }

      if check_mode
        added = [] of String
        removed = [] of String
        pairs = touched.map { |path| {path, dumped_source_content(path), removed_dump(path, normalized)} }
        pairs.each do |path, before, after|
          a, r = dump_diff_files(before, after, path)
          added.concat(a); removed.concat(r)
        end
        return success_result(repo_echo, "absent", true, added, removed, multi_file_diff(pairs))
      end

      touched.each do |path|
        write_dumped_file(path, removed_dump(path, normalized))
      end

      if update_cache
        retries = int_param("update_cache_retries", AptRepositoryCacheRetry::DEFAULT_UPDATE_CACHE_RETRIES)
        if failure = settle_cache_update(retries) { originals.each { |path, content| File.write(path, content) } }
          return failure
        end
      end

      added = [] of String
      removed = [] of String
      pairs = touched.map { |path| {path, befores.find { |entry| entry[0] == path }.try(&.[1]), dumped_source_content(path)} }
      pairs.each do |path, before, after|
        _a, r = dump_diff_files(before, after, path)
        removed.concat(r)
      end
      success_result(repo_echo, "absent", true, added, removed, multi_file_diff(pairs))
    end

    # Real apt_repository computes sources_added/sources_removed as the
    # set difference of the filenames (full paths) carrying at least one
    # valid source line before vs after the operation (its SourcesList
    # dump keys, live-verified against ansible-core 2.19.11: adding a
    # line to an EXISTING non-empty file reports neither field; a file
    # created by the add shows up in sources_added, one emptied/deleted
    # by the remove in sources_removed). "Valid source line" here means
    # a non-blank, non-comment line - a real dump key skips files with
    # none. The cache-update failure paths keep the fields out entirely
    # (Ansible module's fail_json exit carries only msg).
    # Undoes the just-appended line from #add's own File.open(target,
    # "a", ...) write, deleting the whole file if that leaves it empty
    # (mirrors #remove's own identical cleanup) - so a failed add: (the
    # post-write cache update failing) leaves the filesystem exactly as
    # it was found, matching Ansible's own rollback-on-failure
    # behavior for this case.
    # A failed cache update reverts to the exact bytes found before
    # the write (real's revert_sources_list restores its deepcopy);
    # a target that did not exist is removed again.
    private def rollback_line(target : String, normalized : String, prior_content : String?) : Nil
      if prior_content.nil?
        File.delete?(target)
      else
        File.write(target, prior_content)
      end
    end

    private def target_file(normalized : String, filename_source : String) : String
      PluginHelpers::AptRepositoryLine.target_sources_path(@params["filename"]?, filename_source, sources_list_d)
    end

    # ansible-playbook's own apt_repository module FAILS the task
    # when the post-add `apt-get update` itself fails (e.g. a
    # newly-added repo's GPG key can't be verified) - this used to run
    # the update and silently discard the result, always returning
    # `changed: true, failed: false` regardless. That mattered a lot
    # more than it looks: robertdebock.hashicorp's own "Install
    # repository for Debian (modern method)" task sits inside a
    # `block:`/`rescue:` specifically so a broken key falls back to the
    # legacy `apt_key` method - with the update failure swallowed here,
    # the block never saw a failure at all and the `rescue:` never ran,
    # so the broken (armored-not-dearmored) GPG key silently stuck
    # around and the LATER `apt-get install nomad` task failed instead
    # ("Unable to locate package nomad") - a real divergence from
    # Ansible, which recovers via the rescue: at the point it's supposed
    # to. Found benchmarking robertdebock.nomad.
    # ansible-core 2.19.11's apt_repository update_cache block verbatim:
    # `for retry in range(update_cache_retries)` around python-apt's
    # Cache().update(), one warn pair per failed attempt (the fail warn
    # - apt_repository's own wording, without apt.py's "retries" - then
    # the exponential backoff sleep, then the sleeping warn), and after
    # the budget is exhausted a final "Failed to update apt cache after
    # N retries: <err>" fail_json - its 'unknown reason' fallback is
    # `err if err` on the caught exception OBJECT, always truthy once any
    # attempt raised, so it fires only when NO attempt ever ran
    # (update_cache_retries <= 0) and a bare FetchFailedException's empty
    # str() is quoted verbatim as an empty reason. Every
    # FetchFailedException shape counts as a failed attempt: nonzero
    # exit, the bare fetch-failure markers, AND the signature class -
    # a top-level "E:" diagnostic line such as "E: The repository ...
    # is not signed." A failed item is what python-apt raises on, and
    # a top-level E: line is exactly how a failed item prints. The
    # warning-only shapes that apt-get prints while exiting 0 - a
    # standalone "W: GPG error ... NO_PUBKEY ..." line, and the W:
    # form of the unsigned-repo message (apt's allow-insecure path,
    # "W: The repository ... is not signed.") - raise nothing and must
    # succeed, the same changed outcome real ansible reports (verified
    # live in a jammy container: the E:-line case raises
    # FetchFailedException(e) with the W:/E: diagnostic lines as
    # str()), and each failed attempt's exception text becomes the next
    # warning's reason, with apt's two untrusted-repo lines prepended
    # once a repo has been refused authentication - never for the
    # tolerated failure shapes, whose reason stays identical and
    # unprefixed on every attempt (AptLockRetry helpers).
    private def update_cache_with_repo_retry(retries : Int32) : NamedTuple(failed: Bool, unreadable: Bool, last_reason: String)
      max_delay = int_param("update_cache_retry_max_delay", AptRepositoryCacheRetry::DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY)
      attempt = 0
      last_reason = ""
      trailing_refusal = false
      # ansible computes randomize (secrets.randbelow(1000)/1000.0) once
      # before its loop, so one call's attempts all share the same jitter
      # rather than re-drawing it per attempt
      randomize = Random.rand(1000) / 1000.0
      while attempt < retries
        cache_result = remote_exec("apt-get update")
        if apt_source_list_unreadable?(cache_result)
          reason = apt_unreadable_sources_reason(apt_fetch_failure_reason(cache_result), ->remote_exec(String), @vars)
          return {failed: true, unreadable: true, last_reason: reason}
        end
        if cache_result[:exit_code] == 0 && !apt_fetch_failed?(cache_result)
          return {failed: false, unreadable: false, last_reason: ""}
        end
        reason = apt_fetch_failure_reason(cache_result)
        last_reason, trailing_refusal = apt_fetch_attempt_reason(reason, trailing_refusal)
        @warnings << "Failed to update cache after #{attempt + 1} due to #{last_reason} retry, retrying"
        delay = apt_repository_retry_delay(attempt, max_delay, randomize)
        retry_sleep(delay)
        # ansible formats the delay with int(round(delay)) (Python round,
        # ties-to-even: 1.7s -> "2"), NOT %i truncation
        @warnings << "Sleeping for #{AptRepositoryCacheRetry.sleeping_seconds(delay)} seconds, before attempting to update the cache again"
        attempt += 1
      end
      {failed: true, unreadable: false, last_reason: last_reason}
    end

    # Shared tail of add() and remove()'s `if update_cache` block: the
    # retry loop's outcome decides between "fine, carry on" (nil) and the
    # two failure shapes real's apt_repository.py produces.
    #
    # Unreadable source list (apt's "The list of sources could not be
    # read."): python-apt's apt_pkg.Error comes from `apt.Cache()`
    # construction, i.e. before the loop's first attempt, and
    # apt_repository.py's only handler around that block is
    # `except OSError`, which does not catch a SystemError - so the module
    # dies there. No warnings, no "Failed to update apt cache after N
    # retries" wrapper (that message belongs to the loop's own fail_json),
    # and no revert_sources_list either: the change the module just saved
    # stays saved (issue #2364, darkwizard242.keybase warm, where the
    # keybase package's own `signed-by=` line and the role's plain line
    # for the same repo coexist).
    #
    # Exhausted retries: ansible's loop rolls the sources list back before
    # its final fail_json, rather than leaving a broken repo definition
    # behind - found via robertdebock.hashicorp's own block:/rescue:
    # pattern (modern signed-by method, falling back to the legacy apt_key
    # method on failure): without the rollback, the modern method's own
    # (unsigned-key, update-failed) line stayed in the SAME target file
    # the legacy method's retry also writes to, so the legacy attempt's
    # differently-formatted line landed ALONGSIDE it instead of alone -
    # two conflicting `signed-by=` definitions for the same repo URL in
    # one file, which apt itself then refuses outright, turning one
    # recoverable failure into two. *revert* is that rollback, per
    # direction (add strips the line it appended, remove restores the
    # file's bytes).
    private def settle_cache_update(retries : Int32, &revert : -> Nil) : PluginResult?
      outcome = update_cache_with_repo_retry(retries)
      return PluginResult.module_crash(outcome[:last_reason]) if outcome[:unreadable]
      return nil unless outcome[:failed]

      revert.call
      # Real fail_json(msg=...) carries ONLY changed=false + msg - no
      # repo/state keys, and changed stays false (the file was reverted
      # before failing, live-verified vs 2.19.11, round 5215000 confirm:
      # real changed=8 vs krikri changed=9 in the recap came from this
      # +1). 'unknown reason' only when no attempt ever ran - ansible's
      # fallback is `err if err` on the exception OBJECT (see
      # update_cache_with_repo_retry), so a bare FetchFailedException's
      # empty reason is quoted verbatim.
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "Failed to update apt cache after #{retries} retries: #{retries <= 0 ? "unknown reason" : outcome[:last_reason]}"
      )
      result.extra["warnings"] = JSON.parse(@warnings.to_json) unless @warnings.empty?
      result
    end

    private def int_param(name : String, default : Int32) : Int32
      raw = @params[name]?
      return default unless raw
      raw.to_i? || default
    end

    # Reads VERSION_CODENAME= from /etc/os-release - matches
    # Ansible's own `distro.codename` default for `ppa:` lines without an
    # explicit `codename:` (the `distro` library reads the same file;
    # verified against its actual behavior, not assumed).
    private def detect_codename : String?
      return nil unless File.exists?("/etc/os-release")

      File.each_line("/etc/os-release") do |line|
        return line.split('=', 2)[1].strip.strip('"') if line.starts_with?("VERSION_CODENAME=")
      end

      nil
    end

    # Fetches the PPA's signing-key fingerprint from the Launchpad API,
    # then imports it - via `apt-key adv --recv-keys` when that binary
    # exists (Ansible's own preferred path, and the one real Ubuntu
    # 24.04 still actually takes: `apt-key` is deprecated there but not
    # yet removed, unlike on current Debian, confirmed by checking both
    # directly rather than assuming either), or by exporting it from the
    # keyserver into an APT_KEY_DIRS keyfile via plain `gpg` otherwise.
    # Returns nil on success, or a failed PluginResult if any step didn't
    # work. See the class doc above for the full verified-against-real-
    # Ansible breakdown.
    #
    # `apt-key adv --recv-keys` genuinely fetches-and-imports from the
    # keyserver in one step; bare `gpg --export <fingerprint>` (Ansible's own fallback command when `apt-key` is absent) does
    # *not* - `--export` only ever reads a key already present in the
    # local keyring, `--keyserver` alongside it does nothing on modern
    # GnuPG (confirmed directly: gpg 2.4.4 exits 0 with "WARNING:
    # nothing exported" and empty output for a key never previously
    # imported). Ansible's own fallback command hits this identical
    # empty-output failure on any system without `apt-key` and a
    # sufficiently modern `gpg` - a genuine, reproducible gap in
    # Ansible's own module, not something introduced here, and not
    # something to silently "fix" by deviating from what Ansible
    # actually runs (parity means matching real behavior, bugs
    # included) - see the compat verification note in git log.
    # Ansible's own wrapper around EVERY Launchpad fetch failure:
    # "failed to fetch PPA information, error was: <error>" - the
    # inner text is Python's exception string, so a socket read
    # timeout reads "Connection failure: The read operation timed
    # out" (real, round 5222000 warm PPA fetch against a timing-out
    # network) where this engine's IO::TimeoutError says "Read
    # timed out", and an HTTP error reads urllib's str(HTTPError)
    # ("HTTP Error 404: Not Found"). fetch_ppa_signing_key raises the
    # inner text only; the prefix is added exactly once, here.
    private def ppa_info_failure(ex : Exception) : PluginResult
      inner = ex.message == "Read timed out" ? "Connection failure: The read operation timed out" : (ex.message || "unknown error")
      PluginResult.new(changed: false, failed: true, msg: "failed to fetch PPA information, error was: #{inner}")
    end

    # Carries the fail_json-shaped result of a probe that could not run at
    # all (apt-key exists but exits non-zero); #handle_ppa turns it into the
    # task's own failure.
    class AptKeyProbeFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(@result.msg)
      end
    end

    # Ansible's UbuntuSourcesList#_key_already_exists, which add_source
    # calls before its `if not self.module.check_mode` gate: `apt-key
    # export <fingerprint>` under check_rc=True when apt-key exists,
    # otherwise `gpg --list-packets` over /etc/apt/trusted.gpg and every
    # file in APT_KEY_DIRS, looking for the fingerprint in the output.
    # Real judges only the apt-key stderr (`bool(not err or 'nothing
    # exported' not in err)`): the deprecation warning it always prints
    # means nothing, only GnuPG's "nothing exported" means "missing".
    private def key_already_exists?(fingerprint : String) : Bool
      if apt_key = Process.find_executable("apt-key")
        # real's run_command_environ_update for this probe:
        # get_best_parsable_locale's result in all five locale vars, so
        # apt-key/gpg messages stay parseable on a non-English host.
        locale = best_parsable_locale { |cmd| remote_exec(cmd) }
        locale = "C" unless locale.matches?(/\A[A-Za-z0-9_.@+-]+\z/)
        result = remote_exec("LANG=#{locale} LC_ALL=#{locale} LC_MESSAGES=#{locale} LC_CTYPE=#{locale} LANGUAGE=#{locale} #{Shell.quote_arg(apt_key)} export #{shell_single_quote(fingerprint)}")
        if result[:exit_code] != 0
          raise AptKeyProbeFailure.new(
            PluginHelpers::RunCommandFailure.nonzero_exit(
              "#{apt_key} export #{fingerprint}", result[:exit_code], result[:stdout], result[:stderr]
            )
          )
        end
        return !result[:stderr].includes?("nothing exported")
      end

      gpg_key_exists?(fingerprint)
    end

    private def gpg_key_exists?(fingerprint : String) : Bool
      gpg = Process.find_executable("gpg")
      return false unless gpg

      keyfiles = ["/etc/apt/trusted.gpg"]
      PluginHelpers::AptPpa::KEY_DIRS.each do |dir|
        next unless Dir.exists?(dir)
        Dir.children(dir).each do |name|
          keyfiles << File.join(dir, name) unless name.starts_with?('.')
        end
      end

      keyfiles.any? do |keyfile|
        next false unless File.exists?(keyfile)
        remote_exec("#{Shell.quote_arg(gpg)} --list-packets #{shell_single_quote(keyfile)}")[:stdout].includes?(fingerprint)
      end
    end

    private def ensure_ppa_key(ppa : PluginHelpers::AptPpa::Info, codename : String, fingerprint : String?) : PluginResult?
      unless fingerprint
        begin
          fingerprint = fetch_ppa_signing_key(ppa)
        rescue ex
          return ppa_info_failure(ex)
        end
      end

      if apt_key = Process.find_executable("apt-key")
        remote_exec("#{apt_key} adv --recv-keys --no-tty --keyserver #{KEYSERVER} #{shell_single_quote(fingerprint)}")
        return nil
      end

      import_via_gpg(ppa, codename, fingerprint)
    end

    private def import_via_gpg(ppa : PluginHelpers::AptPpa::Info, codename : String, fingerprint : String) : PluginResult?
      keydir = PluginHelpers::AptPpa::KEY_DIRS.find { |dir| Dir.exists?(dir) }
      unless keydir
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Unable to find any existing apt gpg repo directories, tried the following: #{PluginHelpers::AptPpa::KEY_DIRS.join(", ")}"
        )
      end

      keyfile = File.join(keydir, PluginHelpers::AptPpa.keyfile_name(ppa, codename))
      remote_exec("gpg --no-tty --keyserver #{KEYSERVER} --export #{shell_single_quote(fingerprint)} > #{shell_single_quote(keyfile)}")

      unless File.exists?(keyfile) && File.size(keyfile) > 0
        return PluginResult.new(changed: false, failed: true, msg: "Unable to get required signing key")
      end

      nil
    end

    # `_ppa_api_base` is the Launchpad-API spec seam, same family as
    # `_sources_list`/`_apt_get_paths`: it only rewrites the base the PPA
    # metadata URL is built from, so the specs can drive the fetch (and
    # its failure shapes) against a local server instead of the real
    # Launchpad API. Playbooks never see it (Ansible has no such
    # parameter, and anything unknown it would reject).
    private def ppa_api_url(ppa : PluginHelpers::AptPpa::Info) : String
      if base = @params["_ppa_api_base"]?
        return "#{base.rstrip('/')}/~#{ppa.owner}/+archive/#{ppa.name}"
      end
      PluginHelpers::AptPpa.api_url(ppa)
    end

    private def fetch_ppa_signing_key(ppa : PluginHelpers::AptPpa::Info) : String
      uri = URI.parse(ppa_api_url(ppa))
      client = TLSBackend.client(uri)
      client.connect_timeout = 10.seconds
      client.read_timeout = 10.seconds

      response = client.get(uri.request_target, headers: HTTP::Headers{"Accept" => "application/json"})
      # Ansible's fetch_url reports a non-200 as Python's own
      # str(HTTPError), "HTTP Error <code>: <reason>" ("HTTP Error 404:
      # Not Found" for a deleted PPA) - that exact text is what lands
      # after ppa_info_failure's "failed to fetch PPA information, error
      # was: " prefix.
      raise "HTTP Error #{response.status_code}: #{response.status_message}" unless response.status_code == 200

      data = JSON.parse(response.body)
      data["signing_key_fingerprint"]?.try(&.as_s?) || raise "PPA response did not include a signing_key_fingerprint"
    ensure
      client.try(&.close)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::AptRepositoryPlugin.new(config)
plugin.run
