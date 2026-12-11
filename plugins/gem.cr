#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/gem_command"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  # Gem plugin - manages Ruby gems via the `gem` CLI. Compatible with (a
  # subset of) Ansible's community.general.gem module - Ansible's
  # own module also just shells out to the `gem` command line tool
  # internally, not a Ruby API, so this mirrors that approach rather
  # than being a compromise.
  #
  # Real gap found benchmarking geerlingguy.ruby's own "Install
  # Bundler."/"Install configured gems." tasks, and geerlingguy.fluentd's
  # "Ensure Fluentd plugins are installed." (a custom `executable:`
  # pointing at td-agent's own bundled fluent-gem) - entirely
  # unimplemented before (no plugins/gem.cr at all, not in
  # AVAILABLE_PLUGINS), so every real playbook's gem: task was skipped
  # outright ("Plugin not available"), silently never installing
  # anything.
  #
  # Supported parameters:
  # - name (required): a gem name
  # - state: present (default) | absent | latest
  # - version: exact version to install
  # - executable: which `gem` binary to use (default: "gem" via PATH -
  #   fluentd's own td-agent-bundled fluent-gem is a real example of
  #   overriding this)
  # - user_install: install to the user's local gem dir via
  #   `--user-install` (default true, matching Ansible's own
  #   default) rather than system-wide
  # - bindir: custom `--bindir` for installed executables
  #
  # Idempotency: `present` (no version:) checks parsed `gem list` output
  # for existence at ANY version - already installed is a no-op,
  # matching Ansible's own default behavior. `present` with a
  # version: does Ansible's exact-string membership test against
  # the parsed version list (NOT `gem list -i -v`) - so a version
  # SPECIFIER (">= 1.0") is deliberately non-idempotent here exactly as
  # it is in Ansible, where the specifier never matches a parsed
  # version string. `latest` resolves the latest remote version first
  # (Ansible's own remote listing) and then runs the same
  # exact-version check - so an already-latest gem is a no-op with
  # changed=false, and `version` together with `latest` fails with
  # Ansible's own validation message. `gem install` on an already-latest
  # gem is a real no-op at the `gem` CLI level, but this module doesn't
  # attempt to distinguish that from a real upgrade in its own changed:
  # reporting - narrower than pip.cr's own state: latest handling,
  # revisit if a real playbook needs it).
  #
  # - repository: `--source <repository>`
  # - include_dependencies: default true (matching Ansible's own
  #   default exactly - NOT false) - only ever adds a flag
  #   (`--ignore-dependencies`) when explicitly set false; true adds
  #   nothing (modern rubygems installs dependencies by default with no
  #   flag needed)
  # - norc: `--norc` - Ansible's param defaults to True and is gated on
  #   the RubyGems version (>= 2.5.2, unparseable probe output
  #   disables); mirrored here, default True included
  #
  # - gem_source: the install positional - a local .gem file path, and
  #   real's default for it is name, so an unset gem_source installs the
  #   gem by name exactly as before
  # - build_flags: appended as `-- <flags>` so `gem` treats them as
  #   build flags rather than as more gem names
  # - pre_release: `--pre`; include_doc: `--no-document` only when FALSE
  #   (real's default), env_shebang: `--env-shebang` - all default false
  # - force: `--force` on install and uninstall (real's force only adds
  #   the flag; it does NOT skip the installed check)
  # - install_dir: `--install-dir <dir>` on install AND uninstall, plus
  #   real's environ_update of GEM_HOME=<dir> on every command except the
  #   `<gem> --version` probe (see #apply_gem_home_env)
  # - bindir: `--bindir <dir>` on install AND uninstall
  #
  # Every gem argv element is rendered with Shell.quote_arg (Python
  # shlex.quote), because real's failure `cmd` is
  # `' '.join(shlex.quote(arg) for arg in args)`.
  #
  # Verified against real community.general gem.py's own `install`/
  # `uninstall`/`common_opts` source directly (flag order included), via
  # a new pure `PluginHelpers::GemCommand`.
  #
  # check_mode follows gem.py's own `supports_check_mode=True` handling
  # (issue #1346): install()/uninstall() return immediately under
  # --check, AFTER exists() has run its `gem list` probe, so the task
  # reports the same changed/ok answer without touching the host.
  class GemPlugin < BasePlugin
    def execute : PluginResult
      name = @params["name"]?
      return PluginResult.new(changed: false, failed: true, msg: "name is required") unless name

      state = @params["state"]? || "present"
      executable = @params["executable"]?
      version = @params["version"]?
      gem_source = @params["gem_source"]?
      repository = @params["repository"]?

      # AnsibleModule argument_spec: mutually_exclusive=[("gem_source",
      # "repository"), ("gem_source", "version")] - validated at module
      # setup, before main()'s own checks.
      if gem_source && repository
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: gem_source|repository")
      end
      if gem_source && version
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: gem_source|version")
      end

      # Real main()'s own pre-checks run in this exact order, BEFORE any
      # command runs - including the `<gem> --version` probe (the sweep
      # environment's community.general 11.2.1 gem.py: version+latest,
      # then gem_source+latest, then user_install+install_dir - all three
      # fire even when the gem binary is missing or unexecutable).
      if version && state == "latest"
        return PluginResult.new(changed: false, failed: true, msg: "Cannot specify version when state=latest")
      end
      if gem_source && state == "latest"
        return PluginResult.new(changed: false, failed: true, msg: "Cannot maintain state=latest when installing from local source")
      end
      user_install = @params["user_install"]?.nil? || true?(@params["user_install"]?)
      install_dir = @params["install_dir"]?
      if user_install && install_dir
        return PluginResult.new(changed: false, failed: true, msg: "install_dir requires user_install=false")
      end

      # Real gem.py defaults gem_source to name immediately after those
      # pre-checks, and gem_source is the only positional its install
      # args_order has - name never reaches the install command line.
      install_target = gem_source.presence || name

      # Ansible's gem module's first COMMAND is always `<gem> --version`
      # (get_rubygems_version via common_opts, run with check_rc=True) -
      # a missing/unexecutable binary fails here, after the pre-checks
      # above, before the state dispatch below.
      if probe_error = rubygems_probe(executable)
        return probe_error
      end

      # Real's get_rubygems_environ hands every list/install/uninstall
      # run_command an environ_update of {"GEM_HOME": install_dir}; the
      # `<gem> --version` probe above runs without one.
      apply_gem_home_env(install_dir)

      # gem.py declares supports_check_mode=True and both mutating helpers
      # open with `if module.check_mode: return` - so a check-mode task
      # still runs exists()'s `gem list` probe (which can fail hard, as it
      # does for real) and reports the usual changed/ok answer, but never
      # runs `gem install`/`gem uninstall`. Without this, kpg's
      # 000006-multi-gem-chaos (issue #1346) ran the install for real
      # under --check and failed on an unresolvable gem where Ansible
      # reported changed.
      check_mode = true?(@params["_ansible_check_mode"]?)

      case state
      when "absent"
        remove(executable, name, version, check_mode)
      when "latest"
        # Ansible resolves the latest REMOTE version first and then
        # runs the same exact-version installed check as state=present,
        # so state=latest is idempotent for an already-latest gem (the
        # remote listing costs a network round-trip, and an unreachable
        # registry degrades to the "any version installed" check - both
        # real behaviors, kept). Verified against Ansible's gem module's exists():
        # the version param is an exact-string membership test against
        # parsed `gem list` output - NOT `gem list -i -v` - which is why
        # version specifiers (">= 1.0") are deliberately non-idempotent
        # in Ansible: the specifier never matches a parsed version
        # string, so the module reinstalls on every run. Matching that
        # exactly, including the non-idempotence.
        resolved = list_versions(executable, name, remote: true)[0]?
        install(executable, name, install_target, resolved, check_mode)
      else
        install(executable, name, install_target, version, check_mode)
      end
    end

    # Ansible's gem module's first command is always `<gem> --version`
    # (get_rubygems_version via common_opts, run with check_rc=True) - so
    # a missing/unexecutable binary fails before anything else:
    #  - an `executable:` override is used VERBATIM (Ansible's
    #    executable.split(" "), no PATH search): a path that cannot be
    #    exec'd surfaces run_command's OSError shape
    #  - without one, get_bin_path('gem', True) fails with its own
    #    "Failed to find required executable ..." ValueError-turned-msg
    # Also returns the RESOLVED binary path (absolute when the search
    # found one) for the subsequent command builders.
    private def rubygems_probe(executable : String?) : (PluginResult | Nil)
      if exe = executable
        # Real splits the override on spaces ("/path/to/gem --flag" style
        # executables); every part goes into the command verbatim.
        parts = exe.split(' ').reject(&.empty?)
        cmd = (parts + ["--version"]).join(' ')
        @gem_path = parts[0]
        if failure = PluginHelpers::RunCommandFailure.exec_check(parts[0])
          return PluginHelpers::RunCommandFailure.exec_failure(parts[0], failure[0], cmd)
        end
        result = remote_exec(cmd)
        return PluginHelpers::RunCommandFailure.nonzero_exit(cmd, result[:exit_code], result[:stdout], result[:stderr]) unless result[:exit_code] == 0
        parse_rubygems_version(result[:stdout])
        nil
      else
        found = find_binary("gem")
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("gem", @searched_paths)) unless found
        @gem_path = found
        result = remote_exec("#{found} --version")
        return PluginHelpers::RunCommandFailure.nonzero_exit("#{found} --version", result[:exit_code], result[:stdout], result[:stderr]) unless result[:exit_code] == 0
        parse_rubygems_version(result[:stdout])
        nil
      end
    end

    @searched_paths = ""
    @gem_path = "gem"
    @rubygems_version : {Int32, Int32, Int32}?

    # Real get_rubygems_version: RE_VERSION = ^\d+\.\d+\.\d+ matched at
    # the START of `gem --version`'s output (a bare "3.3.5" - any
    # non-numeric prefix makes the match fail, and ver None disables
    # --norc everywhere below). The parsed tuple gates --norc.
    private def parse_rubygems_version(output : String) : Nil
      if match = output.match(/^(\d+)\.(\d+)\.(\d+)/)
        @rubygems_version = {match[1].to_i, match[2].to_i, match[3].to_i}
      end
    end

    # Real norc handling: the module param defaults to True and is
    # ANDed with the RubyGems version gate (ver >= 2.5.2, ver None
    # disables) - make_runner picks the fmt once from the probe result.
    # krikri previously defaulted the param to False and never gated,
    # so a default-param install/uninstall/list never carried --norc
    # where real's every command did.
    private def effective_norc : Bool
      (@params["norc"]?.nil? || true?(@params["norc"]?)) && rubygems_at_least(2, 5, 2)
    end

    # Real's get_rubygems_environ: `install_dir` reaches the gem CLI as an
    # environment overlay (environ_update={"GEM_HOME": install_dir}) rather
    # than a prefix, so it is invisible in the `cmd` a failure reports.
    # krikri already hands a task's `environment:` to the module process'
    # own env through the `_environment` wire key, so the overlay is merged
    # in there - the same child env real builds, with no argv and no
    # command-string prefix to diverge from.
    #
    # Without it a gem managed with install_dir is invisible to the
    # module's own `gem list` idempotency probe (issue #2643: a `state:
    # absent` task reported ok where real uninstalled it).
    private def apply_gem_home_env(install_dir : String?) : Nil
      return unless dir = install_dir
      existing = @params["_environment"]?
      env = if existing
              Hash(String, String).from_json(existing) rescue Hash(String, String).new
            else
              Hash(String, String).new
            end
      env["GEM_HOME"] = dir
      @params["_environment"] = env.to_json
    end

    private def rubygems_at_least(major : Int32, minor : Int32, patch : Int32) : Bool
      ver = @rubygems_version
      !ver.nil? && ver >= {major, minor, patch}
    end

    # get_bin_path on the target: opt_dirs (none here) + $PATH + the sbin
    # dirs real appends when missing from PATH. Returns the first
    # executable hit (absolute), else nil, and leaves the searched list
    # in @searched_paths for the failure message.
    private def find_binary(name : String) : String?
      found, searched = PluginHelpers::GetBinPath.find(->(cmd : String) { remote_exec(cmd) }, name)
      @searched_paths = searched
      found
    end

    # Ansible's get_installed_versions: `gem list --norc [--remote
    # [--source <repository>]] ^name$`, each line parsed with
    # /\S+\s+\((?:default: )?(.+)\)/, versions split on ", ", platform
    # suffixes (everything after the first token) stripped - and then an
    # exact-string membership test for the version param.
    private def list_versions(executable : String?, name : String, remote : Bool) : Array(String)
      # A `repository:` narrows the REMOTE listing in real (--source is
      # only appended inside the remote branch), so state=latest asks the
      # configured gem server rather than rubygems.org.
      cmd = PluginHelpers::GemCommand.list_command(
        gem_binary(executable), name, remote, @params["repository"]?, effective_norc
      )
      result = remote_exec(cmd)
      PluginHelpers::GemCommand.parse_list_versions(result[:stdout])
    end

    private def installed?(executable : String?, name : String, version : String?) : Bool
      versions = list_versions(executable, name, remote: false)
      version ? versions.includes?(version) : !versions.empty?
    end

    private def install(executable : String?, name : String, target : String, version : String?, check_mode : Bool) : PluginResult
      return gem_success(false, name, version) if installed?(executable, name, version)

      # gem.py's install() short-circuits under --check, and main() still
      # marks the task changed because exists() said the gem is missing.
      return gem_success(true, name, version) if check_mode

      user_install = @params["user_install"]?.nil? || true?(@params["user_install"]?)
      bindir = @params["bindir"]?
      include_dependencies = @params["include_dependencies"]?.nil? || true?(@params["include_dependencies"]?)

      cmd = PluginHelpers::GemCommand.install_command(
        gem_binary(executable), target, version, user_install, bindir,
        @params["repository"]?, include_dependencies, effective_norc,
        pre_release: true?(@params["pre_release"]?),
        include_doc: true?(@params["include_doc"]?),
        env_shebang: true?(@params["env_shebang"]?),
        build_flags: @params["build_flags"]?,
        force: true?(@params["force"]?),
        install_dir: @params["install_dir"]?,
      )

      result = remote_exec(cmd)
      unless result[:exit_code] == 0
        # Ansible's gem module runs every gem command through
        # AnsibleModule.run_command(check_rc=True), so an install failure
        # surfaces basic.py's own payload shape - msg is stderr.rstrip()
        # (no "Failed to install gem:" wrapper, trailing newline dropped)
        # plus the cmd/rc/stdout/stderr keys and the display's *_lines
        # splits - not a module-composed message.
        return PluginHelpers::RunCommandFailure.nonzero_exit(cmd, result[:exit_code], result[:stdout], result[:stderr])
      end

      gem_success(true, name, version)
    end

    private def remove(executable : String?, name : String, version : String?, check_mode : Bool) : PluginResult
      return gem_success(false, name, version) unless installed?(executable, name, version)

      # gem.py's uninstall() short-circuits under --check (returning None,
      # not a run_command tuple), so main()'s follow-up present-check below
      # is skipped and the task reports changed without touching the host.
      return gem_success(true, name, version) if check_mode

      cmd = PluginHelpers::GemCommand.uninstall_command(
        gem_binary(executable), name, version, effective_norc, true?(@params["force"]?),
        install_dir: @params["install_dir"]?, bindir: @params["bindir"]?,
      )
      result = remote_exec(cmd)

      unless result[:exit_code] == 0
        # Same run_command(check_rc=True) failure shape as install -
        # ansible's uninstall path fails through the very same helper.
        return PluginHelpers::RunCommandFailure.nonzero_exit(cmd, result[:exit_code], result[:stdout], result[:stderr])
      end

      # `gem uninstall` exits 0 for a gem it refuses to touch - a default
      # or OS-packaged gem prints "Gem bundler-2.5.22 cannot be uninstalled
      # because it is a default gem" and leaves the gem listed. Real's
      # main() re-runs exists() on the uninstall's own output and fails the
      # task instead of reporting changed; krikri reported changed, so a
      # `gem: name=bundler state=absent` task was ok=changed here and
      # fatal+ignored in ansible (issue #2643, live-verified against
      # ansible-core 2.21.6 + community.general 13.2.0 on a debian trixie
      # host, rubygems 3.6.7).
      if installed?(executable, name, version)
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Failed to uninstall gem '#{name}': it is still present after 'gem uninstall'. " \
               "This usually happens with default or system gems provided by the OS, " \
               "which cannot be removed with the gem command.",
          rc: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr],
          stdout_lines: PluginHelpers::AnsibleSplitlines.split(result[:stdout]),
          stderr_lines: PluginHelpers::AnsibleSplitlines.split(result[:stderr]),
        )
      end

      gem_success(true, name, version)
    end

    # Real community.general gem.py builds every success result as
    # result["name"], result["state"], result["version"] (only when a
    # version was requested) then result["changed"], and exits with
    # exit_json(**result) - no msg, no stdout (the "Gem installed"/
    # "already installed" texts and the raw gem output were krikri's own
    # borrows; dropped, npm-style). Live-verified in a Fedora 41
    # container for the changed install, the unchanged rerun and check
    # mode (all register exactly {name, state, changed, failed}); the
    # version-echo position is from module source (result["version"]
    # only when truthy).
    private def gem_success(changed : Bool, name : String, version : String?) : PluginResult
      state = @params["state"]? || "present"
      if version
        PluginResult.new(changed: changed, failed: false, name: name, state: state, version: version,
          key_order: %w[name state version changed])
      else
        PluginResult.new(changed: changed, failed: false, name: name, state: state,
          key_order: %w[name state changed])
      end
    end

    # The binary name for command building: a resolved absolute path when
    # no executable: override was given (Ansible's get_bin_path result).
    private def gem_binary(executable : String?) : String
      executable || @gem_path
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::GemPlugin.new(config)
plugin.run
