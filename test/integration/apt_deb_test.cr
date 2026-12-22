require "../minitest_helper"
require "file_utils"
require "http/server"

# Regression spec for `apt`'s `deb:` handling (round900223,
# j91321.sysmon's "(Ubuntu) Download and install Microsoft repository
# from deb package" task): a deb: URL must be downloaded to a temp file
# first and the DOWNLOADED path (never the raw URL string) handed to the
# dpkg metadata read and the install - and the downloaded temp must live
# until that whole install finished. The old code's ensure-scoped delete
# around just the download removed the file before the very next
# `dpkg-deb -f`, failing every URL deb: with "dpkg-deb: error: failed to
# read archive ... No such file or directory". Ansible's own apt
# module (apt.py's `if '://' in p['deb']: fetch_file(...)`) downloads to
# a module-tmpdir temp registered with add_cleanup_file, i.e. removed
# only at module exit. The local-path deb: case must be completely
# untouched: no download step at all.
#
# Result-value pins come from the Ansible 2.19.11 podman-container oracle
# captures (apt_check_deb / apt_real_deb / apt_real_deb_again /
# apt_fail_deb_*): real install_deb runs `dpkg <options> -i <deb>`, its
# success exit is exit_json(changed=True, stdout=out, stderr=err,
# diff=parse_diff(out)) with NO diff-mode guard and NO msg, its
# already-installed exit is the bare (changed=False, stdout='',
# stderr='', diff='') with diff the EMPTY STRING, and its
# DebPackage-construction failures register "Unable to install package:
# <python-apt error>".

