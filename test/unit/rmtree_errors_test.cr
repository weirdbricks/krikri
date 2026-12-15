require "../minitest_helper"
require "../../src/krikri/plugin_helpers/rmtree_errors"

# The filename CPython's shutil.rmtree puts in str(OSError) moved between
# 3.12 and 3.13, and a real target's module output follows its own
# interpreter: issue #2942's ryanlelek.sshd round (ubuntu 24.04, python
# 3.12) reported the bare 'authorized_keys' where krikri quoted the whole
# child path. These pin both shapes and the target-version choice.
describe "Krikri::RmtreeErrors" do
  it "names a failing child unlink bare on 3.12 and by its parent on 3.13" do
    root = PluginSpecHelper.tmp_path("rmtree-errors-unlink")
    Dir.mkdir_p(root)
    child = File.join(root, "authorized_keys")
    File.write(child, "x")

    Krikri::RmtreeErrors.reported_path(root, child, 12).must_equal("authorized_keys")
    Krikri::RmtreeErrors.reported_path(root, child, 13).must_equal(root)
  end

  it "names a failing child directory bare on 3.12 and by its own path on 3.13" do
    root = PluginSpecHelper.tmp_path("rmtree-errors-rmdir")
    nested = File.join(root, "nested")
    Dir.mkdir_p(nested)

    Krikri::RmtreeErrors.reported_path(root, nested, 12).must_equal("nested")
    Krikri::RmtreeErrors.reported_path(root, nested, 13).must_equal(nested)
  end

  # shutil.rmtree's own rmdir/scandir runs on the absolute path under both
  # versions, which is the shape the existing top-level case already pins
  # (a 0555 ancestor leaving the target dir unremovable).
  it "always names the rmtree root itself, on either version" do
    root = PluginSpecHelper.tmp_path("rmtree-errors-root")
    Dir.mkdir_p(root)

    [12, 13].each do |minor|
      Krikri::RmtreeErrors.reported_path(root, root, minor).must_equal(root)
      Krikri::RmtreeErrors.reported_path(root, nil, minor).must_equal(root)
    end
  end

  it "spells OSError.__str__ with the selected name" do
    root = PluginSpecHelper.tmp_path("rmtree-errors-text")
    nested = File.join(root, "nested")
    Dir.mkdir_p(nested)
    File.write(File.join(nested, "keep"), "x")

    error = begin
      Dir.delete(nested)
      raise "expected Dir.delete to fail on a non-empty directory"
    rescue ex : File::Error
      ex
    end

    Krikri::RmtreeErrors.oserror_text(root, error, 12).must_equal(
      "[Errno 39] Directory not empty: 'nested'")
    Krikri::RmtreeErrors.oserror_text(root, error, 13).must_equal(
      "[Errno 39] Directory not empty: '#{nested}'")
  end

  # A bogus interpreter (or none at all) leaves the shape unknown; the
  # modern stdlib's is the fallback, matching AnsibleInstall's 3.13 default.
  it "falls back to 3.13 for an interpreter that cannot be spawned" do
    vars = {"ansible_python_interpreter" => JSON::Any.new("/nonexistent/python3")}
    Krikri::RmtreeErrors.target_python_minor(vars).must_equal(13)
  end
end
