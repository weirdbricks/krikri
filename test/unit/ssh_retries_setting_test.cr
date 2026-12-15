require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ansible_config"
require "../../src/krikri/connection_settings"

# Issue #2880: ansible_ssh_retries / ANSIBLE_SSH_RETRIES must reach the ssh
# transport. ansible-core's ssh.py resolves its reconnection_retries option
# through the usual vars > env > ini ladder - the `ansible_ssh_retries`
# variable, then ANSIBLE_SSH_RETRIES, then `retries` under [connection] and
# [ssh_connection] (its config manager keeps the LAST listed ini entry
# found, so [ssh_connection] wins) - and the option's own default is 0, one
# dial. The retry behaviour itself is exercised against a stub ssh in
# test/integration/ssh_retries_test.cr; this pins the resolution.
private RETRY_ENV_KEYS = %w[ANSIBLE_SSH_RETRIES ANSIBLE_CONFIG]

private def with_clean_retry_state(&)
  saved = {} of String => String
  RETRY_ENV_KEYS.each do |key|
    saved[key] = ENV[key] if ENV.has_key?(key)
    ENV.delete(key)
  end
  previous_base_dir = Krikri::AnsibleConfig.base_dir
  begin
    yield
  ensure
    Krikri::AnsibleConfig.base_dir = previous_base_dir
    RETRY_ENV_KEYS.each do |key|
      if value = saved[key]?
        ENV[key] = value
      else
        ENV.delete(key)
      end
    end
  end
end

# Writes *content* as the run's ansible.cfg (ANSIBLE_CONFIG pointing at it)
# for the duration of the block - the ansible_config_test.cr pattern.
private def with_retries_cfg(content : String, &)
  dir = PluginSpecHelper.tmp_path("ssh-retries-cfg-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "ansible.cfg"), content)
  ENV["ANSIBLE_CONFIG"] = File.join(dir, "ansible.cfg")
  begin
    Krikri::AnsibleConfig.base_dir = dir
    yield
  ensure
    ENV.delete("ANSIBLE_CONFIG")
  end
end

private def retry_host(vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new) : Krikri::Host
  host = Krikri::Host.new("r1", "root", 22)
  host.vars = vars
  host
end

private def retries_of(host : Krikri::Host, vars : Hash(String, JSON::Any)? = nil) : Int32
  Krikri::ConnectionSettings.resolve(host, vars).retries
end

describe "ssh reconnection_retries resolution (issue #2880)" do
  # ENV and the process-global AnsibleConfig cache are mutated here.
  exclusive!

  it "defaults to the option's 0 (one dial) when nothing sets it" do
    with_clean_retry_state do
      with_retries_cfg("[defaults]\n") do
        Krikri::AnsibleConfig.ssh_retries.must_be_nil
        retries_of(retry_host).must_equal(0)
      end
    end
  end

  it "reads the ansible_ssh_retries variable, task vars outranking the inventory" do
    with_clean_retry_state do
      with_retries_cfg("[defaults]\n") do
        inventory = retry_host({"ansible_ssh_retries" => JSON::Any.new(2_i64)} of String => JSON::Any)
        retries_of(inventory).must_equal(2)

        task_vars = {"ansible_ssh_retries" => JSON::Any.new(4_i64)} of String => JSON::Any
        retries_of(inventory, task_vars).must_equal(4)
      end
    end
  end

  it "accepts the string spelling ansible's integer type also coerces" do
    with_clean_retry_state do
      with_retries_cfg("[defaults]\n") do
        host = retry_host({"ansible_ssh_retries" => JSON::Any.new("3")} of String => JSON::Any)
        retries_of(host).must_equal(3)
      end
    end
  end

  it "clamps a negative count to the single attempt" do
    with_clean_retry_state do
      with_retries_cfg("[defaults]\n") do
        host = retry_host({"ansible_ssh_retries" => JSON::Any.new(-2_i64)} of String => JSON::Any)
        retries_of(host).must_equal(0)
      end
    end
  end

  it "falls back to ANSIBLE_SSH_RETRIES only when no variable is set" do
    with_clean_retry_state do
      with_retries_cfg("[defaults]\n") do
        ENV["ANSIBLE_SSH_RETRIES"] = "5"
        retries_of(retry_host).must_equal(5)

        host = retry_host({"ansible_ssh_retries" => JSON::Any.new(1_i64)} of String => JSON::Any)
        retries_of(host).must_equal(1)
      end
    end
  end

  it "lets ANSIBLE_SSH_RETRIES outrank the ini keys" do
    with_clean_retry_state do
      with_retries_cfg("[ssh_connection]\nretries = 7\n") do
        ENV["ANSIBLE_SSH_RETRIES"] = "2"
        retries_of(retry_host).must_equal(2)
      end
    end
  end

  it "reads the [connection] retries key and lets [ssh_connection] outrank it" do
    with_clean_retry_state do
      with_retries_cfg("[connection]\nretries = 6\n") do
        Krikri::AnsibleConfig.ssh_retries.must_equal(6)
        retries_of(retry_host).must_equal(6)
      end
    end

    with_clean_retry_state do
      with_retries_cfg("[connection]\nretries = 6\n[ssh_connection]\nretries = 9\n") do
        Krikri::AnsibleConfig.ssh_retries.must_equal(9)
        retries_of(retry_host).must_equal(9)
      end
    end
  end

  it "treats an empty ANSIBLE_SSH_RETRIES as unset, like the other env settings" do
    with_clean_retry_state do
      with_retries_cfg("[ssh_connection]\nretries = 4\n") do
        ENV["ANSIBLE_SSH_RETRIES"] = ""
        retries_of(retry_host).must_equal(4)
      end
    end
  end
end
