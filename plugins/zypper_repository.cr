#!/usr/bin/env crystal
# community.general.zypper_repository - full port of community.general 12.5.0.
#
# Issue #2636: krikri took the unavailable-module skip for this module, so
# every task that used it diverged from real ansible on both kinds of run the
# kpg rotation produces - `state:` (real runs the module, whose main() probes
# get_bin_path("zypper", required=True), so a host without zypper FAILS the
# task and drops the host where krikri skipped it) and `--check` (real's
# AnsibleModule(supports_check_mode=False) gate skips with
# "remote module (<name>) does not support check mode", which a conditional
# skip cannot reproduce).
#
# community.general.zypper came back as a probe-only port for that same probe
# (issue #1850, plugins/zypper.cr). This module gets the full port instead:
# unlike zypper's package state machine, everything it does is a handful of
# `zypper` subcommands plus a configparser read of a `.repo` file, so a fake
# `zypper` on PATH pins the whole surface against real ansible (see
# test/fixtures/divergence/2636-zypper-repository-cli), and a partial port
# would report a plain ok for work real actually does.
#
# Transcribed from the 12.5.0 module source, function by function: main()'s
# guard order, _get_cmd's argv, _parse_repos' XML walk, _repo_changes'
# $releasever/$basearch resolution, repo_exists' alias-then-url search,
# addmodify_repo/remove_repo/runrefreshrepo, and every fail_json/exit_json
# shape. The pure pieces (LooseVersion, configparser, Python's str() of a
# list of dicts) live in plugin_helpers/zypper_repository.cr.
require "json"
require "krikri-xml"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/bool_conversion"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/zypper_repository"
require "../src/krikri/plugin_helpers/tls_backend"
require "../src/krikri/shell"

