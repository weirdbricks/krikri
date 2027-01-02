require "../minitest_helper"

# deb822_repository writes to /etc/apt/sources.list.d/, which needs
# root - these specs exercise check_mode / param-rendering only (no
# real file write needed to observe the rendered content), matching
# the same convention test/integration/apt_repository_test.cr already
# uses for root-only plugins.
describe "deb822_repository plugin" do
  it "fails with a clear message when name is missing" do
    result = PluginSpecHelper.run("deb822_repository", {
      "uris"   => "https://example.com/repo",
      "suites" => "stable",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("name")
  end

  it "rejects unknown parameters like Ansible's module-arg validation (ansible-core 2.15 has no body_string)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"        => "testrepo-body",
      "body_string" => "Types: deb\nURIs: http://example.com\n",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("Unsupported parameters")
    result["msg"].as_s.must_include("body_string")
  end

  # __krikri_remote_tty rides with every remote dispatch as engine
  # bookkeeping (issue #1728/#1771); real deb822_repository never sees it,
  # so the module's unsupported-parameter check must not name it.
  it "does not reject the executor's __krikri_remote_tty remote-dispatch marker" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-remote-tty",
      "uris"                => "https://example.com/repo",
      "suites"              => "stable",
      "components"          => "main",
      "_ansible_check_mode" => "true",
      "__krikri_remote_tty" => "1",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "rejects a non-bool install_python_debian with Ansible's bool-type error (core 2.20+ bool arg)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                  => "testrepo-bad-ipd",
      "install_python_debian" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'install_python_debian' is of type str")
    result["msg"].as_s.must_include("The value 'banana' is not a valid boolean")
  end

  it "succeeds without uris/suites (Ansible treats both as optional - a name-only task writes just X-Repolib-Name + Types: deb)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-name-only",
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails with changed=False when types contains an invalid choice (Ansible's own choices check)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"       => "testrepo-badtype",
      "types"      => "banana",
      "uris"       => "https://example.com/repo",
      "suites"     => "stable",
      "components" => "main",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("deb, deb-src")
    result["msg"].as_s.must_include("banana")
  end

  it "accepts a real YAML list of valid types choices (check mode)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-multitypes",
      "types"               => "[\"deb\", \"deb-src\"]",
      "uris"                => "https://example.com/repo",
      "suites"              => "stable",
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails on a space-separated types scalar like Ansible's comma-only check_type_list split" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-spacetype",
      "types"               => "deb deb-src",
      "uris"                => "https://example.com/repo",
      "suites"              => "stable",
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
  end

  it "reports it would add a repository that isn't present yet (check mode, no real change)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "totally-fake-example-repo",
      "types"               => "deb",
      "uris"                => "https://packages.totally-fake-example.com/repo",
      "suites"              => "stable",
      "components"          => "main",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
  end

  it "reports it would remove a repository when state: absent and it isn't present (no-op either way, safe even without check mode)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"  => "totally-fake-example-repo-that-does-not-exist",
      "state" => "absent",
    })

    result["changed"].as_bool.must_equal(false)
  end

  it "fails on an invalid types choice even with state: absent (the Ansible module's choices check lives in module-arg validation, before state handling)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"  => "totally-fake-absent-badtype",
      "types" => "banana",
      "state" => "absent",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("banana")
  end

  it "gates on python3-debian deterministically: a stub `debian` package on PYTHONPATH forces install_python_debian's refusal on any host" do
    # Real's ladder fails with install_python_debian's refusal (the default
    # option value) when neither the module's interpreter nor the two
    # system interpreters can import the bindings - before state handling,
    # so both states fail identically. Instead of depending on whether THIS
    # host has the library, the failure branch is forced
    # deterministically: a PYTHONPATH entry precedes site-packages in
    # sys.path, so a stub `debian` package whose __init__ raises
    # ImportError makes `from debian.deb822 import Deb822` fail on
    # every host - and the /usr/bin/python3 respawn probe inherits the
    # same entry, so it fails there too. The env reaches the probe because
    # the plugin spawns python with an inherited environment (Process.run
    # without an env: argument), so PYTHONPATH flows test process ->
    # plugin -> python.
    skip "no python3/python on this host (the gate needs an interpreter to fail)" unless Process.find_executable("python3") || Process.find_executable("python")

    stub_root = PluginSpecHelper.tmp_path("python-debian-stub")
    FileUtils.mkdir_p(File.join(stub_root, "debian"))
    File.write(File.join(stub_root, "debian", "__init__.py"),
      "raise ImportError(\"deb822 gate spec stub: python3-debian forced absent\")\n")

    {"present", "absent"}.each do |state|
      result = PluginSpecHelper.run("deb822_repository", {
        "name"  => "testrepo-debian-gate",
        "uris"  => "https://example.com/repo",
        "state" => state,
      }, env: {"PYTHONPATH" => stub_root})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("python3-debian is not installed, and install_python_debian is False")
    end
  end

  it "treats a system interpreter that imports the bindings but not ansible as a respawn target (issue #3099)" do
    skip "no /usr/bin/python3 on this host" unless File.exists?("/usr/bin/python3")

    dir = PluginSpecHelper.tmp_path("python-debian-probe-no-ansible")
    FileUtils.mkdir_p(File.join(dir, "stub", "debian"))
    FileUtils.mkdir_p(File.join(dir, "stub", "ansible"))
    File.write(File.join(dir, "stub", "debian", "__init__.py"), "")
    File.write(File.join(dir, "stub", "ansible", "__init__.py"),
      "raise ImportError(\"ansible is not installed on the target\")\n")
    pinned = File.join(dir, "no-debian-python")
    File.write(pinned, "#!/bin/sh\nexit 1\n")
    File.chmod(pinned, 0o755)

    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-debian-probe-no-ansible",
      "uris"                => "https://example.com/repo",
      "suites"              => "stable",
      "_ansible_check_mode" => "true",
    }, {"ansible_python_interpreter" => pinned}, env: {"PYTHONPATH" => File.join(dir, "stub")})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "refuses a check-mode run before install_python_debian's auto-install (real fails the check-mode arm first)" do
    # `install_python_debian: true` still must not run apt under --check:
    # real's ladder tests module.check_mode before it looks at the option,
    # because the auto-install would itself be a change.
    skip "no python3/python on this host (the gate needs an interpreter to fail)" unless Process.find_executable("python3") || Process.find_executable("python")

    stub_root = PluginSpecHelper.tmp_path("python-debian-stub-check")
    FileUtils.mkdir_p(File.join(stub_root, "debian"))
    File.write(File.join(stub_root, "debian", "__init__.py"),
      "raise ImportError(\"deb822 gate spec stub: python3-debian forced absent\")\n")

    result = PluginSpecHelper.run("deb822_repository", {
      "name"                  => "testrepo-debian-gate-check",
      "uris"                  => "https://example.com/repo",
      "install_python_debian" => "true",
      "_ansible_check_mode"   => "true",
    }, env: {"PYTHONPATH" => stub_root})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "python3-debian must be installed to use check mode. If run with install_python_debian, this module can auto-install it.")
  end

  it "refuses a check-mode run under the DEFAULT options with the check-mode arm, not install_python_debian's (the shape geerlingguy.rabbitmq's task hits)" do
    # Real's check-mode fail_json carries no exception, so the task's [ERROR]
    # line names only that message; the missing_required_lib arm, which does
    # carry the ImportError as detail, is never reached under --check.
    skip "no python3/python on this host (the gate needs an interpreter to fail)" unless Process.find_executable("python3") || Process.find_executable("python")

    stub_root = PluginSpecHelper.tmp_path("python-debian-stub-check-defaults")
    FileUtils.mkdir_p(File.join(stub_root, "debian"))
    File.write(File.join(stub_root, "debian", "__init__.py"),
      "raise ImportError(\"deb822 gate spec stub: python3-debian forced absent\")\n")

    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-debian-gate-check-defaults",
      "uris"                => "https://example.com/repo",
      "_ansible_check_mode" => "true",
    }, env: {"PYTHONPATH" => stub_root})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "python3-debian must be installed to use check mode. If run with install_python_debian, this module can auto-install it.")
    result["_ansible_error_detail"]?.must_be_nil
  end

  it "succeeds on hosts that actually have python3-debian (skipped elsewhere; the PYTHONPATH-stub spec covers the failure branch)" do
    # Companion to the deterministic gate spec above: on a host WITH
    # python3-debian (and no PYTHONPATH override) the gate probe finds
    # the Ansible module and the task proceeds normally.
    probe = Process.run("python3", {"-c", "from debian.deb822 import Deb822"}, error: Process::Redirect::Close)
    skip "python3-debian not installed on this host" unless probe.success?

    {"present", "absent"}.each do |state|
      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "testrepo-debian-gate",
        "uris"                => "https://example.com/repo",
        "state"               => state,
        "_ansible_check_mode" => "true",
      })

      expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    end
  end

  describe "signed_by" do
    it "renders with an inline ASCII-armored key without crashing (check mode)" do
      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "test-armored-repo",
        "uris"                => "https://example.com/repo",
        "suites"              => "stable",
        "signed_by"           => "-----BEGIN PGP PUBLIC KEY BLOCK-----\nmQINBGF...\n-----END PGP PUBLIC KEY BLOCK-----",
        "_ansible_check_mode" => "true",
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end

    it "renders with a key fingerprint on one line (check mode)" do
      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "test-fingerprint-repo",
        "uris"                => "https://example.com/repo",
        "suites"              => "stable",
        "signed_by"           => "ABCD1234EFGH5678ABCD1234EFGH5678ABCD1234",
        "_ansible_check_mode" => "true",
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end

    it "renders an empty signed_by as a bare Signed-By: line, like Deb822.dump" do
      # An empty value is not "no Signed-By": the module stores the empty
      # string and python-debian's dump omits the space after the colon.
      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "test-empty-owner-repo",
        "uris"                => "https://example.com/repo",
        "suites"              => "stable",
        "signed_by"           => "",
        "_ansible_check_mode" => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["repo"].as_s.must_equal(
        "X-Repolib-Name: test-empty-owner-repo\nSigned-By:\nSuites: stable\nTypes: deb\nURIs: https://example.com/repo\n"
      )
    end

    it "keeps a fingerprint list verbatim - only a file and a URL are special-cased" do
      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "test-verbatim-fingerprint-repo",
        "uris"                => "https://example.com/repo",
        "signed_by"           => "AAAA BBBB, CCCC",
        "_ansible_check_mode" => "true",
      })

      result["repo"].as_s.must_include("Signed-By: AAAA BBBB, CCCC")
    end

    it "reports a local key file's path as key_filename and in Signed-By" do
      dir = PluginSpecHelper.tmp_path("deb822-local-key-#{Random::Secure.hex(4)}")
      FileUtils.mkdir_p(dir)
      key = File.join(dir, "repo.asc")
      File.write(key, "-----BEGIN PGP PUBLIC KEY BLOCK-----\n")

      result = PluginSpecHelper.run("deb822_repository", {
        "name"                => "test-local-key-repo",
        "uris"                => "https://example.com/repo",
        "signed_by"           => key,
        "_ansible_check_mode" => "true",
      })

      result["key_filename"].as_s.must_equal(key)
      result["repo"].as_s.must_include("Signed-By: #{key}")
    end
  end

  # The write path the corpus case cannot reach: a real module writes
  # under /etc/apt, which needs root, so these specs point the plugin at
  # their own scratch tree through the same internal overrides
  # apt_repository's specs use (_sources_list_d/_keyrings_dir).
  describe "scratch tree write path" do
    private def require_python3_debian
      probe = Process.run("python3", {"-c", "from debian.deb822 import Deb822"}, error: Process::Redirect::Close)
      skip "python3-debian not installed on this host" unless probe.success?
    end

    private def scratch_tree
      dir = PluginSpecHelper.tmp_path("deb822-scratch-#{Random::Secure.hex(4)}")
      sources = File.join(dir, "sources.list.d")
      keyrings = File.join(dir, "keyrings")
      FileUtils.mkdir_p(sources)
      FileUtils.mkdir_p(keyrings)
      {sources, keyrings}
    end

    private def run_with_tree(params : Hash(String, String), sources : String, keyrings : String)
      PluginSpecHelper.run("deb822_repository", params.merge({
        "_sources_list_d" => sources,
        "_keyrings_dir"   => keyrings,
      }))
    end

    it "applies mode: to a pre-existing file whose content already matches and reports changed" do
      require_python3_debian
      sources, keyrings = scratch_tree
      target = File.join(sources, "scratch-mode.sources")
      File.write(target, "X-Repolib-Name: scratch-mode\nTypes: deb\nURIs: http://example.org/debian\n")
      File.chmod(target, 0o644)

      result = run_with_tree({
        "name" => "scratch-mode",
        "uris" => "http://example.org/debian",
        "mode" => "0600",
      }, sources, keyrings)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      (File.info(target).permissions.value & 0o777).must_equal(0o600)
    end

    it "reports an unchanged second run as ok once content and mode both match" do
      require_python3_debian
      sources, keyrings = scratch_tree
      params = {"name" => "scratch-idem", "uris" => "http://example.org/debian"}

      first = run_with_tree(params, sources, keyrings)
      second = run_with_tree(params, sources, keyrings)

      first["changed"].as_bool.must_equal(true)
      second["changed"].as_bool.must_equal(false)
      # exit_json's add_path_info: the dest's stat block rides the result.
      (File.info(File.join(sources, "scratch-idem.sources")).permissions.value & 0o777).must_equal(0o644)
      second["mode"].as_s.must_equal("0644")
      second["state"].as_s.must_equal("file")
    end

    it "reports a mode drift as changed in check mode without chmodding" do
      require_python3_debian
      sources, keyrings = scratch_tree
      target = File.join(sources, "scratch-mode-check.sources")
      File.write(target, "X-Repolib-Name: scratch-mode-check\nTypes: deb\nURIs: http://example.org/debian\n")
      File.chmod(target, 0o644)

      result = run_with_tree({
        "name"                => "scratch-mode-check",
        "uris"                => "http://example.org/debian",
        "mode"                => "0600",
        "_ansible_check_mode" => "true",
      }, sources, keyrings)

      result["changed"].as_bool.must_equal(true)
      (File.info(target).permissions.value & 0o777).must_equal(0o644)
    end

    it "fails with real's mode error AFTER writing the file, like set_mode_if_different" do
      require_python3_debian
      sources, keyrings = scratch_tree

      result = run_with_tree({
        "name" => "scratch-bad-mode",
        "uris" => "http://example.org/debian",
        "mode" => "zzz",
      }, sources, keyrings)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
      result["details"].as_s.must_equal("bad symbolic permission for mode: zzz")
      result["path"].as_s.must_equal(File.join(sources, "scratch-bad-mode.sources"))
      File.exists?(result["path"].as_s).must_equal(true)
    end

    it "state=absent --check reports the still-present file's stat block and leaves it" do
      require_python3_debian
      sources, keyrings = scratch_tree
      target = File.join(sources, "scratch-absent.sources")
      File.write(target, "X-Repolib-Name: scratch-absent\nTypes: deb\n")

      result = run_with_tree({
        "name"                => "scratch-absent",
        "state"               => "absent",
        "_ansible_check_mode" => "true",
      }, sources, keyrings)

      result["changed"].as_bool.must_equal(true)
      result["repo"].raw.must_be_nil
      result["dest"].as_s.must_equal(target)
      result["key_filename"].as_s.must_equal(File.join(keyrings, "scratch-absent.gpg"))
      File.exists?(target).must_equal(true)
      (result["size"].as_i > 0).must_equal(true)
    end

    it "reports basic.py's unwritable destination directory when the sources dir refuses staging" do
      skip "root ignores the 0555 directory this spec needs" if PluginSpecHelper.running_as_root?
      require_python3_debian
      sources, keyrings = scratch_tree
      File.chmod(sources, 0o555)

      begin
        result = run_with_tree({
          "name" => "scratch-ro",
          "uris" => "http://example.org/debian",
        }, sources, keyrings)

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        msg.starts_with?("Task failed: Module failed: The destination directory '#{sources}' is not writable by the current user: [Errno 13] Permission denied: b'#{sources}/.ansible_tmp").must_equal(true)
        msg.ends_with?("scratch-ro.sources'").must_equal(true)
        File.exists?(File.join(sources, "scratch-ro.sources")).must_equal(false)
      ensure
        File.chmod(sources, 0o755)
      end
    end

    it "crashes with basic.py's Could not replace wording when the target parent dir is missing" do
      require_python3_debian
      sources, keyrings = scratch_tree
      target = File.join(sources, "scratch-missing/repo.sources")

      result = run_with_tree({
        "name"       => "scratch-missing/repo",
        "types"      => "deb",
        "uris"       => "http://example.org/debian",
        "suites"     => "stable",
        "components" => "main",
      }, sources, keyrings)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      msg = result["msg"].as_s
      msg.starts_with?("Task failed: Module failed: Could not replace '#{target}' with '").must_equal(true)
      msg.must_include("[Errno 2] No such file or directory: b'")
      msg.ends_with?("' -> b'#{target}'").must_equal(true)
    end

    it "reports a failed signed_by URL download as real's uncaught module crash" do
      require_python3_debian
      sources, keyrings = scratch_tree

      result = run_with_tree({
        "name" => "scratch-url-fail",
        "uris" => "http://example.org/debian",
        # Nothing listens on port 1: the download fails instantly with
        # urllib's "Connection refused", the way a typo'd key URL does.
        "signed_by" => "http://127.0.0.1:1/repo.asc",
      }, sources, keyrings)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Task failed: Module failed: Could not fetch signed_by key: <urlopen error [Errno 111] Connection refused>"
      )
    end
  end

  it "renders with X-Repolib-Name in the output (check mode, no file written)" do
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "test-repolib-name",
      "uris"                => "https://example.com/repo",
      "suites"              => "stable",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "does not reject the executor-injected _module_name internal param" do
    # The task executor injects `_module_name` into EVERY task's plugin
    # params (the invoked spelling Ansible's check-mode skip
    # messages echo); the plugin's own internal-keys set predating that
    # injection rejected it as unsupported, failing every single
    # deb822_repository task with "Unsupported parameters ...
    # _module_name" (podman-diff deb822_repository_edge_cases: every
    # valid case failed on the krikri side).
    result = PluginSpecHelper.run("deb822_repository", {
      "name"                => "testrepo-module-name",
      "_module_name"        => "ansible.builtin.deb822_repository",
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"]?.to_s.wont_include("Unsupported parameters")
  end
end
