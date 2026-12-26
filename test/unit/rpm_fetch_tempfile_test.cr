require "../minitest_helper"
require "uri"
require "../../src/krikri/plugin_helpers/fetch_tempfile"
require "../../src/krikri/plugin_helpers/multiext_split"

# Ansible's fetch_file (ansible/module_utils/urls.py) stages a URL
# download as tempfile.NamedTemporaryFile(prefix=_split_multiext(basename,
# count=2)[0], suffix=...[1]) - the URL basename's stem around an
# 8-character random middle drawn from tempfile's _RandomNameSequence
# charset. dnf echoes that staged basename back in its own error text, so
# issue #818 surfaced ansible's "Public key for
# epel-release-latest-9.noarch<rand8>.rpm is not installed" while krikri's
# dnf/yum plugins staged the download under an opaque
# ".krikri-playbook-rpm-<rand8>.rpm" prefix of their own invention.
describe "PluginHelpers::FetchTempfile" do
  it "names the file stem + 8 lowercase/digit/underscore random chars + ext" do
    path = Krikri::PluginHelpers::FetchTempfile.create("epel-release-latest-9.noarch", ".rpm")
    begin
      basename = File.basename(path)
      basename.must_match(/^epel-release-latest-9\.noarch[a-z0-9_]{8}\.rpm$/)
    ensure
      File.delete(path) rescue nil
    end
  end

  it "keeps the name unique across creations" do
    first = Krikri::PluginHelpers::FetchTempfile.create("pkg.x86_64", ".rpm")
    second = Krikri::PluginHelpers::FetchTempfile.create("pkg.x86_64", ".rpm")
    begin
      File.basename(first).wont_equal(File.basename(second))
    ensure
      File.delete(first) rescue nil
      File.delete(second) rescue nil
    end
  end

  it "creates an empty 0600 file in the given dir, defaulting to the process temp dir" do
    path = Krikri::PluginHelpers::FetchTempfile.create("pkg", ".rpm")
    begin
      File.info(path).permissions.value.to_s(8).must_equal("600")
      File.size(path).must_equal(0)
      File.dirname(path).must_equal(Dir.tempdir)
    ensure
      File.delete(path) rescue nil
    end
    dir = PluginSpecHelper.tmp_path("fetch-tempfile-dir")
    FileUtils.mkdir_p(dir)
    stated = Krikri::PluginHelpers::FetchTempfile.create("pkg", ".rpm", dir)
    begin
      File.dirname(stated).must_equal(dir)
    ensure
      File.delete(stated) rescue nil
    end
  end

  it "module_tmpdir recreates ansible's ansible-tmp dir shape and cleans up" do
    # fetch_file stages under module.tmpdir
    # (`~/.ansible/tmp/ansible-tmp-<time>-<pid>-<rand48>`), which
    # krikri-role-tester's ansible-remote-tmp mask reduces to <TMP>;
    # a Dir.tempdir staging leaked through as a permanent divergence
    # (issue #3557).
    tmpdir = Krikri::PluginHelpers::FetchTempfile.module_tmpdir
    begin
      File.basename(tmpdir).must_match(/^ansible-tmp-[\d.]+-\d+-\d+$/)
      File.dirname(tmpdir)
        .must_equal(File.join(Krikri::NeedleLookup.expand_user("~"), ".ansible", "tmp"))
      File.info(tmpdir).permissions.value.to_s(8).must_equal("700")
      path = Krikri::PluginHelpers::FetchTempfile.create("pkg", ".deb", tmpdir)
      File.dirname(path).must_equal(tmpdir)
      File.delete(path)
      Krikri::PluginHelpers::FetchTempfile.cleanup_module_tmpdir(tmpdir)
      File.exists?(tmpdir).must_equal(false)
    ensure
      File.delete(File.join(tmpdir, Dir.children(tmpdir).try(&.first) || "")) rescue nil
      Krikri::PluginHelpers::FetchTempfile.cleanup_module_tmpdir(tmpdir)
    end
  end

  it "derives the epel URL's stem and extension the way fetch_file does" do
    stem, ext = Krikri::PluginHelpers::MultiextSplit.split(
      File.basename(URI.parse("https://dl.fedoraproject.org/pub/epel/epel-release-latest-9.noarch.rpm").path))
    stem.must_equal("epel-release-latest-9.noarch")
    ext.must_equal(".rpm")
  end
end
