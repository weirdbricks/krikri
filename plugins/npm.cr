#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/py_json"

module Krikri
  # Npm plugin - manages Node.js packages via npm. Compatible with (a
  # subset of) community.general.npm.
  #
  # Entirely unimplemented before - robertdebock.node_red's own "Install
  # node-red" task (`community.general.npm: name: node-red, global:
  # yes, unsafe_perm: yes`) silently skipped ("Plugin not available")
  # while Ansible actually installed the package.
  #
  # Supported parameters: name, version, path, global, production,
  # registry, executable, ignore_scripts, unsafe_perm and every state
  # (present|absent|latest, the last with its `npm outdated` update
  # pass).
  #
  # Idempotency: mirrors Ansible's own algorithm exactly - `npm
  # list --json --long [-g]` (from `path` if given), read the
  # `dependencies` hash; a dependency missing an entry, or present with
  # `"missing"`/`"invalid"` set, counts as NOT installed. `state:
  # present` only installs if the target name (optionally `name@version`)
  # isn't already in the installed set; `state: absent` only uninstalls
  # if it IS.
  class NpmPlugin < BasePlugin
    @searched_paths = ""
    @npm_path = "npm"

    # get_bin_path on the target: $PATH plus the sbin dirs real appends
    # when missing from PATH. Returns the first executable hit (absolute),
    # else nil; leaves the searched list in @searched_paths.
    #
    # Directories are never a hit (real's get_bin_path requires
    # `not os.path.isdir`): an empty name would otherwise "match" any
    # searchable directory via its own trailing slash.
    private def find_binary(name : String) : String?
      found, searched = PluginHelpers::GetBinPath.find(->(cmd : String) { remote_exec(cmd) }, name)
      @searched_paths = searched
      found
    end

    def execute : PluginResult
      name = @params["name"]?
      state = @params["state"]? || "present"

      if invalid = validate_npm_args(state, name)
        return invalid
      end

      # Ansible's npm module resolves the executable via
      # `module.get_bin_path("npm", True)` inside the Npm() constructor -
      # AFTER the required_if checks (validate_npm_args above), BEFORE any
      # command runs - failing "Failed to find required executable ... in
      # paths: ..." when npm isn't installed. An `executable:` override
      # runs through `kwargs["executable"].split(" ")` - but only VERBATIM
      # when it is a path: CmdRunner RE-RESOLVES a bare name through
      # get_bin_path (live-verified vs 2.19.11: a bare nonexistent name
      # fails with the get_bin_path wording, not the OSError shape). A
      # missing/unexecutable PATH override surfaces the raw run_command
      # OSError shape from the FIRST command (the list probe), with
      # rc=errno and the space-joined command string (podman-diff
      # npm_edge_cases N7).
      #
      # The override gate is Python truthiness (`if kwargs['executable']:`)
      # and split(' ') keeps empty words: an EMPTY value is no override at
      # all and falls to the "npm" lookup (fubarhouse.pm2 templates
      # `executable: "{{ which_npm.stdout }}"` from a check-mode-skipped
      # `which npm` probe - issue #1045), and a whitespace-only one
      # re-resolves the empty first word, which get_bin_path can never
      # find (live-verified vs ansible: "" fails with "npm" in the
      # message, " " with "" - this plugin crashed `exe_parts[0]` with
      # "Index out of bounds" on both).
      global = true?(@params["global"]?)
      path = @params["path"]?

      exe = @params["executable"]?
      exe_parts = (exe && !exe.empty?) ? exe.split(' ') : ["npm"]

      unless exe_parts[0].includes?("/")
        found = find_binary(exe_parts[0])
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error(exe_parts[0], @searched_paths)) unless found
        @npm_path = found
        exe_parts = [found]
      end

      version = @params["version"]?
      # community.general 12.5.0+ (the pinned parity target) builds
      # name_version with an f-string - `f"{self.name}@{version}"` - so a
      # `version:` without `name:` yields the literal "None@<version>"
      # rather than the TypeError 11.2.1's string concatenation raised.
      # A version is also ignored for state: absent (the `elif ... else`
      # in Npm.__init__), so the uninstall targets the bare name.
      name_version = if version && !version.empty? && state != "absent"
                       "#{name || "None"}@#{version}"
                     else
                       name
                     end

      ci = true?(@params["ci"]?)
      # The same _exec gate as #run_npm: with ci=true Ansible's FIRST call
      # is the skipped `npm ci`, so in check mode NOTHING runs at all - no
      # makedirs, no "path ... is not a directory" check, no exec surface
      # (live-verified vs ansible: missing executable + ci + --check
      # predicts `changed`, no error). For every other state the list
      # probe runs even in check mode and keeps all three.
      command_runs = !check_mode? || !ci

      # Real _exec: a given `path` is created when missing (os.makedirs)
      # and fails with "path {path} is not a directory" when it exists as
      # something else; it is passed to run_command as cwd.
      if command_runs && path && !remote_dir_exists?(path)
        remote_exec("mkdir -p #{Process.quote(path)}")
      end
      if command_runs && path && remote_file_exists?(path) && !remote_dir_exists?(path)
        return PluginResult.new(changed: false, failed: true, msg: "path #{path} is not a directory")
      end

      # The first command Ansible runs is the exec's failure surface: with
      # ci=true Ansible runs `npm ci` DIRECTLY (main()'s ci branch never
      # lists), for every other state it's the list probe (check_rc=False,
      # so only an exec-start failure kills the task here) - a missing or
      # unexecutable `executable:` path surfaces run_command's OSError
      # shape with rc=errno and the space-joined FIRST command string.
      first_args = ci ? build_args(["ci"], name_version, global, mutating: true) : build_args(["list", "--json", "--long"], nil, global, mutating: false)
      if command_runs
        if failure = PluginHelpers::RunCommandFailure.exec_check(exe_parts[0])
          return PluginHelpers::RunCommandFailure.exec_failure(exe_parts[0], failure[0], (exe_parts + first_args).join(' '))
        end
      end

      if ci
        # Real main(): the ci branch runs `npm ci` unconditionally and
        # exits changed=true (no list, no installed-set check).
        result = run_npm(exe_parts, ["ci"], name_version, global, path)
        return failure(exe_parts, result) unless result[:exit_code] == 0
        return PluginResult.new(changed: true, failed: false)
      end

      listed = list(exe_parts, name, name_version, global, path)
      return listed if listed.is_a?(PluginResult)
      installed, missing = listed

      case state
      when "absent"
        handle_absent(exe_parts, name, name_version, global, path, installed)
      when "latest"
        handle_latest(exe_parts, name_version, global, path, missing)
      else
        handle_present(exe_parts, name_version, global, path, missing)
      end
    end

    # Validate the parameter combinations; returns the failure result or
    # nil when the arguments are valid.
    private def validate_npm_args(state : String, name : String?) : PluginResult?
      # Both checks are the pinned collection's required_if entries
      # ((state, absent, [name]) and (global, False, [path])). The
      # engine's ArgspecValidator normally reports them before the plugin
      # runs; a direct invocation (or a task path that skipped argument
      # validation) has to say the same thing.
      return PluginResult.new(changed: false, failed: true, msg: "state is absent but all of the following are missing: name") if state == "absent" && !name

      global = true?(@params["global"]?)
      path = @params["path"]?
      return PluginResult.new(changed: false, failed: true, msg: "global is False but all of the following are missing: path") if !global && !path

      nil
    end

    # state: absent - uninstall the named package when it is installed
    private def handle_absent(exe_parts : Array(String), name : String?, name_version : String?, global : Bool, path : String?, installed : Array(String)) : PluginResult
      return PluginResult.new(changed: false, failed: true, msg: "name is required") unless name
      unless installed.includes?(name)
        return PluginResult.new(changed: false, failed: false, key_order: %w[changed])
      end
      result = run_npm(exe_parts, ["uninstall"], name_version, global, path)
      return failure(exe_parts, result) unless result[:exit_code] == 0
      # Ansible 2.19.11 (live-verified + module source): npm.py has ONE
      # exit - exit_json(changed=changed) - so success results carry no
      # msg/stdout at all (the "Package removed"/"already absent" msgs
      # were this plugin's own borrow).
      PluginResult.new(changed: true, failed: false, key_order: %w[changed])
    end

    # state: present - install when anything is missing
    private def handle_present(exe_parts : Array(String), name_version : String?, global : Bool, path : String?, missing : Array(String)) : PluginResult
      # Ansible's own `state: present` branch checks `if missing:`
      # alone - it does NOT require a name_version to be given at all.
      # Gating this short-circuit on `name_version &&` (previously)
      # meant a bare `path:`-only install (no `name:`, the common
      # "install everything from package.json" idiom - see round 99's
      # robertdebock.irslackd) always fell through to `npm install`
      # and reported `changed: true` unconditionally, every single
      # run, since `name_version` is nil whenever `name:` is omitted -
      # never actually converging even when every dependency was
      # already correctly installed.
      if missing.empty?
        return PluginResult.new(changed: false, failed: false, key_order: %w[changed])
      end
      result = run_npm(exe_parts, ["install"], name_version, global, path)
      return failure(exe_parts, result) unless result[:exit_code] == 0
      PluginResult.new(changed: true, failed: false, key_order: %w[changed])
    end

    # state: latest - main()'s own branch: install when the list probe
    # left anything missing, THEN update when `npm outdated` reported a
    # package behind. The outdated probe runs before the install (main
    # computes both lists first) and even in check mode; both mutating
    # commands are predicted, never started.
    private def handle_latest(exe_parts : Array(String), name_version : String?, global : Bool, path : String?, missing : Array(String)) : PluginResult
      outdated = outdated_packages(exe_parts, name_version, global, path)
      changed = false
      unless missing.empty?
        result = run_npm(exe_parts, ["install"], name_version, global, path)
        return failure(exe_parts, result) unless result[:exit_code] == 0
        changed = true
      end
      unless outdated.empty?
        result = run_npm(exe_parts, ["update"], name_version, global, path)
        return failure(exe_parts, result) unless result[:exit_code] == 0
        changed = true
      end
      PluginResult.new(changed: changed, failed: false, key_order: %w[changed])
    end

    # Real list_outdated(): `npm outdated` with check_rc=False (its
    # stdout is used whatever the exit code) and add_package_name left
    # True, so the same package spec/flags as install are appended. It
    # runs even in check mode, which is the only extra command `latest`
    # adds there. Only emptiness drives the update decision; a line is
    # dropped only when it is exactly empty - Python's truthiness check
    # keeps a whitespace-only line, so its first (empty) token counts.
    private def outdated_packages(exe_parts : Array(String), name_version : String?, global : Bool, path : String?) : Array(String)
      result = run_npm(exe_parts, ["outdated"], name_version, global, path, mutating: false, include_name: true)
      result[:stdout].gsub("\r\n", "\n").split('\n').compact_map do |line|
        next if line.empty?
        line.split(/\s|@/, 2).first
      end
    end

    # Real _exec with check_rc=True: a started-but-failed command fails
    # with msg=stderr.rstrip() plus cmd/rc/stdout/stderr. `cmd` is the
    # FULL argv Ansible ran - every global/production/ignore_scripts/
    # name_version/registry flag included, never just the subcommand.
    private def failure(exe_parts : Array(String), result) : PluginResult
      PluginHelpers::RunCommandFailure.nonzero_exit(
        (exe_parts + result[:args]).join(' '), result[:exit_code], result[:stdout], result[:stderr]
      )
    end

    private def npm_binary : String
      # An EMPTY `executable:` is no override (the same truthiness gate as
      # the resolution above) - quoting "" would exec nothing instead of
      # the resolved npm.
      exe = @params["executable"]?
      (exe && !exe.empty?) ? exe : @npm_path
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    private def list(exe_parts : Array(String), name : String?, name_version : String?, global : Bool, path : String?) : {Array(String), Array(String)} | PluginResult
      result = run_npm(exe_parts, ["list", "--json", "--long"], nil, global, path, mutating: false)
      installed = [] of String
      missing = [] of String

      # Real list() only converts an EMPTY stdout to "{}"; any other
      # unparseable payload is json.loads' JSONDecodeError turned into
      # fail_json, with CPython's own message text (PyJson ports it).
      begin
        data = JSON.parse(result[:stdout].empty? ? "{}" : result[:stdout])
      rescue
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to parse NPM output with error #{PyJson.error_message(result[:stdout])}")
      end

      begin
        has_dependencies = collect_installed(data, installed, missing)
      rescue ex : NpmListShapeError
        # list() catches ONLY JSONDecodeError, so a syntactically valid
        # payload of the wrong shape reaches the user as a module crash
        # with Python's own exception text.
        return PluginResult.module_crash(ex.message || "", include_detail: false)
      end

      # Ansible's list() splits on whether the probe's JSON has a
      # "dependencies" key: with one it appends the name only when
      # name@version is absent, WITHOUT one it appends the name
      # UNCONDITIONALLY - even when no `name:` was given at all. A Python
      # `missing` of [None] is truthy, so a bare `path:` install over a
      # dependency-free project still predicts `changed` and fires the
      # notified handler (issue #1377: kpg's npm task with only
      # path/no_bin_links/force/registry came back `ok` from krikri but
      # `changed` from ansible). The nameless entry's value is never read -
      # only the list's emptiness matters - so a placeholder stands in for
      # it.
      if has_dependencies
        # `missing.append(self.name)` runs even when name is None (a
        # `version:` without `name:` makes name_version "None@<v>"),
        # and unconditionally when name_version is not in installed -
        # only the entry's presence matters, never its value. Python's
        # `if self.name_version:` is false for the empty string too.
        if name_version && !name_version.empty? && !installed.includes?(name_version)
          missing << (name || "")
        end
      else
        # The placeholder also makes a bare `path:` install over a
        # directory with no package.json run the plain `npm install`,
        # which fails on that missing file exactly as ansible's does
        # (issue #1376); dropping it read the same output as "nothing
        # missing" and reported a bogus ok.
        missing << (name || "")
      end

      {installed, missing}
    end

    # A `npm list --json` payload that parsed but whose shape the
    # `"dependencies" in data` / `.items()` chain cannot handle. Python
    # raises out of it; the message is what reaches the user.
    class NpmListShapeError < Exception
    end

    # Parse `npm list --json --long` output into the installed/missing
    # sets, reporting whether the payload carried a "dependencies" key at
    # all - Ansible's list() branches on exactly that.
    private def collect_installed(data : JSON::Any, installed : Array(String), missing : Array(String)) : Bool
      case raw = data.raw
      when Hash(String, JSON::Any)
        return false unless raw.has_key?("dependencies")
        deps = raw["dependencies"]
        deps_h = deps.as_h?
        raise NpmListShapeError.new("'#{python_type(deps)}' object has no attribute 'items'") unless deps_h
        deps_h.each do |dep, props|
          add_dependency(dep, props.as_h?, installed, missing)
        end
        true
      when Array(JSON::Any)
        return false unless raw.any? { |entry| entry.as_s? == "dependencies" }
        raise NpmListShapeError.new("list indices must be integers or slices, not str")
      when String
        return false unless raw.includes?("dependencies")
        raise NpmListShapeError.new("string indices must be integers, not 'str'")
      when Nil
        raise NpmListShapeError.new("argument of type 'NoneType' is not iterable")
      else
        raise NpmListShapeError.new("argument of type '#{python_type(data)}' is not iterable")
      end
    end

    # The type name CPython's exceptions use for a parsed JSON value.
    private def python_type(data : JSON::Any) : String
      case data.raw
      when Nil                     then "NoneType"
      when Bool                    then "bool"
      when Int64                   then "int"
      when Float64                 then "float"
      when String                  then "str"
      when Array(JSON::Any)        then "list"
      when Hash(String, JSON::Any) then "dict"
      else                              "object"
      end
    end

    # Classify a single dependency entry from npm list output
    private def add_dependency(dep : String, props_h : Hash(String, JSON::Any)?, installed : Array(String), missing : Array(String)) : Nil
      if props_h && ((props_h["missing"]?.try(&.as_bool?) == true) || (props_h["invalid"]?.try(&.as_bool?) == true))
        missing << dep
      else
        installed << dep
        # Python's `if "version" in props and props["version"]` is false
        # for an empty version string, which adds no dep@version entry.
        if props_h && (ver = props_h["version"]?.try(&.as_s?)) && !ver.empty?
          installed << "#{dep}@#{ver}"
        end
      end
    end

    # Real CmdRunner arg order (community.general npm.py's
    # "exec_args global_ production ignore_scripts unsafe_perm
    # name_version registry no_optional no_bin_links force"), with
    # production gated to install/update/ci commands. Exec failure
    # (missing/unexecutable binary) surfaces before anything runs as
    # run_command's OSError shape with the SPACE-JOINED raw args as cmd
    # (Ansible's _clean_args - no shell quoting).
    private def run_npm(exe_parts : Array(String), subcommand : Array(String), name_version : String?, global : Bool, path : String?, mutating : Bool = true, include_name : Bool = false) : NamedTuple(exit_code: Int32, stdout: String, stderr: String, args: Array(String))
      args = build_args(subcommand, name_version, global, mutating, include_name)

      # Ansible's _exec gate (`if not self.module.check_mode or
      # (self.module.check_mode and run_in_check_mode)`): only the list
      # and outdated probes run in check mode - install/uninstall/ci are
      # predicted (`changed` from the installed-set check) but never
      # started, and the skipped run still counts as success.
      return {exit_code: 0, stdout: "", stderr: "", args: args} if mutating && check_mode?

      cmd = "#{Process.quote(npm_binary)} #{args.map { |arg| Process.quote(arg) }.join(' ')}"
      cmd = "cd #{Process.quote(expand_tilde(path))} && #{cmd}" if path
      result = remote_exec(cmd)
      {exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr], args: args}
    end

    # The flag sequence Ansible's CmdRunner composes, in its own order
    # ("exec_args global_ production ignore_scripts unsafe_perm
    # name_version registry no_optional no_bin_links force"), with
    # production gated to install/update/ci commands.
    private def build_args(subcommand : Array(String), name_version : String?, global : Bool, mutating : Bool, include_name : Bool = false) : Array(String)
      args = subcommand.dup
      args << "--global" if global
      if mutating
        args << "--production" if true?(@params["production"]?) && subcommand.any? { |arg| ["install", "update", "ci"].includes?(arg) }
        args << "--ignore-scripts" if true?(@params["ignore_scripts"]?)
        args << "--unsafe-perm" if true?(@params["unsafe_perm"]?)
        args << name_version if name_version
        if registry = @params["registry"]?
          args << "--registry" << registry
        end
        args << "--no-optional" if true?(@params["no_optional"]?)
        args << "--no-bin-links" if true?(@params["no_bin_links"]?)
        args << "--force" if true?(@params["force"]?)
      else
        # The list probe still carries the truthy-only flags and the
        # registry override (Ansible passes the full param set through
        # CmdRunner for list too). It omits the package name
        # (add_package_name=False); the outdated probe is the exception,
        # passing add_package_name's default True.
        args << "--ignore-scripts" if true?(@params["ignore_scripts"]?)
        args << "--unsafe-perm" if true?(@params["unsafe_perm"]?)
        args << name_version if include_name && name_version
        if registry = @params["registry"]?
          args << "--registry" << registry
        end
        args << "--no-optional" if true?(@params["no_optional"]?)
        args << "--no-bin-links" if true?(@params["no_bin_links"]?)
        args << "--force" if true?(@params["force"]?)
      end
      args
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::NpmPlugin.new(config)
plugin.run
