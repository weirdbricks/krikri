require "../minitest_helper"

# npm: actually installing/uninstalling packages needs a real npm
# binary and network access, and mutates the machine running the test
# suite - these specs exercise validation only (safe, no real
# execution), matching the same convention pip.cr's own specs use.
#
# Live-verified separately (not in this spec, to avoid real npm
# mutation/network access): `npm install left-pad` into a scratch
# directory (state: present, global: false) installed cleanly
# (changed: true), a rerun correctly reported "Package already
# installed" (changed: false), and state: absent removed it (changed:
# true) then correctly no-op'd on a second removal (changed: false) -
# all matching Ansible's own community.general.npm algorithm
# (npm list --json --long, checking the "dependencies" hash for a
# missing/invalid entry).
describe "npm plugin" do
  it "fails when neither global nor path is given" do
    result = PluginSpecHelper.run("npm", {"name" => "left-pad"})

    result["failed"].as_bool.must_equal(true)
    # The pinned collection's required_if ("global", False, ["path"])
    # wording (community.general 11.2.1's module-level check used the
    # older "path must be specified when not using global" text).
    result["msg"].as_s.must_equal("global is False but all of the following are missing: path")
  end

  it "fails with a clear message when name is missing for state: absent" do
    result = PluginSpecHelper.run("npm", {"global" => "true", "state" => "absent"})

    result["failed"].as_bool.must_equal(true)
    # Real community.general.npm's own required_if wording:
    # ("state", "absent", ["name"]).
    result["msg"].as_s.must_equal("state is absent but all of the following are missing: name")
  end

  it "fails with the Ansible executable-not-found message instead of silently reporting already installed" do
    # Ansible's own npm module resolves the executable via
    # `module.get_bin_path(npm_path, True)`, which fails the task
    # outright when it's missing - real bug found via a 400-role
    # regression sweep: krikri's own `npm list` shell command just
    # failed silently (bad exit code, empty stdout) and
    # #collect_installed's "malformed output -> nothing installed"
    # fallback turned that into an empty `missing` set, which
    # #handle_present then read as "Package already installed" without
    # npm ever actually having been checked to exist at all.
    result = PluginSpecHelper.run("npm", {
      "name"       => "left-pad",
      "global"     => "true",
      "executable" => "krikri-spec-nonexistent-npm-binary",
    })

    result["failed"].as_bool.must_equal(true)
    # The searched-paths tail is the target's own $PATH (plus the sbin
    # dirs real appends when missing) - env-dependent; pin the wording
    # and the name.
    result["msg"].as_s.must_include(
      "Failed to find required executable \"krikri-spec-nonexistent-npm-binary\" in paths: ")
  end

  it "fails an executable: PATH override with the OSError shape, not the get_bin_path wording" do
    # Real npm runs an `executable:` path VERBATIM (bypasses
    # get_bin_path; CmdRunner only re-resolves a bare name), so a
    # missing path surfaces as run_command's OSError shape from the
    # FIRST command (the list probe) - live-verified vs 2.19.11: msg
    # "Error executing command.", rc 2, the [Errno] exception text
    # composing the display chain, cmd echoing the space-joined list
    # command (podman-diff npm_edge_cases N7).
    result = PluginSpecHelper.run("npm", {
      "name"       => "left-pad",
      "global"     => "true",
      "executable" => "/nonexistent-krikri-npm",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Error executing command.")
    result["rc"].as_i.must_equal(2)
    result["cmd"].as_s.must_equal("/nonexistent-krikri-npm list --json --long --global")
    result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/nonexistent-krikri-npm'")
  end

  it "check mode predicts changed without running the install" do
    # Ansible's _exec gate runs only the list probe in check mode:
    # `npm install`/`uninstall` are predicted from the installed-set
    # check but never started (live-verified vs ansible - `changed:`,
    # nothing executes). A stub npm logs every command it receives so
    # the spec pins that the mutating command never ran; real npm
    # mutation has no suite coverage by design (see this file's header).
    dir = PluginSpecHelper.tmp_path("npm-check-mode")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      echo '{"dependencies":{}}'
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"                => "krikri-test-package",
      "global"              => "true",
      "executable"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal("list --json --long --global\n")
  end

  it "check mode predicts changed for a path-only install when npm lists no dependencies" do
    # Ansible's list() has an `else` for probe output WITHOUT a
    # "dependencies" key: `missing.append(self.name)` runs even with no
    # `name:` given, leaving a [None] list that is truthy - so
    # `state: present` predicts `changed` (live-verified vs ansible
    # 2.21.6: a bare `path:` task over a directory npm reports no
    # dependencies for is `changed: [localhost]` in --check). krikri
    # required a name, reported `ok`, and never fired the notified
    # handler (issue #1377).
    dir = PluginSpecHelper.tmp_path("npm-path-only-no-deps")
    Dir.mkdir_p(dir)
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo '{"name":"empty-project","_dependencies":{},"devDependencies":{}}'
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "path"                => dir,
      "force"               => "true",
      "no_bin_links"        => "true",
      "registry"            => "krikri-invalid-registry",
      "executable"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
  end

  it "check mode stays ok for a path-only install when npm lists an empty dependency set" do
    # The same task over output WITH a "dependencies" key: Ansible's
    # append is gated on `self.name_version`, which is None without a
    # `name:`, so `missing` stays empty and nothing is predicted.
    dir = PluginSpecHelper.tmp_path("npm-path-only-empty-deps")
    Dir.mkdir_p(dir)
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo '{"dependencies":{}}'
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "path"                => dir,
      "executable"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(false)
  end

  it "reports the full argv of a failed install in cmd, with the sanitized msg" do
    # Real ansible (live-verified vs 2.19.11) fails the task with cmd set
    # to the whole command it ran - flags and package spec included - and
    # with msg run through heuristic_log_sanitize, so that a later
    # `'pkg@version'` rewinds to the earlier https:// and blanks
    # everything between. This plugin used to echo only "install" and
    # the raw stderr (issue #1372).
    dir = PluginSpecHelper.tmp_path("npm-failed-install-cmd")
    Dir.mkdir_p(dir)
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      if [ "$1" = "list" ]; then echo '{"dependencies":{}}'; exit 0; fi
      echo 'npm ERR! 404 Not Found - GET https://registry.npmjs.org/krikri-test-package - Not found' >&2
      echo 'npm ERR! 404  '"'"'krikri-test-package@1.2.3'"'"' is not in this registry.' >&2
      exit 1
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"           => "krikri-test-package",
      "version"        => "1.2.3",
      "global"         => "true",
      "ignore_scripts" => "true",
      "registry"       => "krikri-invalid-registry",
      "force"          => "false",
      "executable"     => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(1)
    result["cmd"].as_s.must_equal(
      "#{stub} install --global --ignore-scripts krikri-test-package@1.2.3 --registry krikri-invalid-registry")
    result["msg"].as_s.must_equal(
      "npm ERR! 404 Not Found - GET https:********@1.2.3' is not in this registry.")
  end

  it "echoes npm's per-run debug-log trailer verbatim in stderr and msg" do
    # npm ends a failed run with "A complete log of this run can be found
    # in:" and a $HOME/.npm/_logs/<start-time>-debug-0.log path, and
    # Ansible carries that trailer through untouched (the path's stamp
    # cannot match between the two engines' runs, issue #1374, so the
    # parity harness masks exactly that component). Keeping the line and
    # its split intact here is what gives that mask a stable anchor.
    dir = PluginSpecHelper.tmp_path("npm-failed-install-log-trailer")
    Dir.mkdir_p(dir)
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      if [ "$1" = "list" ]; then echo '{"dependencies":{}}'; exit 0; fi
      printf '%s\\n' 'npm ERR! code E404' >&2
      printf '%s\\n' 'npm ERR! A complete log of this run can be found in:' >&2
      printf '%s\\n' 'npm ERR!     /root/.npm/_logs/2026-11-16T12_10_51_052Z-debug-0.log' >&2
      exit 1
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"       => "krikri-test-package",
      "global"     => "true",
      "executable" => stub,
    })

    log_line = "npm ERR!     /root/.npm/_logs/2026-11-16T12_10_51_052Z-debug-0.log"
    expected = [
      "npm ERR! code E404",
      "npm ERR! A complete log of this run can be found in:",
      log_line,
    ].join("\n")

    result["failed"].as_bool.must_equal(true)
    result["stderr"].as_s.must_equal("#{expected}\n")
    result["stderr_lines"].as_a.map(&.as_s).must_equal(expected.split("\n"))
    result["msg"].as_s.must_equal(expected)
  end

  it "installs None@version when version is given without name" do
    # Npm.__init__ builds name_version with an f-string in the pinned
    # collection (community.general 12.5.0+/13.5.1), so version: with no
    # name: targets the literal "None@<version>". 11.2.1's string
    # concatenation used to crash here; that wording was stale.
    dir = PluginSpecHelper.tmp_path("npm-version-without-name")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      if [ "$1" = "list" ]; then echo '{"dependencies":{}}'; exit 0; fi
      exit 0
      SH
    File.chmod(stub, 0o755)
    path = File.join(dir, "proj")

    result = PluginSpecHelper.run("npm", {
      "path"       => path,
      "version"    => "1.2.3",
      "executable" => stub,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal("list --json --long\ninstall None@1.2.3\n")
  end

  it "state: latest runs npm outdated and updates an installed package that is behind" do
    # main()'s latest branch is list -> outdated -> install-if-missing ->
    # update-if-outdated; treating it as present skipped the outdated
    # probe and reported an outdated package as ok.
    dir = PluginSpecHelper.tmp_path("npm-latest-outdated")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      case "$1" in
        list) echo '{"dependencies":{"foo":{"version":"1.0.0"}}}' ;;
        outdated) echo 'foo  2.0.0  1.0.0  1.0.0  /srv/project' ;;
      esac
      exit 0
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"       => "foo",
      "global"     => "true",
      "state"      => "latest",
      "executable" => stub,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal("list --json --long --global\noutdated --global foo\nupdate --global foo\n")
  end

  it "state: latest probes npm outdated in check mode but does not update" do
    # list_outdated() is _exec(["outdated"], True, False) - run in check
    # mode - while update is only predicted.
    dir = PluginSpecHelper.tmp_path("npm-latest-check-mode")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      case "$1" in
        list) echo '{"dependencies":{"foo":{"version":"1.0.0"}}}' ;;
        outdated) echo 'foo  2.0.0  1.0.0  1.0.0  /srv/project' ;;
      esac
      exit 0
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"                => "foo",
      "global"              => "true",
      "state"               => "latest",
      "executable"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal("list --json --long --global\noutdated --global foo\n")
  end

  it "ignores version when uninstalling" do
    # Npm.__init__ only appends @version when state != absent.
    dir = PluginSpecHelper.tmp_path("npm-absent-version")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      if [ "$1" = "list" ]; then echo '{"dependencies":{"foo":{"version":"1.0.0"}}}'; exit 0; fi
      exit 0
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"       => "foo",
      "version"    => "9.9.9",
      "global"     => "true",
      "state"      => "absent",
      "executable" => stub,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal("list --json --long --global\nuninstall --global foo\n")
  end

  it "fails with CPython's JSON error when npm list output is not JSON" do
    dir = PluginSpecHelper.tmp_path("npm-list-malformed")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      if [ "$1" = "list" ]; then echo 'not json'; exit 0; fi
      exit 0
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"       => "foo",
      "global"     => "true",
      "executable" => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to parse NPM output with error Expecting value: line 1 column 1 (char 0)")
    File.read(log).must_equal("list --json --long --global\n")
  end

  it "crashes like real when list output carries a non-object dependencies value" do
    dir = PluginSpecHelper.tmp_path("npm-list-shape")
    Dir.mkdir_p(dir)
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      if [ "$1" = "list" ]; then echo '{"dependencies":null}'; exit 0; fi
      exit 0
      SH
    File.chmod(stub, 0o755)

    result = PluginSpecHelper.run("npm", {
      "name"       => "foo",
      "global"     => "true",
      "executable" => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'items'")
  end

  it "runs the install for a bare path: when list output has no dependencies key" do
    # Live-verified vs a real npm 9 in an empty directory: `npm list
    # --json --long` prints "_dependencies"/devDependencies/
    # peerDependencies but NO "dependencies", and real ansible's list()
    # still appends self.name (None) to `missing`, so its `if missing:`
    # branch runs `npm install`, which fails on the absent package.json
    # (issue #1376). This plugin treated that output as "nothing
    # missing" and reported an already-converged ok.
    dir = PluginSpecHelper.tmp_path("npm-no-dependencies-key")
    Dir.mkdir_p(dir)
    log = File.join(dir, "commands.log")
    stub = File.join(dir, "npm")
    File.write(stub, <<-SH)
      #!/bin/sh
      echo "$@" >> #{Process.quote(log)}
      if [ "$1" = "list" ]; then
        echo '{"name":"emptydir","_dependencies":{},"devDependencies":{},"peerDependencies":{}}'
        exit 0
      fi
      echo 'npm ERR! code ENOENT' >&2
      echo 'npm ERR! enoent ENOENT: no such file or directory, open package.json' >&2
      exit 254
      SH
    File.chmod(stub, 0o755)
    work = File.join(dir, "work")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("npm", {
      "path"         => work,
      "force"        => "true",
      "no_bin_links" => "true",
      "registry"     => "krikri-invalid-registry",
      "executable"   => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(254)
    result["cmd"].as_s.must_equal(
      "#{stub} install --registry krikri-invalid-registry --no-bin-links --force")
    File.read(log).must_include("install --registry krikri-invalid-registry")
  end
end