# Builds a real minimal .deb (real dpkg-deb control metadata, so the
# plugin's `dpkg-deb -f` read is genuinely executed, not shape-matched)
# plus a PATH shim dir: `dpkg` logs every invocation, delegates
# `--compare-versions` to the real /usr/bin/dpkg (Debian-version
# ordering is not reimplemented in a shell shim) and simulates a
# successful `-i` install; `dpkg-query` answers with an optional
# pre-set status-line set, which drives BOTH installed-status probes -
# the deb's own name/version idempotency check and the dependency
# resolver's; `apt-cache` answers `policy <name>` with a
# "Candidate: 1.0" line for a configurable name list (nothing for any
# other name = an unknown name), "Candidate: (none)" for a configurable
# purely-virtual name list, and `showpkg <name>` with a Reverse Provides
# list ("name:provider1,provider2" entries) for the provider walks; `apt-get` logs, prints optional
# stdout/stderr and exits with a configurable code. Real /usr/bin
# binaries stay reachable behind the shim dir, so `dpkg-deb -f` runs
# for real against the fixture. Yields the `_environment` JSON param,
# the fixture path, the dpkg call log and the
# apt-get call log.
private def with_deb_fixture_shims(dpkg_install_exit : Int32 = 0,
                                   depends : String? = nil, recommends : String? = nil,
                                   dpkg_query_lines : String? = nil, apt_candidate_names : String? = nil,
                                   apt_virtual_names : String? = nil, apt_provides : String? = nil,
                                   apt_get_exit : Int32 = 0, apt_get_stdout : String = "", apt_get_stderr : String = "",
                                   architecture : String = "all", conflicts : String? = nil,
                                   replaces : String? = nil, provides : String? = nil, breaks : String? = nil,
                                   dpkg_status_db : String? = nil, dpkg_native_arch : String? = nil,
                                   dpkg_foreign_archs : String? = nil, &)
  dir = File.join(Dir.tempdir, "krikri-apt-deb-#{Random.rand(1_000_000)}")
  shims = File.join(dir, "shims")
  FileUtils.mkdir_p(File.join(dir, "pkg", "DEBIAN"))
  FileUtils.mkdir_p(shims)
  fixture = File.join(dir, "krikri-spec-deb_1.0_all.deb")
  dpkg_log = File.join(dir, "dpkg.log")
  apt_log = File.join(dir, "apt.log")

  control = "Package: krikri-spec-deb\nVersion: 1.0\nArchitecture: #{architecture}\n" \
            "Maintainer: spec <spec@local>\nDescription: krikri apt deb spec fixture\n"
  control += "Depends: #{depends}\n" if depends
  control += "Recommends: #{recommends}\n" if recommends
  control += "Conflicts: #{conflicts}\n" if conflicts
  control += "Replaces: #{replaces}\n" if replaces
  control += "Provides: #{provides}\n" if provides
  control += "Breaks: #{breaks}\n" if breaks
  File.write(File.join(dir, "pkg", "DEBIAN", "control"), control)
  build = Process.run("dpkg-deb", ["--build", "--root-owner-group", File.join(dir, "pkg"), fixture],
    output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
  raise "dpkg-deb --build failed for the spec fixture" unless build.success?

  File.write(File.join(shims, "dpkg"), <<-SHIM)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_DPKG_CALLS"
    case "$1" in
      --compare-versions)
        exec /usr/bin/dpkg "$@"
        ;;
      --print-foreign-architectures)
        if [ -n "$KRIKRI_DPKG_FOREIGN_ARCHS" ]; then
          printf '%s\n' "$KRIKRI_DPKG_FOREIGN_ARCHS"
          exit 0
        fi
        exec /usr/bin/dpkg "$@"
        ;;
      --print-architecture)
        if [ -n "$KRIKRI_DPKG_NATIVE_ARCH" ]; then
          echo "$KRIKRI_DPKG_NATIVE_ARCH"
          exit 0
        fi
        exec /usr/bin/dpkg "$@"
        ;;
    esac
    echo "Selecting previously unselected package krikri-spec-deb."
    echo "(Reading database ... 1 files and directories currently installed.)"
    echo "Preparing to unpack .../krikri-spec-deb_1.0_all.deb ..."
    echo "Unpacking krikri-spec-deb (1.0) ..."
    echo "Setting up krikri-spec-deb (1.0) ..."
    exit "$KRIKRI_DPKG_INSTALL_EXIT"
    SHIM
  File.write(File.join(shims, "dpkg-query"), <<-SHIM)
    #!/bin/sh
    case "$2" in
      *'${Conflicts}'*)
        if [ -n "$KRIKRI_DPKG_STATUS_DB" ]; then
          printf '%s\n' "$KRIKRI_DPKG_STATUS_DB"
        fi
        exit 0
        ;;
    esac
    if [ -n "$KRIKRI_DPKG_QUERY_LINES" ]; then
      printf '%s\n' "$KRIKRI_DPKG_QUERY_LINES"
    fi
    exit 0
    SHIM
  File.write(File.join(shims, "apt-cache"), <<-SHIM)
    #!/bin/sh
    if [ "$1" = "showpkg" ]; then
      for n in $KRIKRI_APT_PROVIDES; do
        name="${n%%:*}"
        if [ "$name" = "$2" ]; then
          echo "Package: $2"
          echo "Versions: "
          echo ""
          echo "Reverse Provides: "
          rest="${n#*:}"
          oldIFS="$IFS"; IFS=","
          for p in $rest; do echo "$p"; done
          IFS="$oldIFS"
        fi
      done
      exit 0
    fi
    for n in $KRIKRI_APT_VIRTUAL_NAMES; do
      if [ "$n" = "$2" ]; then
        echo "$2:"
        echo "  Installed: (none)"
        echo "  Candidate: (none)"
        echo "  Version table:"
      fi
    done
    for n in $KRIKRI_APT_CANDIDATE_NAMES; do
      if [ "$n" = "$2" ]; then
        echo "$2:"
        echo "  Installed: (none)"
        echo "  Candidate: 1.0"
        echo "  Version table:"
        echo "     1.0 500"
      fi
    done
    exit 0
    SHIM
  File.write(File.join(shims, "apt-get"), <<-SHIM)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_APT_CALLS"
    if [ -n "$KRIKRI_APT_GET_STDOUT" ]; then
      printf '%s\n' "$KRIKRI_APT_GET_STDOUT"
    fi
    if [ -n "$KRIKRI_APT_GET_STDERR" ]; then
      printf '%s\n' "$KRIKRI_APT_GET_STDERR" >&2
    fi
    exit "$KRIKRI_APT_GET_EXIT"
    SHIM
  File.write(File.join(shims, "apt-mark"), <<-SHIM)
    #!/bin/sh
    echo "$@" >> "#{dir}/apt-mark.log"
    exit 0
    SHIM
  File.chmod(File.join(shims, "dpkg"), 0o755)
  File.chmod(File.join(shims, "dpkg-query"), 0o755)
  File.chmod(File.join(shims, "apt-cache"), 0o755)
  File.chmod(File.join(shims, "apt-get"), 0o755)
  File.chmod(File.join(shims, "apt-mark"), 0o755)

  env = {
    "PATH"                       => "#{shims}:/usr/bin:/bin",
    "KRIKRI_DPKG_CALLS"          => dpkg_log,
    "KRIKRI_APT_CALLS"           => apt_log,
    "KRIKRI_DPKG_INSTALL_EXIT"   => dpkg_install_exit.to_s,
    "KRIKRI_DPKG_QUERY_LINES"    => dpkg_query_lines.to_s,
    "KRIKRI_APT_CANDIDATE_NAMES" => apt_candidate_names.to_s,
    "KRIKRI_APT_VIRTUAL_NAMES"   => apt_virtual_names.to_s,
    "KRIKRI_APT_PROVIDES"        => apt_provides.to_s,
    "KRIKRI_APT_GET_EXIT"        => apt_get_exit.to_s,
    "KRIKRI_APT_GET_STDOUT"      => apt_get_stdout,
    "KRIKRI_APT_GET_STDERR"      => apt_get_stderr,
    "KRIKRI_DPKG_STATUS_DB"      => dpkg_status_db.to_s,
    "KRIKRI_DPKG_NATIVE_ARCH"    => dpkg_native_arch.to_s,
    "KRIKRI_DPKG_FOREIGN_ARCHS"  => dpkg_foreign_archs.to_s,
  }.to_json
  yield env, fixture, dpkg_log, apt_log
