require "../minitest_helper"
require "file_utils"
require "http/server"
require "json"

# Issue #2474 (kevincoakley.postgres, round29946675, rocky, --check): the
# role's first RedHat task is `yum: {name: <pgdg release rpm URL>, state:
# present, disable_gpg_check: true}`, and the round's check phase runs on the
# host its own cold run converged - that release rpm is installed AND its
# pgdg-common repo cannot download repomd.xml. Real's dnf module
# fetch_file()s the URL, hands the LOCAL file to base.add_remote_rpms, and
# only after base.fill_sack() has loaded every enabled repo's metadata
# resolves it to dnf's empty transaction - so --check fatal'd inside that
# metadata load. This engine's check mode classified the file as an
# already-installed no-op and never invoked dnf at all: ok, and the play went
# on into three tasks real never reached.
#
# Live-verified on a rockylinux:9 container (ansible-core 2.21.6, a dead
# pgdg-common repo file with an installed release rpm) for
# `yum: {name: /tmp/rpms/tree-1.8.0-10.el9.x86_64.rpm, state: present}`:
#   real --check -> fatal: {"changed": false, "msg": "Failed to download
#       metadata for repo 'pgdg-common': Cannot download repomd.xml: Cannot
#       download repodata/repomd.xml: All mirrors were tried", "rc": 1,
#       "results": []}
#   krikri (before this fix) -> ok
# On the same container with the repo file removed, real --check is the ok
# no-op (msg "Nothing to do", results ["Installed <file>"]) - the issue #781
# shape this must keep.
#
# dnf/rpm are not on the spec host; everything runs against shimmed binaries
# on PATH through the plugin's _environment, so no process-wide ENV mutation
# is involved and no serial! is needed.
private def with_yum2474_shims(installed : Bool, metadata_err : String, &)
  bin_dir = File.join(Dir.tempdir, "krikri-yum2474-#{Random.rand(1_000_000)}")
  rpm_log = File.join(bin_dir, "rpm.log")
  dnf_log = File.join(bin_dir, "dnf.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_RPM_LOG:?}"
    if [ "$1" = "-qp" ]; then
      printf '%s\n' "${KRIKRI_RPM_FILE_NEVRA:-}"
      exit 0
    fi
    [ "${KRIKRI_RPM_INSTALLED:-no}" = "yes" ] && exit 0
    exit 1
    SH

  pkg_shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    case " $* " in
      *" repoquery "*)
        # The fill_sack metadata load: `dnf -y repoquery --whatprovides
        # /krikri-metadata-probe`. Only the repo load itself can fail.
        if [ -n "${KRIKRI_DNF_METADATA_ERR:-}" ]; then
          printf '%b' "${KRIKRI_DNF_METADATA_ERR}" >&2
          exit 1
        fi
        exit 0
        ;;
    esac
    echo "Nothing to do"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), pkg_shim)
  File.write(File.join(bin_dir, "yum"), pkg_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                    => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_RPM_LOG"          => rpm_log,
    "KRIKRI_DNF_LOG"          => dnf_log,
    "KRIKRI_RPM_FILE_NEVRA"   => "tree-1.8.0-10.el9.x86_64",
    "KRIKRI_RPM_INSTALLED"    => installed ? "yes" : "no",
    "KRIKRI_DNF_METADATA_ERR" => metadata_err,
  }.to_json
  yield env, dnf_log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

private YUM2474_METADATA_ERR = "Errors during downloading metadata for repository 'pgdg-common':\n" \
                               "  - Curl error (7): Couldn't connect to server for http://127.0.0.1:1/pgdg/reporpms/repodata/repomd.xml " \
                               "[Failed to connect to 127.0.0.1 port 1: Connection refused]\n" \
                               "Error: Failed to download metadata for repo 'pgdg-common': " \
                               "Cannot download repomd.xml: Cannot download repodata/repomd.xml: All mirrors were tried\n"

private YUM2474_METADATA_MSG = "Failed to download metadata for repo 'pgdg-common': " \
                               "Cannot download repomd.xml: Cannot download repodata/repomd.xml: All mirrors were tried"

# The issue's own shape: `yum:` installing an rpm file whose header NEVRA the
# host already has, under --check, with a repo whose repodata cannot load.
describe "yum plugin - check mode still loads repo metadata for an installed rpm file (issue 2474)" do
  it "fails with libdnf's metadata msg where real --check fatal'd" do
    with_yum2474_shims(true, YUM2474_METADATA_ERR) do |env, dnf_log|
      rpm = PluginSpecHelper.tmp_path("tree-1.8.0-10.el9.x86_64.rpm")
      File.write(rpm, "not a real rpm - the shims never parse it")
      result = PluginSpecHelper.run("yum", {
        "name"                => rpm,
        "state"               => "present",
        "disable_gpg_check"   => "true",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(YUM2474_METADATA_MSG)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      # The verdict came from the metadata load, not from a transaction.
      File.read_lines(dnf_log).any?(&.starts_with?("-y repoquery --whatprovides")).must_equal(true)
      File.read_lines(dnf_log).any?(&.starts_with?("install")).must_equal(false)
    end
  end

  it "keeps the ok no-op when every enabled repo's metadata loads" do
    with_yum2474_shims(true, "") do |env, _dnf_log|
      rpm = PluginSpecHelper.tmp_path("tree-1.8.0-10.el9.x86_64.rpm")
      File.write(rpm, "not a real rpm - the shims never parse it")
      result = PluginSpecHelper.run("yum", {
        "name"                => rpm,
        "state"               => "present",
        "disable_gpg_check"   => "true",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["failed"]?.try(&.as_bool).must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["rc"].as_i.must_equal(0)
    end
  end

  it "owes the same metadata load under state: latest, where a file spec is also a no-op" do
    with_yum2474_shims(true, YUM2474_METADATA_ERR) do |env, _dnf_log|
      rpm = PluginSpecHelper.tmp_path("tree-1.8.0-10.el9.x86_64.rpm")
      File.write(rpm, "not a real rpm - the shims never parse it")
      result = PluginSpecHelper.run("yum", {
        "name"                => rpm,
        "state"               => "latest",
        "disable_gpg_check"   => "true",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(YUM2474_METADATA_MSG)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "stages the URL first and reports the same metadata fatal for it" do
    server = HTTP::Server.new do |context|
      context.response.content_type = "application/x-rpm"
      context.response.print "krikri-spec-rpm"
    end
    address = server.bind_tcp("127.0.0.1", 0)
    done = Channel(Nil).new
    spawn do
      server.listen
      done.send(nil)
    end
    begin
      url = "http://127.0.0.1:#{address.port}/pgdg-redhat-repo-latest.noarch.rpm"
      with_yum2474_shims(true, YUM2474_METADATA_ERR) do |env, _dnf_log|
        result = PluginSpecHelper.run("yum", {
          "name"                => url,
          "state"               => "present",
          "disable_gpg_check"   => "true",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(YUM2474_METADATA_MSG)
        result["rc"].as_i.must_equal(1)
        result["results"].as_a.must_equal([] of JSON::Any)
      end
    ensure
      server.close
      done.receive
    end
  end
end
