require "base64"

require "./remote_staging"
require "./plugin_manager"
require "./shell"

module Krikri
  # Wire protocol for task batching (on by default; --no-batching
  # disables it): builds the bash script
  # that runs several plugin invocations in one SSH round trip, and parses
  # the results back out.
  #
  # Both directions use base64 framing, never marker strings mixed into a
  # plugin's own stdout/stderr - a shell/command task's captured output
  # could in principle contain anything, including a string that collides
  # with a hand-picked delimiter. Base64's own alphabet structurally can't
  # produce that collision, so this is immune to it rather than merely
  # unlikely to hit it.
  #
  # The generated script is meant to be piped via a single `ssh ... bash
  # -s` invocation's stdin. Each step's config is embedded in the script
  # itself (also base64) rather than streamed separately over that same
  # stdin - interleaving "script source" and "step data" on one stdin
  # stream is a well-known footgun (bash's own script-reading can read
  # ahead in blocks, not strictly line-by-line, corrupting the boundary
  # between where the script ends and data begins). A single
  # self-contained script sidesteps that entirely.
  #
  # Assumes GNU coreutils `base64` (supports `-w0`, no line wrapping) on
  # the target - consistent with this project's existing assumption of a
  # Debian/RHEL-family Linux target elsewhere (dpkg/rpm detection, etc.).
  module BatchScript
    # `/var/tmp`, not `/tmp` - see PluginManager.remote_plugin_dir for
    # why (some hardening roles remount `/tmp` as a fresh, empty tmpfs
    # mid-play, which would silently wipe this batch's own per-step
    # output files out from under it).
    REMOTE_DIR_BASE = RemoteStaging::BASE

    # Per-connecting-user parent for batch working dirs, sharing the
    # plugin staging dir's `<user>-<hash>` tag (PluginManager.staging_dir_tag):
    # /var/tmp is sticky-world, so the old single shared parent was an
    # entirely predictable path any local user could pre-create before
    # krikri's first run (the CVE-2014-3498 class), and two krikri users
    # on one host fought over it. Per-user, that cross-user race
    # disappears; the generated script's owner/symlink checks stay as
    # defense in depth. Lives *under* the plugin staging base (not
    # beside it) so this script's 0700 chmod can never clobber the
    # staging base's deliberately traversable 0711 (a `become_user:`
    # exec reaches binaries through it).
    def self.remote_dir_prefix(remote_user : String?) : String
      user = remote_user.presence || "root"
      "#{REMOTE_DIR_BASE}-#{PluginManager.staging_dir_tag(user)}/batch"
    end

    # awk program (POSIX awk, run against one step's stdout file) that
    # answers "does this result JSON have a TOP-LEVEL \"failed\": true?"
    # - exits 0 when it does. Tracks JSON string/escape state and brace
    # depth so "failed" keys nested inside result values (uri:'s parsed
    # response body, string-valued fields carrying escaped copies) never
    # trip it. The result is always a single-line compact JSON object,
    # so per-line state resets are harmless.
    TOP_LEVEL_FAILED_AWK = <<-AWK
      {
        line = $0
        depth = 0
        in_str = 0
        prev = ""
        failed = 0
        bs_run = 0
        n = length(line)
        q = sprintf("%c", 34)
        bs = sprintf("%c", 92)
        key = q "failed" q ":"
        for (i = 1; i <= n; i++) {
          c = substr(line, i, 1)
          if (in_str) {
            if (c == bs) {
              bs_run++
            } else {
              # a quote closes the string only when the run of
              # immediately-preceding backslashes is even (an odd run
              # escapes it: "x" ends with an escaped backslash, so the
              # quote is the real terminator)
              if (c == q && bs_run % 2 == 0) in_str = 0
              bs_run = 0
            }
          } else if (depth == 1 && substr(line, i, 9) == key && substr(line, i + 9) ~ /^ *true/) {
            failed = 1
          } else if (c == q) {
            in_str = 1
          } else if (c == "{" || c == "[") {
            depth++
          } else if (c == "}" || c == "]") {
            depth--
          }
          prev = c
        }
        exit (failed ? 0 : 1)
      }
      AWK

    # One step to run remotely as part of a batch.
    struct Step
      # Already resolved via PluginManager.remote_plugin_target - the
      # bare plugin path, or `sudo -n -u <user> -- <path>` if become:.
      # Used only by the bash-script transport below; the daemon
      # transport (perf item 3) dispatches
      # by module NAME inside an already-running process instead, and
      # gets its privilege from which daemon it is sent to.
      getter plugin_target : String
      # This step's full config, exactly what would be piped via stdin
      # in the non-batched path (PluginManager#execute_remote_plugin).
      getter config_json : String
      getter? ignore_errors : Bool
      # Simple (non-FQCN) module name, for the daemon transport's own
      # dispatch table.
      getter module_name : String
      # The become_user this step must run as, or nil for none. This is
      # the daemon KEY: a daemon is one resident process running as one
      # fixed user, so only steps agreeing on this value can share one
      # daemon batch request - see TaskExecutor#run_batch_steps.
      getter become_user : String?
      # The step's resolved become_flags, or nil for none. Carried so the
      # batch DAEMON transport can refuse a group whose steps need a
      # login-shell escalation (only the script transport's per-step sudo
      # wrapper honours those) - see TaskExecutor#try_daemon_batch.
      getter become_flags : String?
      # The step's resolved become_method (nil means ansible's `sudo`
      # default). The script transport's own wrapper uses it to build the
      # right command line; the DAEMON transport refuses a group whose
      # steps ask for another become plugin, since a daemon is spawned once
      # under sudo (issue #2509).
      getter become_method : String?
      # The step's fully-substituted module params, carried so the batch
      # consumers can attach the same `invocation.module_args` block to the
      # interpreted result the non-batched path does (attach_invocation
      # builds it from exactly these params). nil for the loops path's
      # forced-ignore_errors reconstruction before forwarding.
      getter params : Hash(String, String)?

      def initialize(@plugin_target : String, @config_json : String, @ignore_errors : Bool,
                     @module_name : String = "", @become_user : String? = nil,
                     @params : Hash(String, String)? = nil, @become_flags : String? = nil,
                     @become_method : String? = nil)
      end
    end

    struct StepResult
      getter exit_code : Int32
      getter stdout : String
      getter stderr : String

      def initialize(@exit_code : Int32, @stdout : String, @stderr : String)
      end
    end

    # Builds the full script for one batch. *batch_id* should be unique
    # per invocation (avoids any risk of colliding with a leftover
    # directory from an earlier batch against the same host).
    # *remote_user* is the connecting SSH user - it names the per-user
    # parent directory (see #remote_dir_prefix).
    def self.build(batch_id : String, steps : Array(Step), remote_user : String? = nil) : String
      prefix = remote_dir_prefix(remote_user)
      dir = "#{prefix}/batch-#{batch_id}"
      base = File.dirname(prefix)
      s = String.build do |io|
        io << "#!/bin/bash\n"
        io << "set -u\n"
        # Real Ansible runs every module under the connecting user's login
        # umask (typically 022), so a `file:` task creating a missing
        # ancestor dir (e.g. /var/www) gets 0755 and reports "mode": "0755".
        # Letting the steps inherit this script's 077 made it 0700 (#326).
        # 077 is only for the batch-dir setup below.
        io << "U=$(umask)\n"
        io << "umask 077\n"
        io << "B=" << Shell.single_quote(base) << "\n"
        io << "P=" << Shell.single_quote(prefix) << "\n"
        io << RemoteStaging.staging_check_functions << "\n"
        # Parent dir checks: same threat class the plugin staging path
        # defends against (a local user pre-creating the directory before
        # our first run, then reading - or swapping - everything we put
        # under it). Step .out/.err files carry module stdout/stderr,
        # which can contain secrets. The parent is per-connecting-user
        # now (see #remote_dir_prefix), so a *second krikri user* can no
        # longer collide with it - the checks below stay as defense in
        # depth against a hostile pre-creation at this user's own
        # predictable path, and unlike the old `chmod ... || true` they
        # fail closed: a chmod that can't take effect means someone else
        # owns the directory, and the owner check that follows aborts.
        io << "if [ -e \"$P\" ] && ! [ -d \"$P\" ]; then echo 'krikri batch dir parent is not a directory' >&2; exit 75; fi\n"
        io << "if krikri_staging_unsafe \"$B\"; then echo 'krikri batch dir base unsafe (symlink or foreign owner)' >&2; exit 75; fi\n"
        io << "mkdir -p \"$P\"\n"
        io << "chmod 700 \"$P\"\n"
        io << "if [ -L \"$P\" ] || [ \"$(krikri_owner_uid \"$P\")\" != \"$(id -u)\" ]; then echo 'krikri batch dir parent unsafe (symlink or foreign owner)' >&2; exit 75; fi\n"
        # Sweep stale batch dirs: dump's rm -rf only runs on normal
        # completion - a SIGKILLed SSH connection orphans the dir (and
        # its step output) on the host indefinitely. Only dirs older
        # than an hour, owned by us, go - a concurrent run's live batch
        # is minutes old at most (ids are SecureRandom, so no collision
        # either way).
        io << "find \"$P\" -maxdepth 1 -name 'batch-*' -type d -user \"$(id -u)\" -mmin +60 -exec rm -rf {} + 2>/dev/null || true\n"
        io << "D=" << dir << "\n"
        io << "mkdir -p \"$D\"\n"
        io << "chmod 700 \"$D\"\n"
        # Same owner+symlink check the parent gets: the random batch id
        # makes pre-creating this exact path impractical, but the
        # asymmetry (parent verified, child blindly trusted) was its own
        # finding - same check, same style.
        io << "if [ -L \"$D\" ] || [ \"$(krikri_owner_uid \"$D\")\" != \"$(id -u)\" ]; then echo 'krikri batch dir unsafe (symlink or foreign owner)' >&2; exit 75; fi\n"
        io << dump_function << "\n"
        io << env_fingerprint_function << "\n"
        # $D is chmod 700 explicitly, so step .out/.err stay owner-private
        # under the restored umask.
        io << "umask \"$U\"\n"
        io << "ENV_SIG=$(env_fingerprint)\n"

        steps.each_with_index do |step, idx|
          if idx > 0
            io << "if [ \"$(env_fingerprint)\" != \"$ENV_SIG\" ]; then rm -rf \"$D\"; echo 'RESTART " << idx << "'; exit 0; fi\n"
          end
          encoded = Base64.strict_encode(step.config_json)
          io << "echo " << shell_single_quote(encoded) << " | krikri_b64d | " << step.plugin_target
          io << " > \"$D/#{idx}.out\" 2> \"$D/#{idx}.err\"\n"
          io << "echo $? > \"$D/#{idx}.rc\"\n"

          unless step.ignore_errors?
            io << "rc=$(cat \"$D/#{idx}.rc\")\n"
            # Failed-detection: a depth-aware awk scan, not a naive grep.
            # The old `grep -q '"failed":true'` matched the byte sequence
            # ANYWHERE in the step's stdout - but a plugin's result JSON
            # can legitimately CONTAIN that sequence without having
            # failed: uri: embeds a parsed JSON response body at
            # result.json (an API answering {"failed": true} with a 200
            # is the canonical case), and any string-valued field can
            # carry escaped copies. The awk tracks JSON string/escape
            # state and brace depth and only trips on the TOP-LEVEL
            # "failed" key - the same question the daemon transport's
            # JSON parse answers, so both transports now agree on what
            # "failed" means.
            io << "if [ \"$rc\" != \"0\" ] || awk '"
            io << TOP_LEVEL_FAILED_AWK
            io << "' \"$D/#{idx}.out\" 2>/dev/null; then\n"
            io << "  dump\n"
            io << "  exit 0\n"
            io << "fi\n"
          end

          # Stream each step's result out as soon as it completes (AFTER
          # the fail-fast check above, which reads the step's .rc file -
          # dump_one deletes it), instead of holding every result until
          # the end-of-script dump. The SSH transport carrying this
          # script can die mid-script (sshd session killed mid-play,
          # network drop, host reboot) - with end-only dumping the
          # transport death then destroys the results of steps that
          # COMPLETED, and the controller books the whole group
          # unreachable. Real Ansible runs every task as its own ssh
          # round trip, so its completed tasks stay ok (live-verified on
          # Atlantic.net, probe role kop_sshd_batch vs ansible-core
          # 2.19.11, 2026-10-08: real recapped `ok=2 unreachable=1` -
          # gather_facts + the pre-death task - while this engine
          # recapped `ok=1`). Streaming keeps the already-transmitted
          # results in the captured stdout, where #parse recovers them
          # byte-identically.
          io << "dump_one #{idx}\n"
        end

        io << "dump\n"
      end
      s
    end

    private def self.env_fingerprint_function : String
      <<-BASH
      krikri_stat_line() {
        stat -c '%n %s %y' "$1" 2>/dev/null || stat -f '%N %z %Sm' "$1" 2>/dev/null
      }
      env_fingerprint() {
        {
          for f in "${HOME:-}/.bashrc" "${HOME:-}/.bash_profile" "${HOME:-}/.bash_login" "${HOME:-}/.profile" "${HOME:-}/.bash_aliases" "${HOME:-}/.bash_env" /etc/bashrc /etc/bash.bashrc /etc/profile /etc/environment /etc/zshrc /etc/zprofile /etc/zshenv; do
            if [ -e "$f" ]; then krikri_stat_line "$f"; else printf '%s -\\n' "$f"; fi
          done
          for d in "${HOME:-}/.bashrc.d" "${HOME:-}/.profile.d" /etc/profile.d /etc/environment.d; do
            if [ -e "$d" ]; then
              krikri_stat_line "$d"
              for f in "$d"/*; do [ -e "$f" ] || continue; krikri_stat_line "$f"; done
            else
              printf '%s -\\n' "$d"
            fi
          done
          if [ -n "${BASH_ENV:-}" ]; then
            if [ -e "$BASH_ENV" ]; then krikri_stat_line "$BASH_ENV"; else printf '%s -\\n' "$BASH_ENV"; fi
          fi
        } 2>/dev/null
      }
      BASH
    end

    private def self.dump_function : String
      <<-BASH
      krikri_b64d() {
        base64 -d 2>/dev/null || base64 -D
      }
      krikri_b64e() {
        base64 -w0 2>/dev/null || { base64 -b 0 2>/dev/null || base64; } | tr -d '\\n'
      }
      dump_one() {
        n=$1
        [ -e "$D/$n.rc" ] || return 0
        rc=$(cat "$D/$n.rc")
        printf 'OUT %s %s ' "$n" "$rc"
        krikri_b64e < "$D/$n.out"
        printf '\\n'
        printf 'ERR %s ' "$n"
        krikri_b64e < "$D/$n.err"
        printf '\\n'
        rm -f "$D/$n.rc" "$D/$n.out" "$D/$n.err"
      }
      dump() {
        for f in "$D"/*.rc; do
          [ -e "$f" ] || continue
          dump_one "$(basename "$f" .rc)"
        done
        rm -rf "$D"
      }
      BASH
    end

    # Single-quotes *str* for shell embedding - shared implementation in
    # ./shell.cr (was its own copy, drift risk for a security-relevant
    # primitive).
    private def self.shell_single_quote(str : String) : String
      Shell.single_quote(str)
    end

    # The step index a script stopped at because the target's shell startup
    # files changed since it started (see build's RESTART line), or nil.
    def self.restart_index(raw_stdout : String) : Int32?
      raw_stdout.each_line do |line|
        if m = line.match(/\ARESTART (\d+)\z/)
          return m[1].to_i
        end
      end
      nil
    end

    # Parses a batch script's stdout (as captured from the single SSH
    # invocation that ran it) back into per-step results, keyed by the
    # step's original index. A step whose index is missing never ran (the
    # script halted before reaching it, or the whole batch never started)
    # - callers must not treat a missing entry as an error on its own.
    def self.parse(raw_stdout : String) : Hash(Int32, StepResult)
      outs = {} of Int32 => {Int32, String}
      errs = {} of Int32 => String

      raw_stdout.each_line do |line|
        if m = line.match(/\AOUT (\d+) (-?\d+) (.*)\z/)
          begin
            outs[m[1].to_i] = {m[2].to_i, Base64.decode_string(m[3])}
          rescue
            # Per-step results are streamed as they complete (see build),
            # so a transport death mid-script can truncate the FINAL
            # line mid-base64. An un-decodable payload is not a step
            # result - leave the step missing so callers classify it
            # (unreachable) instead of crashing the parse.
          end
        elsif m = line.match(/\AERR (\d+) (.*)\z/)
          begin
            errs[m[1].to_i] = Base64.decode_string(m[2])
          rescue
          end
        end
      end

      results = {} of Int32 => StepResult
      outs.each do |step_index, (exit_code, stdout)|
        results[step_index] = StepResult.new(exit_code, stdout, errs[step_index]? || "")
      end
      results
    end

    # Stamps the steps whose results never arrived when the SSH
    # transport died mid-script (ssh's own 255 exit), leaving the steps
    # that DID complete - their streamed results are in *parsed* via
    # #parse - untouched. Real Ansible runs every task as its own ssh
    # round trip, so a mid-play sshd death books the already-completed
    # tasks as ok and only the task in flight as UNREACHABLE; without
    # this stamping the missing steps would have no entry at all, which
    # execute_batch_group's contract reads as "skipped", silently NOT
    # running tasks the playbook asked for.
    #
    # The 255 gate is what makes this safe: a batch script that COMPLETED
    # always exits 0 (a failing step dumps and exits 0; the staging-
    # safety refusals exit 75), so 255 can only come from ssh itself.
    # Public (spec seam) because run_batch_script applies it to live
    # transport output and the partial-recovery contract is worth pinning
    # down directly.
    def self.stamp_missing_on_transport_death(parsed : Hash(Int32, StepResult), exit_code : Int32, stderr : String, step_count : Int32) : Hash(Int32, StepResult)
      return parsed unless exit_code == 255
      (0...step_count).each do |idx|
        unless parsed.has_key?(idx)
          parsed[idx] = StepResult.new(exit_code, "", stderr)
        end
      end
      parsed
    end

    # Stamps the steps a batch script that exited NONZERO never produced
    # results for, once the transport-death stamping above has had its
    # turn - the script's own pre-step aborts are the case it exists for,
    # the staging-safety refusals (exit 75: a batch directory that is a
    # file, a symlink or foreign-owned, or one a full disk simply failed
    # to create) above all. The script refuses BEFORE any step runs, so
    # #parse recovers nothing; unlabeled, every member of the group then
    # falls through execute_batch_group's "no entry = skipped" contract.
    # Atlantic round 29896654 (0xRedpoll.ludus_mythic_teamserver, issue
    # #834) turned exactly that into the worst possible report: seventeen
    # consecutive tasks printed `skipping:` and the run exited 0 while
    # real Ansible - one ssh round trip per task - fails the task in
    # flight (its own temporary-directory creation fails the same way on
    # a full disk) and halts the host. The stamped steps carry the
    # script's own evidence; interpret_remote_result books them as failed
    # tasks (the refusal stderr names krikri's batch dir, never the ssh
    # transport), the first member's failure halts the host, and the
    # members after it stay silent exactly like real's post-failure
    # tasks.
    #
    # A completed script always exits 0 (a failing step dumps and exits
    # 0), so any nonzero exit leaves at least one step without a result
    # of its own making - including a mid-script death ssh reports with a
    # non-255 status (the transport-death stamp only answers 255). Steps
    # whose results DID arrive (streamed before the death, or a fail-fast
    # dump - though a fail-fast always exits 0) are left untouched.
    #
    # Public (spec seam) like stamp_missing_on_transport_death, for the
    # same reason.
    def self.stamp_missing_on_nonzero_exit(parsed : Hash(Int32, StepResult), exit_code : Int32, stderr : String, step_count : Int32) : Hash(Int32, StepResult)
      return parsed if exit_code == 0
      (0...step_count).each do |idx|
        unless parsed.has_key?(idx)
          parsed[idx] = StepResult.new(exit_code, "", stderr)
        end
      end
      parsed
    end
  end
end
