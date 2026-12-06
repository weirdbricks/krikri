require "../minitest_helper"
require "file_utils"
require "json"
require "../../src/krikri/plugin_helpers/repo_cache_refresh"

# Issue #2393 (adfinis-sygroup.azure_linux_image, warm + check pass).
#
# The role's "remove interfering software" task is `package: {name:
# cloud-init, state: absent}` on a Rocky 9 host whose cloud-init is
# already gone. Ansible's dnf module fills its sack from the metadata
# cache (hours inside Rocky's expiry) and reports ok even though the
# baseos mirrorlist was momentarily unresolvable; this engine's fill_sack
# probe ran `dnf -y makecache`, which re-downloads repomd.xml no matter
# how current the cache is, and failed the whole task with "Failed to
# download metadata for repo 'baseos': Cannot prepare internal
# mirrorlist: ...".
#
# The probe is now the expiry-honouring load (`dnf -y repoquery
# --whatprovides <path nothing provides>`), which resolves from a current
# cache and still fails once the metadata has expired or a repo was never
# cached, so issue #1019's dead-repo failure is unchanged. Live-verified
# on rockylinux:9 with dnf 4.14 in both states.
private class RepoMetadataLoad2393
  include Krikri::PluginHelpers::RepoCacheRefresh
end

private def with_dnf2393_shims(dead_repo : Bool, &)
  bin_dir = PluginSpecHelper.tmp_path("fake-dnf-2393")
  log = File.join(bin_dir, "calls.log")
  Dir.mkdir_p(bin_dir)

  # Nothing is installed on the host either pass starts from: cloud-init
  # is already gone, which is what leaves the removal with nothing to do.
  rpm_shim = <<-SH
    #!/bin/sh
    exit 1
    SH

  # The metadata cache is current, so the load resolves from it; only the
  # forced refresh reaches the dead mirrorlist.
  dnf_shim = <<-SH
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    sub="$1"
    [ "$sub" = "-y" ] && sub="$2"
    if [ "${KRIKRI_DNF_DEAD_REPO:-0}" = "1" ] || [ "$sub" = "makecache" ]; then
      echo "Errors during downloading metadata for repository 'baseos':" >&2
      echo "  - Curl error (6): Couldn't resolve host name for https://mirrors.rockylinux.org/mirrorlist?arch=x86_64&repo=BaseOS-9 [Could not resolve host: mirrors.rockylinux.org]" >&2
      echo "Error: Failed to download metadata for repo 'baseos': Cannot prepare internal mirrorlist: Curl error (6): Couldn't resolve host name for https://mirrors.rockylinux.org/mirrorlist?arch=x86_64&repo=BaseOS-9 [Could not resolve host: mirrors.rockylinux.org]" >&2
      exit 1
    fi
    echo "Nothing to do"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  {"dnf", "yum"}.each { |bin| File.write(File.join(bin_dir, bin), dnf_shim) }
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                 => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG"       => log,
    "KRIKRI_DNF_DEAD_REPO" => dead_repo ? "1" : "0",
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

private BASEOS_METADATA_MSG_2393 = "Failed to download metadata for repo 'baseos': " \
                                   "Cannot prepare internal mirrorlist: Curl error (6): Couldn't resolve host name " \
                                   "for https://mirrors.rockylinux.org/mirrorlist?arch=x86_64&repo=BaseOS-9 " \
                                   "[Could not resolve host: mirrors.rockylinux.org]"

describe "rpm repo metadata load - fill_sack honours the cache (issue 2393)" do
  it "probes with an expiry-honouring load, never the forced cache refresh" do
    probe = RepoMetadataLoad2393.new
    probe.repo_metadata_load_command("dnf").must_equal("dnf -y repoquery --whatprovides /krikri-metadata-probe")
    probe.repo_metadata_load_command("yum").must_equal("yum -y repoquery --whatprovides /krikri-metadata-probe")
    probe.rpm_family_repo_metadata_load_command.must_equal(
      "dnf -y repoquery --whatprovides /krikri-metadata-probe || yum -y repoquery --whatprovides /krikri-metadata-probe")
  end

  it "keeps the forced refresh where ansible's update_cache belongs" do
    probe = RepoMetadataLoad2393.new
    probe.repo_cache_refresh_command("dnf").must_equal("dnf -y makecache")
    probe.rpm_family_repo_cache_refresh_command.must_equal("dnf -y makecache || yum -y makecache")
  end

  it "keeps dnf5 on the refresh, whose repoquery contacts the repo too" do
    RepoMetadataLoad2393.new.repo_metadata_load_command("dnf5").must_equal("dnf5 -y makecache")
  end

  it "reports ok for a package: removal over a current cache with the mirrorlist unreachable" do
    with_dnf2393_shims(false) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => "cloud-init",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("repoquery --whatprovides").must_equal(true)
      calls.includes?("makecache").must_equal(false)
    end
  end

  it "reports ok for the dnf module's own removal over the same cache" do
    with_dnf2393_shims(false) do |env, log|
      result = PluginSpecHelper.run("dnf", {
        "name"         => "cloud-init",
        "state"        => "absent",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("repoquery --whatprovides").must_equal(true)
      calls.includes?("makecache").must_equal(false)
    end
  end

  it "still fails a removal on a repo whose metadata cannot load at all" do
    with_dnf2393_shims(true) do |env, _log|
      result = PluginSpecHelper.run("package", {
        "name"         => "cloud-init",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["msg"].as_s.must_equal(BASEOS_METADATA_MSG_2393)
    end
  end
end
