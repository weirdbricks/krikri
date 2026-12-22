require "../minitest_helper"
require "file_utils"

# Issue #3193: community.general.make's run_command uses Popen(argv, cwd=...)
# with no shell, so bash's startup file is sourced only by make's own recipe
# shells. A wrapper bash around gmake sourced it one extra time and exported
# its variables into gmake and every recipe child.
describe "make plugin without a wrapper shell" do
  it "runs gmake directly without sourcing bash's startup file" do
    dir = PluginSpecHelper.tmp_path("make-no-wrapper-bash-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    bashrc = File.join(dir, "bashrc")
    File.write(bashrc, "echo FROM_BASHRC >&2\nexport MAKE_WRAPPER_LEAK=1\n")
    File.write(File.join(dir, "Makefile"),
      "SHELL := /bin/bash\n" \
      "$(info make_env_leak=${MAKE_WRAPPER_LEAK})\n" \
      "all:\n" \
      "\t@echo hi\n" \
      "\t@false\n")

    result = PluginSpecHelper.run("make", {
      "chdir"  => dir,
      "target" => "all",
    }, env: {"BASH_ENV" => bashrc})

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(2)
    result["stdout"].as_s.must_equal("make_env_leak=\nhi\n")
    result["stderr_lines"].as_a.map(&.as_s).must_equal([
      "FROM_BASHRC",
      "FROM_BASHRC",
      "gmake: *** [Makefile:5: all] Error 1",
    ])
  end
end
