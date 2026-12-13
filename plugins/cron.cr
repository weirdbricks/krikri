#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/cron_table"

module Krikri
  # Cron plugin - manages a named entry in a crontab-style file
  # Compatible with (a subset of) Ansible's ansible.builtin.cron module
  #
  # Parameters:
  #   name (required): Unique identifier for the entry - stored as a
  #     "#Ansible: <name>" comment marker so the entry can be found again.
  #     With env: true this is instead the NAME of a crontab environment
  #     variable (see env below).
  #   job (required unless state: absent; `value:` is its documented
  #     alias - cron.py's `job=dict(type='str', aliases=['value'])`):
  #     The command to run. With env: true, the variable's VALUE instead.
  #     env-mode roles in the wild (infOpen.lynis, round 811204) spell it
  #     `value:`, so the alias must resolve or the task fails validation
  #     even though ansible-playbook accepts it.
  #   minute/hour/day/month/weekday (optional, default "*")
  #   special_time (optional): reboot/yearly/annually/monthly/weekly/daily/hourly
  #     - overrides minute/hour/day/month/weekday
  #   state (optional): present (default) or absent
  #   disabled (optional): comment the entry out instead of removing it
  #   env (optional, default false): manage a crontab ENVIRONMENT VARIABLE
  #     line instead of a scheduled job - writes `NAME="value"` (job is the
  #     value), with no marker comment. A NEW variable defaults to the TOP
  #     of the crontab (real cron.py's add_env), insertafter/insertbefore
  #     position it relative to another declared variable (naming a
  #     nonexistent one is a hard failure, "Variable named '%s' not
  #     found.", unlike real cronvar's silent drop), and a name containing
  #     a space is rejected ("Invalid name for environment variable").
  #   insertafter/insertbefore (optional, mutually exclusive; env: yes
  #     and state: present only - real cron.py fails with "Insertafter
  #     and insertbefore parameters are valid only with env=yes"
  #     otherwise): position a NEW env variable relative to the named
  #     existing one.
  #   backup (optional, default false): before modifying the crontab,
  #     save a copy to a "/tmp/crontabXXXXXXXX" file (real cron.py's
  #     tempfile.mkstemp(prefix='crontab') convention, 0600 perms) and
  #     report its path as `backup_file` in the result - only when
  #     something actually changed (Ansible module deletes the backup
  #     otherwise). Never taken in check mode.
  #   user (optional): included as a field in the entry line when
  #     cron_file: is given (cron.d style); when cron_file: is omitted,
  #     selects WHICH user's live crontab to edit instead (`crontab -u
  #     <user>`) and is NOT itself part of the rendered line (a user's
  #     own personal crontab has no user column) - defaults to whatever
  #     user this plugin process is already running as.
  #   cron_file (optional): path to a crontab-style file under
  #     /etc/cron.d to manage instead of a live user crontab -
  #     Ansible's own default (this param omitted) edits the live
  #     crontab via the `crontab` command.
  #
  # Real bug found benchmarking geerlingguy.certbot's own "Add cron job
  # for certbot renewal" task, which uses exactly the default (no
  # cron_file:) form - this was a documented, deliberate scope cut
  # ("editing this process's real login crontab as a side effect of an
  # automated test run is not something tests here are willing to
  # risk"), narrower than it needed to be: the risk is real for THIS
  # process's own crontab specifically, not for managing an arbitrary
  # target user's crontab via `crontab -u`, which is exactly what this
  # module needs to do when actually deployed. Implemented by shelling
  # out to `crontab -u <user> -l`/`crontab -u <user> <tmpfile>` (same
  # PluginHelpers::CronTable upsert logic the cron_file: path already
  # uses) rather than adding a live-crontab spec that could still
  # corrupt whoever runs this test suite's own real crontab.
  class CronPlugin < BasePlugin
    # ansible.builtin.cron's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.cron). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[backup disabled env]
    end

    def execute : PluginResult
      result = execute_impl
      warnings = [] of String
      if cron_warning = cron_file_warning
        warnings << cron_warning
      end
      warnings << "Job should not contain line breaks" if job_line_break_warning?(result)
      result.extra["warnings"] = JSON::Any.new(warnings.map { |warn_text| JSON::Any.new(warn_text) }) unless warnings.empty?
      result
    end

    # Real main(): an interior line break in the rendered `job` (after
    # the leading/trailing strip) emits a module warning. Asked only of
    # a successful non-env run - the warning rides on the exit, and a
    # failed task's warning shape is the fail_json one.
    private def job_line_break_warning?(result : PluginResult) : Bool
      return false if result.failed?
      return false if true?(@params["env"]?)
      return false unless (@params["state"]? || "present") == "present"
      job = @params["job"]?
      return false unless job
      stripped = job.strip("\r\n")
      stripped.includes?('\r') || stripped.includes?('\n')
    end

    # cron.py main(): module.warn when the cron_file basename falls outside
    # [A-Z0-9_-] (case-insensitive) - the warning rides on the result.
    private def cron_file_warning : String?
      cron_file = @params["cron_file"]?
      return nil if cron_file.nil? || cron_file.empty?
      base = File.basename(cron_file)
      return nil if base.matches?(/\A[A-Z0-9_-]+\z/i)
      %(Filename portion of cron_file ("#{base}") should consist solely of upper- and lower-case letters, digits, underscores, and hyphens)
    end

    private def execute_impl : PluginResult
      validate_bool_params!
      name = @params["name"]?
      return missing_param("name") unless name

      env = true?(@params["env"]?)
      insertafter = @params["insertafter"]?
      insertbefore = @params["insertbefore"]?
      if failure = arg_spec_failure
        return failure
      end
      # cron.py main() refuses the system crontab by name before it even
      # builds CronTab: /etc/crontab's lines carry a user column, which this
      # module's cron.d-shaped writer would corrupt.
      if @params["cron_file"]? == "/etc/crontab"
        return PluginResult.new(changed: false, failed: true, msg: "Will not manage /etc/crontab via cron_file, see documentation.")
      end
      # Ansible's CronTab.__init__ resolves the crontab binary with
      # get_bin_path(required=True) before any read or write, so even a
      # cron_file: entry (binary never invoked) fails on a host without
      # it. cron.py main() builds CronTab before its user-input checks
      # (missing job, special_time conflict), so a task that is both
      # invalid and on a crontab-less host reports the binary failure.
      unless find_required_binary("crontab")
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("crontab"))
      end
      if failure = cron_param_failure(name, env, insertafter, insertbefore)
        return failure
      end
      state = @params["state"]? || "present"
      job = @params["job"]?

      cron_file = @params["cron_file"]?
      if env
        cron_file ? execute_env_file(cron_file, name, job, state, insertafter, insertbefore) : execute_env_user_crontab(name, job, state, insertafter, insertbefore)
      else
        cron_file ? execute_file(name, cron_file) : execute_user_crontab(name)
      end
    end

    # The checks AnsibleModule runs from the argument_spec itself, before
    # main() constructs CronTab: the insertafter/insertbefore
    # mutually_exclusive pair and `value:`'s alias write of `job:`.
    private def arg_spec_failure : PluginResult?
      if @params["insertafter"]? && @params["insertbefore"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: insertafter|insertbefore")
      end

      # Real cron.py's argument_spec gives `job` the alias `value`, and
      # env-mode tasks (infOpen.lynis, round 811204) use the alias
      # spelling - without this resolution `value:` fell through as nil
      # and state=present failed with "job parameter required".
      # Ansible's _handle_aliases makes a present alias OVERWRITE the
      # canonical name, so `value:` wins when both spellings are given
      # (same convention yum_repository.cr already follows).
      if value_param = @params["value"]?
        @params["job"] = value_param
      end
      # `dom`/`dow` alias `day`/`weekday` too, and an alias present in the
      # params overwrites the canonical name exactly like `value:` does.
      if dom_param = @params["dom"]?
        @params["day"] = dom_param
      end
      if dow_param = @params["dow"]?
        @params["weekday"] = dow_param
      end

      nil
    end

    # cron.py's own option checks, in source order: the
    # cron_file/user pairing, the present-mode schedule-field
    # validation, and env mode's name check. Returns the first failure
    # any of them produces (nil when the params are acceptable).
    private def cron_param_failure(name : String, env : Bool, insertafter : String?, insertbefore : String?) : PluginResult?
      state = @params["state"]? || "present"
      job = @params["job"]?

      # Real cron.py's user-input validation (the 2.x-era block still
      # shipped in ansible-core 2.14, which is what the harness's real
      # side runs): special_time and explicit time/date fields are
      # mutually exclusive - compared against the argument_spec's literal
      # "*" defaults, so only an explicitly-SET field rejects, not the
      # implicit defaults.
      if state == "present" && @params["cron_file"]?.presence && @params["user"]?.presence.nil?
        return PluginResult.new(changed: false, failed: true, msg: "To use cron_file=... parameter you must specify user=... as well")
      end

      if failure = validate_present_params(state, job, env, insertafter, insertbefore)
        return failure
      end

      if env && name.includes?(" ")
        return PluginResult.new(changed: false, failed: true, msg: "Invalid name for environment variable")
      end

      nil
    end

    # Real cron.py's special_time vs time-fields mutual exclusion: any of
    # the five schedule fields explicitly set (i.e. not the argument
    # spec's "*" default) alongside special_time rejects.
    private def special_time_conflict? : Bool
      return false unless @params["special_time"]?
      ["minute", "hour", "day", "month", "weekday"].any? do |field|
        value = @params[field]?
        value != nil && value != "*"
      end
    end

    # Shared state=present validation (real cron.py's 2.x-era user-input
    # validation block, still shipped in ansible-core 2.14: special_time
    # and explicit time/date fields are mutually exclusive - compared
    # against the argument_spec's literal "*" defaults, so only an
    # explicitly-SET field rejects, not the implicit defaults; job
    # required when installing; insertafter/insertbefore are env-only).
    # Returns the failure result, or nil.
    private def validate_present_params(state : String, job : String?, env : Bool, insertafter : String?, insertbefore : String?) : PluginResult?
      if special_time_conflict?
        return PluginResult.new(changed: false, failed: true, msg: "You cannot combine special_time with any of the time or day/date parameters.")
      end
      return nil unless state == "present"
      return PluginResult.new(changed: false, failed: true, msg: "You must specify 'job' to install a new cron job or variable") unless job
      if (insertafter || insertbefore) && !env
        return PluginResult.new(changed: false, failed: true, msg: "Insertafter and insertbefore parameters are valid only with env=yes")
      end
      nil
    end

    private def execute_file(name : String, raw_cron_file : String) : PluginResult
      # Ansible resolves a relative cron_file: against /etc/cron.d -
      # only an absolute path is used as-is (cron.py's CronTab#__init__).
      cron_file = resolve_cron_file(raw_cron_file)
      state = @params["state"]? || "present"
      job = @params["job"]?

      new_line = state == "present" ? build_line(job || "", include_user: true) : nil

      check_mode = true?(@params["_ansible_check_mode"]?)

      original_content = File.exists?(cron_file) ? File.read(cron_file) : ""
      new_content, changed = PluginHelpers::CronTable.upsert(original_content, name, new_line)

      # A removal that leaves nothing but blank lines unlinks the file
      # instead of writing an empty one.
      if emptied = removal_empties_file(raw_cron_file, cron_file, name, state, original_content, new_content, check_mode)
        return emptied
      end

      changed = with_terminating_newline_changed?(original_content, changed)
      backup_file, failure = persist_file(cron_file, original_content, new_content, changed, check_mode)
      return failure if failure

      report_backup(success_result(changed, new_content, raw_cron_file,
        changed ? cron_diff(original_content, new_content, cron_file) : nil), backup_file)
    end

    private def execute_user_crontab(name : String) : PluginResult
      state = @params["state"]? || "present"
      job = @params["job"]?
      target_user = @params["user"]?
      crontab_target = target_user ? "-u #{shell_single_quote(target_user)}" : ""

      new_line = state == "present" ? build_line(job || "", include_user: false) : nil

      check_mode = true?(@params["_ansible_check_mode"]?)

      # A user with no crontab yet makes `crontab -l` exit non-zero
      # ("no crontab for <user>") - not a real error, just "start from
      # empty" (matches Ansible's own CronTab.read behavior).
      list_result = remote_exec("crontab #{crontab_target} -l 2>/dev/null")
      original_content = list_result[:exit_code] == 0 ? strip_installed_header(list_result[:stdout]) : ""

      new_content, changed = PluginHelpers::CronTable.upsert(original_content, name, new_line)

      changed = with_terminating_newline_changed?(original_content, changed)
      backup_file, failure = persist_user_crontab(crontab_target, original_content, new_content, changed, check_mode)
      return failure if failure

      report_backup(success_result(changed, new_content, nil,
        changed ? cron_diff(original_content, new_content, cron_diff_header(target_user)) : nil), backup_file)
    end

    private def execute_env_file(raw_cron_file : String, name : String, job : String?, state : String, insertafter : String?, insertbefore : String?) : PluginResult
      cron_file = resolve_cron_file(raw_cron_file)
      check_mode = true?(@params["_ansible_check_mode"]?)

      original_content = File.exists?(cron_file) ? File.read(cron_file) : ""
      new_content, changed, missing_target = PluginHelpers::CronTable.upsert_env(
        original_content, name, env_decl(name, job, state), insertafter, insertbefore
      )
      return missing_insert_target(missing_target) if missing_target

      changed = with_terminating_newline_changed?(original_content, changed)
      backup_file, failure = persist_file(cron_file, original_content, new_content, changed, check_mode)
      return failure if failure

      report_backup(success_result(changed, new_content, raw_cron_file,
        changed ? cron_diff(original_content, new_content, cron_file) : nil), backup_file)
    end

    private def execute_env_user_crontab(name : String, job : String?, state : String, insertafter : String?, insertbefore : String?) : PluginResult
      target_user = @params["user"]?
      crontab_target = target_user ? "-u #{shell_single_quote(target_user)}" : ""
      check_mode = true?(@params["_ansible_check_mode"]?)

      list_result = remote_exec("crontab #{crontab_target} -l 2>/dev/null")
      original_content = list_result[:exit_code] == 0 ? strip_installed_header(list_result[:stdout]) : ""

      new_content, changed, missing_target = PluginHelpers::CronTable.upsert_env(
        original_content, name, env_decl(name, job, state), insertafter, insertbefore
      )
      return missing_insert_target(missing_target) if missing_target

      changed = with_terminating_newline_changed?(original_content, changed)
      backup_file, failure = persist_user_crontab(crontab_target, original_content, new_content, changed, check_mode)
      return failure if failure

      report_backup(success_result(changed, new_content, nil,
        changed ? cron_diff(original_content, new_content, cron_diff_header(target_user)) : nil), backup_file)
    end

    # Applies a computed change to a cron.d-style file: backup first
    # (backup: true), then write. Returns {backup_file, failure}.
    private def persist_file(path : String, original_content : String, new_content : String, changed : Bool, check_mode : Bool) : {String?, PluginResult?}
      return {nil, nil} if !changed || check_mode

      backup_file = should_backup? ? write_backup(PluginHelpers::CronTable.render_text(original_content)) : nil
      dir = File.dirname(path)
      Dir.mkdir_p(dir) unless Dir.exists?(dir)
      File.write(path, new_content)
      {backup_file, nil}
    end

    # Applies a computed change to a live user crontab: backup first
    # (backup: true), then install. Returns {backup_file, failure}.
    private def persist_user_crontab(crontab_target : String, original_content : String, new_content : String, changed : Bool, check_mode : Bool) : {String?, PluginResult?}
      return {nil, nil} if !changed || check_mode

      backup_file = should_backup? ? write_backup(PluginHelpers::CronTable.render_text(original_content)) : nil
      failure = install_user_crontab(crontab_target, new_content)
      return {backup_file, failure} if failure
      {backup_file, nil}
    end

    private def resolve_cron_file(raw_cron_file : String) : String
      raw_cron_file.starts_with?("/") ? raw_cron_file : File.join("/etc/cron.d", raw_cron_file)
    end

    # cron.py's changed-result diff: before is the crontab as the module
    # read it, after the rendered result, and both carry the same label -
    # the cron_file path, or a user crontab's own "crontab for user X" /
    # "crontab" header. Absent without diff mode, like the module's
    # `if module._diff:` guard around the payload. A removal that empties
    # the cron_file labels the after side /dev/null instead (the file is
    # about to be unlinked).
    private def cron_diff(before : String, after : String, header : String, after_header : String? = nil) : JSON::Any?
      return nil unless @diff_mode
      JSON::Any.new({
        "before"        => JSON::Any.new(before),
        "before_header" => JSON::Any.new(header),
        "after"         => JSON::Any.new(after),
        "after_header"  => JSON::Any.new(after_header || header),
      })
    end

    private def cron_diff_header(user : String?) : String
      user ? %(crontab for user "#{user}") : "crontab"
    end

    # CronTab#read drops the "installed on" banner a Debian/Ubuntu
    # `crontab -l` prints from the lines it works with and from its
    # n_existing snapshot - so a rewrite loses it, and the diff's before
    # side never shows it - but only for lines among the FIRST three (a
    # job further down that merely looks like the banner stays).
    private def strip_installed_header(text : String) : String
      result = text.dup
      text.lines(chomp: true).first(3).each do |line|
        next unless line.starts_with?("# DO NOT EDIT THIS FILE - edit the master and reinstall.") ||
                    line.matches?(/\A# \(\/tmp\/.*installed on.*\)/) ||
                    line.matches?(/\A# \(.*version.*\)/)
        result = result.sub(Regex.new(Regex.escape(line) + "\\r?\\n?"), "")
      end
      result
    end

    # A state=absent removal that leaves the cron_file: with nothing but
    # blank lines - the point where cron.py stops writing and unlinks the
    # file instead.
    private def entry_removal_empties?(new_content : String) : Bool
      lines = PluginHelpers::CronTable.split_lines(new_content)
      lines.all? { |line| line.strip.empty? }
    end

    # cron.py's early exit once a state=absent removal has emptied the
    # cron_file: unlink it and return before the jobs/envs result is
    # built, with the diff's after side pointing at /dev/null. Without
    # diff mode the early exit still carries an empty diff dict - the
    # fallback in that branch of main(), unlike the payload it builds
    # only under _diff (live-verified against 2.21.6:
    # no --diff -> no diff key; --diff -> the /dev/null payload).
    private def removal_empties_file(raw_cron_file : String, cron_file : String, name : String, state : String,
                                     original_content : String, new_content : String, check_mode : Bool) : PluginResult?
      return nil unless state == "absent"
      found, _, _ = PluginHelpers::CronTable.find_job(PluginHelpers::CronTable.split_lines(original_content), name)
      return nil unless found
      return nil unless entry_removal_empties?(new_content)
      removed = check_mode ? File.exists?(cron_file) : File.delete?(cron_file)
      PluginResult.new(
        changed: removed,
        failed: false,
        cron_file: raw_cron_file,
        state: state,
        diff: removal_diff(original_content, cron_file),
        key_order: ["changed", "cron_file", "state", "diff"]
      )
    end

    # the /dev/null after-header payload under --diff, the empty dict
    # main() falls back to without it.
    private def removal_diff(original_content : String, cron_file : String) : JSON::Any
      cron_diff(original_content, "", cron_file, "/dev/null") || JSON::Any.new(Hash(String, JSON::Any).new)
    end

    # main()'s closing rule: a run that changed nothing still reports
    # changed when the existing crontab lacks a terminating newline
    # (render() appends one when it writes it back).
    private def with_terminating_newline_changed?(original_content : String, changed : Bool) : Bool
      return true if changed
      return false if original_content.empty?
      !(original_content.ends_with?('\r') || original_content.ends_with?('\n'))
    end

    # The success exit: jobs/envs lists first (res_args is built in that
    # order), then changed, with diff/backup_file/cron_file appended by
    # main() in that order. `cron_file:` echoes the PARAMETER the task
    # gave (a relative name stays relative), not the resolved path -
    # the resolved path is only the diff header. No msg, no name/state.
    private def success_result(changed : Bool, new_content : String, raw_cron_file : String?, diff : JSON::Any?) : PluginResult
      result = PluginResult.new(
        changed: changed,
        failed: false,
        diff: diff,
        jobs: PluginHelpers::CronTable.job_names(new_content),
        envs: PluginHelpers::CronTable.env_names(new_content),
        cron_file: raw_cron_file,
        key_order: ["jobs", "envs", "changed", "diff", "backup_file", "cron_file"]
      )
      result.extra.delete("cron_file") unless raw_cron_file
      result
    end

    # env: true renders NAME="value" (state: absent needs no decl, hence
    # the nilable job and return). Callers only ask for a decl when
    # execute's validation already established job is present.
    private def env_decl(name : String, job : String?, state : String) : String?
      return nil unless state == "present"
      PluginHelpers::CronTable.env_decl(name, job || "")
    end

    private def missing_insert_target(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Variable named '#{name}' not found.")
    end

    # Install the updated crontab via a tmp file. Returns the failure
    # result when `crontab` rejects it, nil on success.
    private def install_user_crontab(crontab_target : String, new_content : String) : PluginResult?
      # Random::Secure (not Random.rand): the predictable numeric suffix
      # let any local user pre-create/symlink the path and get root to
      # write through it. Same class of fix copy.cr already made, and the
      # same "/tmp/crontabXXXXXXXX" naming write_backup already uses for
      # cron.py's tempfile(prefix='crontab') - the path is part of the
      # failure message, so it must look like Ansible's.
      tmp_path = "/tmp/crontab#{Random::Secure.hex(4)}"
      begin
        # CronTable.upsert already appends its own single trailing "\n"
        # to a non-empty new_content - adding another here produced a
        # blank line at the end of the installed crontab, which
        # `crontab -l` then read back verbatim, making the very next
        # run's own upsert see a "changed" diff against itself
        # forever (never converging to idempotent). The empty case
        # gets the exact content too (an empty file, no newline):
        # installing a literal "\n" made `crontab -l` read back a
        # newline-only crontab, whose normalize() baseline is "\n"
        # while the next run's upsert of it computed "" - a permanent
        # changed=true on every state=absent rerun (found via the
        # podman-diff cron_edge_cases C7 case). An empty crontab is
        # installed fine by `crontab <file>` and lists back as empty
        # output with exit 0, which the read above already treats as
        # the start-from-empty baseline.
        File.write(tmp_path, new_content)
        File.chmod(tmp_path, 0o600)
        install_result = remote_exec("crontab #{crontab_target} #{shell_single_quote(tmp_path)}")
        unless install_result[:exit_code] == 0
          # cron.py's write(): fail_json(msg=f"Failed to install new
          # cronfile: {path}", stderr=err, stdout=out, rc=rc) - the
          # wording names the tmp file alone, and crontab's own output
          # rides in the usual command fields so a rescue/ignore_errors
          # task can read result.rc and result.stderr (live-verified
          # against ansible-core 2.21.5).
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Failed to install new cronfile: #{tmp_path}",
            rc: install_result[:exit_code],
            stderr: install_result[:stderr],
            stdout: install_result[:stdout],
            key_order: ["msg", "rc", "stderr", "stdout"]
          )
        end
      ensure
        File.delete(tmp_path) rescue nil
      end

      nil
    end

    private def should_backup? : Bool
      true?(@params["backup"]?)
    end

    # Real cron.py's backup convention: tempfile.mkstemp(prefix='crontab')
    # - a "/tmp/crontabXXXXXXXX" path, created 0600 - written with the
    # pre-modification crontab content and reported as `backup_file`,
    # but only retained when something actually changed (the module
    # deletes the backup itself when nothing did, so only creating it on
    # a real change is observably identical).
    private def write_backup(content : String) : String
      backup_file = File.join("/tmp", "crontab#{Random::Secure.hex(4)}")
      File.write(backup_file, content)
      File.chmod(backup_file, 0o600)
      backup_file
    end

    private def report_backup(result : PluginResult, backup_file : String?) : PluginResult
      result.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      result
    end

    private def build_line(job : String, include_user : Bool) : String
      # Real cron.py's get_cron_job normalizes "any leading/trailing
      # newlines (ansible/ansible-modules-core#3791)" - `job.strip('\r\n')`
      # - before rendering the entry line. Without it a folded-scalar
      # `job: >` (hspaans.nagios "Sent out a heartbeat via Slack", round
      # 2300278) carries its trailing newline into the rendered line, so
      # the written crontab gains a blank line the next run's own
      # upsert never converges back to - changed=true forever.
      job = job.strip("\r\n")

      schedule = PluginHelpers::CronTable.schedule(
        @params["minute"]? || "*",
        @params["hour"]? || "*",
        @params["day"]? || "*",
        @params["month"]? || "*",
        @params["weekday"]? || "*",
        @params["special_time"]?
      )

      PluginHelpers::CronTable.render_line(schedule, job, include_user ? @params["user"]? : nil, true?(@params["disabled"]?))
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Missing required parameter: #{name}")
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::CronPlugin.new(config)
plugin.run
