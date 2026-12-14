require "../minitest_helper"
require "file_utils"

# pip: actually installing/uninstalling packages needs a real pip
# binary and network access, and mutates the machine running the test
# suite - these specs exercise validation only (safe, no real
# execution), matching the same convention apt.cr's own fixes use
# (test/integration/apt_repository_test.cr's own comment, and
# haproxy-certbot-benchmark-round.md's documented rationale for why
# cron.cr's user-crontab path has no spec either).
describe "pip plugin" do
  it "fails with Ansible's required_one_of message when neither name nor requirements is given" do
    result = PluginSpecHelper.run("pip", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("one of the following is required: name, requirements")
  end

  it "fails with Ansible's mutually_exclusive message when both name and requirements are given" do
    result = PluginSpecHelper.run("pip", {
      "name"         => "six",
      "requirements" => "/tmp/requirements.txt",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: name|requirements")
  end

  it "fails with Ansible's mutually_exclusive message when both executable and virtualenv are given" do
    # Validation runs before anything else (Ansible checks it in
    # AnsibleModule.__init__), so no venv is created and no pip is
    # discovered - safe to point virtualenv: anywhere.
    result = PluginSpecHelper.run("pip", {
      "name"       => "six",
      "executable" => "pip3",
      "virtualenv" => "/tmp/never-created-venv",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: executable|virtualenv")
    File.directory?("/tmp/never-created-venv").must_equal(false)
  end

  it "no-ops with pip's module warning when name: is present but resolves to an empty list" do
    # Round 131 (robertdebock.vagrant): name: "{{ vagrant_pip_packages }}"
    # resolving to an empty list rendered as the literal text "[]" -
    # Ansible's pip.py treats `if name:` as Python truthiness, so
    # an empty list is not an error, it falls through to the
    # "nothing to do" branch as name: omitted, exiting changed: false.
    # That exit is a module.warn(...) + exit_json(changed=False) - the
    # text rides the result's `warnings` list and the wire carries NO
    # msg at all (the display shows the
    # [WARNING] line above a bare `ok:`), so msg: text here printed an
    # ok line with a message body where real Ansible doesn't.
    result = PluginSpecHelper.run("pip", {"name" => "[]"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"]?.must_be_nil
    result["warnings"].as_a.map(&.as_s).must_equal(["No valid name or requirements file found."])
  end

  it "unwraps a single-element name: list to the bare package name" do
    # state: absent on a not-installed package runs a real `pip
    # uninstall` unconditionally (matching Ansible), so the fake
    # pip shim keeps this hermetic - no real pip, no network.
    with_absent_pip_shim do |fake_pip|
      result = PluginSpecHelper.run("pip", {
        "name"       => "['definitely-not-a-real-package-xyz']",
        "state"      => "absent",
        "executable" => fake_pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["msg"].as_s.wont_include("[")
    end
  end

  it "joins a multi-element name: list into comma-separated packages, not the bracketed text" do
    # Real bug found benchmarking claranet.postgresql's own `name: "{{
    # _postgresql_dependencies_pip_packages }}"` - a full-value Jinja
    # substitution of a real multi-item list variable renders as
    # bracketed text (`['psycopg2', 'ipaddress']`), and normalize_name
    # only unwrapped the SINGLE-element case, returning a >1-item list's
    # bracketed text unchanged - #install then comma-split THAT text
    # naively, truncating everything after the first item's own
    # internal comma into a bogus "package" ("['psycopg2'"), and pip
    # errored "Invalid requirement" instead of ever seeing two real
    # package names. state: absent on two not-installed packages now
    # runs the uninstall unconditionally (Ansible semantics), so
    # the fake pip shim keeps this hermetic.
    with_absent_pip_shim do |fake_pip|
      result = PluginSpecHelper.run("pip", {
        "name"       => "['definitely-not-a-real-package-xyz', 'also-not-a-real-package-abc']",
        "state"      => "absent",
        "executable" => fake_pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["msg"].as_s.wont_include("[")
      result["msg"].as_s.wont_include("Invalid requirement")
    end
  end

  it "strips a PEP 508 extras suffix before checking pip (regression: robertdebock.ara round 144 - pip show 'ara[server]' fails outright, extras aren't a separate installed distribution)" do
    # Before the fix, `pip show 'definitely-not-a-real-package-xyz[extra]'`
    # would have been shelled out with the extras suffix intact (pip
    # itself rejects that form outright), and any `name: "pkg[extra]"`
    # install task would never converge to changed: false. The fake pip
    # shim keeps the unconditional uninstall hermetic.
    with_absent_pip_shim do |fake_pip|
      result = PluginSpecHelper.run("pip", {
        "name"       => "definitely-not-a-real-package-xyz[extra]",
        "state"      => "absent",
        "executable" => fake_pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["changed"].as_bool.must_equal(false)
    end
  end

  # Real bug found benchmarking konstruktoid.docker_rootless (0.9.616):
  # `name: [docker, "urllib3<2"]` (a literal YAML list) reaches this
  # plugin already comma-joined by the parser ("docker,urllib3<2") -
  # checked here as ONE bogus "package" via `pip show
  # docker,urllib3<2`, which always fails, so the idempotency
  # short-circuit could never succeed and a warm rerun always reported
  # changed: true even when every package was already installed.
  # Separately (not spec-covered here - would need a real network
  # install - see this file's own no-real-execution convention above),
  # the unescaped `<` in the same comma-joined string reached a
  # `bash -c` pip-install invocation as a literal shell metacharacter,
  # redirecting stdin from a nonexistent file named "2" instead of
  # being part of the package spec - verified live against the real
  # host that found it.
  it "sends a comma-joined multi-package name to pip as separately quoted argv words" do
    shim_dir = File.tempname(".krikri-spec-pip-bin")
    Dir.mkdir(shim_dir)
    shim = File.join(shim_dir, "multi-pkg-pip")
    File.write(shim, <<-SH
      #!/bin/sh
      export PATH=/usr/local/bin:/usr/bin:/bin
      printf '%s\n' "$*" >> #{File.join(shim_dir, "marker")}
      case "$1 $2 $3" in
        "install pip pip") echo "Requirement already satisfied: pip in /usr/lib/python3/dist-packages (1.0)"; exit 0 ;;
      esac
      exit 1
      SH
    )
    File.chmod(shim, 0o755)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "pip,pip",
        "executable" => shim,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["changed"].as_bool.must_equal(false)
      marker = File.read(File.join(shim_dir, "marker"))
      marker.must_include("install pip pip")
      marker.wont_include("pip,pip")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  # 2.21 passes `-e` before EVERY package instead of merging one -e into
  # extra_args (2.19's shape bound the flag to the first package only, so
  # the rest installed non-editable).
  it "flags every package with -e when editable: is set (2.21)" do
    shim_dir = File.tempname(".krikri-spec-pip-editable")
    Dir.mkdir(shim_dir)
    shim = File.join(shim_dir, "editable-pip")
    File.write(shim, <<-SH
      #!/bin/sh
      export PATH=/usr/local/bin:/usr/bin:/bin
      printf '%s\n' "$*" >> #{File.join(shim_dir, "marker")}
      case "$1 $2 $3" in
        "install pip pip") echo "Requirement already satisfied: pip in /usr/lib/python3/dist-packages (1.0)"; exit 0 ;;
      esac
      if [ "$1" = "show" ]; then exit 1; fi
      exit 0
      SH
    )
    File.chmod(shim, 0o755)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "alpha,beta",
        "editable"   => "true",
        "executable" => shim,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      marker = File.read(File.join(shim_dir, "marker"))
      marker.must_include("-e alpha -e beta")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  # Only a ref the packaging grammar rejects reaches pip.py's
  # _resolve_package_names; a bare name parses (its specifier is simply
  # empty), so check mode never asks the index about one and an
  # installed-but-outdated package is ok (issue #1004). A VCS url DOES
  # get resolved through pip >= 24.1's `--dry-run --report`, so a
  # resolution landing on a version other than the frozen one still
  # reports changed. With executable: set pip.py asks that executable
  # for the pip version gating the resolution (`-c` probes, see issue
  # #1610), so the shim answers those like an interpreter that has pip
  # 24.1; a real pip binary cannot, and the task fails outright.
  it "resolves a VCS url, not a bare name, to pip's concrete version in check mode" do
    shim_dir = File.tempname(".krikri-spec-pip-resolve")
    Dir.mkdir(shim_dir)
    marker = File.join(shim_dir, "marker")
    shim = File.join(shim_dir, "resolve-pip")
    File.write(shim, <<-SH
      #!/bin/sh
      export PATH=/usr/local/bin:/usr/bin:/bin
      printf '%s\\n' "$*" >> #{marker}
      case "$1" in
        -c) echo "24.1"; exit 0 ;;
        show) echo "Name: pip"; echo "Version: 24.1"; exit 0 ;;
        list) echo "alpha==1.0"; exit 0 ;;
        freeze) echo "alpha==1.0"; exit 0 ;;
        install)
          for arg in "$@"; do
            case "$arg" in
              --report=*)
                report="${arg#--report=}"
                printf '{"install": [{"metadata": {"name": "alpha", "version": "2.0"}}]}' > "$report"
                ;;
            esac
          done
          exit 0
          ;;
      esac
      exit 0
      SH
    )
    File.chmod(shim, 0o755)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"                => "git+https://example.invalid/alpha.git",
        "executable"          => shim,
        "_ansible_check_mode" => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      # resolved alpha==2.0 against a frozen alpha==1.0 -> changed
      result["changed"].as_bool.must_equal(true)
      File.read(marker).must_include("--dry-run")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  it "keeps a version-specifier comma as part of one requirement, not a second bogus package" do
    # Real bug found benchmarking jonaspammer.openssl (round 813196):
    # `name: "cryptography>3,<3.5"` - a single string whose comma is
    # part of one PEP 440 version spec, not a separator between two
    # packages. Naive comma-splitting produced a bogus second "package"
    # starting with `<`, which real pip rejects outright ("Invalid
    # requirement: '<3.5': Expected package name at the start of
    # dependency specifier") - Ansible's pip.py re-merges such
    # pieces onto the preceding requirement before invoking pip.
    # pieces onto the preceding requirement before invoking pip.
    # state: absent now runs the uninstall unconditionally (Ansible semantics), so the fake pip shim keeps this hermetic.
    with_absent_pip_shim do |fake_pip|
      result = PluginSpecHelper.run("pip", {
        "name"       => "definitely-not-a-real-package-xyz<3.5,>3",
        "state"      => "absent",
        "executable" => fake_pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.wont_include("Invalid requirement")
    end
  end

  it "keeps a bracketed multi-extra requirement as ONE pip word, not three pieces" do
    # Real bug found benchmarking grycap.horovod (round 900263):
    # `name: "horovod[keras,pytorch,tensorflow]"` - the commas are
    # pip's own extras syntax, part of one PEP 508 requirement token,
    # not separators between packages. Real pip's requirement grammar
    # treats `pkg[e1,e2]` atomically (a truncated `horovod[keras` is
    # rejected outright: "Expected matching RIGHT_BRACKET"), and
    # Ansible's pip.py reassembles bracket-interior comma pieces
    # verbatim (`_recover_package_name`'s in-brackets state) - verified
    # against ansible-playbook -vvv: the whole bracketed string
    # reaches pip as one argv word. Naive comma-splitting sent pip
    # three pieces and pip failed with its own "Invalid requirement:
    # 'horovod[keras'" before ever attempting the install. The shim
    # records its argv, so the assertion is on what pip actually got.
    shim_dir = File.tempname(".krikri-spec-pip-bin")
    Dir.mkdir(shim_dir)
    pip = write_pip_shim(shim_dir)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "horovod[keras,pytorch,tensorflow]",
        "executable" => pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      marker = File.read(File.join(shim_dir, "marker"))
      marker.must_include("horovod[keras,pytorch,tensorflow]")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  it "still splits a plain multi-package comma-separated name: string into separate pip words" do
    # The bracket-aware split must not regress the pre-existing real
    # behavior it exists for: a single `name:` string carrying several
    # package specs (the parser comma-joins a YAML list into exactly
    # this shape). Each spec must still reach pip as its own argv word,
    # not one comma-glued "package" (the konstruktoid.docker_rootless
    # bug this split originally fixed, 0.9.616).
    shim_dir = File.tempname(".krikri-spec-pip-bin")
    Dir.mkdir(shim_dir)
    pip = write_pip_shim(shim_dir)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "pkgB==1.0,pkgC",
        "executable" => pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      marker = File.read(File.join(shim_dir, "marker"))
      marker.must_include("pkgB==1.0")
      marker.must_include("pkgC")
      marker.wont_include("pkgB==1.0,pkgC")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  it "splits a mixed bracketed-extras + pinned-spec string into two pip words, extras intact" do
    # Mixed shape verified against ansible-playbook -vvv before
    # this fix: `name: "pkgA[extra1,extra2],pkgB==1.0"` reaches real
    # pip as exactly two argv words - `pkgA[extra1,extra2]` (extras
    # commas kept, matching pip.py's _recover_package_name) and
    # `pkgB==1.0` (a genuine separator comma still splits).
    shim_dir = File.tempname(".krikri-spec-pip-bin")
    Dir.mkdir(shim_dir)
    pip = write_pip_shim(shim_dir)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "fakepkgA[extra1,extra2],fakepkgB==1.0",
        "executable" => pip,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      marker = File.read(File.join(shim_dir, "marker"))
      marker.must_include("fakepkgA[extra1,extra2]")
      marker.must_include("fakepkgB==1.0")
      marker.wont_include("fakepkgB==1.0]")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  # The plugin's default virtualenv_command is Ansible's own
  # argument_spec default ("virtualenv", the classic tool - often NOT
  # installed on minimal hosts, which is Ansible's behavior too:
  # it would fail with "Failed to find required executable ... in
  # paths:"). These specs pass the space-separated `python3 -m venv`
  # form explicitly, which is itself one of the two virtualenv_command
  # shapes Ansible documents. Creating a real venv is deliberately kept
  # out of the per-test path - `python3 -m venv`'s ensurepip step is
  # ~1.4s of each ~1.7s test - so both specs start from pip_venv_skeleton,
  # a REAL venv built once (cached under gitignored test/tmp/, validated
  # by a `pip --version` probe so a system Python upgrade rebuilds it)
  # and copied per test: the plugin's contract for a venv is only
  # "run the given command with the target as its last argument, then
  # find a working <venv>/bin/pip", which the copy satisfies exactly
  # like a fresh creation does.
  describe "virtualenv:" do
    it "reports changed: true when the task itself created the virtualenv (even if the package is already satisfied by the fresh venv)" do
      # A python3 shim keeps the command form the plugin executes literally
      # `python3 -m venv` (space-separated argv splitting, the real
      # `--help` probe - delegated to the real interpreter - and last-arg
      # targeting) while replacing only the expensive ensurepip creation
      # with a copy of the skeleton venv.
      shim_dir = File.tempname(".krikri-spec-pip-venv-bin")
      Dir.mkdir(shim_dir)
      python3_shim = File.join(shim_dir, "python3")
      File.write(python3_shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
        case "$1" in
        --help) exec "$(command -v python3)" "$@" ;;
        esac
        for last in "$@"; do :; done
        mkdir -p "$last"
        cp -a #{pip_venv_skeleton}/. "$last/"
        SH
      )
      File.chmod(python3_shim, 0o755)
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "python3 -m venv",
          "_environment"       => {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/local/bin:/usr/bin:/bin"}"}.to_json,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.directory?(venv).must_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    # pip.py creates the virtualenv (and resolves pip) BEFORE the
    # empty-name branch, so a task with no packages but a virtualenv:
    # reports the creation as its change (the `elif venv_created and not
    # name and not requirements` exit) instead of the "No valid name..."
    # warning and leaving no venv behind.
    it "creates the virtualenv and reports changed for an empty name list" do
      shim_dir = File.tempname(".krikri-spec-pip-venv-bin")
      Dir.mkdir(shim_dir)
      python3_shim = File.join(shim_dir, "python3")
      File.write(python3_shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
        case "$1" in
        --help) exec "$(command -v python3)" "$@" ;;
        esac
        for last in "$@"; do :; done
        mkdir -p "$last"
        cp -a #{pip_venv_skeleton}/. "$last/"
        SH
      )
      File.chmod(python3_shim, 0o755)
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "[]",
          "virtualenv"         => venv,
          "virtualenv_command" => "python3 -m venv",
          "_environment"       => {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/local/bin:/usr/bin:/bin"}"}.to_json,
        })

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        result["changed"].as_bool.must_equal(true)
        File.directory?(venv).must_equal(true)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "fails with Ansible's message when virtualenv_python is used with a venv-style virtualenv_command" do
      # _is_venv_command's own rule: -p is a virtualenv option, not a
      # venv one, so pairing virtualenv_python: with `... -m venv` is a
      # hard validation error - checked before any creation attempt.
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "python3 -m venv",
          "virtualenv_python"  => "/usr/bin/python3",
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("virtualenv_python should not be used when using the venv module or pyvenv as virtualenv_command")
        File.directory?(venv).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    # Issue #686: the glued `-mvenv` form must classify as a venv command
    # too (Ansible's _is_venv_command parses the command with argparse,
    # which glues a short option to its value, so `-mvenv` == `-m venv`).
    # The python3 shim records its argv to a marker file, so the absence
    # of `-p...` in the creation invocation is asserted directly - with
    # the argv-ignoring creation shim, a wrongly appended `-p` would not
    # fail the task on its own.
    it "treats the glued -mvenv form as a venv-style command and appends no -p" do
      shim_dir = File.tempname(".krikri-spec-pip-venv-bin")
      Dir.mkdir(shim_dir)
      python3_shim = File.join(shim_dir, "python3")
      marker = File.join(shim_dir, "marker")
      File.write(python3_shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
        case "$1" in
        --help) exec "$(command -v python3)" "$@" ;;
        esac
        printf '%s\\n' "$@" > #{marker}
        for last in "$@"; do :; done
        mkdir -p "$last"
        cp -a #{pip_venv_skeleton}/. "$last/"
        SH
      )
      File.chmod(python3_shim, 0o755)
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "python3 -mvenv",
          "_environment"       => {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/local/bin:/usr/bin:/bin"}"}.to_json,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.directory?(venv).must_equal(true)
        marker_content = File.read(marker)
        marker_content.must_include("-mvenv")
        marker_content.wont_include("-ppython")
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end

    it "rejects virtualenv_python with the glued -mvenv form like the spaced form" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "python3 -mvenv",
          "virtualenv_python"  => "/usr/bin/python3",
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("virtualenv_python should not be used when using the venv module or pyvenv as virtualenv_command")
        File.directory?(venv).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "fails when the virtualenv_command binary is missing from PATH" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "no-such-venv-tool-xyz",
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include(%(Failed to find required executable "no-such-venv-tool-xyz" in paths:))
        File.directory?(venv).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "reports the exec-failure shape when an absolute virtualenv_command does not exist" do
      # Ansible's _get_cmd_options probes `<cmd> --help` through
      # run_command, whose exec of a missing absolute path raises
      # OSError - msg "Error executing command.", rc 2, the [Errno]
      # exception text - not the "Could not get output from" wording.
      missing_dir = File.join(Dir.tempdir, "krikri-pip-spec-missing-#{Random::Secure.hex(8)}")
      missing = File.join(missing_dir, "ome-python3-virtualenv")
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => missing,
        })

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("Error executing command.")
        result["rc"].as_i.must_equal(2)
        result["cmd"].as_s.must_equal("#{missing} --help")
        result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'#{missing}'")
        File.directory?(venv).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
        FileUtils.rm_rf(missing_dir)
      end
    end

    # Issue #343: a failing venv command fails through Ansible's _fail
    # shape - the command's own argv plus both output streams ("stdout: "
    # only when present, then "\n:stderr: ..."), not the stderr-only
    # "Failed to create virtualenv: ..." text. Real `python3 -m venv`'s
    # ensurepip error lands entirely on stdout, so the old shape produced
    # an empty message for it. The shim is venv-style (`pyvenv`, so
    # neither -p nor --no-site-packages can be appended) and fails after
    # printing, like ensurepip's message does.
    it "reports Ansible's _fail shape when the virtualenv_command itself fails" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      write_failing_venv_shim(shim_dir, "pyvenv")
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "pyvenv",
          "_environment"       => {"PATH" => shim_dir}.to_json,
        })

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("stdout: pyvenv stdout simulated ensurepip failure\n")
        result["cmd"].as_a.map(&.as_s).must_equal([File.join(shim_dir, "pyvenv"), venv])
        File.directory?(venv).must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end

    # Issue #2525 (juju4.openwebui): pip.py's main() hands
    # setup_virtualenv's output to the rest of the run in the SAME out/err
    # pair every later command's output is appended to, so _fail reports
    # the creation banner first ("stdout: created virtual environment
    # ...", then pip's own stderr). krikri discarded the creation output,
    # so its failed-install msg started at pip's own output. The shim is
    # venv-style (no -p appended) and prints the banner the real
    # virtualenv tool prints before building the venv.
    it "prefixes a failed install's msg with the virtualenv creation output" do
      shim_dir = File.tempname(".krikri-spec-pip-venv-bin")
      Dir.mkdir(shim_dir)
      write_banner_venv_shim(shim_dir, "pyvenv")
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "krikri-spec-missing-package",
          "virtualenv"         => venv,
          "virtualenv_command" => "pyvenv",
          "extra_args"         => "--no-index",
          "_environment"       => {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/local/bin:/usr/bin:/bin"}"}.to_json,
        })

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        msg.starts_with?("stdout: created virtual environment CPython3.12.3.final.0-64 in 268ms\n").must_equal(true)
        msg.must_include(":stderr: ERROR: Could not find a version that satisfies the requirement krikri-spec-missing-package")
        msg.must_include("ERROR: No matching distribution found for krikri-spec-missing-package")
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end

    it "keeps the virtualenv creation output in a successful install's stdout" do
      shim_dir = File.tempname(".krikri-spec-pip-venv-bin")
      Dir.mkdir(shim_dir)
      write_banner_venv_shim(shim_dir, "pyvenv")
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "pyvenv",
          "extra_args"         => "--no-index",
          "_environment"       => {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/local/bin:/usr/bin:/bin"}"}.to_json,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["stdout"].as_s.starts_with?("created virtual environment CPython3.12.3.final.0-64 in 268ms\n").must_equal(true)
        result["stdout"].as_s.must_include("Requirement already satisfied: pip")
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end

    it "reports changed: false for an already-satisfied package in a pre-existing virtualenv" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "name"       => "pip",
          "virtualenv" => venv,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    # Ansible's _get_pip, in the virtualenv branch, tries the venv's own
    # pip3 FIRST and only falls back to pip ('pip3', 'pip'). CoffeeITWorks.
    # ansible_burpui_server (issue #794) recorded cmd
    # ["/venv_apps/bui/bin/pip3", ...] where krikri ran .../bin/pip - which
    # also changed pip's own "To update, run: ..." stderr notice wording,
    # since pip prints the -m form when it was not invoked through the
    # pip3-style entry point.
    it "prefers the virtualenv's own pip3 like Ansible's _get_pip" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      pip3_marker = File.join(Dir.tempdir, "krikri-pip3-marker-#{Random::Secure.hex(8)}")
      pip_marker = File.join(Dir.tempdir, "krikri-pip-marker-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        File.write(File.join(venv, "bin", "pip3"), <<-SH
          #!/bin/sh
          printf '%s\\n' "$0 $*" >> #{pip3_marker}
          exit 0
          SH
        )
        File.chmod(File.join(venv, "bin", "pip3"), 0o755)
        File.write(File.join(venv, "bin", "pip"), <<-SH
          #!/bin/sh
          printf '%s\\n' "$0 $*" >> #{pip_marker}
          exit 1
          SH
        )
        File.chmod(File.join(venv, "bin", "pip"), 0o755)

        result = PluginSpecHelper.run("pip", {
          "name"       => "pip",
          "virtualenv" => venv,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.read(pip3_marker).must_include("bin/pip3")
        File.exists?(pip_marker).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
        FileUtils.rm_rf(pip3_marker)
        FileUtils.rm_rf(pip_marker)
      end
    end

    it "falls back to the virtualenv's own pip when pip3 is absent" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      pip_marker = File.join(Dir.tempdir, "krikri-pip-marker-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        Dir.glob(File.join(venv, "bin", "pip3*")).each { |script| File.delete(script) }
        File.write(File.join(venv, "bin", "pip"), <<-SH
          #!/bin/sh
          printf '%s\\n' "$0 $*" >> #{pip_marker}
          exit 0
          SH
        )
        File.chmod(File.join(venv, "bin", "pip"), 0o755)

        result = PluginSpecHelper.run("pip", {
          "name"       => "pip",
          "virtualenv" => venv,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.read(pip_marker).must_include("bin/pip")
      ensure
        FileUtils.rm_rf(venv)
        FileUtils.rm_rf(pip_marker)
      end
    end
  end

  describe "umask:" do
    # Real bug found via a proactive scope-cut audit: umask: was
    # entirely unimplemented. Verified against real
    # the Ansible module's observed behavior, including its exact "umask
    # must be an octal integer" validation message - matched verbatim.
    # Live-verified separately (not in this spec, to avoid real pip
    # mutation/network access, matching this file's own established
    # convention): a real `pip install` into a fresh venv with
    # umask: "0022" succeeds, and the same invalid value below fails
    # with this exact message before ever reaching resolve_pip_binary's
    # own venv-creation step.
    it "fails with Ansible's exact message for a non-octal umask:" do
      result = PluginSpecHelper.run("pip", {"name" => "six", "umask" => "not_an_octal"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("umask must be an octal integer")
    end

    it "accepts a valid octal umask: without failing validation" do
      result = PluginSpecHelper.run("pip", {"name" => "six", "umask" => "0022", "executable" => "/bin/false"})

      # /bin/false as executable: means the actual pip invocation always
      # fails - this only confirms umask: validation itself passed (the
      # failure message is about the install, not umask).
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.wont_equal("umask must be an octal integer")
    end
  end

  describe "pip-module interpreter discovery" do
    # Real bug found benchmarking aloysius-lim.elasticsearch_api (round
    # 91020, Atlantic Rocky 9.6): the host ships only /usr/bin/python3.9 -
    # no unversioned `python3` command at all (common on minimal
    # RHEL-family images) and no `pip3` script - yet Ansible's pip
    # module installs cleanly there, because it runs pip as
    # `[sys.executable, '-m', 'pip']` with sys.executable being its
    # DISCOVERED interpreter (/usr/bin/python3.9), never a literal
    # `python3`. Krikri's discovery probed the literal name `python3`,
    # got 127, fell through to the pip3 PATH check, also 127, and failed
    # the task with Ansible's own "Unable to find any of pip3 to
    # use." message on a host where Ansible succeeded.
    #
    # Simulated with a shim dir REPLACING the whole PATH (apt_key_spec.cr's
    # established shim pattern, scoped to the plugin child via the
    # `_environment` param rather than this process's own ENV - a process-
    # wide PATH swap would break every concurrently running test's own
    # shell-outs under --parallel): python3.9 present (a wrapper that execs
    # the real interpreter for discovery but answers the uninstall
    # invocation itself), python3 and pip3 absent. state: absent now
    # runs `pip uninstall` unconditionally (Ansible semantics), so
    # the wrapper keeps that hermetic instead of invoking the spec
    # machine's real pip.
    it "falls back to a versioned interpreter (python3.9) when the host has no python3 or pip3 binary" do
      python = Process.find_executable("python3") || Process.find_executable("python")
      raise "this spec needs a working python3 -m pip on the spec machine" unless python && python_with_pip?(python)

      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.write(File.join(shim_dir, "python3.9"), <<-SH
        #!/bin/sh
        if [ "$1" = "-m" ] && [ "$2" = "pip" ] && [ "$3" = "uninstall" ]; then
          echo "WARNING: Skipping $5 as it is not installed."
          exit 0
        fi
        exec #{File.realpath(python)} "$@"
        SH
      )
      File.chmod(File.join(shim_dir, "python3.9"), 0o755)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      begin
        result = PluginSpecHelper.run("pip", {
          "name"         => "definitely-not-a-real-package-xyz",
          "state"        => "absent",
          "_environment" => {"PATH" => shim_dir}.to_json,
        })

        # Got past discovery (not the "Unable to find any of pip3"
        # failure) and the resolved `python3.9 -m pip` command actually
        # ran: pip show answered "not installed" ("Package already
        # absent") rather than the module failing to find any pip at all.
        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["msg"].as_s.must_equal("Package already absent")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #122: a task `environment: PATH: /nonexistent-bin` hides every
    # bare interpreter name from discovery's PATH-resolved probe, yet
    # Ansible's module still runs pip (its sys.executable is absolute, so
    # PATH never matters to it). Simulated with a PATH holding only sh:
    # no python3, python3.N, python or pip3 can be resolved by name, so
    # discovery has to reach the absolute /usr/bin spelling. The outcome
    # of the install itself depends on the spec machine (PEP 668 on
    # Debian-family hosts), so the assertion is only that discovery
    # no longer reports "Unable to find any of pip3".
    it "finds an absolute interpreter when the task PATH hides every bare python name" do
      raise "this spec needs /usr/bin/python3 on the spec machine" unless File.exists?("/usr/bin/python3")

      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      begin
        result = PluginSpecHelper.run("pip", {
          "name"         => "definitely-not-a-real-package-xyz",
          "state"        => "absent",
          "_environment" => {"PATH" => shim_dir}.to_json,
        })

        result["msg"]?.try(&.as_s).to_s.includes?("Unable to find any of pip3").must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #226: discovery used to probe candidates with
    # `-m pip --version`, so a host whose pip CLI is broken (vendored
    # urllib3 failing on Python 3.10+) but whose pip MODULE is present
    # fell back to bare `pip3`, while ansible's _have_pip_module only
    # checks the pip package is importable and still runs
    # `[python, -m, pip, install ...]`, failing from that command. The
    # shim answers the presence-only import check but fails every
    # `-m pip` invocation, and pip3 is absent from the shim PATH:
    # getting past discovery to the install's own failure proves the
    # probe no longer gates on pip's CLI. The shim sits at python3.10
    # rather than bare python3 because (issue #474) the fallback order
    # candidates - versioned names, then absolute /usr/bin/python3 -
    # are probed BEFORE bare python3, and the spec machine's real
    # /usr/bin/python3 has a healthy pip that would win the probe and
    # mask the broken-CLI shim entirely.
    it "selects an interpreter whose pip module is present but whose pip CLI is broken" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.write(File.join(shim_dir, "python3.10"), <<-SH
        #!/bin/sh
        if [ "$1" = "-c" ]; then
          exit 0
        fi
        echo "krikri-fake-broken-pip stdout"
        echo "krikri-fake-broken-pip stderr" >&2
        exit 1
        SH
      )
      File.chmod(File.join(shim_dir, "python3.10"), 0o755)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      begin
        result = PluginSpecHelper.run("pip", {
          "name"         => "definitely-not-a-real-package-xyz",
          "_environment" => {"PATH" => shim_dir}.to_json,
        })

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        msg.must_include("stdout: krikri-fake-broken-pip stdout")
        msg.must_include("\n:stderr: krikri-fake-broken-pip stderr")
        msg.includes?("Failed to install").must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #474: with no executable:, the module must run pip under
    # the interpreter Ansible's interpreter discovery picked
    # (sys.executable), not whatever bare `python3` resolves to. On a
    # Ubuntu 22.04 host real reports
    # ["/usr/bin/python3.10", "-m", "pip", ...] because discovery's
    # fallback order tries the versioned names BEFORE python3, while
    # krikri probed python3 first and reported /usr/bin/python3.
    # Simulated with a shim PATH REPLACING the whole PATH (the
    # established pattern above) where BOTH python3.10 and python3
    # stubs pass the importable-pip probe: only the winner's `-m pip`
    # invocation ever runs, so each stub brands its stderr and the
    # failing uninstall names the interpreter that was picked.
    # python3.13/python3.12/python3.11 are left unshimmed (absent from
    # the shim PATH) so the probe cannot be hijacked by whichever
    # newer interpreters the spec machine happens to have.
    it "picks the versioned interpreter over bare python3 when both can import pip" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      {
        "python3.10" => "krikri-picked-python3.10",
        "python3"    => "krikri-picked-bare-python3",
      }.each do |name, marker|
        File.write(File.join(shim_dir, name), <<-SH
          #!/bin/sh
          if [ "$1" = "-c" ]; then
            exit 0
          fi
          echo "#{marker}" >&2
          exit 1
          SH
        )
        File.chmod(File.join(shim_dir, name), 0o755)
      end
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      begin
        result = PluginSpecHelper.run("pip", {
          "name"         => "definitely-not-a-real-package-xyz",
          "state"        => "absent",
          "_environment" => {"PATH" => shim_dir}.to_json,
        })

        # Got past discovery into the uninstall itself, and the
        # interpreter that ran it is the versioned one, never bare
        # python3. Ansible reports the argv under `cmd` and the stub's
        # branded stderr in the msg ("\n:stderr: <marker>"), so both name
        # the winning interpreter.
        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        msg.must_include(":stderr: krikri-picked-python3.10")
        msg.wont_include("krikri-picked-bare-python3")
        result["cmd"].as_a.map(&.as_s).first.ends_with?("python3.10").must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  # virtualenv_command / virtualenv_site_packages argument plumbing,
  # verified with a FAKE venv-creation shim (no real virtualenv tool, no
  # network): the shim records its argv to a marker file, fabricates a
  # minimal <venv>/bin/pip stub (exit 0, so the post-creation
  # already-installed check passes without touching any real pip), and
  # mirrors the two --help shapes Ansible's _get_cmd_options
  # distinguishes (a virtualenv-tool-like help listing --no-site-packages
  # vs. a venv-like one that doesn't). The PATH-replacement shim pattern
  # is pip_spec's own interpreter-discovery spec / apt_key_spec.cr's.
  describe "virtualenv_command + virtualenv_site_packages" do
    it "passes --system-site-packages when virtualenv_site_packages is true" do
      python = Process.find_executable("python3") || Process.find_executable("python")
      raise "this spec needs a python3 on PATH" unless python

      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      write_venv_shim(shim_dir, "fakevenv", false)
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                     => "pip",
          "virtualenv"               => venv,
          "virtualenv_command"       => "fakevenv",
          "virtualenv_site_packages" => "true",
          "_environment"             => {"PATH" => shim_dir}.to_json,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.directory?(venv).must_equal(true)
        marker = File.read(File.join(shim_dir, "marker"))
        marker.must_include("--system-site-packages")
        marker.wont_include("--no-site-packages")
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end

    it "appends --no-site-packages only when the venv command's --help advertises it" do
      python = Process.find_executable("python3") || Process.find_executable("python")
      raise "this spec needs a python3 on PATH" unless python

      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      File.symlink("/bin/sh", File.join(shim_dir, "sh"))
      # virtualenv-tool-like: --help lists --no-site-packages (the
      # classic tool's deprecated option); venv-like: it doesn't.
      write_venv_shim(shim_dir, "venvtool", true)
      write_venv_shim(shim_dir, "venvtool_like", false)
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "venvtool",
          "_environment"       => {"PATH" => shim_dir}.to_json,
        })
        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.read(File.join(shim_dir, "marker")).must_include("--no-site-packages")

        FileUtils.rm_rf(venv)
        File.delete(File.join(shim_dir, "marker"))

        result = PluginSpecHelper.run("pip", {
          "name"               => "pip",
          "virtualenv"         => venv,
          "virtualenv_command" => "venvtool_like",
          "_environment"       => {"PATH" => shim_dir}.to_json,
        })
        result["failed"]?.try(&.as_bool).wont_equal(true)
        File.read(File.join(shim_dir, "marker")).wont_include("--no-site-packages")
      ensure
        FileUtils.rm_rf(shim_dir)
        FileUtils.rm_rf(venv)
      end
    end
  end

  # break_system_packages: Ansible's pip.py sets
  # PIP_BREAK_SYSTEM_PACKAGES=1 in the module's own environment (an env
  # var, not the --break-system-packages flag, so pip < 23.0 works).
  # Verified with a fake pip shim on an absolute executable: path that
  # records that env var plus its argv - `show` exits nonzero for the
  # install-path package (forcing a real pip install invocation) and
  # zero for the uninstall-path one (forcing the uninstall). No real
  # pip, no network.
  describe "break_system_packages" do
    it "sets PIP_BREAK_SYSTEM_PACKAGES=1 on the pip install invocation when true" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                  => "missing-pkg",
          "executable"            => pip,
          "break_system_packages" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        marker = File.read(File.join(shim_dir, "marker"))
        marker.must_include("env=1")
        marker.must_include("install")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "leaves PIP_BREAK_SYSTEM_PACKAGES unset when the param is absent" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "missing-pkg",
          "executable" => pip,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        marker = File.read(File.join(shim_dir, "marker"))
        marker.must_include("env=unset")
        marker.must_include("install")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "also sets PIP_BREAK_SYSTEM_PACKAGES=1 on the pip uninstall invocation (PEP 668 blocks that too)" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                  => "present-pkg",
          "state"                 => "absent",
          "executable"            => pip,
          "break_system_packages" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        marker = File.read(File.join(shim_dir, "marker"))
        marker.must_include("env=1")
        marker.must_include("uninstall")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  # geerlingguy.elasticsearch-curator (round 975000-975099): a repeat
  # `pip: name: argparse` reported ok in krikri but changed in
  # Ansible. Root cause: pip's own installed-distribution iteration
  # (pip._internal.metadata.base.stdlib_pkgs = {'argparse', 'python',
  # 'wsgiref'} in pip 25) SKIPS these stdlib-shadow names, so `pip
  # install argparse` never sees the previous install and reinstalls,
  # printing "Successfully installed" every run - while `pip show
  # argparse` (the pre-check krikri used to run) does NOT skip it, so
  # the old short-circuit reported "Package already installed" where
  # Ansible, which has no pre-check and decides purely on
  # 'Successfully installed' in the install output, reports changed.
  # (The same no-pre-check rule is what now covers EVERY non-VCS
  # present spec - see the rolehippie.ansible round-5460398 describe.)
  # The shim reproduces exactly that pip duality hermetically: `show`
  # finds argparse (exit 0), `install` "reinstalls" it with real pip's
  # own "Successfully installed argparse-1.4.0" line.
  describe "pip stdlib-skipped distributions" do
    it "reports changed: true for a repeat install of argparse (pip reinstalls stdlib-shadow names every run)" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_stdlib_skip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "argparse",
          "executable" => pip,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
        result["msg"].as_s.wont_equal("Package already installed")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "still runs the install for a non-stdlib package pip show finds, changed decided by pip's own output" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_stdlib_skip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "regularpkg",
          "executable" => pip,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
        marker = File.read(File.join(shim_dir, "marker"))
        marker.must_include("install regularpkg")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  # rolehippie.ansible (round 5460398, warm phase): the role pins
  # ansible-doctor/ansible-later on pathspec==0.11.1 and
  # jsonschema==4.17.3 while ansible-lint's own resolution upgrades
  # those same dependencies, so every rerun of
  # `pip install ansible-doctor==2.1.1` DOWNGRADES them back and prints
  # "Successfully installed pathspec-0.11.1" - even though
  # `pip show ansible-doctor` reports 2.1.1 (the top-level pin) the
  # whole time (live-verified in a throwaway Ubuntu 22.04 container:
  # install ansible-doctor==2.1.1, install pathspec==1.1.1 over it,
  # install ansible-doctor==2.1.1 again -> "Successfully installed
  # pathspec-0.11.1"). Ansible's pip.py has no pre-check for
  # state=present: it always runs the install and decides changed from
  # that output - so real reports changed on every rerun while a
  # `pip show`-based pre-check whose top-level `==` comparison matched
  # reported ok. The shim reproduces that duality hermetically: `show`
  # finds the pin satisfied, `install` prints pip's own
  # dep-reconciliation "Successfully installed" line.
  describe "pip present has no idempotency pre-check for plain name/version specs" do
    it "reports changed when pip itself reconciles a violated dependency pin despite a satisfied top-level pin" do
      shim_dir = File.tempname(".krikri-spec-pip-bin")
      Dir.mkdir(shim_dir)
      pip = write_dep_reconcile_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "ansible-doctor",
          "version"    => "2.1.1",
          "executable" => pip,
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  # pip.py's Package.__init__ joins name and version, then hands the
  # result to packaging's Requirement parser; a version that parser
  # rejects is dropped from the requirement entirely, so the install
  # proceeds against the BARE package name rather than an invalid
  # requirement pip itself refuses. Live-verified against ansible-core
  # 2.21.6: `hikuzk`, `=1.2`, `>=banana` and `1.0 2` all reach pip as
  # `install present-pkg` (issue #1287).
  describe "pip version: Ansible's requirement parser rejects" do
    it "installs the bare package name, unpinned, like Ansible" do
      ["hikuzk", "=1.2", ">=banana", "1.0 2"].each do |version|
        shim_dir = File.tempname(".krikri-spec-pip-version")
        Dir.mkdir(shim_dir)
        pip = write_pip_shim(shim_dir)
        begin
          result = PluginSpecHelper.run("pip", {
            "name"       => "present-pkg",
            "version"    => version,
            "executable" => pip,
          })

          result["failed"]?.try(&.as_bool).wont_equal(true)
          File.read(File.join(shim_dir, "marker")).must_include("args=install present-pkg\n")
        ensure
          FileUtils.rm_rf(shim_dir)
        end
      end
    end

    it "keeps a pin packaging accepts, normalized and sorted like str(Requirement)" do
      {
        "1.2"         => "args=install present-pkg==1.2\n",
        ">=3.0"       => "args=install present-pkg>=3.0\n",
        ">= 1.0,<2.0" => "args=install present-pkg<2.0,>=1.0\n",
      }.each do |version, expected|
        shim_dir = File.tempname(".krikri-spec-pip-version")
        Dir.mkdir(shim_dir)
        pip = write_pip_shim(shim_dir)
        begin
          result = PluginSpecHelper.run("pip", {
            "name"       => "present-pkg",
            "version"    => version,
            "executable" => pip,
          })

          result["failed"]?.try(&.as_bool).wont_equal(true)
          File.read(File.join(shim_dir, "marker")).must_include(expected)
        ensure
          FileUtils.rm_rf(shim_dir)
        end
      end
    end
  end

  # --- state: latest + version: parity ---------------------------------
  #
  # pip.py guards `if state == 'latest' and version is not None` INSIDE
  # the umask try-block, before chdir handling and before any
  # virtualenv/pip resolution. A version: pinned at state: latest
  # therefore fails with that message rather than with whatever the
  # deeper resolution would have hit first (a missing virtualenv
  # command, an unresolvable pip, ...). `version is not None` is a
  # presence check, so an empty version: string trips it too.

  it "rejects version: at state: latest before resolving the virtualenv" do
    venv = PluginSpecHelper.tmp_path("pip-latest-version-venv")

    result = PluginSpecHelper.run("pip", {
      "name"       => "somepkg",
      "state"      => "latest",
      "version"    => "1.2.3",
      "virtualenv" => venv,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("version is incompatible with state=latest")
    # No venv was created: the guard fires before setup_virtualenv().
    File.exists?(venv).must_equal(false)
  end

  it "treats an empty version: at state: latest as present, like Ansible's None check" do
    result = PluginSpecHelper.run("pip", {"name" => "somepkg", "state" => "latest", "version" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("version is incompatible with state=latest")
  end

  it "does not trip the version guard on an explicit null version, like Ansible's None" do
    # `expr | default(omit)` does NOT replace a None value - a null
    # version: reaches the module as Python None, and pip.py's
    # `version is not None` is False for it, so the install proceeds
    # (rolehippie.mongodb round 5210000: real proceeded, krikri failed
    # with "version is incompatible with state=latest"). BasePlugin
    # records such a null param with a demoted "" value, so the wire
    # form this test pins is an explicit JSON null on the version key.
    result = PluginSpecHelper.run_raw("pip", {
      "name"    => JSON::Any.new("somepkg"),
      "state"   => JSON::Any.new("latest"),
      "version" => JSON::Any.new(nil),
    })

    result["msg"].as_s.wont_equal("version is incompatible with state=latest")
  end

  it "rejects version: at state: latest after a bad umask, matching pip.py's order" do
    result = PluginSpecHelper.run("pip", {
      "name"    => "somepkg",
      "state"   => "latest",
      "version" => "1.2.3",
      "umask"   => "not-octal",
    })

    result["failed"].as_bool.must_equal(true)
    # The umask conversion is the try-block's own prologue and runs first.
    result["msg"].as_s.must_equal("umask must be an octal integer")
  end

  it "leaves version: at state: present alone" do
    shim_dir = File.tempname(".krikri-spec-pip-latest-bin")
    Dir.mkdir(shim_dir)
    pip = write_pip_shim(shim_dir)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "present-pkg",
        "state"      => "present",
        "version"    => "1.2.3",
        "executable" => pip,
      })

      result["msg"].as_s.wont_equal("version is incompatible with state=latest")
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  # pip.py's version= block runs only when `version is not None` (an
  # explicit null is Python's None and skips it), and its package count
  # comes from _recover_package_name (which merges bracket-interior and
  # version-continuation commas). A single package that already carries a
  # specifier is the separate "conflicts with any version specifier" error.
  describe "version: ambiguity and conflict checks" do
    it "does not trip the ambiguity error on an explicit null version (Python's None)" do
      shim_dir = File.tempname(".krikri-spec-pip-ver-null")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run_raw("pip", {
          "name"       => JSON::Any.new("alpha,beta"),
          "version"    => JSON::Any.new(nil),
          "executable" => JSON::Any.new(pip),
        })

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        (result["msg"]?.try(&.as_s) || "").includes?("ambiguous").must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "does not miscount a bracketed extras name as several packages" do
      shim_dir = File.tempname(".krikri-spec-pip-ver-bracket")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "requests[security,socks]",
          "version"    => "2.0",
          "executable" => pip,
        })

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        (result["msg"]?.try(&.as_s) || "").includes?("ambiguous").must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "fails with the version-conflicts-with-specifier message when the package already pins a version" do
      shim_dir = File.tempname(".krikri-spec-pip-ver-conflict")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "foo>=1.0",
          "version"    => "1.5",
          "executable" => pip,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("The 'version' argument conflicts with any version specifier provided along with a package name. " \
                                      "Please keep the version specifier, but remove the 'version' argument.")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "still fails with the ambiguity message for two real packages" do
      shim_dir = File.tempname(".krikri-spec-pip-ver-multi")
      Dir.mkdir(shim_dir)
      pip = write_pip_shim(shim_dir)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "alpha,beta",
          "version"    => "1.5",
          "executable" => pip,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("'version' argument is ambiguous when installing multiple package distributions. " \
                                      "Please specify version restrictions next to each package in 'name' argument.")
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  # pip.py builds `pip uninstall -y` from EVERY name the same way install
  # does (`for p in packages: cmd.append(p)`), and `-r <file>` when only
  # requirements: is given. A bare multi-name list is one uninstall call
  # with both packages, not a single comma-glued "a,b" argument, and an
  # absent task with requirements: no longer crashes building the command.
  describe "state: absent" do
    it "uninstalls every name in a multi-name list in one invocation" do
      shim_dir = File.tempname(".krikri-spec-pip-absent-multi")
      Dir.mkdir(shim_dir)
      marker = File.join(shim_dir, "marker")
      shim = File.join(shim_dir, "multi-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        printf '%s\\n' "$*" >> #{marker}
        if [ "$1" = "uninstall" ]; then
          echo "WARNING: Skipping alpha as it is not installed."
          echo "WARNING: Skipping beta as it is not installed."
          exit 0
        fi
        exit 1
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"       => "alpha,beta",
          "state"      => "absent",
          "executable" => shim,
        })

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        logged = File.read(marker)
        logged.includes?("uninstall -y alpha beta").must_equal(true)
        logged.includes?("alpha,beta").must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "runs pip uninstall -r for a requirements file instead of crashing" do
      shim_dir = File.tempname(".krikri-spec-pip-absent-req")
      Dir.mkdir(shim_dir)
      marker = File.join(shim_dir, "marker")
      shim = File.join(shim_dir, "req-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        printf '%s\\n' "$*" >> #{marker}
        if [ "$1" = "uninstall" ]; then
          echo "WARNING: Skipping alpha as it is not installed."
          exit 0
        fi
        exit 1
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "requirements" => "/tmp/krikri-absent-requirements.txt",
          "state"        => "absent",
          "executable"   => shim,
        })

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        File.read(marker).includes?("uninstall -y -r /tmp/krikri-absent-requirements.txt").must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end
  end

  it "runs forcereinstall as 'install -U --force-reinstall' like Ansible's state_map" do
    # JonasPammer.pip's cold run (issue #380): state: forcereinstall fell
    # through to a bare `pip install pip>=22`, which - the constraint
    # already satisfied - printed "Requirement already satisfied" and
    # reinstalled nothing, so the role's before/after `pip --version`
    # comparison task reported ok where Ansible's
    # `pip install -U --force-reinstall pip>=22` genuinely upgraded pip
    # and reported changed. The shim prints pip's own two distinguishable
    # outputs depending on whether the reinstall flags are present, so
    # both the invocation and the changed verdict are pinned here.
    shim_dir = File.tempname(".krikri-spec-pip-forcereinstall")
    Dir.mkdir(shim_dir)
    marker = File.join(shim_dir, "marker")
    shim = File.join(shim_dir, "forcereinstall-pip")
    File.write(shim, <<-SH
      #!/bin/sh
      export PATH=/usr/local/bin:/usr/bin:/bin
      printf '%s\\n' "$*" >> #{marker}
      if [ "$1" = "install" ]; then
        case "$*" in
          *--force-reinstall*) echo "Attempting uninstall: pip"; echo "Successfully installed pip-26.2.2"; exit 0 ;;
          *) echo "Requirement already satisfied: pip>=22 in /usr/lib/python3/dist-packages (24.0)"; exit 0 ;;
        esac
      fi
      exit 1
      SH
    )
    File.chmod(shim, 0o755)
    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "pip",
        "state"      => "forcereinstall",
        "version"    => ">=22",
        "executable" => shim,
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      File.read(marker).must_include("-U --force-reinstall pip>=22")
      result["changed"].as_bool.must_equal(true)
    ensure
      FileUtils.rm_rf(shim_dir)
    end
  end

  # --- check_mode ------------------------------------------------------
  #
  # pip.py's setup_virtualenv opens with `if module.check_mode:
  # module.exit_json(changed=True)` BEFORE creating anything, and its
  # check_mode block decides the rest from `pip list --format=freeze`
  # presence. CoffeeITWorks.ansible_burpui_server (issue #794) leans on
  # both: its `check_mode: yes` "check only if burpui is installed" task
  # runs right before `update pip`, so on a cold host Ansible's
  # update-pip task creates the venv itself and reports changed
  # (venv_created counts as a change), while a plugin that ignores check
  # mode runs the probe for real - creating the venv and its package
  # state early - and then reports ok on the already-existing venv.
  describe "check_mode" do
    it "reports changed without creating a missing virtualenv" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                => "pip>=20",
          "state"               => "present",
          "virtualenv"          => venv,
          "virtualenv_command"  => "python3 -m venv",
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
        File.exists?(File.join(venv, "bin", "activate")).must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    # pip.py's check_mode block flips changed only for state=present/absent
    # (`if (state == 'present' and not is_present) or (state == 'absent' and
    # is_present)`); state=forcereinstall matches neither, so an installed or
    # even a missing package reports ok - unlike state=present.
    it "reports ok for state: forcereinstall even when the package is missing" do
      shim_dir = File.tempname(".krikri-spec-pip-forcereinstall-check")
      Dir.mkdir(shim_dir)
      shim = File.join(shim_dir, "fr-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          show) echo "Name: pip"; echo "Version: 24.1"; exit 0 ;;
          list|freeze) echo "alpha==1.0"; exit 0 ;;
        esac
        exit 0
        SH
      )
      File.chmod(shim, 0o755)
      begin
        forced = PluginSpecHelper.run("pip", {
          "name"                => "beta",
          "state"               => "forcereinstall",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })
        (forced["failed"]?.try(&.as_bool) || false).must_equal(false)
        forced["changed"].as_bool.must_equal(false)

        present = PluginSpecHelper.run("pip", {
          "name"                => "beta",
          "state"               => "present",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })
        present["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #954: Ansible declares virtualenv: as a path-type param, so it
    # expands `~` before deciding whether the venv exists - a "~/demo_venv"
    # that is already present is found, the package is probed, and a
    # satisfied one reports ok. With the path left literal the existence
    # check never matches and the module wrongly answers changed.
    it "expands a ~-led virtualenv: and reports ok for a satisfied package (issue #954)" do
      home = PluginSpecHelper.tmp_path("pip_tilde_home")
      Dir.mkdir_p(home)
      venv = File.join(home, "demo_venv")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "name"                => "pip>=20",
          "virtualenv"          => "~/demo_venv",
          "_ansible_check_mode" => "true",
        }, env: {"HOME" => home})

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
      ensure
        FileUtils.rm_rf(home)
      end
    end

    # A shim rather than a real venv, so the freeze list is fixed instead
    # of tracking whatever PyPI serves today.
    it "reports ok for a satisfied bare name" do
      shim_dir = File.tempname(".krikri-spec-pip-satisfied")
      Dir.mkdir(shim_dir)
      shim = File.join(shim_dir, "satisfied-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          show) echo "Name: pip"; echo "Version: 24.1"; exit 0 ;;
          list|freeze) echo "alpha==1.0"; exit 0 ;;
        esac
        exit 0
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                => "alpha",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #1004: pip.py's Package.has_requirement is `self._requirement
    # is not None`, which a bare name satisfies (its specifier is just
    # empty), so _resolve_package_names never resolves one to the version
    # the index serves. The frozen installed version therefore satisfies
    # it and the task is ok even when that version is outdated - real
    # ansible-playbook 2.21.6 reports ok here (verified with six==1.15.0
    # in a venv while PyPI serves 1.17.0). A shim keeps that comparison
    # offline: the report it would hand back advertises alpha 2.0.
    it "reports ok for an installed but outdated bare name (issue #1004)" do
      shim_dir = File.tempname(".krikri-spec-pip-outdated")
      Dir.mkdir(shim_dir)
      marker = File.join(shim_dir, "install-called")
      shim = File.join(shim_dir, "outdated-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          show) echo "Name: pip"; echo "Version: 24.1"; exit 0 ;;
          list|freeze) echo "alpha==1.0"; exit 0 ;;
          install)
            printf '%s\\n' "$*" >> #{marker}
            for arg in "$@"; do
              case "$arg" in
                --report=*) printf '{"install": [{"metadata": {"name": "alpha", "version": "2.0"}}]}' > "${arg#--report=}" ;;
              esac
            done
            exit 0
            ;;
        esac
        exit 0
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                => "alpha",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
        File.exists?(marker).must_equal(false)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #1290: pip.py folds version: into its single package before
    # the check_mode block, so the probe sees name==version rather than
    # the bare name. A version the requirement grammar rejects survives
    # that fold as an unparseable Package that still carries the BARE
    # name: pip <24.1 cannot resolve it, so it warns and _is_present
    # answers False (changed for state=present) where probing the bare
    # name reported ok; pip >=24.1 resolves the bare name through
    # `install --dry-run --report` and compares the version it lands on.
    # Each shim answers the `-c` probes pip.py runs against executable:,
    # which decide the pip version gating the resolution (issue #1610);
    # a real pip binary cannot, and the task fails outright.
    it "folds version: into the check-mode probe like pip.py (issue #1290)" do
      shim_dir = File.tempname(".krikri-spec-pip-version")
      Dir.mkdir(shim_dir)

      old_pip = File.join(shim_dir, "old-pip")
      File.write(old_pip, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          -c) echo "23.0.2"; exit 0 ;;
          show) echo "Name: pip"; echo "Version: 23.0.2"; exit 0 ;;
          list|freeze) echo "pip==22.0.2"; echo "alpha==1.0"; exit 0 ;;
        esac
        exit 0
        SH
      )

      new_pip = File.join(shim_dir, "new-pip")
      File.write(new_pip, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          -c) echo "25.1.1"; exit 0 ;;
          show) echo "Name: pip"; echo "Version: 25.1.1"; exit 0 ;;
          list|freeze) echo "pip==22.0.2"; echo "alpha==1.0"; exit 0 ;;
          install)
            for arg in "$@"; do
              case "$arg" in
                --report=*) printf '{"install": [{"metadata": {"name": "pip", "version": "22.0.2"}}]}' > "${arg#--report=}" ;;
              esac
            done
            exit 0
            ;;
        esac
        exit 0
        SH
      )
      File.chmod(old_pip, 0o755)
      File.chmod(new_pip, 0o755)
      begin
        rejected = PluginSpecHelper.run("pip", {
          "name"                => "pip",
          "version"             => "oduuxb",
          "executable"          => old_pip,
          "_ansible_check_mode" => "true",
        })
        falsey?(rejected["failed"]?.try(&.as_bool)).must_equal(true)
        rejected["changed"].as_bool.must_equal(true)
        rejected["warnings"].as_a.map(&.as_s).must_equal([
          "Using check mode with packages from vcs urls, file paths, or archives will not behave as expected when using pip versions <24.1.",
        ])

        resolved = PluginSpecHelper.run("pip", {
          "name"                => "pip",
          "version"             => "oduuxb",
          "executable"          => new_pip,
          "_ansible_check_mode" => "true",
        })
        falsey?(resolved["failed"]?.try(&.as_bool)).must_equal(true)
        resolved["changed"].as_bool.must_equal(false)

        satisfied = PluginSpecHelper.run("pip", {
          "name"                => "alpha",
          "version"             => "1.0",
          "executable"          => old_pip,
          "_ansible_check_mode" => "true",
        })
        falsey?(satisfied["failed"]?.try(&.as_bool)).must_equal(true)
        satisfied["changed"].as_bool.must_equal(false)

        unsatisfied = PluginSpecHelper.run("pip", {
          "name"                => "alpha",
          "version"             => "2.0",
          "executable"          => old_pip,
          "_ansible_check_mode" => "true",
        })
        falsey?(unsatisfied["failed"]?.try(&.as_bool)).must_equal(true)
        unsatisfied["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    # Issue #1289: pip.py folds version: into the package BEFORE its
    # check-mode block (Package(name_string, version_string)), joining with
    # `==` only when the version starts with a digit and with a plain space
    # otherwise. "setuptools hikuzk" carries no usable version specifier,
    # so the packaging grammar rejects it and pip.py has a package to
    # RESOLVE - and on a pip older than 24.1 it cannot resolve, so it
    # warns and leaves the task changed. Check mode used to drop version:
    # here, parse the bare name, and answer silently. Verified against
    # real ansible-playbook 2.21.6 in a container whose pip is 24.0: the
    # same task prints this warning on stderr and reports changed.
    it "warns about an unusable version: ref on an old pip, like pip.py's check-mode warning (issue #1289)" do
      shim_dir = File.tempname(".krikri-spec-pip-old-version")
      Dir.mkdir(shim_dir)
      shim = File.join(shim_dir, "old-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          show) echo "Name: pip"; echo "Version: 23.0"; exit 0 ;;
          list|freeze) echo "alpha==1.0"; exit 0 ;;
        esac
        exit 0
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                => "setuptools",
          "version"             => "hikuzk",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
        result["warnings"].as_a.map(&.as_s).must_equal([
          "Using check mode with packages from vcs urls, file paths, or archives will not behave as expected when using pip versions <24.1.",
        ])
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "reports changed for an unsatisfied version pin in an existing virtualenv" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "name"                => "pip==0.0.1",
          "virtualenv"          => venv,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "reports changed for state: absent when the package IS present" do
      shim_dir = File.tempname(".krikri-spec-pip-absent")
      Dir.mkdir(shim_dir)
      shim = File.join(shim_dir, "absent-pip")
      File.write(shim, <<-SH
        #!/bin/sh
        export PATH=/usr/local/bin:/usr/bin:/bin
        case "$1" in
          show) echo "Name: pip"; echo "Version: 24.1"; exit 0 ;;
          list|freeze) echo "alpha==1.0"; exit 0 ;;
          install)
            for arg in "$@"; do
              case "$arg" in
                --report=*) printf '{"install": [{"metadata": {"name": "alpha", "version": "1.0"}}]}' > "${arg#--report=}" ;;
              esac
            done
            exit 0
            ;;
        esac
        exit 0
        SH
      )
      File.chmod(shim, 0o755)
      begin
        result = PluginSpecHelper.run("pip", {
          "name"                => "alpha",
          "state"               => "absent",
          "executable"          => shim,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(shim_dir)
      end
    end

    it "reports ok for state: absent when the package is missing" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "name"                => "definitely-not-a-real-package-xyz",
          "state"               => "absent",
          "virtualenv"          => venv,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(false)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "reports changed outright for requirements:, like pip.py's check_mode block" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "requirements"        => "/tmp/krikri-pip-spec-requirements-does-not-exist.txt",
          "virtualenv"          => venv,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(venv)
      end
    end

    it "reports changed outright for state: latest in an existing virtualenv" do
      venv = File.join(Dir.tempdir, "krikri-pip-spec-venv-#{Random::Secure.hex(8)}")
      begin
        FileUtils.cp_r(pip_venv_skeleton, venv)
        result = PluginSpecHelper.run("pip", {
          "name"                => "pip",
          "state"               => "latest",
          "virtualenv"          => venv,
          "_ansible_check_mode" => "true",
        })

        result["failed"]?.try(&.as_bool).wont_equal(true)
        result["changed"].as_bool.must_equal(true)
      ensure
        FileUtils.rm_rf(venv)
      end
    end
  end
end

# A fake pip mirroring real pip's argparse duality: `show argparse`
# SUCCEEDS (pip show does not go through the stdlib skip list) while
# `install argparse` acts as a real reinstall would - "Successfully
# installed argparse-1.4.0" on stdout, exit 0. `show regularpkg` also
# succeeds (so the idempotency short-circuit takes it). Records its
# argv to a marker file. No real pip, no network.
private def write_stdlib_skip_shim(shim_dir : String) : String
  shim = File.join(shim_dir, "stdlib-skip-pip")
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    printf '%s\\n' "$*" >> #{File.join(shim_dir, "marker")}
    case "$1 $2" in
      "show argparse") exit 0 ;;
      "show regularpkg") exit 0 ;;
      "install argparse") echo "Successfully installed argparse-1.4.0"; exit 0 ;;
      "install regularpkg") echo "Requirement already satisfied: regularpkg in /usr/lib/python3/dist-packages (1.0)"; exit 0 ;;
    esac
    exit 1
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

