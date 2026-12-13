require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/repo_cache_refresh"

# dgibbs64.netdata on a Rocky 9 target (round round29939409, issue #2307).
#
# The role configures a `repo_gpgcheck: true` netdata repo, has `rpm_key`
# import its key, then notifies "Update dnf cache" and flushes handlers.
# Real ansible's dnf module drives libdnf in-process, and that API imports
# the repo's `gpgkey=` without asking - so `update_cache: true` reported
# ok/"Cache updated" and the role carried on to its install task. The
# `dnf` CLI asks first ("Importing GPG key 0xECFA8F4F: ... Is this ok
# [y/N]:") and this engine's plugin run has no tty, so dnf read EOF,
# dropped the import and failed the metadata download with "repomd.xml
# GPG signature verification error: Bad GPG signature" - a fatal handler,
# and the same fatal on the next pass's `package: state: absent` whose
# fill_sack probe loads the same metadata. Live-verified on rockylinux:9
# (dnf 4.14) with the role's own repo file: `dnf makecache` prompts and
# fails, `dnf -y makecache` imports the key and succeeds.
#
# Both shims below are that CLI: they only get past the key prompt with
# `-y`.
private def with_dnf_key_prompt_shims(with_dnf : Bool = true, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-key-prompt-2307")
  Dir.mkdir_p(shim_dir)
  log = "#{shim_dir}/dnf.log"
  shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_PROMPT_LOG:?}"
    for arg in "$@"; do
      if [ "$arg" = "-y" ]; then
        echo "Metadata cache created"
        exit 0
      fi
    done
    echo "Importing GPG key 0xECFA8F4F:" >&2
    echo "Is this ok [y/N]: " >&2
    echo "Error: Failed to download metadata for repo 'netdata-stable': repomd.xml GPG signature verification error: Bad GPG signature" >&2
    exit 1
    SH
  {"dnf", "yum"}.each do |bin|
    next if bin == "dnf" && !with_dnf
    File.write(File.join(shim_dir, bin), shim)
    File.chmod(File.join(shim_dir, bin), 0o755)
  end
  # Nothing is installed on the host the warm pass starts from.
  File.write(File.join(shim_dir, "rpm"), "#!/bin/sh\nexit 1\n")
  File.chmod(File.join(shim_dir, "rpm"), 0o755)
  begin
    yield shim_dir, log
  ensure
    FileUtils.rm_r(shim_dir)
  end
end

describe "dnf repo cache refresh - ansible's silent gpgkey import (issue 2307)" do
  it "refreshes the cache like ansible's update_cache_only: no key prompt to answer" do
    with_dnf_key_prompt_shims do |shim_dir, log|
      result = PluginSpecHelper.run("dnf", {"update_cache" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}", "KRIKRI_PROMPT_LOG" => log})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Cache updated")
      File.read(log).split("\n").reject(&.empty?).must_equal(["-y makecache"])
    end
  end

  it "still reports ok for a package: removal whose fill_sack probe loads that repo" do
    with_dnf_key_prompt_shims do |shim_dir, log|
      result = PluginSpecHelper.run("package",
        {"name" => "[\"netdata-repo\",\"netdata-repo-edge\"]", "state" => "absent", "use" => "dnf"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}", "KRIKRI_PROMPT_LOG" => log})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      # The fill_sack probe is an expiry-honouring metadata load rather
      # than a refresh (issue #2393), and needs `-y` for this same import.
      calls = File.read(log).split("\n").reject(&.empty?)
      calls.count("-y repoquery --whatprovides #{Krikri::PluginHelpers::RepoCacheRefresh::METADATA_PROBE_PATH}").must_equal(1)
      calls.includes?("makecache").must_equal(false)
    end
  end

  it "passes -y to the yum half of a host that has no dnf" do
    with_dnf_key_prompt_shims(with_dnf: false) do |shim_dir, log|
      result = PluginSpecHelper.run("package",
        {"name" => "netdata-repo", "state" => "absent", "use" => "yum"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}", "KRIKRI_PROMPT_LOG" => log})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      calls = File.read(log).split("\n").reject(&.empty?)
      calls.count("-y repoquery --whatprovides #{Krikri::PluginHelpers::RepoCacheRefresh::METADATA_PROBE_PATH}").must_equal(1)
      calls.includes?("makecache").must_equal(false)
    end
  end
end