module Krikri
  class ZypperRepositoryPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real's argument_spec (community.general 12.5.0), name => aliases, in
    # declaration order - AnsibleModule validates types and then choices in
    # this order, and reports only the FIRST error.
    SPEC = {
      "name"               => [] of String,
      "repo"               => [] of String,
      "state"              => [] of String,
      "runrefresh"         => [] of String,
      "description"        => [] of String,
      "disable_gpg_check"  => [] of String,
      "autorefresh"        => %w[refresh],
      "priority"           => [] of String,
      "enabled"            => [] of String,
      "overwrite_multiple" => [] of String,
      "auto_import_keys"   => [] of String,
    }

    STATES = %w[present absent]

    # _parse_repos' REPO_OPTS: the attributes it copies off every <repo>
    # element, in the order its own dict (and Python's str() of that dict)
    # lists them, with "url" appended last.
    REPO_OPTS = %w[alias name priority enabled autorefresh gpgcheck]

    # addmodify_repo's two LooseVersion floors.
    PRIORITY_WARNING = "Setting priority only available for zypper >= 1.12.25. Ignoring priority argument."
    GPGCHECK_WARNING = "Enabling/disabling gpgcheck only available for zypper >= 1.6.2. Using zypper default value."

    # One repository: REPO_OPTS' attributes plus its url, in that insertion
    # order. A nil value is a Python None (an absent XML attribute has no
    # such thing - `getAttribute` returns "" instead).
    alias Repo = Hash(String, String?)

    # The result of one zypper run: run_command's three values, or the
    # failure a check_rc=True run turns into.
    private record CommandOutcome, rc : Int32, stdout : String, stderr : String, failure : PluginResult?

    # repo_exists' (exists, mod, old_repos) plus its own fail_json path.
    private record RepoLookup, exists : Bool, modified : Bool, old : Array(Repo)?, failure : PluginResult?

    # _parse_repos' list plus its fail_json path.
    private record RepoList, repos : Array(Repo), failure : PluginResult?

    @overwrite_multiple = false
    @auto_import_keys = false
    @runrefresh = false
    @disable_gpg_check = false
    # AnsibleModule.warn's collected texts, attached to whichever result the
    # module exits with.
    @warnings = [] of String

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if error = validate_arguments
        return error
      end

      # basic.py's AnsibleModule(supports_check_mode=False) gate, which sits
      # after argument-spec validation (a bogus state still fails first) and
      # before main() runs at all - so check mode never reaches the zypper
      # probe. Live-verified vs 2.21.6: the message quotes the task's own
      # spelling ("remote module (zypper_repository) ..." for the bare name).
      if true?(@params["_ansible_check_mode"]?)
        return PluginResult.new(changed: false, failed: false,
          msg: "remote module (#{invoked_name}) does not support check mode", skipped: true,
          omit_changed: true, key_order: ["skipped", "msg"])
      end

      # main()'s first statement: get_zypper_version(module), whose
      # get_bin_path("zypper", required=True) is the module's first zypper
      # contact - before even the "state=present requires repo" check, which
      # is why a repo-less task on a host without zypper reports the missing
      # executable rather than its own message.
      zypper_path = find_required_binary("zypper")
      unless zypper_path
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("zypper", @bin_searched_paths))
      end
      zypper_version = get_zypper_version(zypper_path)

      repo = given_param("repo")
      alias_name = given_param("name")
      state = param("state") || "present"
      @overwrite_multiple = bool_param("overwrite_multiple", false)
      @auto_import_keys = bool_param("auto_import_keys", false)
      @runrefresh = bool_param("runrefresh", false)
      @disable_gpg_check = bool_param("disable_gpg_check", false)
      autorefresh = bool_param("autorefresh", true)
      enabled = bool_param("enabled", true)

      repodata = Repo.new
      repodata["url"] = repo
      repodata["alias"] = alias_name
      repodata["name"] = given_param("description")
      repodata["priority"] = priority_value
      # "rewrite bools in the language that zypper lr -x provides for easier
      # comparison"
      repodata["enabled"] = enabled ? "1" : "0"
      repodata["gpgcheck"] = @disable_gpg_check ? "0" : "1"
      repodata["autorefresh"] = autorefresh ? "1" : "0"

      # Check run-time module parameters
      if repo == "*" || alias_name == "*"
        unless @runrefresh
          return finish(fail_with("repo=* can only be used with the runrefresh option."))
        end
        failure = runrefresh_repo(zypper_path, @auto_import_keys, nil)
        return finish(failure) if failure
        result = PluginResult.new(changed: false, failed: false, key_order: ["changed", "runrefresh"])
        result.extra["runrefresh"] = JSON::Any.new(true)
        return finish(result)
      end

      if state == "present" && blank?(repo)
        return finish(fail_with("Module option state=present requires repo"))
      end
      if state == "absent" && blank?(repo) && blank?(alias_name)
        return finish(fail_with("Alias or repo parameter required when state=absent"))
      end

      dot_repo = !blank?(repo) && repo.to_s.ends_with?(".repo")
      if dot_repo
        unless blank?(alias_name)
          return finish(fail_with("Incompatible option: 'name'. Do not use name when adding .repo files"))
        end
      elsif blank?(alias_name) && state == "present"
        return finish(fail_with("Name required when adding non-repo files."))
      end

      # Download / Open and parse .repo file to ensure idempotency
      if dot_repo && (repo_path = repo)
        text_result = repofile_text(repo_path)
        return finish(text_result) if text_result.is_a?(PluginResult)
        parsed = begin
          PluginHelpers::ZypperRepository.parse_repo_file(text_result.as(String))
        rescue PluginHelpers::ZypperRepository::RepoFileParseError
          return finish(fail_with("Invalid format, .repo file could not be parsed"))
        end

        # No support for .repo file with zero or more than one repository
        unless parsed.sections.size == 1
          return finish(fail_with("Invalid format, .repo file contains #{parsed.sections.size} repositories, expected 1"))
        end

        section = parsed.sections[0]
        repofile_items = parsed.items[section]
        unless repofile_items.has_key?("baseurl")
          return finish(fail_with("No baseurl found in .repo file"))
        end

        # Set alias (name) and url based on values from .repo file
        alias_name = section
        repodata["alias"] = section
        repodata["url"] = repofile_items["baseurl"]

        # If gpgkey is part of the .repo file, auto import key
        @auto_import_keys = true if repofile_items.has_key?("gpgkey")

        # Map additional values, if available
        repodata["name"] = repofile_items["name"] if repofile_items.has_key?("name")
        repodata["enabled"] = repofile_items["enabled"] if repofile_items.has_key?("enabled")
        if repofile_items.has_key?("autorefresh")
          repodata["autorefresh"] = repofile_items["autorefresh"]
        end
        repodata["gpgcheck"] = repofile_items["gpgcheck"] if repofile_items.has_key?("gpgcheck")
      end

      lookup = repo_exists(zypper_path, repodata)
      return finish(lookup.failure.as(PluginResult)) if lookup.failure

      shortname = alias_name || repo
      rc = 0
      stdout = ""
      stderr = ""
      if state == "present"
        if lookup.exists && !lookup.modified
          if @runrefresh
            failure = runrefresh_repo(zypper_path, @auto_import_keys, shortname)
            return finish(failure) if failure
          end
          return finish(exit_unchanged(repodata, state))
        end
        outcome = addmodify_repo(zypper_path, repodata, lookup.old, zypper_version)
        return finish(outcome.failure.as(PluginResult)) if outcome.failure
        rc, stdout, stderr = outcome.rc, outcome.stdout, outcome.stderr
        if rc == 0 && (@runrefresh || @auto_import_keys)
          failure = runrefresh_repo(zypper_path, @auto_import_keys, shortname)
          return finish(failure) if failure
        end
      elsif state == "absent"
        return finish(exit_unchanged(repodata, state)) unless lookup.exists
        outcome = remove_repo(zypper_path, shortname)
        return finish(outcome.failure.as(PluginResult)) if outcome.failure
        rc, stdout, stderr = outcome.rc, outcome.stdout, outcome.stderr
      end

      if rc == 0
        return finish(changed_result(repodata, state))
      end

      result = PluginResult.new(changed: false, failed: true,
        msg: "Zypper failed with rc #{rc}",
        rc: rc, stdout: stdout, stderr: stderr, repodata: json_repodata(repodata), state: state,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr),
        key_order: %w[rc stdout stderr repodata state failed msg stdout_lines stderr_lines])
      finish(result)
    end

    # exit_json(changed=False, repodata=repodata, state=state)
    private def exit_unchanged(repodata : Repo, state : String) : PluginResult
      result = PluginResult.new(changed: false, failed: false, key_order: %w[changed repodata state])
      result.extra["repodata"] = json_repodata(repodata)
      result.extra["state"] = JSON::Any.new(state)
      result
    end

    # exit_json(changed=True, repodata=repodata, state=state)
    private def changed_result(repodata : Repo, state : String) : PluginResult
      result = exit_unchanged(repodata, state)
      result.changed = true
      result
    end

    # AnsibleModule.warn collects into the result's "warnings" list, which the
    # controller prints as [WARNING] lines - so every exit path carries them.
    private def finish(result : PluginResult) : PluginResult
      unless @warnings.empty?
        result.extra["warnings"] = JSON.parse(@warnings.to_json)
      end
      result
    end

    private def fail_with(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # The module's repodata dict, emitted with the module's own key order.
    # priority is the only int-typed option, and real keeps it a Python int in
    # the result (`repodata.priority` is 20, never "20").
    private def json_repodata(repodata : Repo) : JSON::Any
      hash = Hash(String, JSON::Any).new
      repodata.each_key do |key|
        value = repodata[key]
        hash[key] = if key == "priority"
                      (value && (number = value.to_i64?)) ? JSON::Any.new(number) : JSON::Any.new(nil)
                    else
                      json_value(value)
                    end
      end
      JSON::Any.new(hash)
    end

    private def json_value(value : String?) : JSON::Any
      return JSON::Any.new(nil) if value.nil?
      JSON::Any.new(value)
    end

    # The priority option as the module's repodata carries it: nil when the
    # task left it out (real stores the Python None), the digits otherwise.
    private def priority_value : String?
      raw = given_param("priority")
      return nil if raw.nil? || raw.empty?
      raw
    end

    # get_zypper_version: `zypper --version`, whose untrustworthy output
    # (non-zero rc, or a first line that is not "zypper <version>") falls back
    # to LooseVersion("1.0"). Real never checks the command's rc here, so a
    # failure is not reported - it just disables the two gated flags.
    private def get_zypper_version(zypper_path : String) : String
      result = remote_exec(shell_join([zypper_path, "--version"]))
      stdout = result[:stdout]
      return PluginHelpers::ZypperRepository::FALLBACK_VERSION unless stdout.starts_with?("zypper ")
      tokens = stdout.split
      # Real indexes [1] unchecked, so a bare "zypper " line is the module's
      # own IndexError crash; answering the fallback version keeps the task
      # running rather than inventing a crash wording krikri cannot match.
      return PluginHelpers::ZypperRepository::FALLBACK_VERSION if tokens.size < 2

      tokens[1]
    end

    # _get_cmd: the non-interactive zypper argv every command starts from.
    private def get_cmd(zypper_path : String, args : Array(String)) : Array(String)
      [zypper_path, "--quiet", "--non-interactive"] + args
    end

    # _parse_repos: `zypper --xmlout repos`, whose <repo> elements carry the
    # alias/name/priority/enabled/autorefresh/gpgcheck attributes the module
    # compares against. rc 6 is ZYPPER_EXIT_NO_REPOS (no repositories).
    #
    # An unparseable body is a module CRASH in real (xml.dom.minidom's
    # ExpatError escapes main()), so it must not escape as an engine traceback
    # here either.
    private def parse_repos(zypper_path : String) : RepoList
      cmd = get_cmd(zypper_path, ["--xmlout", "repos"])
      run = remote_exec(shell_join(cmd))
      if run[:exit_code] == 0
        repos = [] of Repo
        begin
          each_element(run[:stdout]) do |name, element|
            next unless name == "repo"
            repo = Repo.new
            REPO_OPTS.each do |option|
              repo[option] = element.attribute_value(option) || ""
            end
            # `repo.getElementsByTagName("url")[0].firstChild.data`, with
            # IndexError as the only tolerated failure: a repo without a <url>
            # element reports its metalink attribute instead.
            url = find_first_url(element)
            repo["url"] = url.nil? ? (element.attribute_value("metalink") || "") : url
            repos << repo
          end
        rescue error : KXML::Error
          return RepoList.new([] of Repo, PluginResult.module_crash(error.message || "XML parse error"))
        end
        return RepoList.new(repos, nil)
      end
      return RepoList.new([] of Repo, nil) if run[:exit_code] == 6

      failure = PluginResult.new(changed: false, failed: true,
        msg: %(Failed to execute "#{cmd.join(' ')}"),
        rc: run[:exit_code], stdout: run[:stdout], stderr: run[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(run[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(run[:stderr]),
        key_order: %w[rc stdout stderr failed msg stdout_lines stderr_lines])
      RepoList.new([] of Repo, failure)
    end

    # The module's own tree walk (xml.dom.minidom's getElementsByTagName),
    # limited to the elements it actually asks for.
    private def each_element(xml : String, &block : (String, KXML::Element) -> Nil) : Nil
      root = KXML.parse(xml).root
      return if root.nil?
      walk(root, &block)
    end

    private def walk(element : KXML::Element, &block : (String, KXML::Element) -> Nil) : Nil
      element.elements.each do |child|
        block.call(child.local_name, child)
        walk(child, &block)
      end
    end

    # The first descendant <url> element's text, or nil when there is none (the
    # IndexError branch of real's try/except). The text is taken verbatim:
    # real reads `firstChild.data`, which keeps any surrounding whitespace a
    # pretty-printed <url> would carry, so it must reach the comparison
    # unchanged.
    private def find_first_url(element : KXML::Element) : String?
      found = nil.as(String?)
      walk(element) do |name, child|
        next if found
        next unless name == "url"
        found = child.text_content
      end
      found
    end

    # _repo_changes: whether the requested settings differ from an existing
    # repository's. Only truthy requested values are compared, so an option
    # the task left alone never reports a change.
    private def repo_changes?(realrepo : Repo, repocmp : Repo) : Bool # ameba:disable Metrics/CyclomaticComplexity
      repocmp.each do |key, value|
        return true if zypper_truthy?(key, value) && !realrepo.has_key?(key)
      end

      realrepo.each do |key, value|
        requested = repocmp[key]?
        next unless zypper_truthy?(key, requested)
        valold = requested || ""
        valnew = value || ""
        if key == "url"
          if valold.includes?("$releasever") || valnew.includes?("$releasever")
            replacement = os_release_value("%{version}")
            return true if replacement.is_a?(PluginResult)
            valnew = valnew.gsub("$releasever", replacement.as(String))
            valold = valold.gsub("$releasever", replacement.as(String))
          end
          if valold.includes?("$basearch") || valnew.includes?("$basearch")
            replacement = os_release_value("%{arch}")
            return true if replacement.is_a?(PluginResult)
            valnew = valnew.gsub("$basearch", replacement.as(String))
            valold = valold.gsub("$basearch", replacement.as(String))
          end
          valold = valold.rstrip('/')
          valnew = valnew.rstrip('/')
        end
        return true if valold != valnew
      end
      false
    end

    # `rpm -q --qf <format> -f /etc/os-release` with check_rc=True, which
    # resolves the $releasever/$basearch placeholders a SUSE repository URL
    # may carry. Returns the value, or the failure real's check_rc raises.
    private def os_release_value(format : String) : String | PluginResult
      cmd = ["rpm", "-q", "--qf", format, "-f", "/etc/os-release"]
      begin
        run = remote_exec(shell_join(cmd))
      rescue error : Exception
        # run_command's OSError branch: rpm is not installed on a non-RPM host.
        return PluginHelpers::RunCommandFailure.exec_failure(error, "rpm", cmd.join(' '))
      end
      return run[:stdout] if run[:exit_code] == 0

      failure = PluginHelpers::RunCommandFailure.nonzero_exit(cmd.join(' '), run[:exit_code], run[:stdout], run[:stderr])
      failure.key_order = %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines]
      failure
    end

    # repo_exists: look for repositories matching the requested alias or URL,
    # decide whether they differ, and refuse more than one match unless
    # overwrite_multiple was asked for.
    private def repo_exists(zypper_path : String, repodata : Repo) : RepoLookup
      listing = parse_repos(zypper_path)
      return RepoLookup.new(false, false, nil, listing.failure) if listing.failure

      existing_repos = listing.repos
      repos = [] of Repo
      matched_name = ""
      %w[alias url].each do |key|
        name = repodata[key]? || ""
        matched_name = name
        existing_repos.each do |oldr|
          # `repodata[kw] == oldr[kw]` in real, where a None never equals the
          # "" an absent XML attribute yields.
          next unless repodata[key]? == oldr[key]?
          next if repos.includes?(oldr)
          repos << oldr
        end
      end

      if repos.empty?
        return RepoLookup.new(false, false, nil, nil)
      elsif repos.size == 1
        return RepoLookup.new(true, repo_changes?(repos[0], repodata), repos, nil)
      end

      if @overwrite_multiple
        return RepoLookup.new(true, true, repos, nil)
      end

      rendered = PluginHelpers::ZypperRepository.python_list_of_dicts(repos.map(&.to_a))
      errmsg = %(More than one repo matched "#{matched_name}": "#{rendered}".)
      errmsg += " Use overwrite_multiple to allow more than one repo to be overwritten"
      RepoLookup.new(false, false, nil, fail_with(errmsg))
    end

    # addmodify_repo: remove the repositories that would conflict, then add
    # the requested one. check_rc=False - the caller turns a non-zero rc into
    # its own "Zypper failed with rc N".
    private def addmodify_repo(zypper_path : String, repodata : Repo, # ameba:disable Metrics/CyclomaticComplexity
                               old_repos : Array(Repo)?, zypper_version : String) : CommandOutcome
      repo = repodata["url"] || ""
      cmd = get_cmd(zypper_path, ["addrepo", "--check"])
      if name = repodata["name"]
        cmd.concat(["--name", name]) unless name.empty?
      end

      # priority on addrepo available since 1.12.25. Real's `if
      # repodata["priority"]` tests the INT it stored there, so a priority of 0
      # is falsy: no --priority flag AND no version warning.
      if priority = repodata["priority"]?
        if zypper_truthy?("priority", priority)
          if PluginHelpers::ZypperRepository.version_at_least?(zypper_version, PluginHelpers::ZypperRepository::PRIORITY_VERSION)
            cmd.concat(["--priority", priority])
          else
            @warnings << PRIORITY_WARNING
          end
        end
      end

      cmd << "--disable" if repodata["enabled"]? == "0"

      # gpgcheck available since 1.6.2; the default changed in the past, so
      # real neither assumes a default nor passes a flag an old zypper would
      # reject - it warns instead.
      if PluginHelpers::ZypperRepository.version_at_least?(zypper_version, PluginHelpers::ZypperRepository::GPGCHECK_VERSION)
        if repodata["gpgcheck"]? == "1"
          cmd << "--gpgcheck"
        else
          cmd << "--no-gpgcheck"
        end
      else
        @warnings << GPGCHECK_WARNING
      end

      cmd << "--refresh" if repodata["autorefresh"]? == "1"

      cmd << repo
      cmd << (repodata["alias"]? || "") unless repo.ends_with?(".repo")

      if old = old_repos
        old.each do |oldrepo|
          removal = remove_repo(zypper_path, oldrepo["url"])
          return CommandOutcome.new(removal.rc, removal.stdout, removal.stderr, removal.failure) if removal.failure
        end
      end

      run = remote_exec(shell_join(cmd))
      CommandOutcome.new(run[:exit_code], run[:stdout], run[:stderr], nil)
    end

    # remove_repo: `zypper removerepo <shortname>` with check_rc=True.
    private def remove_repo(zypper_path : String, shortname : String?) : CommandOutcome
      cmd = get_cmd(zypper_path, ["removerepo", shortname || ""])
      run = remote_exec(shell_join(cmd))
      return CommandOutcome.new(run[:exit_code], run[:stdout], run[:stderr], nil) if run[:exit_code] == 0

      failure = PluginHelpers::RunCommandFailure.nonzero_exit(cmd.join(' '), run[:exit_code], run[:stdout], run[:stderr])
      failure.key_order = %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines]
      CommandOutcome.new(run[:exit_code], run[:stdout], run[:stderr], failure)
    end

    # runrefreshrepo: `zypper [--gpg-auto-import-keys] refresh --force [-r
    # <shortname>]` with check_rc=True.
    private def runrefresh_repo(zypper_path : String, auto_import_keys : Bool, shortname : String?) : PluginResult?
      args = auto_import_keys ? ["--gpg-auto-import-keys", "refresh", "--force"] : ["refresh", "--force"]
      cmd = get_cmd(zypper_path, args)
      cmd.concat(["-r", shortname]) unless shortname.nil?
      run = remote_exec(shell_join(cmd))
      return nil if run[:exit_code] == 0

      failure = PluginHelpers::RunCommandFailure.nonzero_exit(cmd.join(' '), run[:exit_code], run[:stdout], run[:stderr])
      failure.key_order = %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines]
      failure
    end

    # The `.repo` body: a URL is fetched (fetch_url(force=True), which only
    # fails on a non-200 or a transport error), a path is read. Both failures
    # are the module's own.
    private def repofile_text(repo : String) : String | PluginResult
      if repo.starts_with?("http://") || repo.starts_with?("https://")
        body = fetch_repofile(repo)
        return fail_with("Error downloading .repo file from provided URL") if body.nil?
        return body
      end

      begin
        File.read(repo)
      rescue File::Error
        fail_with("Error opening .repo file from provided path")
      end
    end

    # fetch_url(module=module, url=url, force=True): the body of a 200, nil for
    # anything else. Real treats a non-200 exactly like an unreachable URL.
    private def fetch_repofile(url : String) : String?
      TLSBackend.get(url) do |response|
        return nil unless response.status_code == 200
        return response.body
      end
    rescue
      nil
    end

    # AnsibleModule's own type/choices checks, in the order arg_spec.py runs
    # them: types in declaration order, then choices in declaration order,
    # then the unsupported-parameters error last (so a typo never masks a bad
    # value). The controller-side table (data/argspecs.json) does this for a
    # real playbook run; this copy keeps the plugin correct on its own.
    private def validate_arguments : PluginResult? # ameba:disable Metrics/CyclomaticComplexity
      resolve_param_aliases!(SPEC)

      %w[runrefresh disable_gpg_check autorefresh enabled overwrite_multiple auto_import_keys].each do |key|
        next unless param_given?(key)
        raw = @params[key]?
        next if raw.nil? || PluginHelpers::BoolConversion.convertible?(raw)
        return bool_type_error(key, raw)
      end

      if param_given?("priority")
        raw = @params["priority"]?
        if raw && !raw.empty? && !PluginHelpers::AnsibleArgValidation.int_convertible?(raw)
          return int_type_error("priority", raw)
        end
      end

      if param_given?("state")
        state = @params["state"]?
        if state && !state.empty? && !STATES.includes?(state)
          return choices_error("state", STATES, state)
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_name, unsupported, SPEC)
      end

      nil
    end

    private def invoked_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.general.zypper_repository"
    end

    private def param(key : String) : String?
      @params[key]?
    end

    # Python's `module.params[key]` for a value that reached the module as an
    # explicit null: real sees None, which every guard here treats as absent.
    private def given_param(key : String) : String?
      return nil unless param_given?(key)
      @params[key]?
    end

    private def bool_param(key : String, default : Bool) : Bool
      return default unless param_given?(key)
      value = @params[key]?
      return default if value.nil? || value.empty?
      true?(value, default)
    end

    private def blank?(value : String?) : Bool
      value.nil? || value.empty?
    end

    # Python truthiness of a None-or-str, which is what every
    # `if repocmp[k]`/`if not repo` test in the module means.
    private def truthy_text?(value : String?) : Bool
      !value.nil? && !value.empty?
    end

    # The same for one repodata key. priority is the only int-typed option, so
    # real's `if repocmp["priority"]` is an INT test there and 0 is falsy.
    private def zypper_truthy?(key : String, value : String?) : Bool
      return false unless truthy_text?(value)
      return true unless key == "priority"
      value.as(String).to_i64? != 0
    end

    private def shell_join(args : Array(String)) : String
      args.map { |arg| Shell.quote_arg(arg) }.join(' ')
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::ZypperRepositoryPlugin.new(config)
plugin.run
