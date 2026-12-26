require "../minitest_helper"
require "../../src/krikri/base_plugin"

# Probe plugin for the daemon-isolation case below: echoes the PATH
# its own process sees, the same direct ENV read a native plugin's
# get_bin_path-style lookup makes (issue #2677).
private class EnvProbePlugin < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false, msg: ENV["PATH"]? || "")
  end
end

# Regression: `with_environment` (src/krikri/base_plugin.cr) interpolated the
# task `environment:` KEY unquoted into the `export #{key}='#{value}'` prefix
# that `#remote_exec` prepends to every plugin command string. That string is
# executed by a real shell (LocalExecutor falls through to /bin/bash -c; the
# SSH side runs `ssh host <string>`), so a task-controlled key like
# `X; touch /tmp/pwned; #` was arbitrary command execution on the managed
# host. The VALUE side was always Shell.single_quote'd - only the key was
# raw. Ansible hands the environment dict to subprocess's `env:` and can
# never execute through a key, so keys that are valid POSIX identifiers
# behave identically and anything else is now rejected with a clear plugin
# error instead of reaching the shell.
#
# Driven through the real getent plugin binary via PluginSpecHelper - getent
# is one of the plugins that shells out via #remote_exec, which is the path
# with_environment guards.
# The classic suite kept the marker path in a describe-body local (its
# its are closures over it); minitest's describe bodies are class
# bodies, so it becomes a method. The marker is deleted-then-probed, so
# it stays at this fixed /tmp path on purpose: the injected environment
# KEY is what must not execute, and its text is baked into the spec.
private def marker : String
  "/tmp/krikri-env-key-injection-marker"
end

describe "environment: key validation (command injection regression)" do
  exclusive! # the overlay test changes this process's PATH, which other tests' children inherit

  it "rejects a key with shell metacharacters without executing it" do
    File.delete(marker) if File.exists?(marker)

    result = PluginSpecHelper.run("getent", {
      "database"     => "passwd",
      "key"          => "root",
      "_environment" => %({"X; touch #{marker}; #": "x"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Invalid environment variable name")
    File.exists?(marker).must_equal(false)
  end

  it "rejects an apostrophe-escape payload key without executing it" do
    File.delete(marker) if File.exists?(marker)

    result = PluginSpecHelper.run("getent", {
      "database"     => "passwd",
      "key"          => "root",
      "_environment" => %({"K'; touch #{marker}; K'": "x"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Invalid environment variable name")
    File.exists?(marker).must_equal(false)
  end

  it "still honors a valid identifier key (normal environment: usage)" do
    result = PluginSpecHelper.run("getent", {
      "database"     => "passwd",
      "key"          => "root",
      "_environment" => %({"KRIKRI_SPEC_VALID_KEY": "task-env-value", "PATH": "/usr/bin:/bin"}),
    })

    result["failed"]?.try(&.as_bool).wont_equal(true)
    result["ansible_facts"]["getent_passwd"].as_h.has_key?("root").must_equal(true)
  end

  it "setup: rejects an invalid key through the shared overlay wrapper" do
    result = PluginSpecHelper.run("setup", {
      "_environment" => %({"X; touch #{marker}; #": "x"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Invalid environment variable name")
    File.exists?(marker).must_equal(false)
  end

  it "gather_facts: rejects an invalid key through the shared overlay wrapper" do
    result = PluginSpecHelper.run("gather_facts", {
      "_environment" => %({"X; touch #{marker}; #": "x"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Invalid environment variable name")
    File.exists?(marker).must_equal(false)
  end

  # Issue #2677: the task `environment:` overlay now applies to the
  # native plugin process itself (BasePlugin#run_and_capture), not only to
  # children spawned through #remote_exec. The `make` plugin resolves
  # its binary through the plugin process's own ENV["PATH"] (a direct
  # read, the same shape a real module's get_bin_path makes of
  # os.environ), so a task PATH naming no `make` must fail exactly as
  # real Ansible's does (live-verified vs ansible-core 2.21.6: "Failed
  # to find required executable \"make\" in paths:
  # /nonexistent-k2677-bin:/sbin:/usr/sbin:/usr/local/sbin").
  it "a native plugin's own PATH lookup sees the task environment (issue #2677)" do
    result = PluginSpecHelper.run("make", {
      "chdir"        => "/tmp",
      "_environment" => %({"PATH": "/nonexistent-k2677-bin"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Failed to find required executable "make" in paths: /nonexistent-k2677-bin:/sbin:/usr/sbin:/usr/local/sbin))
  end

  # The daemon-isolation half of the same fix: PluginDaemon.serve
  # constructs one plugin object per request in one long-lived
  # process, so a task's overlay must be undone when its run ends
  # (BasePlugin#restore_task_environment_overlay, driven by
  # run_and_capture's ensure) - otherwise the next task the daemon
  # serves inherits the previous task's PATH. Pinned here at the
  # BasePlugin seam the daemon actually drives, with a probe plugin
  # that reads the process env the same way make.cr's which_bin does:
  # run with an overlay, and the process PATH is restored;
  # a second request with no environment starts un-overlaid.
  it "the overlay is restored after a run (daemon isolation)" do
    saved_path = ENV["PATH"]?
    config = JSON.parse({
      "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
      "params" => {"_environment" => %({"PATH": "/nonexistent-k2677-bin"})},
      "vars"   => {} of String => String,
    }.to_json)

    plugin = EnvProbePlugin.new(config)
    output = plugin.run_and_capture
    JSON.parse(output)["msg"].as_s.must_equal("/nonexistent-k2677-bin")
    ENV["PATH"]?.must_equal(saved_path)

    config2 = JSON.parse({
      "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
      "params" => {} of String => String,
      "vars"   => {} of String => String,
    }.to_json)
    plugin2 = EnvProbePlugin.new(config2)
    JSON.parse(plugin2.run_and_capture)["msg"].as_s.must_equal(saved_path || "")
    ENV["PATH"]?.must_equal(saved_path)
  ensure
    if saved_path
      ENV["PATH"] = saved_path
    else
      ENV.delete("PATH")
    end
  end
end
