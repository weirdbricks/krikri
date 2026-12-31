require "../minitest_helper"
require "../../src/krikri/plugin_helpers/github_release_support"

# Pure-logic layer for weirdbricks/krikri#3790 (the
# krikri.github_release_install extension module). Each expectation
# mirrors a design-doc decision (/home/labros/git_work/DRA_plugin.md §4
# Parameters/Layout/Behavior contract, §8 resolved decisions) restated at
# the helper level, so no plugin process is needed to exercise it.

# Short handles for the module under test and its nested types (the
# describe subject below spells the full path out; these names are
# unique across test/ so the shared test binary never sees a clash).
GRS = Krikri::PluginHelpers::GithubReleaseSupport
alias GRSInstallRecord = Krikri::PluginHelpers::GithubReleaseSupport::InstallRecord
alias GRSOutcome = Krikri::PluginHelpers::GithubReleaseSupport::AssetSelection::Outcome

# The record every record/compare test starts from (design doc §8
# decision 1: repo, symlink, install root, canonical tag, asset name,
# asset URL, checksum, effective binary member).
private def grs_record(checksum : String? = "sha256:abc123",
                       binary : String? = "gh_2.40.0_linux_amd64/bin/gh")
  GRSInstallRecord.new(
    repo: "cli/cli",
    symlink: "/usr/local/bin/gh",
    install_root: "/opt/gh",
    tag: "v2.40.0",
    asset: "gh_2.40.0_linux_amd64.tar.gz",
    asset_url: "https://example.invalid/gh_2.40.0_linux_amd64.tar.gz",
    checksum: checksum,
    binary: binary,
  )
end

