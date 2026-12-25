require "../minitest_helper"
require "file_utils"
require "../../src/krikri/python_environment_probe"

# A directory holding one fake `python3` (or nothing), used as the only PATH
# entry the probe can spawn from.
private def fake_python_path(name : String, body : String? = nil, mode : Int32 = 0o755) : String
  dir = PluginSpecHelper.tmp_path("probe-path-#{name}")
  FileUtils.rm_rf(dir)
  Dir.mkdir_p(dir)
  if body
    script = File.join(dir, "python3")
    File.write(script, "#!/bin/sh\n#{body}\n")
    File.chmod(script, mode)
  end
  dir
end

describe Krikri::PythonEnvironmentProbe do
  describe "parse" do
    it "returns the string values of a probe object" do
      values = Krikri::PythonEnvironmentProbe.parse(%({"python_version": "3.13.5", "python_executable": "/usr/bin/python3"}))

      values.must_equal({"python_version" => "3.13.5", "python_executable" => "/usr/bin/python3"})
    end

    it "raises ParseException for output that is not JSON" do
      assert_raises(JSON::ParseException) do
        Krikri::PythonEnvironmentProbe.parse("Traceback (most recent call last):")
      end
    end

    it "raises ParseException for empty output" do
      assert_raises(JSON::ParseException) do
        Krikri::PythonEnvironmentProbe.parse("")
      end
    end

    it "raises ShapeError for a JSON array" do
      assert_raises(Krikri::PythonEnvironmentProbe::ShapeError) do
        Krikri::PythonEnvironmentProbe.parse("[1, 2]")
      end
    end

    it "raises ShapeError for a JSON null" do
      assert_raises(Krikri::PythonEnvironmentProbe::ShapeError) do
        Krikri::PythonEnvironmentProbe.parse("null")
      end
    end

    it "raises ShapeError for a non-string value instead of stringifying it" do
      assert_raises_message(Krikri::PythonEnvironmentProbe::ShapeError, /python_version value is not a string/) do
        Krikri::PythonEnvironmentProbe.parse(%({"python_version": 3}))
      end
    end
  end

  describe "run" do
    # The probe spawns `python3` from PATH, and these examples replace PATH
    # for the whole suite process, so no other test may run meanwhile: one that
    # spawns a tool would not find it.
    describe "with a fake python3 on PATH" do
      exclusive!

      private def run_with_path(path : String) : {Hash(String, String), String?}
        previous = ENV["PATH"]?
        ENV["PATH"] = path
        Krikri::PythonEnvironmentProbe.run
      ensure
        previous ? (ENV["PATH"] = previous) : ENV.delete("PATH")
      end

      it "reports a missing python3 as a failed probe with no values" do
        values, failure = run_with_path(fake_python_path("missing"))

        values.must_be_empty
        failure.must_match(/python3/)
      end

      it "reports a python3 that is not executable as a failed probe" do
        values, failure = run_with_path(fake_python_path("not-exec", "echo {}", 0o644))

        values.must_be_empty
        failure.must_match(/python3/)
      end

      it "reports garbage printed by python3 as a failed probe" do
        values, failure = run_with_path(fake_python_path("garbage", "echo this is not json"))

        values.must_be_empty
        failure.wont_be_nil
      end

      it "reports JSON of the wrong shape from python3 as a failed probe" do
        values, failure = run_with_path(fake_python_path("wrong-shape", %(echo '["3.13"]')))

        values.must_be_empty
        failure.must_equal("the probe did not print a JSON object")
      end

      it "returns the values and no failure when python3 prints a probe object" do
        body = %(echo '{"python_version": "3.13.5", "python_executable": "/fake/python3"}')
        values, failure = run_with_path(fake_python_path("good", body))

        values.must_equal({"python_version" => "3.13.5", "python_executable" => "/fake/python3"})
        failure.must_be_nil
      end
    end
  end
end
