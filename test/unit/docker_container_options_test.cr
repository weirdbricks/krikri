require "../minitest_helper"
require "../../src/krikri/plugin_helpers/docker_container_options"

describe Krikri::PluginHelpers::DockerContainerOptions do
  alias Opts = Krikri::PluginHelpers::DockerContainerOptions

  describe ".compare_generic" do
    it "treats a nil expected allow_more_present set as equal" do
      Opts.compare_generic(JSON::Any.new(nil), JSON::Any.new([] of JSON::Any), "allow_more_present", "set").must_equal(true)
    end

    it "treats a nil actual set expected value as unequal" do
      Opts.compare_generic(JSON::Any.new([JSON::Any.new("a")]), JSON::Any.new(nil), "allow_more_present", "set").must_equal(false)
    end

    it "compares numbers across int and float spellings" do
      Opts.compare_generic(JSON::Any.new(1_i64), JSON::Any.new(1.0), "strict", "value_int").must_equal(true)
    end
  end

  describe ".preprocess_ports" do
    it "expands a published port range and the exposed list" do
      result = Opts.preprocess_ports(["8080-8081:80-81"], [] of String)
      result.exposed.map { |entry| Opts.normalize_port_key(entry) }.must_equal(["80/tcp", "81/tcp"])
      result.bindings.keys.sort!.must_equal(["80", "81"])
    end

    it "rejects the all published port spelling with real's wording" do
      assert_raises_message(Opts::Fail, /no longer allowed/) do
        Opts.preprocess_ports(["all"], [] of String)
      end
    end

    it "rejects a hostname bind address with real's wording" do
      assert_raises_message(Opts::Fail, /not hostnames/) do
        Opts.preprocess_ports(["myhost:8080:80"], [] of String)
      end
    end
  end

  describe ".valid_volume_permissions?" do
    it "accepts docker's permission tokens and rejects others" do
      Opts.valid_volume_permissions?("ro").must_equal(true)
      Opts.valid_volume_permissions?("ro,z").must_equal(true)
      Opts.valid_volume_permissions?("bogusmode").must_equal(false)
    end
  end

  describe ".preprocess_mounts" do
    it "rejects a duplicate mount target across volumes" do
      assert_raises_message(Opts::Fail, /appears/) do
        Opts.preprocess_mounts([] of JSON::Any, ["/tmp:/data:ro", "/other:/data:ro"], "", "/")
      end
    end

    it "rejects an invalid volumes mode with real's wording" do
      assert_raises_message(Opts::Fail, /Found invalid volumes mode: bogusmode/) do
        Opts.preprocess_mounts([] of JSON::Any, ["/tmp:/data:bogusmode"], "", "/")
      end
    end
  end

  describe ".healthcheck_create_dict" do
    it "maps an empty healthcheck to the NONE test real sends" do
      result = Opts.healthcheck_create_dict("{}")
      result.not_nil!["Test"].as_a.map(&.as_s).must_equal(["NONE"]) # ameba:disable Lint/NotNil
    end
  end
end
