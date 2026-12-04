require "../minitest_helper"
require "../../src/krikri/plugin_manager"

# Real ansible wraps every module exec in `ssh -tt` (ssh's use_tty
# default) unless the module payload rides exec_command's in_data (i.e.
# pipelining is on), so the remote module process inherits the
# CONTROLLER's TERM through that pty. krikri's plugin dispatch has no
# pty, so the value has to ride along as an assignment prefix - without
# it a script that gates its color output on TERM (docksal's `fin`,
# issue #1564) renders plain text where ansible's output carries ESC
# codes.
describe "Krikri::PluginManager (remote_term_forwarding_test.cr)" do
  serial! # mutates process-global ENV

  # Runs the block with TERM/*pipelining_env* pinned, restoring whatever
  # the suite had afterwards - the option's two layers are process-wide.
  private def with_term_env(term : String?, pipelining : String? = nil, &)
    saved_term = ENV["TERM"]?
    saved_pipelining = ENV["ANSIBLE_PIPELINING"]?
    begin
      if term
        ENV["TERM"] = term
      else
        ENV.delete("TERM")
      end
      if pipelining
        ENV["ANSIBLE_PIPELINING"] = pipelining
      else
        ENV.delete("ANSIBLE_PIPELINING")
      end
      yield
    ensure
      if saved_term
        ENV["TERM"] = saved_term
      else
        ENV.delete("TERM")
      end
      if saved_pipelining
        ENV["ANSIBLE_PIPELINING"] = saved_pipelining
      else
        ENV.delete("ANSIBLE_PIPELINING")
      end
    end
  end

  # A stand-in ssh client that answers every query with *config*: the
  # pty-TERM lookup only reads what `ssh -G` prints, so this pins both
  # shapes without a host, a config file or a network.
  private def fake_ssh(config : String) : String
    path = PluginSpecHelper.tmp_path("fake-ssh-#{config.hash.abs}")
    File.write(path, "#!/bin/sh\ncat <<'CFG'\n#{config}CFG\n")
    File.chmod(path, 0o755)
    path
  end

  # A connection settings object whose ssh client is *executable* - the
  # `ansible_ssh_executable` option ansible's own ssh plugin honours.
  private def connection_with_ssh(executable : String) : Krikri::ConnectionSettings
    vars = {"ansible_ssh_executable" => JSON::Any.new(executable)}
    host = Krikri::Host.new("h", "root", 2222)
    host.vars = vars
    Krikri::ConnectionSettings.resolve(host, vars)
  end

  describe ".remote_term_forwarding" do
    it "forwards the controller's TERM when pipelining is off" do
      with_term_env("xterm-256color") do
        Krikri::PluginManager.remote_term_forwarding
          .must_equal("xterm-256color")
      end
    end

    it "forwards nothing under the ansible_pipelining vars" do
      # Pipelining makes the module exec carry stdin, so ansible drops
      # -tt and allocates no tty: the target's own TERM stands, which is
      # what krikri already produced (live-verified against
      # ansible-core 2.21.6: TERM=[dumb] with pipelining, the
      # controller's value without).
      with_term_env("xterm-256color") do
        Krikri::PluginManager.remote_term_forwarding({"ansible_pipelining" => JSON::Any.new(true)}).must_be_nil
        Krikri::PluginManager.remote_term_forwarding({"ansible_ssh_pipelining" => JSON::Any.new("yes")}).must_be_nil
      end
    end

    it "forwards nothing under the ANSIBLE_PIPELINING env layer" do
      with_term_env("xterm-256color", pipelining: "True") do
        Krikri::PluginManager.remote_term_forwarding.must_be_nil
      end
    end

    it "forwards nothing when the controller has no TERM" do
      with_term_env(nil) do
        Krikri::PluginManager.remote_term_forwarding.must_be_nil
      end
      with_term_env("") do
        Krikri::PluginManager.remote_term_forwarding.must_be_nil
      end
    end

    # ssh(1) fills the pty request's TERM from an effective
    # `SetEnv TERM=` when the ssh_config chain sets one - outranking its
    # own TERM env - so a controller with `Host * / SetEnv
    # TERM=xterm-256color` presents that to every session it opens.
    # buluma.debug's whole-scope dump printed real's xterm-256color
    # against this engine's own controller TERM (issue #2302).
    it "prefers the ssh config's SetEnv TERM over the controller's own" do
      with_term_env("xterm-ghostty") do
        conn = connection_with_ssh(fake_ssh("host x\nsetenv TERM=xterm-256color\n"))
        Krikri::PluginManager.remote_term_forwarding(nil, conn).must_equal("xterm-256color")
      end
    end

    it "falls back to the controller's TERM when the config sets none" do
      with_term_env("xterm-ghostty") do
        conn = connection_with_ssh(fake_ssh("host x\nport 22\n"))
        Krikri::PluginManager.remote_term_forwarding(nil, conn).must_equal("xterm-ghostty")
      end
    end
  end

  # The `ssh -G` query itself, pinned against a fake client so no config
  # file or host is involved: `-G` resolves the whole chain (system,
  # per-user, -o) and prints it instead of connecting.
  describe ".pty_request_term" do
    it "reads the SetEnv TERM out of the resolved config" do
      Krikri::SSHManager.pty_request_term(nil, nil, "root", "h", [] of String,
        fake_ssh("host h\nsetenv TERM=xterm-probe-abc\n"))
        .must_equal("xterm-probe-abc")
    end

    it "answers nil when the config sets no SetEnv TERM" do
      Krikri::SSHManager.pty_request_term(nil, nil, "root", "h", [] of String, fake_ssh("host h\n")).must_be_nil
    end

    it "answers nil for an empty SetEnv TERM" do
      Krikri::SSHManager.pty_request_term(nil, nil, "root", "h", [] of String, fake_ssh("setenv TERM=\n")).must_be_nil
    end

    it "answers nil when the ssh client cannot answer at all" do
      Krikri::SSHManager.pty_request_term(nil, nil, "root", "h", [] of String,
        PluginSpecHelper.tmp_path("no-such-ssh")).must_be_nil
    end

    it "asks with the connection's own identity, port and options" do
      # A different -F or -o answer would be a different session's TERM,
      # so the query has to carry everything the connection carries.
      Krikri::SSHManager.pty_request_term_argv("/k", 2222, "root", "h", ["-F", "/dev/null"], "sshw")
        .must_equal(["sshw", "-i", "/k", "-p", "2222", "-F", "/dev/null", "-G", "root@h"])
      Krikri::SSHManager.pty_request_term_argv(nil, nil, "root", "h")
        .must_equal(["ssh", "-G", "root@h"])
    end
  end

  describe ".remote_plugin_target with a forwarded TERM" do
    it "prefixes the bare plugin path when no escalation is needed" do
      # become: true to the user we already are - the shape the docksal
      # round ran, where the target's sshd exported TERM=dumb and fin
      # printed its notice as plain text.
      Krikri::PluginManager.remote_plugin_target("copy", true, "root", "root", nil, nil, "xterm-256color")
        .must_equal("TERM=xterm-256color #{Krikri::PluginManager.remote_plugin_dir(nil)}/copy")
    end

    it "prefixes the sudo invocation, not the plugin path" do
      # sudo is what installs the value into the become user's
      # environment (the become daemon's own `TERM=... sudo` spawn has
      # relied on that since issue #606).
      Krikri::PluginManager.remote_plugin_target("copy", true, "appuser", "root", nil, nil, "xterm-256color")
        .must_equal("TERM=xterm-256color sudo -H -n -u appuser -- #{Krikri::PluginManager.remote_plugin_dir(nil)}/copy")
    end

    it "prefixes both sudo branches of the become-password wrapper" do
      # The wrapper is `if <probe>; then <sudo>; else ... | <sudo>; fi`,
      # so an assignment in front of the `if` would be a shell syntax
      # error - each launching sudo takes its own.
      target = Krikri::PluginManager.remote_plugin_target("copy", true, "appuser", "root", "pw123", nil, "xterm-256color")
      dir = Krikri::PluginManager.remote_plugin_dir(nil)
      target.includes?("then TERM=xterm-256color sudo -H -n -u appuser -- #{dir}/copy; ").must_equal(true)
      target.includes?("| TERM=xterm-256color sudo -H -S -p '' -u appuser -- #{dir}/copy; fi").must_equal(true)
      # The NOOPASSWD probe itself sets nothing up: it only decides
      # which branch feeds stdin.
      target.starts_with?("if sudo -n -u appuser -- true 2>/dev/null; ").must_equal(true)
    end

    it "quotes a TERM holding shell metacharacters" do
      Krikri::PluginManager.remote_plugin_target("copy", false, nil, "root", nil, nil, "x; rm -rf /")
        .must_equal("TERM='x; rm -rf /' #{Krikri::PluginManager.remote_plugin_dir(nil)}/copy")
    end

    it "leaves every launch shape untouched without a TERM to forward" do
      dir = Krikri::PluginManager.remote_plugin_dir(nil)
      Krikri::PluginManager.remote_plugin_target("copy", true, "root", "root")
        .must_equal("#{dir}/copy")
      Krikri::PluginManager.remote_plugin_target("copy", true, "appuser", "root")
        .must_equal("sudo -H -n -u appuser -- #{dir}/copy")
      Krikri::PluginManager.remote_plugin_target("copy", true, "appuser", "root", "pw123")
        .starts_with?("if sudo -n -u appuser -- true 2>/dev/null; then sudo -H -n").must_equal(true)
    end
  end
end
