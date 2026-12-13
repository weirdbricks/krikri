require "../minitest_helper"
require "file_utils"
require "http/server"
require "json"

# Issue #1973 (ihmels.rpmfusion_repo, round29930900, rocky, --check): the
# role installs RPM Fusion's release repositories as URL specs
# (`ansible.builtin.package: {name: "{{ rpmfusion_repo_free_repo_url }}",
# state: present}`), and the round's check phase re-runs the host the
# role's own cold/warm phases already converged - the rpmfusion-release
# rpms are installed by then. Real's dnf module fetch_file()s the URL,
# hands the LOCAL file to the transaction, and resolves it to the EMPTY
# one, so `ansible-playbook --check` says ok; this engine's check-mode
# plan classified every URL spec as "would install" and said changed.
# Live-verified on a rockylinux:9 container (ansible-core 2.21.6), the
# issue's own URL:
#   converged host, --check -> ok: {"changed": false, "msg": "Nothing
#       to do", "rc": 0, "results": ["Installed /root/.ansible/tmp/
#       ansible-tmp-.../rpmfusion-free-release-9.noarch<rand>.rpm"]}
#   fresh host, --check     -> changed: ... "results": ["Installed
#       <fetch temp path>", "Installed: <nevra>", ...]
# The rpm shim answers for http(s)/ftp specs the way real rpm does -
# it reads the header off the URL - and the download itself comes from a
# local server (with_package1973_url), because the engine stages a `://`
# name before any transaction. dnf/rpm are not on the spec host; everything
# runs against shimmed binaries on PATH through the plugin's _environment,
# so no process-wide ENV mutation is involved and no serial! is needed.
private def with_package1973_shims(
  installed : Array(String),
  url_nevra : String,
  install_out : String = "",
  install_rc : Int32 = 0,
  metadata_err : String = "",
  &
)
  bin_dir = File.join(Dir.tempdir, "krikri-pkg1973-#{Random.rand(1_000_000)}")
  url_log = File.join(bin_dir, "urls.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-'SH'
    #!/bin/sh
    if [ "$1" = "-qp" ]; then
      case "$4" in
        http://*|https://*|ftp://*)
          printf '%s\n' "$4" >> "${KRIKRI_RPM_URL_LOG:?}"
          printf '%s\n' "${KRIKRI_RPM_URL_NEVRA:-}"
          exit 0
          ;;
      esac
      [ -f "$4" ] || exit 1
      printf '%s\n' "${KRIKRI_RPM_URL_NEVRA:-}"
      exit 0
    fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    for pair in ${KRIKRI_RPM_INSTALLED:-}; do
      pkg="${pair%%=*}"; nevra="${pair#*=}"
      [ "$qarg" = "$pkg" ] && { printf '%s\n' "$nevra"; exit 0; }
    done
    exit 1
    SH

  dnf_shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    [ "$1" = "-y" ] && shift
    case "$1" in
      makecache|repoquery)
        # The fill_sack metadata load (issue #2474), which runs before any
        # resolve: only the repo load itself can fail.
        if [ -n "${KRIKRI_DNF_METADATA_ERR:-}" ]; then
          printf '%b' "${KRIKRI_DNF_METADATA_ERR}" >&2
          exit 1
        fi
        exit 0
        ;;
      install|upgrade)
        if [ -n "${KRIKRI_DNF_INSTALL_OUT:-}" ]; then
          printf '%b' "${KRIKRI_DNF_INSTALL_OUT:-}"
          exit "${KRIKRI_DNF_INSTALL_RC:-0}"
        fi
        case " $* " in
          *" --assumeno "*)
            # The check-mode resolve probe's --assumeno stands in for
            # real's check-mode stop: a goal with work to do aborts at
            # the confirmation prompt ("Operation aborted.", rc 1).
            echo "Operation aborted."
            exit 1
            ;;
        esac
        ;;
    esac
    echo "Nothing to do"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), dnf_shim)
  File.write(File.join(bin_dir, "yum"), dnf_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                    => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG"          => File.join(bin_dir, "calls.log"),
    "KRIKRI_RPM_URL_LOG"      => url_log,
    "KRIKRI_RPM_INSTALLED"    => installed.join(" "),
    "KRIKRI_RPM_URL_NEVRA"    => url_nevra,
    "KRIKRI_DNF_INSTALL_OUT"  => install_out,
    "KRIKRI_DNF_INSTALL_RC"   => install_rc.to_s,
    "KRIKRI_DNF_METADATA_ERR" => metadata_err,
  }.to_json
  yield env, url_log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

