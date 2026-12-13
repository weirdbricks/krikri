#!/usr/bin/env crystal

# dpkg_selections module (ansible.builtin.dpkg_selections) - sets a
# package's dpkg selection state (hold/install/deinstall/purge) via the
# real `dpkg` binary, same approach Ansible's own module takes
# (dpkg_selections.py shells out to `dpkg --get-selections` /
# `dpkg --set-selections` with check_rc=True, no python-apt binding).
#
# Parameters:
#   name (required): package name
#   selection (required): one of install, hold, deinstall, purge

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/heuristic_log_sanitize"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class DpkgSelectionsPlugin < BasePlugin
    VALID_SELECTIONS = ["install", "hold", "deinstall", "purge"]

    # The locale dpkg_selections.py forces on every run_command it
    # spawns (get_best_parsable_locale: the first of C.utf8/C.UTF-8/
    # en_US.utf8/en_US.UTF-8/C/POSIX that `locale -a` lists, placed in
    # LANG/LC_ALL/LC_MESSAGES/LC_CTYPE/LANGUAGE): 'no packages found
    # matching' must match English even where the host locale calls it
    # something else - and dpkg's own unknown-package text is
    # translated from those vars too (issue #2552). Computed once per
    # run, like the real module's single AnsibleModule init.
    @dpkg_locale = ""

    def execute : PluginResult
      # AnsibleModule's required/choices validation runs at module
      # construction, BEFORE get_bin_path('dpkg', True) and before any
      # command - so a missing name/selection (plain absence only;
      # check_type_str makes an explicit null "" and a typed scalar
      # Python str(), which the wire already demotes) OR an invalid
      # selection fails here even on a host with no dpkg.
      unless @params.has_key?("name")
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name")
      end
      unless @params.has_key?("selection")
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: selection")
      end

      name = @params["name"]
      selection = @params["selection"]

      unless VALID_SELECTIONS.includes?(selection)
        return PluginResult.new(changed: false, failed: true, msg: "value of selection must be one of: #{VALID_SELECTIONS.join(", ")}, got: #{selection}")
      end

      # Real resolves dpkg through get_bin_path(required=True) at the top
      # of main(), before it reads any selection - so on a host that has
      # no dpkg at all (every rpm-family distro) Ansible fails there, and
      # its missing-package wording below never appears. Probing the
      # package first reported the wrong failure for exactly that case
      # (#951, live-verified against ansible-playbook in a Rocky podman
      # container).
      dpkg = find_required_binary("dpkg")
      unless dpkg
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("dpkg", @bin_searched_paths))
      end

      # run_command expands every argv element (the binary and the
      # package name alike) through os.path.expanduser(expandvars())
      # before the exec - `$VAR`/`~/...` names reach dpkg expanded
      # while module.params keeps the literal text (live-verified vs
      # 2.21.6, issue #2552: name="$KRIKRI_CASE_PKG" queried fakepkg
      # and fed the same literal, unexpanded, to --set-selections'
      # stdin). The stdin data is NOT expanded - it is fed as-is.
      exec_name = expand_tilde(expand_dollar_vars(name))
      exec_dpkg = expand_tilde(expand_dollar_vars(dpkg))

      # dpkg_selections.py reads the current selection from
      # `dpkg --get-selections <name>` run with check_rc=True: a
      # non-zero exit fails with stderr.rstrip() as msg plus
      # cmd/rc/stdout/stderr - there is no separate dpkg-query probe
      # (live-verified vs 2.21.6, issue #2552). The "no packages found
      # matching" check only runs when that command SUCCEEDED with
      # empty-ish output: real dpkg exits 0 for an unknown package and
      # writes that text to stderr, so the rc==0 case is the
      # missing-package failure, while an rc!=0 exit is run_command's
      # check_rc failure verbatim.
      current = run_dpkg(dpkg_bin: exec_dpkg, args: ["--get-selections", exec_name])
      if current[:exit_code] != 0
        return check_rc_failure(current, PluginHelpers::RunCommandFailure.clean_args([exec_dpkg, "--get-selections", exec_name]))
      end

      if current[:stderr].includes?("no packages found matching")
        return PluginResult.new(changed: false, failed: true, msg: "Failed to find package '#{name}' to perform selection '#{selection}'.")
      end

      # Real: current = 'not present' when stdout is empty, else
      # out.split()[1] - INDEXING raises on a one-field line, and
      # AnsibleModule's crash wrapper turns it into the generic
      # "Task failed: Module failed: list index out of range" failure
      # (live-verified vs 2.21.6 on a fake dpkg answering one field).
      fields = current[:stdout].split
      current_selection =
        if fields.empty?
          "not present"
        elsif fields.size == 1
          return PluginResult.new(changed: false, failed: true, msg: "Task failed: Module failed: list index out of range")
        else
          fields[1]
        end

      changed = current_selection != selection
      if !changed || true?(@params["_ansible_check_mode"]?)
        # Real dpkg_selections.py: every exit is
        # `module.exit_json(changed=changed, before=current, after=selection)`
        # - no msg on any success path (check mode, changed and
        # unchanged runs all identical).
        return PluginResult.new(changed: changed, failed: false, before: current_selection, after: selection, key_order: ["changed", "before", "after"])
      end

      # `--set-selections` reads "<name> <selection>" from stdin
      # (run_command appends '\n' to data); check_rc=True, so a
      # non-zero exit is the same check_rc failure shape as the probe.
      result = run_dpkg(dpkg_bin: exec_dpkg, args: ["--set-selections"], stdin_data: "#{name} #{selection}")
      if result[:exit_code] != 0
        return check_rc_failure(result, PluginHelpers::RunCommandFailure.clean_args([exec_dpkg, "--set-selections"]))
      end

      PluginResult.new(changed: true, failed: false, before: current_selection, after: selection, key_order: ["changed", "before", "after"])
    end

    # One dpkg invocation the way dpkg_selections.py spawns it:
    # module.run_command([dpkg, ...], check_rc=True,
    # data=...) with run_command_environ_update = the forced locale
    # (LANG/LC_ALL/LC_MESSAGES/LC_CTYPE/LANGUAGE). The command string
    # rides #remote_exec (local execv / SSH shell) so a non-local
    # target still works; every argv element is shell-quoted (the
    # resolved dpkg path too - quoting is transparent to the shell).
    # The locale env is prefixed so
    # dpkg phrases "no packages found matching" in English on any host
    # locale - real's check is a substring test on that English text.
    private def run_dpkg(dpkg_bin : String, args : Array(String), stdin_data : String? = nil) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      quoted = ([dpkg_bin] + args).map { |arg| shell_quote(arg) }.join(" ")
      locale_prefix = dpkg_locale_env.map { |k, v| "#{k}=#{shell_quote(v)}" }.join(" ")
      command = "#{locale_prefix} #{quoted}"
      if stdin_data
        command = "printf '%s\\n' #{shell_quote(stdin_data)} | #{command}"
      end
      remote_exec(command)
    end

    # The locale get_best_parsable_locale(module) resolves (see
    # @dpkg_locale): `locale -a` on the TARGET (through remote_exec,
    # like get_bin_path), first preferred entry it lists, else 'C'.
    private def dpkg_locale_env : Hash(String, String)
      if @dpkg_locale.empty?
        @dpkg_locale = "C"
        listing = remote_exec("locale -a 2>/dev/null")
        if listing[:exit_code] == 0 && !listing[:stdout].strip.empty?
          available = listing[:stdout].lines.map(&.strip)
          %w[C.utf8 C.UTF-8 en_US.utf8 en_US.UTF-8 C POSIX].each do |pref|
            if available.includes?(pref)
              @dpkg_locale = pref
              break
            end
          end
        end
      end
      {
        "LANG" => @dpkg_locale, "LC_ALL" => @dpkg_locale,
        "LC_MESSAGES" => @dpkg_locale, "LC_CTYPE" => @dpkg_locale,
        "LANGUAGE" => @dpkg_locale,
      }
    end

    # basic.py's check_rc failure: msg = heuristic_log_sanitize(
    # stderr.rstrip()), with cmd/rc/stdout/stderr carried raw and the
    # *_lines splits derived. The cmd is _clean_args' shlex-quoted
    # join of the EXEC argv (expanded name, resolved dpkg path).
    private def check_rc_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), cmd : String) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: PluginHelpers::HeuristicLogSanitize.sanitize(result[:stderr].rstrip),
        cmd: cmd, rc: result[:exit_code],
        stdout: result[:stdout], stderr: result[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(result[:stderr]),
      )
    end

    private def shell_quote(str : String) : String
      "'" + str.gsub("'", "'\\''") + "'"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DpkgSelectionsPlugin.new(config)
plugin.run
