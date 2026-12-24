require "../minitest_helper"
require "file_utils"
require "../../src/krikri/async_status_file"

describe Krikri::AsyncStatusFile do
  it "writes the status file at mode 0600 with exactly the bytes it was given" do
    status = PluginSpecHelper.tmp_path("status-mode-j1.1")
    tmp = "#{status}.tmp"
    payload = %({"changed": true, "finished": true})

    Krikri::AsyncStatusFile.write(status, tmp, payload)

    (File.info(status).permissions.value & 0o777).must_equal(0o600)
    File.read(status).must_equal(payload)
  end

  it "leaves no temporary file behind after a status write" do
    status = PluginSpecHelper.tmp_path("status-no-tmp-j2.2")
    tmp = "#{status}.tmp"

    Krikri::AsyncStatusFile.write(status, tmp, "{}")

    File.exists?(tmp).must_equal(false)
    File.exists?(status).must_equal(true)
  end

  it "replaces an existing status file in one rename" do
    status = PluginSpecHelper.tmp_path("status-replace-j3.3")
    File.write(status, %({"old": true}))

    Krikri::AsyncStatusFile.write(status, "#{status}.tmp", %({"new": true}))

    File.read(status).must_equal(%({"new": true}))
    File.exists?("#{status}.tmp").must_equal(false)
  end

  it "keeps the timeout writer's tmp name separate from the final writer's" do
    status = PluginSpecHelper.tmp_path("status-two-tmps-j4.4")
    timeout_tmp = "#{status}.timeout.tmp"
    File.write(timeout_tmp, "in-flight timeout bytes")

    Krikri::AsyncStatusFile.write(status, "#{status}.tmp", %({"final": true}))

    File.read(status).must_equal(%({"final": true}))
    File.read(timeout_tmp).must_equal("in-flight timeout bytes")
  end

  it "removes the job config" do
    config = PluginSpecHelper.tmp_path("config-removed-j5.config.json")
    File.write(config, %({"vars": {"ansible_password": "secret"}}))
    io = IO::Memory.new

    Krikri::AsyncStatusFile.remove_config(config, io)

    File.exists?(config).must_equal(false)
    io.to_s.must_equal("")
  end

  it "treats an already-missing job config as success and reports nothing" do
    config = PluginSpecHelper.tmp_path("config-already-gone-j6.config.json")
    io = IO::Memory.new

    Krikri::AsyncStatusFile.remove_config(config, io)

    io.to_s.must_equal("")
  end

  it "reports another IO failure removing the job config without raising" do
    # A directory cannot be unlinked as a file, so this is a real IO error
    # that is not ENOENT, whoever runs the suite.
    config = PluginSpecHelper.tmp_path("config-is-a-dir-j7.config.json")
    Dir.mkdir_p(config)
    File.write(File.join(config, "keep"), "x")
    io = IO::Memory.new

    Krikri::AsyncStatusFile.remove_config(config, io)

    io.to_s.must_match(/\Akrikri-playbook: could not remove job config #{Regex.escape(config)}: /)
    Dir.exists?(config).must_equal(true)
  end
end