private def write_dep_reconcile_shim(shim_dir : String) : String
  shim = File.join(shim_dir, "dep-reconcile-pip")
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    printf '%s\n' "$*" >> #{File.join(shim_dir, "marker")}
    case "$1 $2" in
      "show ansible-doctor") echo "Name: ansible-doctor"; echo "Version: 2.1.1"; exit 0 ;;
      "install ansible-doctor==2.1.1") echo "Requirement already satisfied: ansible-doctor==2.1.1 in /usr/local/lib/python3.10/dist-packages (2.1.1)"; echo "  Attempting uninstall: pathspec"; echo "Successfully installed pathspec-0.11.1"; exit 0 ;;
    esac
    exit 1
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

private def write_venv_shim(shim_dir : String, name : String, help_lists_no_site_packages : Bool) : String
  shim = File.join(shim_dir, name)
  no_site = help_lists_no_site_packages ? " [--no-site-packages]" : ""
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    if [ "$1" = "--help" ]; then
      printf 'usage: #{name}#{no_site} ENV_DIR\\n'
      exit 0
    fi
    for last in "$@"; do :; done
    printf '%s\\n' "$@" >> #{File.join(shim_dir, "marker")}
    mkdir -p "$last/bin"
    printf '#!/bin/sh\\nexit 0\\n' > "$last/bin/pip"
    chmod +x "$last/bin/pip"
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