ensure
  FileUtils.rm_rf(dir) if dir
end

# Reference-type request counter: a plain `Atomic(Int32)` is a struct in
# current Crystal, so the server handler's closure and the yielded value
# would each hold their own copy and the count would never be shared.
private class DebServerRequestCounter
  getter count = 0

  @mutex = Mutex.new

  def increment
    @mutex.synchronize { @count += 1 }
  end
end

# Stands in for the network on 127.0.0.1: serves the fixture .deb bytes
# for the success path, or a caller-chosen HTTP status for the failure
# path. The download runs inside the plugin's own process (no curl shim
# involved anymore), so a real local HTTP server is the only faithful
# stand-in - yields the URL to fetch and the request counter.
private def with_local_deb_server(fixture : String, status_code : Int32 = 200, &)
  requests = DebServerRequestCounter.new
  server = HTTP::Server.new do |context|
    requests.increment
    if status_code == 200
      context.response.content_type = "application/vnd.debian.binary-package"
      File.open(fixture) { |io| IO.copy(io, context.response) }
    else
      context.response.status_code = status_code
    end
  end
  address = server.bind_tcp("127.0.0.1", 0)
  done = Channel(Nil).new
  spawn do
    server.listen
    done.send(nil)
  end
  begin
    yield "http://127.0.0.1:#{address.port}/krikri-spec-deb_1.0_all.deb", requests
  ensure
    server.close
    done.receive
  end
end

