require "../minitest_helper"
require "../../src/krikri/plugin_helpers/zypper_repository"

# Unit-tests the Python-library behaviours community.general.zypper_repository
# leans on (distutils' LooseVersion, configparser's .repo read, Python's str()
# of a list of dicts) - the module's own flow needs a zypper binary, these do
# not. The end-to-end shapes are pinned by
# test/fixtures/divergence/2636-zypper-repository-cli.
describe Krikri::PluginHelpers::ZypperRepository do
  describe ".version_at_least?" do
    it "compares LooseVersion numeric parts numerically, not as text" do
      Krikri::PluginHelpers::ZypperRepository.version_at_least?("1.14.42", "1.12.25").must_equal(true)
      Krikri::PluginHelpers::ZypperRepository.version_at_least?("1.4.0", "1.6.2").must_equal(false)
      # "1.9" > "1.12" as text, below it as versions.
      Krikri::PluginHelpers::ZypperRepository.version_at_least?("1.9", "1.12.25").must_equal(false)
    end

    it "counts the floor itself as satisfying the check" do
      Krikri::PluginHelpers::ZypperRepository.version_at_least?("1.12.25", "1.12.25").must_equal(true)
      Krikri::PluginHelpers::ZypperRepository.version_at_least?("1.6.2", "1.6.2").must_equal(true)
    end

    it "keeps the fallback version below both gated floors" do
      fallback = Krikri::PluginHelpers::ZypperRepository::FALLBACK_VERSION
      Krikri::PluginHelpers::ZypperRepository.version_at_least?(fallback, "1.6.2").must_equal(false)
      Krikri::PluginHelpers::ZypperRepository.version_at_least?(fallback, "1.12.25").must_equal(false)
    end
  end

  describe ".parse_repo_file" do
    it "reads a .repo file's one section, its items and their order" do
      parsed = Krikri::PluginHelpers::ZypperRepository.parse_repo_file(<<-REPO)
        [python-devel]
        name=python devel
        baseurl: http://download.opensuse.org/repositories/devel:/languages:/python/
        enabled=0
        REPO
      parsed.sections.must_equal(["python-devel"])
      parsed.items["python-devel"].keys.must_equal(%w[name baseurl enabled])
      parsed.items["python-devel"]["name"].must_equal("python devel")
      # A ':' delimiter splits at its FIRST occurrence, so the URL keeps its
      # own scheme separator.
      parsed.items["python-devel"]["baseurl"]
        .must_equal("http://download.opensuse.org/repositories/devel:/languages:/python/")
    end

    it "lowercases keys, skips comments and blank lines, joins continuations" do
      parsed = Krikri::PluginHelpers::ZypperRepository.parse_repo_file(<<-REPO)
        # a comment
        ; another one

        [oss]
        NAME = openSUSE-oss
        baseurl=http://example.invalid/repo/
          ?arch=x86_64
        REPO
      parsed.items["oss"]["name"].must_equal("openSUSE-oss")
      parsed.items["oss"]["baseurl"].must_equal("http://example.invalid/repo/\n?arch=x86_64")
    end

    it "refuses what configparser refuses" do
      # A key before any section header.
      assert_raises(Krikri::PluginHelpers::ZypperRepository::RepoFileParseError) do
        Krikri::PluginHelpers::ZypperRepository.parse_repo_file("baseurl=http://example.invalid/\n")
      end
      # A duplicate section (strict mode is the default).
      assert_raises(Krikri::PluginHelpers::ZypperRepository::RepoFileParseError) do
        Krikri::PluginHelpers::ZypperRepository.parse_repo_file("[a]\nx=1\n[a]\ny=2\n")
      end
      # A line with no delimiter and allow_no_value off.
      assert_raises(Krikri::PluginHelpers::ZypperRepository::RepoFileParseError) do
        Krikri::PluginHelpers::ZypperRepository.parse_repo_file("[a]\nnonsense\n")
      end
    end

    it "reports zero or two sections, which the module also refuses" do
      Krikri::PluginHelpers::ZypperRepository.parse_repo_file("# nothing\n").sections.must_equal([] of String)
      Krikri::PluginHelpers::ZypperRepository
        .parse_repo_file("[a]\nbaseurl=http://x/\n[b]\nbaseurl=http://y/\n").sections
        .must_equal(%w[a b])
    end
  end

  describe ".python_list_of_dicts" do
    it "renders the module's repo dicts the way Python's str() does" do
      repos = [
        [{"alias", "python-devel"}, {"priority", "20"}, {"url", "http://x/"}],
        [{"alias", "oss"}, {"priority", "50"}, {"url", nil}],
      ]
      Krikri::PluginHelpers::ZypperRepository.python_list_of_dicts(repos)
        .must_equal("[{'alias': 'python-devel', 'priority': '20', 'url': 'http://x/'}, " \
                    "{'alias': 'oss', 'priority': '50', 'url': None}]")
    end
  end
end