# A fake pip whose `uninstall` branch succeeds with pip's own "not
# installed" line (state=absent now runs that invocation
# unconditionally, matching Ansible) and whose other subcommands
# fail - so an absent-on-never-installed spec needs no real pip, no
# network, and mutates nothing. Yields the absolute path (trusted
# as-is by the plugin's executable: resolution).
private def with_absent_pip_shim(&)
  shim_dir = File.tempname(".krikri-spec-pip-absent")
  Dir.mkdir(shim_dir)
  shim = File.join(shim_dir, "absent-pip")
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    if [ "$1" = "uninstall" ]; then
      echo "WARNING: Skipping $3 as it is not installed."
      exit 0
    fi
    exit 1
    SH
  )
  File.chmod(shim, 0o755)
  begin
    yield shim
  ensure
    FileUtils.rm_rf(shim_dir)
  end
end

private def write_failing_venv_shim(shim_dir : String, name : String) : String
  shim = File.join(shim_dir, name)
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    if [ "$1" = "--help" ]; then
      printf 'usage: #{name} ENV_DIR\\n'
      exit 0
    fi
    echo "#{name} stdout simulated ensurepip failure"
    exit 1
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

# A venv-style creation shim (so no -p is appended) that prints the banner
# the real virtualenv tool prints and then copies the cached skeleton venv,
# which keeps a fresh-venv pip task off ensurepip's ~1.4s per test.
private def write_banner_venv_shim(shim_dir : String, name : String) : String
  shim = File.join(shim_dir, name)
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
    case "$1" in
    --help) exec "$(command -v python3)" -m venv "$@" ;;
    esac
    echo "created virtual environment CPython3.12.3.final.0-64 in 268ms"
    for last in "$@"; do :; done
    mkdir -p "$last"
    cp -a #{pip_venv_skeleton}/. "$last/"
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

