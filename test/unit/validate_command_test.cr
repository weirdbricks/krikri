require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "../../src/krikri/plugin_helpers/validate_command"
require "file_utils"

# PluginHelpers::ValidateCommand - the ONE runner behind every module's
# `validate:` parameter (copy, template, lineinfile, blockinfile, replace,
# assemble). AnsibleModule.run_command takes the command STRING, shlex-splits
# it and execve()s that argv directly - `shell = False` - so krikri must not
# put a /bin/sh in front of it. Issue #2482 (aalaesar.manage-bind's "Setup
# default zones" copy task) is the visible half: a validator that is not
# installed fails inside run_command ("Error executing command.", rc=the
# execve errno) instead of reaching the module's own "failed to validate"
# branch, which is what a shelled-out command (rc 127) produced.
describe "PluginHelpers::ValidateCommand" do
  it "reports a validator that never started as run_command's exec failure" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run(
      "/usr/sbin/named-checkzone db.root %s", "/tmp/staged/db.root")

    outcome[:ok].must_equal(false)
    failure = outcome[:exec_failure]
    if failure.nil?
      flunk("expected run_command's exec failure result")
    else
      # basic.py's `except OSError: fail_json(rc=ex.errno, stdout='',
      # stderr='', msg="Error executing command.", cmd=self._clean_args(args),
      # exception=ex)` - the shape real ansible dumps for the issue's task.
      failure.msg.must_equal("Error executing command.")
      failure.extra["rc"].as_i.must_equal(2)
      failure.extra["cmd"].as_s.must_equal("/usr/sbin/named-checkzone db.root /tmp/staged/db.root")
      failure.extra["stdout"].as_s.must_equal("")
      failure.extra["stderr"].as_s.must_equal("")
      failure.extra["exception"].as_s.must_equal(
        "[Errno 2] No such file or directory: b'/usr/sbin/named-checkzone'")
    end
  end

  it "censors and quotes the reported cmd the way _clean_args does" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run(
      "/no/such/tool 'a b' --password=sekrit %s >/dev/null", "/tmp/staged")

    failure = outcome[:exec_failure]
    if failure.nil?
      flunk("expected run_command's exec failure result")
    else
      # Live-verified against 2.21.6: run_command's OSError path reports
      # _clean_args(args), which censors password-like tokens and shlex-quotes
      # every word, so the issue's validator renders as shown in #3000.
      failure.extra["cmd"].as_s.must_equal(
        "/no/such/tool 'a b' '--password=********' /tmp/staged '>/dev/null'")
    end
  end

  it "takes shell metacharacters as ordinary argv words, as a shell-less exec does" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run("/bin/echo hello > /dev/null %s", "/tmp/staged")

    # A /bin/sh -c wrapper would have swallowed the redirect and printed
    # "hello"; real ansible hands echo the literal words (live-verified
    # against 2.21.6: `validate: "cat %s > /dev/null"` makes cat open a file
    # named ">" and fails the task).
    outcome[:ok].must_equal(true)
    outcome[:stdout].must_equal("hello > /dev/null /tmp/staged\n")
  end

  it "keeps a quoted staged path one word and splices it in raw" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run("/bin/echo \"%s\"", "/tmp/a b/sudoers.tmp")

    # The role's own `validate: 'visudo -cf "%s"'` (issue #2215) must reach
    # the validator without the quotes and without the path being split.
    outcome[:ok].must_equal(true)
    outcome[:stdout].must_equal("/tmp/a b/sudoers.tmp\n")
  end

  it "collapses %% like Python's % formatting around the %s substitution" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run("/bin/echo 100%% %s", "/tmp/staged")

    outcome[:stdout].must_equal("100% /tmp/staged\n")
  end

  it "expands $VAR and a leading ~ per word, with an unset name left verbatim" do
    outcome = Krikri::PluginHelpers::ValidateCommand.run(
      "/bin/echo $KRIKRI_VALIDATE_SET/${KRIKRI_VALIDATE_UNSET}x ~/staged %s",
      "/tmp/staged",
      {"KRIKRI_VALIDATE_SET" => "expanded"})

    outcome[:stdout].must_equal("expanded/${KRIKRI_VALIDATE_UNSET}x #{ENV["HOME"]?}/staged /tmp/staged\n")
  end

  it "words a validator that ran and failed as the copy modules do, checksum included" do
    script = File.tempname("validate-command-fail", ".sh")
    File.write(script, "#!/bin/sh\necho out line\necho err line >&2\nexit 3\n")
    File.chmod(script, 0o755)

    outcome = Krikri::PluginHelpers::ValidateCommand.run("#{script} %s", "/tmp/staged")
    failure = Krikri::PluginHelpers::ValidateCommand.copy_failure(outcome, "abc123")

    outcome[:exec_failure].must_be_nil
    failure.msg.must_equal("failed to validate")
    failure.extra["exit_status"].as_i.must_equal(3)
    failure.extra["checksum"].as_s.must_equal("abc123")
    # copy.py hands fail_json the two streams raw and unstripped.
    failure.extra["stdout"].as_s.must_equal("out line\n")
    failure.extra["stdout_lines"].as_a.map(&.as_s).must_equal(["out line"])
    failure.extra["stderr"].as_s.must_equal("err line\n")
    failure.extra["stderr_lines"].as_a.map(&.as_s).must_equal(["err line"])
  ensure
    File.delete(script) if script && File.exists?(script)
  end

  it "words a validator that ran and failed as the edited-file modules do, on stderr alone" do
    script = File.tempname("validate-command-edit-fail", ".sh")
    File.write(script, "#!/bin/sh\necho out line\necho err line >&2\nexit 1\n")
    File.chmod(script, 0o755)

    outcome = Krikri::PluginHelpers::ValidateCommand.run("#{script} %s", "/tmp/staged")
    failure = Krikri::PluginHelpers::ValidateCommand.edit_failure(outcome)

    # lineinfile.py/blockinfile.py/replace.py/assemble.py:
    # fail_json(msg='failed to validate: rc:%s error:%s' % (rc, err)) - stderr
    # only, unstripped (live-verified against 2.21.6, whose dumped msg keeps
    # the validator's trailing newline).
    failure.msg.must_equal("failed to validate: rc:1 error:err line\n")
    failure.extra.has_key?("stdout").must_equal(false)
  ensure
    File.delete(script) if script && File.exists?(script)
  end

  it "formats %r and rejects Python format errors with the module-crash text" do
    repr = Krikri::PluginHelpers::ValidateCommand.run("/bin/echo %r", "/tmp/staged")
    repr[:ok].must_equal(true)
    repr[:stdout].must_equal("/tmp/staged\n")

    spaced = Krikri::PluginHelpers::ValidateCommand.run("/usr/bin/printf '%%s|' %r", "/tmp/a b")
    spaced[:ok].must_equal(true)
    spaced[:stdout].must_equal("/tmp/a b|")

    {"true %s %s" => "not enough arguments for format string",
     "true %%s"   => "not all arguments converted during string formatting",
     "true %s %"  => "incomplete format",
     "true %d"    => "%d format: a real number is required, not str",
     "true %(x)s" => "format requires a mapping",
     "true %c"    => "%c requires int or char",
     "true %z"    => "unsupported format character 'z' (0x7a) at index 6",
     "true %s %d" => "not enough arguments for format string",
     "true %*s"   => "* wants int"}.each do |template, expected|
      outcome = Krikri::PluginHelpers::ValidateCommand.run(template, "/tmp/staged")
      outcome[:ok].must_equal(false)
      failure = outcome[:exec_failure]
      if failure.nil?
        flunk("expected a module-crash failure for #{template.inspect}")
      else
        failure.msg.must_equal("Task failed: Module failed: #{expected}")
      end
    end
  end
end
