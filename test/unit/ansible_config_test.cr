require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ansible_config"
require "../../src/krikri/connection_settings"
require "../../src/krikri/ssh_manager"
require "../../src/krikri/role_loader"

private FORKS_BINARY = File.expand_path("../../bin/krikri-playbook", __DIR__)

# The ansible.cfg reader behind issue #1478: search order, env > ini
# precedence, the path-expansion rules ansible's ConfigManager applies
# (relative paths resolve against the CONFIG FILE's directory, `~` and
# `{{CWD}}` are unfracked, pathspec splits on ':', pathlist on ','), and
# the two connection settings that used to come from env only.
#
# Processes in this suite share one AnsibleConfig cache and one ENV, and
# other workers read the same settings through RoleLoader/CollectionIndex,
# so these cases opt into the exclusive window.
private ANSIBLE_ENV_KEYS = %w[
  ANSIBLE_CONFIG
  ANSIBLE_INVENTORY
  ANSIBLE_ROLES_PATH
  ANSIBLE_LIBRARY
  ANSIBLE_REMOTE_USER
  ANSIBLE_REMOTE_TMP
  ANSIBLE_REMOTE_TEMP
  ANSIBLE_SSH_ARGS
  ANSIBLE_FORKS
  ANSIBLE_POLL_INTERVAL
  ANSIBLE_DEPRECATION_WARNINGS
  ANSIBLE_ALLOW_EMBEDDED_TEMPLATES
  ANSIBLE_SHOW_CUSTOM_STATS
  ANSIBLE_PYTHON_INTERPRETER
  ANSIBLE_COLLECTIONS_PATH
  ANSIBLE_COLLECTIONS_PATHS
  ANSIBLE_HOME
]