private def write_pip_shim(shim_dir : String) : String
  shim = File.join(shim_dir, "shimmed-pip")
  File.write(shim, <<-SH
    #!/bin/sh
    export PATH=/usr/local/bin:/usr/bin:/bin
    printf 'env=%s args=%s\\n' "${PIP_BREAK_SYSTEM_PACKAGES:-unset}" "$*" >> #{File.join(shim_dir, "marker")}
    case "$1 $2" in
      "show present-pkg") exit 0 ;;
      show*) exit 1 ;;
    esac
    exit 0
    SH
  )
  File.chmod(shim, 0o755)
  shim
end

private def python_with_pip?(python : String) : Bool
  Process.run(python, ["-m", "pip", "--version"]).success?
rescue
  false
end

# A real venv, built once and cached under gitignored test/tmp/, then
# COPIED per test: `python3 -m venv`'s ensurepip step dominates each
# venv-creating spec, and the copied tree is indistinguishable to the
# plugin (bin/pip, pyvenv.cfg, the bin/python* symlinks all come
# along). The cached tree's bin/pip* scripts are rewritten to a
# launcher that resolves its own directory - venv's originals hardcode
# the creating venv's absolute path in their shebangs - so a copy needs
# no per-copy fixing. A stale skeleton (e.g. after a system Python
# upgrade, which strands the bin/python3 symlink's modules) fails the
# `pip --version` validity probe and is rebuilt.
#
# The build happens once per suite RUN, not once per shard process:
# test/tmp is shared by every shard (the suite slices per test, not per
# file), so an in-process mutex alone let each cold-cache shard's first
# virtualenv spec launch its own `python3 -m venv` at the same moment
# (issue #2850). The flock orders shards, and the validity probe runs
# again once it is held, so a shard that loses the race finds the
# skeleton the winner installed and builds nothing.
PIP_VENV_SKELETON       = File.join(PluginSpecHelper::PROJECT_ROOT, "test", "tmp", "pip-venv-skeleton")
PIP_VENV_SKELETON_LOCK  = "#{PIP_VENV_SKELETON}.lock"
PIP_VENV_SKELETON_MUTEX = Mutex.new