describe "apt plugin deb: URL download-then-install" do
  it "downloads a deb: URL first and installs the downloaded temp path via dpkg -i" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      with_local_deb_server(fixture) do |url, requests|
        result = PluginSpecHelper.run("apt", {
          "deb"               => url,
          "state"             => "present",
          "_environment"      => env,
          "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        # Ansible's deb exits carry NO msg key (the old "Installed ..." msg
        # was this engine's invention).
        result["msg"]?.must_be_nil
        result["stdout"].as_s.must_include("Setting up krikri-spec-deb (1.0)")
        # Real install_deb applies parse_diff with NO diff-mode guard.
        result["diff"].as_h["prepared"].as_s.must_include("Setting up")

        # The download step ran, against the URL, exactly once.
        requests.count.must_equal(1)

        # The install consumed a private /tmp staging file, not the URL -
        # and one that still existed when dpkg-deb -f read it (the old
        # ensure-scoped delete removed it before that read, which is the
        # exact regression here). Real dpkg-deb -f succeeded above (the
        # fixture's Package: krikri-spec-deb metadata drove the idempotency
        # probe), and the install itself went through Ansible's
        # `dpkg <options> -i <deb>` shape.
        dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
        install_calls = dpkg_calls.select(&.includes?(" -i "))
        install_calls.size.must_equal(1)
        install_line = install_calls.first
        install_line.must_include("--force-confdef --force-confold")
        install_line.wont_include(url)
        temp_path = install_line.split(" ").last
        temp_path.starts_with?(File.join(Dir.tempdir, "krikri-spec-deb_1.0_all")).must_equal(true)
        # Command-line apt-get/dpkg refuse non-.deb files with "Unsupported
        # file ... given on commandline" (python-apt, which Ansible
        # uses, never sees the filename, so only our own path was broken).
        temp_path.ends_with?(".deb").must_equal(true)
        # Ansible's add_cleanup_file semantics: the temp is removed
        # at module exit, not before the install.
        File.exists?(temp_path).must_equal(false)
        # The apt-get dependency fallback never ran for a dep-free deb.
        File.exists?(apt_log).must_equal(false)
      end
    end
  end

  it "copies a file:// deb: URL before installing, like fetch_file (issue #3050)" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      url = "file://#{fixture}"
      result = PluginSpecHelper.run("apt", {
        "deb"               => url,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"]?.must_be_nil
      result["stdout"].as_s.must_include("Setting up krikri-spec-deb (1.0)")

      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      install_calls = dpkg_calls.select(&.includes?(" -i "))
      install_calls.size.must_equal(1)
      install_calls.first.wont_include(url)
      install_calls.first.split(" ").last.ends_with?(".deb").must_equal(true)
      File.exists?(apt_log).must_equal(false)
    end
  end

  it "reports fetch_file's download error for a missing file:// deb: URL" do
    missing = "#{File.tempname("krikri-spec-missing")}.deb"
    result = PluginSpecHelper.run("apt", {
      "deb"   => "file://#{missing}",
      "state" => "present",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failure downloading file://#{missing}, Request failed: <urlopen error [Errno 2] No such file or directory: '#{missing}'>")
  end

  it "downloads a deb: URL in check mode too, then installs it with dpkg --simulate (issue #1434)" do
    # Ansible's main() fetches the deb URL before install_deb with no
    # check_mode guard, so a --check run reads the downloaded control
    # metadata and gets as far as `dpkg --simulate -i`. The old engine
    # skipped the fetch under --check and handed the raw URL to the
    # metadata read, failing every check-mode deb: URL with
    # "Unable to install package: E:Could not open file <url> - open (2:
    # No such file or directory)" while Ansible reported its --simulate
    # result (mahdi22.puppet_agent's "Install Repo for Puppet 6" task).
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      with_local_deb_server(fixture) do |url, requests|
        result = PluginSpecHelper.run("apt", {
          "deb"                 => url,
          "state"               => "present",
          "_environment"        => env,
          "_ansible_check_mode" => "true",
          "_policy_rc_d_path"   => File.join(File.dirname(fixture), "policy-rc.d"),
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        requests.count.must_equal(1)

        dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
        install_calls = dpkg_calls.select(&.includes?(" -i "))
        install_calls.size.must_equal(1)
        install_calls.first.must_include("--simulate")
        install_calls.first.wont_include(url)
        File.exists?(apt_log).must_equal(false)
      end
    end
  end

  it "reports ok in check mode when the URL deb's package is already installed (issue #1434)" do
    with_deb_fixture_shims(dpkg_query_lines: "ii 1.0 krikri-spec-deb") do |env, fixture, dpkg_log, _apt_log|
      with_local_deb_server(fixture) do |url, requests|
        result = PluginSpecHelper.run("apt", {
          "deb"                 => url,
          "state"               => "present",
          "_environment"        => env,
          "_ansible_check_mode" => "true",
          "_policy_rc_d_path"   => File.join(File.dirname(fixture), "policy-rc.d"),
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"]?.must_be_nil
        requests.count.must_equal(1)
        dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
        dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
      end
    end
  end

  it "fails with the download error when the URL fetch fails" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      with_local_deb_server(fixture, status_code: 404) do |url, requests|
        result = PluginSpecHelper.run("apt", {
          "deb"               => url,
          "state"             => "present",
          "_environment"      => env,
          "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
        })

        result["failed"].as_bool.must_equal(true)
        # fetch_url's HTTPError text, interpolated by fetch_file into
        # "Failure downloading <url>, <msg>" - the old engine surfaced
        # curl's own "The requested URL returned error: 404" wording here.
        result["msg"].as_s.must_equal("Failure downloading #{url}, HTTP Error 404: Not Found")
        requests.count.must_equal(1)
        # Nothing reached dpkg.
        File.exists?(dpkg_log).must_equal(false)
        File.exists?(apt_log).must_equal(false)
      end
    end
  end

  it "installs a local-path deb: unchanged, with no download step" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, _apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"]?.must_be_nil

      # No download for a local file: the install consumes the given
      # path verbatim through dpkg -i.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      install_calls = dpkg_calls.select(&.includes?(" -i "))
      install_calls.size.must_equal(1)
      install_calls.first.must_include(fixture)
    end
  end

  it "skips the install when the deb's own name/version is already installed" do
    with_deb_fixture_shims(dpkg_query_lines: "ii 1.0 krikri-spec-deb") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"]?.must_be_nil
      # Ansible's already-installed deb exit: empty stdout/stderr and diff
      # as the EMPTY STRING (retvals.get('diff', '')).
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["diff"].as_s.must_equal("")
      # Only the metadata + idempotency probes ran - no install, no
      # apt-get fallback.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
      File.exists?(apt_log).must_equal(false)
    end
  end

  it "skips the install when the deb's package is installed under a hold selection (issue #413)" do
    # `dpkg --set-selections '<pkg> hold'` - what dpkg_selections does, and
    # what andrewmackett.splunk_common's "pin splunk version" task runs
    # right after its "install splunk from deb" - leaves dpkg's
    # Status-Abbrev "hi": DESIRED hold, STATE installed. Ansible asks
    # python-apt's `Package.installed`, which reads only the STATE, so its
    # warm rerun of the deb task is changed=False. Reading the whole "ii"
    # pair instead made every rerun of a pinned package reinstall it: the
    # changed then also un-pinned it for the following task, satisfied a
    # `when: <task>.changed` touch, and fired a restart handler real
    # ansible never notified (the #413 round's exit 2 vs ansible's 0).
    with_deb_fixture_shims(dpkg_query_lines: "hi 1.0 krikri-spec-deb") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"]?.must_be_nil
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["diff"].as_s.must_equal("")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
      File.exists?(apt_log).must_equal(false)
    end
  end

  it "registers Ansible's dpkg failure shape when a dep-free deb's dpkg -i fails (no apt-get fallback)" do
    # Real install_deb never falls back to `apt-get install <deb>`: the
    # dependency pre-install goes through install() BEFORE the dpkg run,
    # so a deb with no dependency fields whose dpkg -i fails (e.g. a
    # failing preinst script) fails with the dpkg failure shape directly.
    with_deb_fixture_shims(dpkg_install_exit: 1) do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("dpkg --force-confdef --force-confold -i #{fixture} failed")
      # dpkg -i ran exactly once and apt-get never ran - the dependency
      # pre-install has nothing to do when the deb declares no Depends.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
      File.exists?(apt_log).must_equal(false)
    end
  end

  it "carries stdout_lines/stderr_lines on the dpkg failure result like Ansible's fail_json" do
    # basic.py's _return_formatted derives the <key>_lines companions for
    # every fail_json that carries stdout/stderr, so real ansible's fatal
    # dump for a failing `dpkg -i` shows them (dimMaryanto93.opensearch,
    # issue #861: krikri's fatal line lacked both keys entirely - the
    # registered var was fine, the fatal dump renders the raw result).
    with_deb_fixture_shims(dpkg_install_exit: 1) do |env, fixture, _, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["stdout_lines"].as_a.map(&.as_s).must_equal([
        "Selecting previously unselected package krikri-spec-deb.",
        "(Reading database ... 1 files and directories currently installed.)",
        "Preparing to unpack .../krikri-spec-deb_1.0_all.deb ...",
        "Unpacking krikri-spec-deb (1.0) ...",
        "Setting up krikri-spec-deb (1.0) ...",
      ])
      result["stderr_lines"].as_a.map(&.as_s).must_equal([] of String)
    end
  end

  it "registers Ansible's DebPackage-construction failure wording for a missing deb file" do
    result = PluginSpecHelper.run("apt", {
      "deb"   => "/tmp/krikri-spec-nosuch.deb",
      "state" => "present",
    })

    result["failed"].as_bool.must_equal(true)
    # python-apt's own open() error text, via Ansible's
    # "Unable to install package: <e>" fail_json.
    result["msg"].as_s.must_equal("Unable to install package: E:Could not open file /tmp/krikri-spec-nosuch.deb - open (2: No such file or directory)")
  end

  it "registers Ansible's DebPackage-construction failure wording for a non-archive file" do
    dir = File.join(Dir.tempdir, "krikri-apt-deb-bad-#{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(dir)
    begin
      bad = File.join(dir, "not-a-deb.deb")
      File.write(bad, "this is not a deb\n")
      result = PluginSpecHelper.run("apt", {
        "deb"   => bad,
        "state" => "present",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to install package: E:Invalid archive signature")
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end

# Regression spec for the round-1200xxx divergence (appsilon.r_language,
# JonasPammer/kso512.checkmk_server, Oefenweb.rstudio_server): real
# install_deb resolves the .deb's own Depends/Pre-Depends FIRST -
# missing dependencies go through install()'s apt-get machinery - and
# only then runs `dpkg <options> -i`. A bare dpkg -i cannot resolve
# dependencies and dies with "dependency problems prevent
# configuration", which is exactly what the old engine registered (the
# real roles' missing deps: libbz2-dev/traceroute/libssl-dev et al).
# The old `apt-get install <deb>` dpkg-failure fallback is gone - real
# install_deb has no such second chance.
describe "apt plugin deb: dependency pre-install" do
  it "pre-installs the deb's missing dependencies via apt-get, then runs dpkg -i" do
    with_deb_fixture_shims(depends: "dep-a, dep-b",
      dpkg_query_lines: "", apt_candidate_names: "dep-a dep-b",
      apt_get_stdout: "Setting up dep-a (1.0) ...") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"]?.must_be_nil

      # One apt-get install for BOTH missing deps in one shot, each spec
      # carrying install()'s resolved-candidate pin, before dpkg runs.
      apt_calls = File.exists?(apt_log) ? File.read_lines(apt_log) : [] of String
      apt_calls.size.must_equal(1)
      apt_calls.first.must_include("install")
      apt_calls.first.must_include("dep-a=1.0")
      apt_calls.first.must_include("dep-b=1.0")
      apt_calls.first.wont_include(fixture)

      # dpkg -i ran once, AFTER the deps install.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)

      # install_deb's merge: deps stdout first, dpkg stdout after.
      stdout = result["stdout"].as_s
      deps_idx = stdout.index("Setting up dep-a (1.0) ...")
      deb_idx = stdout.index("Setting up krikri-spec-deb (1.0)")
      flunk("expected deps output before dpkg output") unless deps_idx && deb_idx && deps_idx < deb_idx

      # retvals carried a diff with diff mode off -> the bare {} stays,
      # parse_diff of the dpkg output does NOT replace it here.
      result["diff"].as_h.size.must_equal(0)
    end
  end

  it "satisfies a versioned dependency from the already-installed package without touching apt-get" do
    with_deb_fixture_shims(depends: "dep-a (>= 1.0)",
      dpkg_query_lines: "ii 1.0 dep-a") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["stdout"].as_s.must_include("Setting up krikri-spec-deb (1.0)")
      File.exists?(apt_log).must_equal(false)
      # The satisfaction decision went through dpkg's own version ordering.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.any?(&.includes?("--compare-versions")).must_equal(true)
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "satisfies a versioned dependency from a hold-pinned package without touching apt-get" do
    # The same STATE-not-DESIRED rule the deb idempotency probe above
    # needs (issue #413): python-apt's check() asks whether the dependency
    # has an installed version, and an `apt-mark hold`/dpkg_selections pin
    # ("hi") does - so it never lands in missing_deps and no apt-get runs.
    with_deb_fixture_shims(depends: "dep-a (>= 1.0)",
      dpkg_query_lines: "hi 1.0 dep-a") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "picks the first installable alternative of an or-group dependency" do
    with_deb_fixture_shims(depends: "dep-a | dep-b",
      apt_candidate_names: "dep-a dep-b") do |env, fixture, _, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      apt_calls = File.exists?(apt_log) ? File.read_lines(apt_log) : [] of String
      apt_calls.size.must_equal(1)
      apt_calls.first.must_include("dep-a=1.0")
      apt_calls.first.wont_include("dep-b")
    end
  end

  it "satisfies a purely virtual dependency through the installed provider (checkmk libffi8ubuntu1)" do
    # round-1300024/1300039 checkmk_server: jammy's check-mk-raw Depends:
    # "libffi8ubuntu1" is purely virtual on the archive (only libffi8
    # (= 3.4.2-4) exists, Provides: libffi8ubuntu1) and libffi8 is
    # already installed on the base image. python-apt's
    # _is_or_group_satisfied answers satisfied through the installed
    # provider; the old engine (which only consulted installed names and
    # apt candidates) failed "Dependency is not satisfiable:
    # libffi8ubuntu1" while real ansible succeeded on the same host.
    with_deb_fixture_shims(depends: "libffi8ubuntu1",
      dpkg_query_lines: "ii 3.4.2-4 libffi8",
      apt_virtual_names: "libffi8ubuntu1",
      apt_provides: "libffi8ubuntu1:libffi8") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"]?.must_be_nil
      # The group is satisfied by the installed provider, so NOTHING is
      # pre-installed and the dpkg -i run goes straight through.
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "installs a purely virtual dependency's single provider when nothing provides it yet" do
    # _satisfy_or_group's provider path: a purely-virtual name with
    # EXACTLY ONE provider installs that provider (python-apt's "just
    # pick that, like apt" rule), still through install()'s machinery.
    with_deb_fixture_shims(depends: "kra-virt-a",
      apt_virtual_names: "kra-virt-a",
      apt_provides: "kra-virt-a:kra-provider",
      apt_candidate_names: "kra-provider") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      apt_calls = File.exists?(apt_log) ? File.read_lines(apt_log) : [] of String
      apt_calls.size.must_equal(1)
      apt_calls.first.must_include("kra-provider=1.0")
      apt_calls.first.wont_include("kra-virt-a")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "still fails with DebPackage's wording for a multi-provider virtual dependency nothing provides" do
    # python-apt's _satisfy_or_group skips a purely-virtual name with
    # MORE than one provider (no lone provider to auto-pick), so the
    # group fails check() with the same unsatisfiable wording.
    with_deb_fixture_shims(depends: "kra-virt-b",
      apt_virtual_names: "kra-virt-b",
      apt_provides: "kra-virt-b:kra-provider-1,kra-provider-2") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Dependency is not satisfiable: kra-virt-b\n")
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "fails with DebPackage's unsatisfiable-dependency wording before any install runs" do
    with_deb_fixture_shims(depends: "dep-x (>= 2.0)") do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      # python-apt's gettext string, trailing "\n" included; no
      # alternative has an apt candidate, so the group is unsatisfiable.
      result["msg"].as_s.must_equal("Dependency is not satisfiable: dep-x (>= 2.0)\n")
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "re-fails install()'s retvals when the dependency apt-get install fails" do
    with_deb_fixture_shims(depends: "dep-a",
      apt_candidate_names: "dep-a",
      apt_get_exit: 100, apt_get_stderr: "E: Unable to locate package dep-a") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      # install()'s own failure msg shape, re-failed by install_deb
      # (apt-get resolves through PATH, so the binary in the quoted cmd
      # is the shim's absolute path).
      result["msg"].as_s.must_include("' failed: E: Unable to locate package dep-a")
      result["msg"].as_s.must_include("install 'dep-a=1.0'")
      result["rc"].as_i.must_equal(100)
      # The re-failed retvals carry the _lines companions too (issue #861).
      result["stdout_lines"]?.try(&.as_a).wont_be_nil
      result["stderr_lines"]?.try(&.as_a).wont_be_nil
      # The dpkg run never happened - the deps install short-circuits it.
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "fails with DebPackage's later-version wording when the installed version is newer" do
    with_deb_fixture_shims(dpkg_query_lines: "ii 2.0 krikri-spec-deb") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("A later version is already installed")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "proceeds with the dpkg downgrade when force: releases the later-version gate" do
    with_deb_fixture_shims(dpkg_query_lines: "ii 2.0 krikri-spec-deb") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "force"             => "true",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      install_calls = dpkg_calls.select(&.includes?(" -i "))
      install_calls.size.must_equal(1)
      install_calls.first.must_include("--force-all")
    end
  end

  it "merges the deps and dpkg diffs through install_deb's prepared-append rule in diff mode" do
    with_deb_fixture_shims(depends: "dep-a",
      apt_candidate_names: "dep-a",
      apt_get_stdout: "Reading state information...\n1 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.\n") do |env, fixture, _, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_ansible_diff"     => "true",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      prepared = result["diff"].as_h["prepared"].as_s
      deps_idx = prepared.index("1 upgraded, 1 newly installed")
      deb_idx = prepared.index("Setting up krikri-spec-deb (1.0)")
      flunk("expected deps output before dpkg output") unless deps_idx && deb_idx && deps_idx < deb_idx
      # install_deb's own separator between the two prepared chunks.
      prepared.must_include("not upgraded.\n\nSelecting previously unselected package")
    end
  end
end

# Issue #3202: byte-for-byte parity audit of apt.py's install_deb().
describe "apt plugin deb: byte-parity fixes (issue 3202)" do
  it "splits a comma-separated deb list and runs one dpkg -i over every deb" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => "#{fixture},#{fixture}",
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      install_calls = dpkg_calls.select(&.includes?(" -i "))
      install_calls.size.must_equal(1)
      install_calls.first.scan(fixture).size.must_equal(2)
      File.exists?(apt_log).must_equal(false)
    end
  end

  it "resolves Recommends through the apt cache instead of whitespace-splitting the field" do
    with_deb_fixture_shims(recommends: "rec-a (>= 1.0), rec-b",
      dpkg_query_lines: "", apt_candidate_names: "rec-a rec-b",
      apt_get_stdout: "Setting up rec-a (1.0) ...") do |env, fixture, _, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"                => fixture,
        "state"              => "present",
        "install_recommends" => "true",
        "_environment"       => env,
        "_policy_rc_d_path"  => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      apt_calls = File.exists?(apt_log) ? File.read_lines(apt_log) : [] of String
      apt_calls.size.must_equal(1)
      apt_calls.first.must_include("rec-a=1.0")
      apt_calls.first.must_include("rec-b=1.0")
      apt_calls.first.wont_include("rec-a,")

      mark_log = File.join(File.dirname(fixture), "apt-mark.log")
      marks = File.exists?(mark_log) ? File.read_lines(mark_log) : [] of String
      marks.any? { |line| line.starts_with?("manual ") }.must_equal(true)
      marks.any? { |line| line.starts_with?("auto ") }.must_equal(true)
    end
  end

  it "reports python-apt's archive-construction wording for an archive without a control member" do
    with_deb_fixture_shims do |env, fixture, _, _|
      bad = File.join(File.dirname(fixture), "magic-only.deb")
      File.write(bad, "!<arch>\n")
      result = PluginSpecHelper.run("apt", {
        "deb"               => bad,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to install package: E:Internal error, could not locate member control.tar.{zstlz4gzxzbz2lzma}")
    end
  end

  it "reports python-apt's read-too-short wording for an empty deb file" do
    with_deb_fixture_shims do |env, fixture, _, _|
      empty = File.join(File.dirname(fixture), "empty.deb")
      File.write(empty, "")
      result = PluginSpecHelper.run("apt", {
        "deb"               => empty,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to install package: E:read, still have 8 to read but none left")
    end
  end

  it "accepts an odd-sized trailing ar member with its pad byte (issue 3219)" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, _|
      padded = File.join(File.dirname(fixture), "odd-padded.deb")
      extra_header = String.build do |io|
        io << "extra".ljust(16)
        io << "0".ljust(12)
        io << "0".ljust(6)
        io << "0".ljust(6)
        io << "100644".ljust(8)
        io << "1".ljust(10)
        io << "`\n"
      end
      File.open(padded, "wb") do |io|
        io.write(File.read(fixture).to_slice)
        io.write(extra_header.to_slice)
        io << "x\n"
      end
      result = PluginSpecHelper.run("apt", {
        "deb"               => padded,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "rejects a foreign-architecture deb with DebPackage.check()'s wording" do
    with_deb_fixture_shims(architecture: "mips64el") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Wrong architecture 'mips64el' -- Run dpkg --add-architecture to add it and update afterwards")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "fails a deb that conflicts with an installed package with DebPackage's wording" do
    with_deb_fixture_shims(conflicts: "hello", dpkg_query_lines: "ii 1.0 hello") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Conflicts with the installed package 'hello'")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "allows a conflict the deb replaces" do
    with_deb_fixture_shims(conflicts: "hello", replaces: "hello", dpkg_query_lines: "ii 1.0 hello") do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end
end

describe "apt plugin deb: ordering against cleanup (issue 3202)" do
  it "installs the deb before autoclean can exit the task" do
    with_deb_fixture_shims do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "autoclean"         => "true",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end
end

# Issue #3215: apt.py's install_deb() runs python-apt's
# DebPackage.check() on every deb:, whose check_breaks_existing_packages()
# half had no counterpart here - a deb that would break an already
# installed package sailed through to dpkg -i and reported changed where
# real ansible fails the task first. Wording below is pinned against
# Debian 13's python3-apt driven over a synthetic dpkg status database
# (apt.debfile.DebPackage(...).check() with Dir pointed at a fake root):
# relations print apt's normalized single-character spellings, an
# unversioned Conflicts prints a bare "( )", the conflicts-against-the-deb
# direction only fires for a deb built for the native architecture
# (python-apt matches the target's per-arch cache instance, which for a
# plain name is the native arch), and the deb's own Breaks: field is
# never consulted at all - dpkg enforces it at -i time, so that failure
# keeps the "dpkg ... failed" shape instead.
describe "apt plugin deb: existing-package breaks guard (issue 3215)" do
  it "fails a deb that breaks an installed package's versioned dependency" do
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb (= 0.9)\t"
    with_deb_fixture_shims(dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-spec-smc' dependency krikri-spec-deb (= 0.9)")
      result.as_h.keys.must_equal(["failed", "msg", "changed", "exception"])
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "prints apt's normalized single-character relation in the dependency break" do
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb (<< 0.5)\t"
    with_deb_fixture_shims(dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-spec-smc' dependency krikri-spec-deb (< 0.5)")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "does not trip the breaks guard on an unversioned dependency" do
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb\t"
    with_deb_fixture_shims(dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "fails a deb an installed package conflicts with, for a native-arch deb" do
    status_db = "ii\tkrikri-spec-mail\t\t\tkrikri-spec-deb (<< 2.0)"
    with_deb_fixture_shims(architecture: "amd64", dpkg_native_arch: "amd64", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-spec-mail' conflict: krikri-spec-deb (< 2.0)")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "never trips the conflicts break for an Architecture: all deb" do
    status_db = "ii\tkrikri-spec-mail\t\t\tkrikri-spec-deb (<< 2.0)"
    with_deb_fixture_shims(dpkg_native_arch: "amd64", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "prints a bare ( ) for an unversioned conflicts break" do
    status_db = "ii\tkrikri-spec-mail\t\t\tkrikri-spec-deb"
    with_deb_fixture_shims(architecture: "amd64", dpkg_native_arch: "amd64", dpkg_status_db: status_db) do |env, fixture, _dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-spec-mail' conflict: krikri-spec-deb ( )")
    end
  end

  it "fails a deb whose Provides an installed package conflicts with" do
    status_db = "ii\tkrikri-prov-consumer\t\t\tkrikri-spec-virt"
    with_deb_fixture_shims(provides: "krikri-spec-virt", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-prov-consumer' that conflict: 'krikri-spec-virt'. " +
        "But the '#{fixture}' provides it via: 'krikri-spec-virt'")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end

  it "ignores the deb's own Breaks field like python-apt does" do
    status_db = "ii\tkrikri-spec-victim\t\t\t"
    with_deb_fixture_shims(breaks: "krikri-spec-victim (<< 9.0)", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "force: passes a breaks failure straight to dpkg without the dependency pre-install" do
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb (= 0.9)\t"
    with_deb_fixture_shims(depends: "dep-a", apt_candidate_names: "dep-a", dpkg_status_db: status_db) do |env, fixture, dpkg_log, apt_log|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "force"             => "true",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      # DebPackage.check() stops at its first failing stage, so
      # missing_deps stays empty and install_deb's force: pass hands the
      # deb straight to dpkg -i: no apt dependency pre-install runs.
      File.exists?(apt_log).must_equal(false)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      install_calls = dpkg_calls.select(&.includes?(" -i "))
      install_calls.size.must_equal(1)
      install_calls.first.must_include("--force-all")
    end
  end

  it "never trips the dependency break for a foreign-arch deb on a plain-name dependency" do
    # python-apt's check() rewrites pkgname to "name:i386" for a
    # registered foreign architecture, so a plain "name" Depends never
    # matches it (live-verified: Depends: name (<< 2.0) with a
    # name_3.0_i386.deb stays ok).
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb (>= 2.0)\t"
    with_deb_fixture_shims(architecture: "i386", dpkg_native_arch: "amd64",
      dpkg_foreign_archs: "i386", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.count(&.includes?(" -i ")).must_equal(1)
    end
  end

  it "trips the dependency break for a foreign-arch deb on an arch-qualified dependency" do
    # ... and the qualified "name:i386" Depends does match, printing the
    # qualified name in the message (live-verified).
    status_db = "ii\tkrikri-spec-smc\t\tkrikri-spec-deb:i386 (>= 2.0)\t"
    with_deb_fixture_shims(architecture: "i386", dpkg_native_arch: "amd64",
      dpkg_foreign_archs: "i386", dpkg_status_db: status_db) do |env, fixture, dpkg_log, _|
      result = PluginSpecHelper.run("apt", {
        "deb"               => fixture,
        "state"             => "present",
        "_environment"      => env,
        "_policy_rc_d_path" => File.join(File.dirname(fixture), "policy-rc.d"),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Breaks existing package 'krikri-spec-smc' dependency krikri-spec-deb:i386 (>= 2.0)")
      dpkg_calls = File.exists?(dpkg_log) ? File.read_lines(dpkg_log) : [] of String
      dpkg_calls.select(&.includes?(" -i ")).empty?.must_equal(true)
    end
  end
end
