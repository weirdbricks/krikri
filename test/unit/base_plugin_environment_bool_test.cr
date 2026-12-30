require "../minitest_helper"
require "../../src/krikri/base_plugin"

# Exercises the two shared BasePlugin seams directly: the BOOLEANS_TRUE/FALSE
# helpers now backed by PluginHelpers::BoolConversion, and the task
# environment parsing/validation/overlay shared by plugins and setup/
# gather_facts.
private class EnvBoolProbePlugin < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  def truthy?(value : String?, default : Bool = false) : Bool
    true?(value, default)
  end

  def falsy?(value : String?) : Bool
    false?(value)
  end

  def overlay : Nil
    apply_task_environment_overlay
  end

  def restore : Nil
    restore_task_environment_overlay
  end

  def task_env : Hash(String, String)?
    task_environment
  end
end

private def env_bool_probe(params_json : String = "{}") : EnvBoolProbePlugin
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": #{params_json}, "vars": {}}))
  EnvBoolProbePlugin.new(config)
end

describe "BasePlugin bool helpers" do
  it "accepts every BOOLEANS_TRUE spelling case-insensitively" do
    probe = env_bool_probe
    Krikri::PluginHelpers::BoolConversion::TRUE_STRINGS.each do |spelling|
      probe.truthy?(spelling).must_equal(true)
      probe.truthy?(spelling.upcase).must_equal(true)
    end
    probe.truthy?("bogus").must_equal(false)
    probe.truthy?("no").must_equal(false)
    probe.truthy?(nil).must_equal(false)
    probe.truthy?(nil, default: true).must_equal(true)
  end

  it "strips surrounding whitespace like Ansible boolean()" do
    probe = env_bool_probe
    probe.truthy?(" yes ").must_equal(true)
    probe.truthy?("\tTRUE\n").must_equal(true)
    probe.falsy?(" no ").must_equal(true)
    probe.falsy?("\tFALSE\n").must_equal(true)
  end

  it "accepts every BOOLEANS_FALSE spelling case-insensitively in false?" do
    probe = env_bool_probe
    Krikri::PluginHelpers::BoolConversion::FALSE_STRINGS.each do |spelling|
      probe.falsy?(spelling).must_equal(true)
      probe.falsy?(spelling.upcase).must_equal(true)
    end
    probe.falsy?("bogus").must_equal(false)
    probe.falsy?("yes").must_equal(false)
    probe.falsy?(nil).must_equal(false)
  end
end

describe "BasePlugin environment parsing and overlay" do
  serial!

  it "applies a valid overlay and restores the prior environment" do
    key = "KRIKRI_SPEC_OVERLAY_PROBE"
    original = ENV[key]?
    begin
      ENV.delete(key)
      probe = env_bool_probe(%({"_environment": "{\\"#{key}\\": \\"task-value\\"}"}))
      probe.overlay
      ENV[key]?.must_equal("task-value")
      probe.restore
      ENV[key]?.must_be_nil

      ENV[key] = "before"
      probe2 = env_bool_probe(%({"_environment": "{\\"#{key}\\": \\"task-value\\"}"}))
      probe2.overlay
      ENV[key]?.must_equal("task-value")
      probe2.restore
      ENV[key]?.must_equal("before")
    ensure
      if original
        ENV[key] = original
      else
        ENV.delete(key)
      end
    end
  end

  it "validates every key before applying any of them" do
    key = "KRIKRI_SPEC_OVERLAY_PROBE"
    original = ENV[key]?
    begin
      ENV.delete(key)
      probe = env_bool_probe(%({"_environment": "{\\"#{key}\\": \\"should-not-apply\\", \\"BAD KEY\\": \\"x\\"}"}))
      error = assert_raises(ArgumentError) { probe.overlay }
      error.message.to_s.must_include("Invalid environment variable name")
      ENV[key]?.must_be_nil
    ensure
      if original
        ENV[key] = original
      else
        ENV.delete(key)
      end
    end
  end

  it "parses and validates task_environment from the same wire param" do
    env_bool_probe.task_env.must_be_nil
    env_bool_probe(%({"_environment": "{}"})).task_env.must_be_nil

    key = "KRIKRI_SPEC_ENV_PROBE"
    probe = env_bool_probe(%({"_environment": "{\\"#{key}\\": \\"task\\"}"}))
    probe.task_env.try(&.[key]?).must_equal("task")

    bad = env_bool_probe(%({"_environment": "{\\"BAD KEY\\": \\"x\\"}"}))
    error = assert_raises(ArgumentError) { bad.task_env }
    error.message.to_s.must_include("Invalid environment variable name")
  end
end