describe Krikri::PluginHelpers::GithubReleaseSupport do
  describe ".fnmatch" do
    it "matches a literal name with no wildcards" do
      GRS.fnmatch("gh_2.40.0_linux_amd64.tar.gz", "gh_2.40.0_linux_amd64.tar.gz")
        .must_equal(true)
    end

    it "matches '*' against any run of characters, including none" do
      # The design-doc example pattern (dra-style wildcard).
      GRS.fnmatch("gh_*_linux_amd64.tar.gz", "gh_2.40.0_linux_amd64.tar.gz")
        .must_equal(true)
      # '*' may match an empty run...
      GRS.fnmatch("a*b", "ab").must_equal(true)
      # ...or the whole name.
      GRS.fnmatch("*", "anything").must_equal(true)
      GRS.fnmatch("*.gz", "gh_2.40.0_linux_amd64.tar.gz").must_equal(true)
    end

    it "does not let '*' rescue a mismatched tail" do
      GRS.fnmatch("gh_*_linux_amd64.tar.gz", "gh_2.40.0_linux_arm64.tar.gz")
        .must_equal(false)
    end

    it "matches '?' against exactly one character" do
      GRS.fnmatch("gh_?_linux_amd64", "gh_2_linux_amd64").must_equal(true)
      # '?' matches one character - not two, not zero.
      GRS.fnmatch("gh_?_linux_amd64", "gh_22_linux_amd64").must_equal(false)
      GRS.fnmatch("gh_?_linux_amd64", "gh_linux_amd64").must_equal(false)
      GRS.fnmatch("a?c", "abc").must_equal(true)
      GRS.fnmatch("a?c", "a_c").must_equal(true)
      GRS.fnmatch("a?c", "ac").must_equal(false)
    end

    it "returns false when the pattern fits nothing" do
      GRS.fnmatch("gh_*", "k9s-linux-amd64").must_equal(false)
      GRS.fnmatch("gh_2.40.0_linux_amd64.tar.gz", "gh_2.40.0_linux_amd64.tar.zst")
        .must_equal(false)
    end

    it "handles empty pattern and empty name" do
      GRS.fnmatch("", "").must_equal(true)
      GRS.fnmatch("", "x").must_equal(false)
      GRS.fnmatch("x", "").must_equal(false)
      GRS.fnmatch("*", "").must_equal(true)
    end

    it "treats '.' in the pattern as a literal character" do
      GRS.fnmatch("1.2.3", "1x2y3").must_equal(false)
      GRS.fnmatch("v1.*", "v1.2.3").must_equal(true)
    end
  end

  describe ".select_asset" do
    # A realistic release asset list: two archives plus a checksum file.
    # Design doc §4 Parameters (asset): the pattern must match exactly
    # one asset; 0 or >1 matches fail with the candidate list, and
    # dra's first-match ordering is deliberately NOT used.
    def asset_names : Array(String)
      ["gh_2.40.0_linux_amd64.tar.gz",
       "gh_2.40.0_linux_arm64.tar.gz",
       "checksums.txt"]
    end

    it "reports Unique with the single match" do
      selection = GRS.select_asset("gh_2.40.0_linux_amd64.tar.gz", asset_names)

      selection.outcome.must_equal(GRSOutcome::Unique)
      selection.unique?.must_equal(true)
      selection.matches.must_equal(["gh_2.40.0_linux_amd64.tar.gz"])
      selection.match.must_equal("gh_2.40.0_linux_amd64.tar.gz")
    end

    it "reports ZeroMatches with an empty candidate list" do
      selection = GRS.select_asset("gh_*_windows.zip", asset_names)

      selection.outcome.must_equal(GRSOutcome::ZeroMatches)
      selection.unique?.must_equal(false)
      selection.matches.must_be_empty
      selection.match.must_be_nil
    end

    it "reports ManyMatches with every candidate in input order" do
      selection = GRS.select_asset("gh_*", asset_names)

      selection.outcome.must_equal(GRSOutcome::ManyMatches)
      selection.unique?.must_equal(false)
      # Input order preserved, so the failure message is deterministic.
      selection.matches.must_equal([
        "gh_2.40.0_linux_amd64.tar.gz",
        "gh_2.40.0_linux_arm64.tar.gz",
      ])
      selection.match.must_be_nil
    end

    it "reports Unique when a wildcard pattern fits exactly one asset" do
      selection = GRS.select_asset("gh_*_linux_amd64.tar.gz", asset_names)

      selection.unique?.must_equal(true)
      selection.match.must_equal("gh_2.40.0_linux_amd64.tar.gz")
    end
  end

  describe ".valid_tag?" do
    # Design doc §4 (security validation): tags are interpolated into a
    # filesystem path - reject any tag containing '/', '\0', or a
    # '.'/'..' path segment.
    it "accepts ordinary tags, including dotted ones" do
      ["v1.2.3", "1.2.3", "release-2024-01-01", "v2.40.0-rc1"].each do |tag|
        GRS.valid_tag?(tag).must_equal(true)
      end
    end

    it "rejects a tag containing a slash" do
      GRS.valid_tag?("v1/2").must_equal(false)
      GRS.valid_tag?("feature/x").must_equal(false)
    end

    it "rejects a tag containing a NUL byte" do
      GRS.valid_tag?("v1\u{0}x").must_equal(false)
    end

    it "rejects '.' and '..' as the whole tag" do
      GRS.valid_tag?(".").must_equal(false)
      GRS.valid_tag?("..").must_equal(false)
    end
  end

  describe ".opposite_v_tag" do
    # Design doc §4 Parameters (tag): on 404 the module retries once with
    # the opposite v-spelling when the value matches v?\d... - stated
    # explicitly, not "never guessed".
    it "drops the v from a v-prefixed numeric tag" do
      GRS.opposite_v_tag("v1.2.3").must_equal("1.2.3")
      GRS.opposite_v_tag("v2").must_equal("2")
      GRS.opposite_v_tag("v2.40.0-rc1").must_equal("2.40.0-rc1")
    end

    it "adds the v to a bare numeric tag" do
      GRS.opposite_v_tag("1.2.3").must_equal("v1.2.3")
      GRS.opposite_v_tag("20240101").must_equal("v20240101")
    end

    it "leaves tags that do not look like v + digits unchanged" do
      GRS.opposite_v_tag("release-1").must_equal("release-1")
      GRS.opposite_v_tag("vx.y").must_equal("vx.y")
      GRS.opposite_v_tag("v").must_equal("v")
      GRS.opposite_v_tag("").must_equal("")
    end
  end

  describe ".default_install_dir" do
    # Design doc §4 Parameters (install_dir): defaults to
    # /opt/<symlink basename> when the param is omitted - derived from
    # the symlink name, NOT the asset name.
    it "derives /opt/<basename> from an absolute symlink path" do
      GRS.default_install_dir("/usr/local/bin/gh").must_equal("/opt/gh")
      GRS.default_install_dir("/usr/bin/k9s").must_equal("/opt/k9s")
    end

    it "derives /opt/<basename> from a bare symlink name" do
      GRS.default_install_dir("gh").must_equal("/opt/gh")
    end
  end

  describe ".record_path" do
    # The record lives inside the versioned dir, not next to the symlink
    # (design doc §4 behavior contract / §8 decision 1).
    it "joins install root, tag and the record basename" do
      GRS.record_path("/opt/gh", "v2.40.0")
        .must_equal("/opt/gh/v2.40.0/.krikri_record.json")
    end
  end

  # Hand-built record JSON for the malformed-shape tests: every key a
  # well-formed record carries, with the checksum value injectable so a
  # test can make it wrong-typed.
  private def grs_record_json(checksum_json : String = "null")
    %({"schema": 1, "repo": "cli/cli", "symlink": "/usr/local/bin/gh",) +
      %("install_root": "/opt/gh", "tag": "v2.40.0",) +
      %("asset": "gh_2.40.0_linux_amd64.tar.gz",) +
      %("asset_url": "https://example.invalid/a.tar.gz",) +
      %("checksum": #{checksum_json}, "binary": null})
  end

  # The play-side comparison wrapper: defaults mirror grs_record, so a
  # test only names the param it is invalidating (design doc §4 trust
  # rule: all recorded fields compared, asset matched as a pattern).
  private def grs_matches(record : GRSInstallRecord, repo : String = "cli/cli",
                          symlink : String = "/usr/local/bin/gh",
                          install_root : String = "/opt/gh",
                          tag : String = "v2.40.0",
                          asset_pattern : String = "gh_*_linux_amd64.tar.gz",
                          checksum : String? = "sha256:abc123",
                          binary : String? = "gh_2.40.0_linux_amd64/bin/gh")
    GRS.record_matches_params?(record, repo, symlink, install_root, tag,
      asset_pattern, checksum, binary)
  end

  describe ".write_record / .read_record" do
    # Design doc §4 (behavior contract): a small schema-versioned JSON
    # file written atomically inside <install_dir>/<tag>/; a malformed
    # record is treated as absent (read returns nil rather than raising).
    it "round-trips every field, checksum and binary included" do
      root = PluginSpecHelper.tmp_path("grs-roundtrip")
      path = GRS.record_path(root, "v2.40.0")
      FileUtils.mkdir_p(File.dirname(path))
      GRS.write_record(path, grs_record)

      if (read = GRS.read_record(path))
        read.schema.must_equal(
          Krikri::PluginHelpers::GithubReleaseSupport::SCHEMA_VERSION
        )
        read.repo.must_equal("cli/cli")
        read.symlink.must_equal("/usr/local/bin/gh")
        read.install_root.must_equal("/opt/gh")
        read.tag.must_equal("v2.40.0")
        read.asset.must_equal("gh_2.40.0_linux_amd64.tar.gz")
        read.asset_url.must_equal("https://example.invalid/gh_2.40.0_linux_amd64.tar.gz")
        read.checksum.must_equal("sha256:abc123")
        read.binary.must_equal("gh_2.40.0_linux_amd64/bin/gh")
      else
        flunk("record did not round-trip")
      end
    end

    it "round-trips null checksum and null binary" do
      root = PluginSpecHelper.tmp_path("grs-nulls")
      path = GRS.record_path(root, "v2.40.0")
      FileUtils.mkdir_p(File.dirname(path))
      GRS.write_record(path, grs_record(checksum: nil, binary: nil))

      if (read = GRS.read_record(path))
        read.checksum.must_be_nil
        read.binary.must_be_nil
        read.repo.must_equal("cli/cli")
      else
        flunk("record did not round-trip")
      end
    end

    it "leaves no temp file behind after the atomic rename" do
      root = PluginSpecHelper.tmp_path("grs-atomic")
      path = GRS.record_path(root, "v2.40.0")
      FileUtils.mkdir_p(File.dirname(path))
      GRS.write_record(path, grs_record)

      Dir.children(File.dirname(path)).sort.must_equal([".krikri_record.json"])
    end

    it "treats malformed JSON as absent" do
      path = PluginSpecHelper.tmp_path("grs-malformed.json")
      File.write(path, "{not json")
      GRS.read_record(path).must_be_nil
    end

    it "treats a non-object record as absent" do
      path = PluginSpecHelper.tmp_path("grs-array.json")
      File.write(path, "[1, 2]")
      GRS.read_record(path).must_be_nil
    end

    it "treats a wrong schema version as absent" do
      path = PluginSpecHelper.tmp_path("grs-schema.json")
      File.write(path, %({"schema": 999}))
      GRS.read_record(path).must_be_nil
    end

    it "treats a record missing keys as absent" do
      path = PluginSpecHelper.tmp_path("grs-missing-keys.json")
      File.write(path, %({"schema": 1}))
      GRS.read_record(path).must_be_nil
    end

    it "treats a wrong-typed field as absent" do
      path = PluginSpecHelper.tmp_path("grs-bad-repo.json")
      File.write(path, %({"schema": 1, "repo": 5}))
      GRS.read_record(path).must_be_nil
    end

    it "treats a wrong-typed nullable field as absent" do
      path = PluginSpecHelper.tmp_path("grs-bad-checksum.json")
      File.write(path, grs_record_json(checksum_json: "5"))
      GRS.read_record(path).must_be_nil
    end

    it "treats a missing file as absent" do
      GRS.read_record(PluginSpecHelper.tmp_path("grs-nope.json")).must_be_nil
    end
  end

  describe ".record_matches_params?" do
    # Design doc §4 (trust rule) / §8 decision 1: the record is honored
    # only if every recorded field still matches the play's params; the
    # play's asset value is a PATTERN matched locally with fnmatch
    # against the recorded asset name, preserving the zero-network fast
    # path.
    it "honors a record whose every recorded field matches the play params" do
      # The asset param is the pattern, matched against the recorded
      # name - not a literal comparison.
      grs_matches(grs_record).must_equal(true)
    end

    it "invalidates when the repo changes" do
      grs_matches(grs_record, repo: "other/repo").must_equal(false)
    end

    it "invalidates when the symlink changes" do
      grs_matches(grs_record, symlink: "/usr/bin/gh").must_equal(false)
    end

    it "invalidates when the install root changes" do
      grs_matches(grs_record, install_root: "/opt/other").must_equal(false)
    end

    it "invalidates when the canonical tag changes" do
      grs_matches(grs_record, tag: "v2.41.0").must_equal(false)
    end

    it "invalidates when the checksum changes" do
      grs_matches(grs_record, checksum: "sha256:def456").must_equal(false)
    end

    it "invalidates when the play drops the checksum" do
      grs_matches(grs_record, checksum: nil).must_equal(false)
    end

    it "invalidates when the binary member changes" do
      grs_matches(grs_record, binary: "gh_2.40.0_linux_amd64/usr/bin/gh")
        .must_equal(false)
    end

    it "invalidates when the asset pattern does not match the recorded name" do
      grs_matches(grs_record, asset_pattern: "gh_*_linux_arm64.tar.gz")
        .must_equal(false)
    end

    it "matches the asset pattern against the recorded name locally" do
      grs_matches(grs_record, asset_pattern: "gh_2.40.0_*").must_equal(true)
      grs_matches(grs_record, asset_pattern: "*arm64*").must_equal(false)
    end

    it "honors a raw-binary record with no checksum and no binary" do
      grs_matches(grs_record(checksum: nil, binary: nil),
        checksum: nil, binary: nil).must_equal(true)
    end
  end
end