private def with_ansible_cfg(content : String, & : String ->)
  dir = PluginSpecHelper.tmp_path("ansible-cfg-unit-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "ansible.cfg"), content)

  saved = {} of String => String
  ANSIBLE_ENV_KEYS.each do |key|
    saved[key] = ENV[key] if ENV.has_key?(key)
    ENV.delete(key)
  end
  ENV["ANSIBLE_CONFIG"] = File.join(dir, "ansible.cfg")

  begin
    Krikri::AnsibleConfig.base_dir = dir
    yield dir
  ensure
    Krikri::AnsibleConfig.base_dir = Dir.current
    ANSIBLE_ENV_KEYS.each do |key|
      if value = saved[key]?
        ENV[key] = value
      else
        ENV.delete(key)
      end
    end
  end
end

private def ssh_arg_pair?(argv : Array(String), option : String, value : String) : Bool
  argv.each_cons(2).any? { |pair| pair[0] == option && pair[1] == value }
end

describe "ansible.cfg reading" do
  exclusive!

  it "reads INTERPRETER_PYTHON from env over [defaults] interpreter_python" do
    with_ansible_cfg("[defaults]\ninterpreter_python = /usr/bin/python3\n") do
      Krikri::AnsibleConfig.python_interpreter_setting.must_equal("/usr/bin/python3")

      ENV["ANSIBLE_PYTHON_INTERPRETER"] = "auto_silent"
      Krikri::AnsibleConfig.python_interpreter_setting.must_equal("auto_silent")

      # A present but empty env var still outranks the ini and means discovery.
      ENV["ANSIBLE_PYTHON_INTERPRETER"] = ""
      Krikri::AnsibleConfig.python_interpreter_setting.must_equal("")
    end

    with_ansible_cfg("[defaults]\n") do
      Krikri::AnsibleConfig.python_interpreter_setting.must_be_nil
    end
  end

  it "reads the shell remote_tmp setting from env over [defaults] remote_tmp" do
    with_ansible_cfg("[defaults]\nremote_tmp = /tmp/cfg-remote\n") do
      Krikri::AnsibleConfig.remote_tmp_setting.must_equal("/tmp/cfg-remote")

      ENV["ANSIBLE_REMOTE_TEMP"] = "/tmp/temp-remote"
      Krikri::AnsibleConfig.remote_tmp_setting.must_equal("/tmp/temp-remote")

      ENV["ANSIBLE_REMOTE_TMP"] = "/tmp/tmp-remote"
      Krikri::AnsibleConfig.remote_tmp_setting.must_equal("/tmp/tmp-remote")
    end

    with_ansible_cfg("[defaults]\n") do
      Krikri::AnsibleConfig.remote_tmp_setting.must_be_nil
    end
  end

  it "resolves [defaults] inventory against the config file's directory" do
    with_ansible_cfg("[defaults]\ninventory = ./inv.ini\n") do |dir|
      Krikri::AnsibleConfig.inventory_sources.must_equal([File.join(dir, "inv.ini")])
    end
  end

  it "splits roles_path and library as colon-separated pathspecs" do
    with_ansible_cfg("[defaults]\nroles_path = ./myroles:~/galaxy-roles\nlibrary = ./library\n") do |dir|
      Krikri::AnsibleConfig.roles_paths.must_equal([
        File.join(dir, "myroles"),
        File.join(ENV["HOME"]? || Path.home.to_s, "galaxy-roles"),
      ])
      Krikri::AnsibleConfig.library_paths.must_equal([File.join(dir, "library")])
    end
  end

  # Issue #2010: COLLECTIONS_PATHS as `ansible-config dump` (2.21.6) reports
  # it. Either source REPLACES the two default install locations, and an
  # empty entry resolves to the base directory instead of being dropped.
  it "resolves [defaults] collections_path like ansible, empty entries included" do
    with_ansible_cfg("[defaults]\ncollections_path = rel:~/a::/b\n") do |dir|
      Krikri::AnsibleConfig.collections_paths.must_equal([
        File.join(dir, "rel"),
        File.join(ENV["HOME"]? || Path.home.to_s, "a"),
        dir,
        "/b",
      ])
    end
  end

  it "lets ANSIBLE_COLLECTIONS_PATH replace both the ini value and the defaults" do
    with_ansible_cfg("[defaults]\ncollections_path = ./inicoll\n") do |dir|
      ENV["ANSIBLE_COLLECTIONS_PATH"] = "envcoll:/abs/"
      Krikri::AnsibleConfig.collections_paths.must_equal([File.join(dir, "envcoll"), "/abs"])
      ENV["ANSIBLE_COLLECTIONS_PATH"] = ""
      Krikri::AnsibleConfig.collections_paths.must_equal([dir])
    end
  end

  it "falls back to ANSIBLE_HOME/collections and the system dir only when unset" do
    with_ansible_cfg("[defaults]\ncollections_paths = /plural-ini\n") do |dir|
      # Neither plural spelling is read by ansible-core any more.
      ENV["ANSIBLE_COLLECTIONS_PATHS"] = "/plural"
      ENV["ANSIBLE_HOME"] = "ahome"
      Krikri::AnsibleConfig.collections_paths.must_equal([
        File.join(dir, "ahome", "collections"),
        "/usr/share/ansible/collections",
      ])
      ENV.delete("ANSIBLE_HOME")
      Krikri::AnsibleConfig.collections_paths.must_equal([
        File.join(ENV["HOME"]? || Path.home.to_s, ".ansible", "collections"),
        "/usr/share/ansible/collections",
      ])
    end
  end

  it "searches the playbook-adjacent collections dir ahead of the configured paths" do
    with_ansible_cfg("[defaults]\n") do
      ENV["ANSIBLE_COLLECTIONS_PATH"] = "/only"
      Krikri::RoleLoader.collections_paths("/pb").must_equal(["/pb/collections", "collections", "/only"])
    end
  end

  it "lets an env var replace the ini value" do
    with_ansible_cfg("[defaults]\nroles_path = ./myroles\n") do |dir|
      ENV["ANSIBLE_ROLES_PATH"] = "./envroles"
      Krikri::AnsibleConfig.roles_paths.must_equal([File.join(dir, "envroles")])
    end
  end

  it "reads [defaults] remote_user, below ANSIBLE_REMOTE_USER" do
    with_ansible_cfg("[defaults]\nremote_user = nosuchuser\n") do
      Krikri::ConnectionSettings.configured_remote_user.must_equal("nosuchuser")
      ENV["ANSIBLE_REMOTE_USER"] = "envuser"
      Krikri::ConnectionSettings.configured_remote_user.must_equal("envuser")
    end
  end

  it "adds [ssh_connection] ssh_args to the ssh argv and drops an inline comment" do
    with_ansible_cfg("[ssh_connection]\nssh_args = -o ProxyCommand=false ; inline\n") do
      Krikri::AnsibleConfig.ssh_args.must_equal("-o ProxyCommand=false")

      argv = Krikri::SSHManager.ssh_argv("/tmp/control", nil, nil, "nosuchuser", "example.test", ["true"])
      argv.first.must_equal("ssh")
      ssh_arg_pair?(argv, "-o", "ProxyCommand=false").must_equal(true, argv.join(" "))
      argv.last.must_equal("true")
    end
  end

  # Issue #3183: ansible-core's ssh.py _build_command option set, spelling
  # and order, including its default ssh_args and always-present
  # NumberOfPasswordPrompts under the default ssh_askpass mechanism.
  it "emits ansible's default ssh_args and ssh option ordering" do
    with_ansible_cfg("[defaults]\n") do
      argv = Krikri::SSHManager.ssh_argv(
        "/home/u/.ansible/cp/499fffdc5e", "/tmp/fakekey", 2222, "root",
        "127.0.0.1", ["exit"],
        extra_options: ["-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null"],
        caller_args: ["-tt"]
      )
      argv.must_equal([
        "ssh", "-C", "-o", "ControlMaster=auto", "-o", "ControlPersist=60s",
        "-o", "Port=2222", "-o", %(IdentityFile="/tmp/fakekey"),
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "PreferredAuthentications=gssapi-with-mic,gssapi-keyex,hostbased,publickey",
        "-o", "PasswordAuthentication=no", "-o", %(User="root"),
        "-o", "ConnectTimeout=10",
        "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
        "-o", %(ControlPath="/home/u/.ansible/cp/499fffdc5e"),
        "-o", "NumberOfPasswordPrompts=1", "-tt", "127.0.0.1", "exit",
      ])
    end
  end

  it "omits User and Port when no remote_user or port was configured" do
    with_ansible_cfg("[defaults]\n") do
      argv = Krikri::SSHManager.ssh_argv(
        "/home/u/.ansible/cp/21f0e6a9ae", nil, nil, nil,
        "127.0.0.1", ["exit"],
        caller_args: ["-tt"]
      )
      argv.must_equal([
        "ssh", "-C", "-o", "ControlMaster=auto", "-o", "ControlPersist=60s",
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "PreferredAuthentications=gssapi-with-mic,gssapi-keyex,hostbased,publickey",
        "-o", "PasswordAuthentication=no",
        "-o", "ConnectTimeout=10",
        "-o", %(ControlPath="/home/u/.ansible/cp/21f0e6a9ae"),
        "-o", "NumberOfPasswordPrompts=1", "-tt", "127.0.0.1", "exit",
      ])
    end
  end

  # Issue #1543: ssh_args decides how the client dials, so a warm
  # ControlMaster must not answer for a run whose args differ. krikri's
  # sockets outlive the process on purpose (a second run rides the first
  # one's master), and ansible hashes its own ssh options into the
  # ControlPath for exactly this reason: live, a host reached with no
  # ssh_args and then re-run under `ssh_args = -o ProxyCommand=false` is
  # UNREACHABLE for ansible-playbook but was `ok=1` here, the mux reusing
  # the earlier master instead of dialing the broken transport.
  it "keys the connection signature on the configured ssh args" do
    proxy_off = ""
    with_ansible_cfg("[ssh_connection]\nssh_args = -o ProxyCommand=false\n") do
      proxy_off = Krikri::SSHManager.connection_sig(nil, [] of String, nil)
      proxy_off.wont_equal("")
      # Same options twice: the same socket, no gratuitous reconnects.
      Krikri::SSHManager.connection_sig(nil, [] of String, nil).must_equal(proxy_off)

      # The env form of the same setting is part of the fingerprint too.
      ENV["ANSIBLE_SSH_ARGS"] = "-o ConnectTimeout=9"
      Krikri::SSHManager.connection_sig(nil, [] of String, nil).wont_equal(proxy_off)
    end

    with_ansible_cfg("[ssh_connection]\nssh_args = -o ConnectTimeout=7\n") do
      Krikri::SSHManager.connection_sig(nil, [] of String, nil).wont_equal(proxy_off)
    end
  end

  # DEFAULT_FORKS is the setting behind the fork count: the ini spelling
  # is what ansible reads by default and ANSIBLE_FORKS outranks it.
  it "reads [defaults] forks as DEFAULT_FORKS, below a non-empty ANSIBLE_FORKS" do
    with_ansible_cfg("[defaults]\nforks = 7\n") do
      Krikri::AnsibleConfig.forks_setting.must_equal(7)
      Krikri::AnsibleConfig.invalid_forks_setting.must_be_nil

      ENV["ANSIBLE_FORKS"] = "2"
      Krikri::AnsibleConfig.forks_setting.must_equal(2)

      # An EMPTY variable still outranks the file in ansible's config
      # manager; it lands on the built-in default instead of the ini's
      # value (verified vs 2.21.6: `forks = 7` plus ANSIBLE_FORKS=""
      # reports ansible_forks=5).
      ENV["ANSIBLE_FORKS"] = ""
      Krikri::AnsibleConfig.forks_setting.must_be_nil
    end
  end

  # An empty ini value is not the empty-env case: ansible only falls back
  # to the built-in default for an empty ENVIRONMENT variable, so a bare
  # `forks =` in the file is a refused value (verified vs 2.21.6).
  it "refuses an empty [defaults] forks value" do
    with_ansible_cfg("[defaults]\nforks =\n") do |dir|
      Krikri::AnsibleConfig.invalid_forks_setting.must_equal({"", File.join(dir, "ansible.cfg")})
    end
  end

  # ensure_type's `integer` branch parses with Python's decimal.Decimal
  # and keeps the value only when it equals its own integer part, so a
  # zero-mantissa float/exponent counts and underscores are allowed,
  # while int()'s own literal forms (0x10) are not part of that grammar.
  it "accepts and refuses the DEFAULT_FORKS values ansible's integer type does" do
    with_ansible_cfg("") do
      {"5" => 5, "5.0" => 5, " 3 " => 3, "1e2" => 100, "+3" => 3, "3_0" => 30}.each do |raw, expected|
        ENV["ANSIBLE_FORKS"] = raw
        Krikri::AnsibleConfig.forks_setting.must_equal(expected, raw)
        Krikri::AnsibleConfig.invalid_forks_setting.must_be_nil(raw)
      end
      {"kpg-many", "3.5", "0x10", ".5"}.each do |raw|
        ENV["ANSIBLE_FORKS"] = raw
        Krikri::AnsibleConfig.invalid_forks_setting.must_equal({raw, "env: ANSIBLE_FORKS"}, raw)
      end
    end
  end

  # DEFAULT_POLL_INTERVAL decides WHEN an async task without its own
  # `poll:` is checked again, so its 15-second default is what puts
  # krikri's ticks on ansible's: the old hardcoded 10 let a job that
  # finished in between be seen still running by krikri and already
  # finished by real, one extra ASYNC POLL line (issue #2196).
  it "reads ANSIBLE_POLL_INTERVAL and [defaults] poll_interval as DEFAULT_POLL_INTERVAL" do
    with_ansible_cfg("") do
      Krikri::AnsibleConfig.poll_interval.must_equal(15)

      ENV["ANSIBLE_POLL_INTERVAL"] = "4"
      Krikri::AnsibleConfig.poll_interval.must_equal(4)

      ENV["ANSIBLE_POLL_INTERVAL"] = "nope"
      Krikri::AnsibleConfig.poll_interval.must_equal(15)
    end

    with_ansible_cfg("[defaults]\npoll_interval = 7\n") do
      Krikri::AnsibleConfig.poll_interval.must_equal(7)

      ENV["ANSIBLE_POLL_INTERVAL"] = "2"
      Krikri::AnsibleConfig.poll_interval.must_equal(2)

      # An empty variable counts as unset and still outranks the file,
      # the DEFAULT_FORKS rule above.
      ENV["ANSIBLE_POLL_INTERVAL"] = ""
      Krikri::AnsibleConfig.poll_interval.must_equal(15)
    end
  end

  # DEPRECATION_WARNINGS is the setting ansible's own "Deprecation warnings
  # can be disabled" line names (issue #1660). Its `boolean` coercion is
  # non-strict, so anything outside the true set - an empty env var and a
  # typo alike - reads as False, and only an UNSET variable falls through
  # to the ini (live-verified vs 2.21.6).
  it "reads [defaults] deprecation_warnings below ANSIBLE_DEPRECATION_WARNINGS" do
    with_ansible_cfg("[defaults]\ndeprecation_warnings = False\n") do
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(false)

      ENV["ANSIBLE_DEPRECATION_WARNINGS"] = "True"
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(true)

      ENV["ANSIBLE_DEPRECATION_WARNINGS"] = ""
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(false)

      ENV["ANSIBLE_DEPRECATION_WARNINGS"] = "nope"
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(false)
    end

    with_ansible_cfg("[defaults]\ndeprecation_warnings = yes\n") do
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(true)
    end

    with_ansible_cfg("") do
      Krikri::AnsibleConfig.deprecation_warnings_enabled?.must_equal(true)
    end
  end

  # ALLOW_EMBEDDED_TEMPLATES (ansible-core 2.19's temporary opt-out,
  # issue #2948): the env form outranks [defaults] allow_embedded_templates,
  # both default to true, and - like the real config manager - an empty or
  # unparsable value reads as False rather than falling back (live-verified
  # vs 2.21.6: a play with `when: '"{{ x }}" == "a"'` skips under
  # `ANSIBLE_ALLOW_EMBEDDED_TEMPLATES=`).
  it "reads [defaults] allow_embedded_templates below ANSIBLE_ALLOW_EMBEDDED_TEMPLATES" do
    with_ansible_cfg("[defaults]\nallow_embedded_templates = False\n") do
      Krikri::AnsibleConfig.embedded_templates_enabled?.must_equal(false)

      ENV["ANSIBLE_ALLOW_EMBEDDED_TEMPLATES"] = "True"
      Krikri::AnsibleConfig.embedded_templates_enabled?.must_equal(true)

      ENV["ANSIBLE_ALLOW_EMBEDDED_TEMPLATES"] = ""
      Krikri::AnsibleConfig.embedded_templates_enabled?.must_equal(false)
    end

    with_ansible_cfg("[defaults]\nallow_embedded_templates = yes\n") do
      Krikri::AnsibleConfig.embedded_templates_enabled?.must_equal(true)
    end

    with_ansible_cfg("") do
      Krikri::AnsibleConfig.embedded_templates_enabled?.must_equal(true)
    end
  end

  # SHOW_CUSTOM_STATS (set_stats' CUSTOM STATS: block, issue #2604): the
  # env form outranks [defaults] show_custom_stats. Both default to OFF,
  # unlike the two settings above - this one is decoration a project
  # turns on - and the same present-but-empty/non-strict rules apply.
  it "reads [defaults] show_custom_stats below ANSIBLE_SHOW_CUSTOM_STATS" do
    with_ansible_cfg("[defaults]\nshow_custom_stats = True\n") do
      Krikri::AnsibleConfig.show_custom_stats.must_equal(true)

      ENV["ANSIBLE_SHOW_CUSTOM_STATS"] = "False"
      Krikri::AnsibleConfig.show_custom_stats.must_equal(false)

      ENV["ANSIBLE_SHOW_CUSTOM_STATS"] = ""
      Krikri::AnsibleConfig.show_custom_stats.must_equal(false)
    end

    with_ansible_cfg("[defaults]\nshow_custom_stats = nope\n") do
      Krikri::AnsibleConfig.show_custom_stats.must_equal(false)
    end

    with_ansible_cfg("") do
      Krikri::AnsibleConfig.show_custom_stats.must_equal(false)
    end
  end
end

# Real ansible-playbook resolves DEFAULT_FORKS while importing its
# constants module, so a value the `integer` coercion refuses kills the
# process before argument parsing: nothing on stdout, the ERROR line plus
# BOTH chained Python tracebacks on stderr, rc=5 - the playbook never
# starts. krikri used to ignore the variable and play the whole book
# (issue #1501).
describe "DEFAULT_FORKS validation" do
  private def with_forks_playbook(& : String ->)
    dir = PluginSpecHelper.tmp_path("default-forks-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), "[g]\nlocalhost ansible_connection=local\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: fork probe
            ansible.builtin.debug:
              msg: 'forks={{ ansible_forks }}'
      YAML
    yield dir
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "refuses a non-integer ANSIBLE_FORKS before running anything" do
    with_forks_playbook do |dir|
      out_io = IO::Memory.new
      err_io = IO::Memory.new
      status = Process.run(FORKS_BINARY, ["-i", "inv.ini", "pb.yml"],
        output: out_io, error: err_io, chdir: dir, env: {"ANSIBLE_FORKS" => "kpg-many"})
      status.exit_code.must_equal(5)
      out_io.to_s.must_equal("")

      message = "Config 'DEFAULT_FORKS' from 'env: ANSIBLE_FORKS' has an invalid value: " \
                "Invalid value provided for 'integer': 'kpg-many'"
      err = err_io.to_s
      err.lines[0].must_equal("ERROR: #{message}")
      err.scan("Traceback (most recent call last):").size.must_equal(2)
      err.must_include("ValueError: Invalid value provided for 'integer': 'kpg-many'")
      err.must_include("ansible.errors.AnsibleOptionsError: #{message}")
      err.ends_with?("\n\n").must_equal(true)
      err.includes?("PLAY RECAP").must_equal(false)
    end
  end

  # The counterfeited traceback used to be the kpg podman image's Python
  # 3.13 verbatim, but the generator's reference hosts also include Ubuntu
  # 24.04 microVMs, whose Python 3.12 names its own install path and still
  # underlines every call frame (issue #1620). The two transcripts are
  # real ansible-core 2.21.6 stderr, captured from ubuntu:24.04 (Python
  # 3.12.3) and debian:trixie-slim (Python 3.13.5).
  it "renders the refused ANSIBLE_FORKS crash for the controller's own Python" do
    with_forks_playbook do |dir|
      fixtures = File.expand_path("../fixtures/ansible_config", __DIR__)
      {"3.12" => "forks_crash_py312.stderr", "3.13" => "forks_crash_py313.stderr"}.each do |minor, fixture|
        bindir = File.join(dir, "python-#{minor}")
        Dir.mkdir_p(bindir)
        shim = File.join(bindir, "python3")
        File.write(shim, "#!/bin/sh\necho /usr/local/lib/python#{minor}/dist-packages\n")
        File.chmod(shim, 0o755)

        err_io = IO::Memory.new
        status = Process.run(FORKS_BINARY, ["-i", "inv.ini", "pb.yml"],
          output: IO::Memory.new, error: err_io, chdir: dir,
          env: {"ANSIBLE_FORKS" => "kpg-many", "PATH" => "#{bindir}:#{ENV["PATH"]?}"})
        status.exit_code.must_equal(5, minor)
        err_io.to_s.must_equal(File.read(File.join(fixtures, fixture)), minor)
      end
    end
  end

  # The accepted spelling still has to reach the run: DEFAULT_FORKS is
  # what ansible_forks reports when no -f/--forks is given.
  it "takes the fork count from a valid ANSIBLE_FORKS" do
    with_forks_playbook do |dir|
      out_io = IO::Memory.new
      status = Process.run(FORKS_BINARY, ["-i", "inv.ini", "pb.yml"],
        output: out_io, error: out_io, chdir: dir, env: {"ANSIBLE_FORKS" => "3"})
      status.exit_code.must_equal(0)
      out_io.to_s.must_include("forks=3")
    end
  end
end