private def pip_venv_skeleton : String
  with_pip_venv_skeleton_lock do
    build_pip_venv_skeleton unless pip_venv_skeleton_valid?(PIP_VENV_SKELETON)
  end
  PIP_VENV_SKELETON
end

# Same shape as PluginSpecHelper.with_ssm_staging_lock: the in-process
# mutex serializes this shard's fibers, then a non-blocking flock poll
# (the sleep yields the fiber rather than parking an OS thread that other
# fibers share) serializes shard processes. Not reentrant - it is only
# taken at the top of the skeleton accessor.
private def with_pip_venv_skeleton_lock(&)
  PIP_VENV_SKELETON_MUTEX.synchronize do
    FileUtils.mkdir_p(File.dirname(PIP_VENV_SKELETON))
    File.open(PIP_VENV_SKELETON_LOCK, "w") do |lock|
      until LibC.flock(lock.fd, LibC::FlockOp::EX | LibC::FlockOp::NB) == 0
        sleep 25.milliseconds
      end
      begin
        yield
      ensure
        LibC.flock(lock.fd, LibC::FlockOp::UN)
      end
    end
  end
end

private def pip_venv_skeleton_valid?(skeleton : String) : Bool
  return false unless File.file?(File.join(skeleton, "pyvenv.cfg")) &&
                      File.file?(File.join(skeleton, "bin", "pip"))
  system("#{skeleton}/bin/python3 -m pip --version >/dev/null 2>&1")
end

private def build_pip_venv_skeleton : Nil
  FileUtils.mkdir_p(File.dirname(PIP_VENV_SKELETON))
  staging = File.join(File.dirname(PIP_VENV_SKELETON),
    "pip-venv-skeleton.build-#{Process.pid}-#{Random::Secure.hex(4)}")
  begin
    FileUtils.rm_rf(staging)
    system("python3 -m venv #{staging}") ||
      raise("python3 -m venv failed while building the pip test skeleton venv")
    Dir.glob(File.join(staging, "bin", "pip*")).each do |script|
      File.write(script, <<-SH)
        #!/bin/sh
        exec "$(dirname "$0")/python3" -m pip "$@"
        SH
      File.chmod(script, 0o755)
    end
    FileUtils.rm_rf(PIP_VENV_SKELETON)
    FileUtils.mv(staging, PIP_VENV_SKELETON)
  ensure
    FileUtils.rm_rf(staging) if File.exists?(staging)
  end
end
