require "../minitest_helper"
require "file_utils"
require "../../src/krikri/base_plugin"
require "../../src/krikri/plugin_helpers/crypto_write_file"

# community.crypto's module_utils/_io.py write_file stages in the system
# tempdir and wraps every atomic_move failure in "Error while writing
# result: ...". Issue #3937: an unwritable destination directory used to
# surface a raw Crystal File error from next-to-destination staging.
describe "CryptoWriteFile helper" do
  it "reports real write_file's unwritable-directory failure and cleans its staged file" do
    skip "root ignores the 0555 directory this spec needs" if PluginSpecHelper.running_as_root?

    base = PluginSpecHelper.tmp_path("crypto-write-ro")
    dir = File.join(base, "w")
    Dir.mkdir_p(dir)
    dest = File.join(dir, "key.pem")
    File.chmod(dir, 0o555)
    tmp = Krikri::PluginHelpers::CryptoWriteFile.stage
    File.write(tmp, "payload")

    begin
      error = Krikri::PluginHelpers::CryptoWriteFile.commit(tmp, dest)
      error.must_equal(
        "Error while writing result: The destination directory '#{dir}' is not writable by the current user.")
      File.exists?(tmp).must_equal(false)
      File.exists?(dest).must_equal(false)
    ensure
      File.chmod(dir, 0o755)
      File.delete(tmp) if File.exists?(tmp)
    end
  end

  it "double-quotes a destination directory whose name contains an apostrophe" do
    skip "root ignores the 0555 directory this spec needs" if PluginSpecHelper.running_as_root?

    base = PluginSpecHelper.tmp_path("crypto-write-quote")
    dir = File.join(base, "a'b")
    Dir.mkdir_p(dir)
    dest = File.join(dir, "key.pem")
    File.chmod(dir, 0o555)
    tmp = Krikri::PluginHelpers::CryptoWriteFile.stage
    File.write(tmp, "payload")

    begin
      error = Krikri::PluginHelpers::CryptoWriteFile.commit(tmp, dest)
      error.must_equal(
        "Error while writing result: The destination directory \"#{dir}\" is not writable by the current user.")
    ensure
      File.chmod(dir, 0o755)
      File.delete(tmp) if File.exists?(tmp)
    end
  end

  it "writes a new destination with the umask-derived mode" do
    base = PluginSpecHelper.tmp_path("crypto-write-ok")
    Dir.mkdir_p(base)
    dest = File.join(base, "out.pem")

    error = Krikri::PluginHelpers::CryptoWriteFile.write(dest, "payload\n")
    error.must_be_nil
    File.read(dest).must_equal("payload\n")
    mode = File.info(dest).permissions.value
    (mode & 0o600).must_equal(0o600)
    (mode & 0o111).must_equal(0)
  end

  it "preserves the target mode when replacing a symlink destination" do
    base = PluginSpecHelper.tmp_path("crypto-write-symlink")
    Dir.mkdir_p(base)
    target = File.join(base, "target")
    dest = File.join(base, "key.pem")
    File.write(target, "old\n")
    File.chmod(target, 0o644)
    File.symlink(target, dest)

    error = Krikri::PluginHelpers::CryptoWriteFile.write(dest, "payload\n")
    error.must_be_nil
    File.symlink?(dest).must_equal(false)
    File.read(dest).must_equal("payload\n")
    (File.info(dest).permissions.value.to_i & 0o7777).must_equal(0o644)
  end
end
