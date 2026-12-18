require "../minitest_helper"

# The empty-command-source decision table of ansible-core 2.21.6's
# command.py (shared verbatim by shell.py with _uses_shell=True):
#
#   args = module.params['_raw_params'] or module.params['cmd']
#   if not shell and args: args = shlex.split(args)
#   args = args or argv
#   r['cmd'] = args
#
# Every falsy step is observable output. A mapping-form `cmd: ''` (or an
# explicit null, which the wire demotes to the same "") falls through to
# the argv list; a whitespace-only string shlex-splits to the EMPTY list,
# which is falsy again - so with no argv: both resolve to None and
# run_command raises TypeError("Argument 'args' to run_command must be
# list or string") (fail_json rc 257, cmd kept null on the wire, no
# stdout/stderr keys), while `argv: []` resolves to the empty LIST and
# Popen([])'s IndexError takes run_command's generic exception branch
# ("list index out of range", cmd ""). shell has no shlex split, so its
# whitespace-only source stays truthy and runs. Expected strings below are
# copied from ansible-core 2.21.6 runs of the same tasks on this machine
# (`env -u ANSIBLE_GATHERING -u ANSIBLE_CACHE_PLUGIN -u
# ANSIBLE_CACHE_PLUGIN_CONNECTION ansible-playbook -i localhost, ...`).
describe "command/shell empty-source run_command shapes" do
  describe "command with an empty cmd source" do
    it "resolves to run_command's TypeError shape (cmd null, rc 257)" do
      result = PluginSpecHelper.run("command", {"cmd" => ""})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Argument 'args' to run_command must be list or string")
      result["cmd"].raw.must_be_nil
      result["rc"].as_i.must_equal(257)
      # no stdout/stderr keys at all - run_command's own fail_json, not
      # the module's result dict
      result.as_h.has_key?("stdout").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      # the exception placeholder rides for the failed_when suppression flow
      result["exception"].as_s.must_equal("(traceback unavailable)")
    end
  end

  describe "command with a whitespace-only cmd" do
    it "shlex-splits to the falsy empty list and resolves to the same TypeError shape" do
      result = PluginSpecHelper.run("command", {"cmd" => "   "})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Argument 'args' to run_command must be list or string")
      result["cmd"].raw.must_be_nil
      result["rc"].as_i.must_equal(257)
    end
  end

  describe "command with an empty argv list" do
    it "keeps the empty LIST and reports Popen's IndexError through the generic branch" do
      result = PluginSpecHelper.run("command", {"argv" => "[]"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Error executing command.")
      result["cmd"].as_s.must_equal("")
      result["rc"].as_i.must_equal(257)
      result["exception"].as_s.must_equal("list index out of range")
    end
  end

  describe "command with an empty argv element" do
    it "reports the empty executable as execvp's EACCES (ansible: [Errno 13] Permission denied)" do
      result = PluginSpecHelper.run("command", {"argv" => [""].to_json})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Error executing command.")
      # _clean_args shlex-quotes the empty element
      result["cmd"].as_s.must_equal("''")
      result["rc"].as_i.must_equal(13)
      result["exception"].as_s.must_equal("[Errno 13] Permission denied: b''")
    end
  end

  describe "shell with an empty cmd source" do
    it "resolves to run_command's TypeError shape (cmd null, rc 257)" do
      result = PluginSpecHelper.run("shell", {"cmd" => ""})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Argument 'args' to run_command must be list or string")
      result["cmd"].raw.must_be_nil
      result["rc"].as_i.must_equal(257)
      result.as_h.has_key?("stdout").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  describe "shell with a whitespace-only cmd" do
    it "keeps the truthy string (no shlex split) and runs sh -c '   ' successfully" do
      result = PluginSpecHelper.run("shell", {"cmd" => "   "})

      result["failed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(0)
      result["cmd"].as_s.must_equal("   ")
    end
  end

  describe "shell with an argv list" do
    it "reports the argv LIST as the result cmd (ansible's r['cmd'] = args), not the quoted join" do
      result = PluginSpecHelper.run("shell", {"argv" => ["/bin/false"].to_json})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("The command exited with a non-zero return code.")
      result["cmd"].as_a.map(&.as_s).must_equal(["/bin/false"])
    end

    it "keeps the argv LIST as the result cmd on the chdir failure shape too" do
      result = PluginSpecHelper.run("shell", {
        "argv"  => ["/bin/echo", "hi"].to_json,
        "chdir" => "/nonexistent-krikri-shell-argv-chdir-zzz",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to change directory before execution.")
      result["cmd"].as_a.map(&.as_s).must_equal(["/bin/echo", "hi"])
    end
  end

  describe "command with an argv list" do
    it "reports the argv LIST as the result cmd on the non-zero-rc failure" do
      result = PluginSpecHelper.run("command", {"argv" => ["/bin/false"].to_json})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("The command exited with a non-zero return code.")
      result["cmd"].as_a.map(&.as_s).must_equal(["/bin/false"])
    end
  end
end