# `package:` fetches a `://` name itself before any transaction (the dnf
# module's fetch_file), so the spec serves the rpm it names: the verdict
# still comes from the shims, the bytes never matter.
private def with_package1973_url(&)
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
    yield "http://127.0.0.1:#{address.port}/rpmfusion-free-release-9.noarch.rpm"
  ensure
    server.close
    done.receive
  end
end

describe "package plugin - check mode resolves a fetched URL rpm against the installed set (issue 1973)" do
  it "present for an already-installed URL rpm is the no-op ok, not changed" do
    with_package1973_url do |url|
      with_package1973_shims(
        ["rpmfusion-free-release-9-1.noarch=rpmfusion-free-release-9-1.noarch"],
        "rpmfusion-free-release-9-1.noarch") do |env, url_log|
        result = PluginSpecHelper.run("package", {
          "name"                => url,
          "state"               => "present",
          "use"                 => "dnf",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        result["failed"]?.try(&.as_bool).must_be_nil
        result.as_h.keys.must_equal(["msg", "changed", "results", "rc"])
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("Nothing to do")
        # Real's results entry for a fetched URL names its random fetch temp
        # path, which this engine does not invent (see the file plan's own
        # comment); the verdict and the msg are what the round compares.
        result["results"].as_a.must_equal([] of JSON::Any)
        result["rc"].as_i.must_equal(0)
        # The verdict came from the URL's own header, not from a name lookup.
        File.read_lines(url_log).must_equal([url])
      end
    end
  end

  it "latest for an already-installed URL rpm is the same no-op ok" do
    with_package1973_url do |url|
      with_package1973_shims(
        ["rpmfusion-free-release-9-1.noarch=rpmfusion-free-release-9-1.noarch"],
        "rpmfusion-free-release-9-1.noarch") do |env, _url_log|
        result = PluginSpecHelper.run("package", {
          "name"                => url,
          "state"               => "latest",
          "use"                 => "dnf",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("Nothing to do")
        result["results"].as_a.must_equal([] of JSON::Any)
        result["rc"].as_i.must_equal(0)
      end
    end
  end

  it "present for a URL rpm this host does not have still reports the would-install shape" do
    with_package1973_url do |url|
      with_package1973_shims([] of String, "rpmfusion-free-release-9-1.noarch") do |env, _url_log|
        result = PluginSpecHelper.run("package", {
          "name"                => url,
          "state"               => "present",
          "use"                 => "dnf",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        result["changed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Check mode: No changes made, but would have if not in check mode")
        result["results"].as_a.map(&.as_s).must_equal(["Installed: #{url}"])
        result["rc"].as_i.must_equal(0)
      end
    end
  end
end

private PACKAGE2474_METADATA_ERR = "Errors during downloading metadata for repository 'pgdg-common':\n" \
                                   "  - Curl error (7): Couldn't connect to server for http://127.0.0.1:1/pgdg/reporpms/repodata/repomd.xml " \
                                   "[Failed to connect to 127.0.0.1 port 1: Connection refused]\n" \
                                   "Error: Failed to download metadata for repo 'pgdg-common': " \
                                   "Cannot download repomd.xml: Cannot download repodata/repomd.xml: All mirrors were tried\n"

private PACKAGE2474_METADATA_MSG = "Failed to download metadata for repo 'pgdg-common': " \
                                   "Cannot download repomd.xml: Cannot download repodata/repomd.xml: All mirrors were tried"

# Issue #2474 (kevincoakley.postgres, --check on a converged host): the
# `package:` dnf backend had the same hole as the dnf:/yum: plugins - a
# URL/file spec whose own header NEVRA is installed dropped out of the
# check-mode plan without the fill_sack metadata load real's dnf module runs
# first, so a role whose own release repo cannot download repomd.xml fatal'd
# on real ansible-playbook --check and read ok here. The real-host
# transcript is in yum_check_mode_installed_file_metadata_test.cr's header.
describe "package plugin - check mode still loads repo metadata for an installed rpm file (issue 2474)" do
  it "fails with libdnf's metadata msg where real --check fatal'd" do
    with_package1973_url do |url|
      with_package1973_shims(
        ["rpmfusion-free-release-9-1.noarch=rpmfusion-free-release-9-1.noarch"],
        "rpmfusion-free-release-9-1.noarch",
        metadata_err: PACKAGE2474_METADATA_ERR) do |env, _url_log|
        result = PluginSpecHelper.run("package", {
          "name"                => url,
          "state"               => "present",
          "use"                 => "dnf",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal(PACKAGE2474_METADATA_MSG)
        result["rc"].as_i.must_equal(1)
        result["results"].as_a.must_equal([] of JSON::Any)
      end
    end
  end
end
