require "../minitest_helper"
require "../../src/krikri/param_sentinels"
require "../../src/krikri/result_shape"
require "file_utils"
require "json"

# Byte-parity regression coverage for the 2026-12-22 dnf/package audit
# (issue #3203): 2.21.6's result shapes, option forwarding and preflight
# errors all observed live against ansible-playbook on Rocky 9.9.
private def fb_test_shim_dir : String
  dir = PluginSpecHelper.tmp_path("fb3203-shims")
  FileUtils.mkdir_p(dir)
  fb_write_shim(dir, "python3", "#!/bin/sh\nexit 1\n")
  dir
end

private def fb_write_shim(dir : String, name : String, body : String) : Nil
  path = File.join(dir, name)
  File.write(path, body)
  File.chmod(path, 0o755)
end

private def fb_env(dir : String, log : String, extra : Hash(String, String) = {} of String => String) : String
  env = {
    "PATH"           => "#{dir}:/usr/bin:/bin",
    "FB3203_DNF_LOG" => log,
  }
  extra.each { |k, v| env[k] = v }
  env.to_json
end

# A dnf shim that logs invocations and answers fill_sack's repoquery probe.
private def fb_dnf_shim(log_install : String = "", body : String = "") : String
  <<-SH
    #!/bin/sh
    printf '%s\\n' "$*" >> "#{log_install}"
    case "$*" in
      *"repoquery --whatprovides /krikri-metadata-probe"*) exit 0 ;;
    esac
    #{body}
    SH
end

private def fb_rpm_shim(installed : String = "") : String
  <<-SH
    #!/bin/sh
    if [ "$1" = "-e" ]; then exit 0; fi
    if [ "$2" = "--whatprovides" ]; then exit 1; fi
    if [ "$1" = "-qa" ]; then exit 1; fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    for pair in #{installed}; do
      pkg="${pair%%=*}"; nevra="${pair#*=}"
      [ "$qarg" = "$pkg" ] && { printf '%s' "$nevra"; exit 0; }
    done
    exit 1
    SH
end

describe "dnf/package byte parity audit fixes" do
  it "keeps a module's own results list entries free of loop-item backfilled keys" do
    module_result = {
      "changed" => JSON::Any.new(false),
      "msg"     => JSON::Any.new(""),
      "results" => JSON::Any.new([
        JSON::Any.new({"name" => JSON::Any.new("gzip"), "arch" => JSON::Any.new("x86_64"), "epoch" => JSON::Any.new("0")}),
      ]),
    }
    Krikri::ResultShape.normalize_registered!(module_result)
    entry = module_result["results"].as_a.first.as_h
    entry.has_key?("changed").must_equal(false)
    entry.has_key?("failed").must_equal(false)

    loop_result = {
      "changed" => JSON::Any.new(false),
      "msg"     => JSON::Any.new("All items completed"),
      "results" => JSON::Any.new([
        JSON::Any.new({"item" => JSON::Any.new("a"), "msg" => JSON::Any.new("ok")}),
      ]),
    }
    Krikri::ResultShape.normalize_registered!(loop_result, loop_results: true)
    loop_entry = loop_result["results"].as_a.first.as_h
    loop_entry["changed"].as_bool.must_equal(false)
    loop_entry["failed"].as_bool.must_equal(false)
  end

  it "dnf list CLI fallback reports 2.21.6 package dicts with epoch envra/nevra and @System repo" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = <<-B
      #!/bin/sh
      printf '%s\\n' "$*" >> "#{log}"
      if [ "$1" = "-q" ] && [ "$2" = "repoquery" ]; then exit 0; fi
      if [ "$1" = "-y" ] && [ "$2" = "repoquery" ]; then exit 0; fi
      if [ "$1" = "list" ]; then
        cat <<'OUT'
      Installed Packages
      gzip.x86_64            1.12-2.el9_8           @4bdce230b15846a3a2ca096269cfd529
      Available Packages
      gzip.x86_64            1.12-2.el9_8           baseos
      OUT
        exit 0
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "list"         => "gzip",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result.as_h.has_key?("rc").must_equal(false)
    entries = result["results"].as_a
    entries.size.must_equal(2)
    installed = entries[0].as_h
    installed["envra"].as_s.must_equal("0:gzip-1.12-2.el9_8.x86_64")
    installed["nevra"].as_s.must_equal("0:gzip-1.12-2.el9_8.x86_64")
    installed["repo"].as_s.must_equal("@System")
    installed["yumstate"].as_s.must_equal("installed")
    installed.has_key?("changed").must_equal(false)
    installed.has_key?("failed").must_equal(false)
    entries[1].as_h["repo"].as_s.must_equal("baseos")
    entries[1].as_h["yumstate"].as_s.must_equal("available")
  end

  it "dnf list of a missing spec is the empty-success result, not a task failure" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = <<-B
      #!/bin/sh
      printf '%s\\n' "$*" >> "#{log}"
      case "$*" in
        *"repoquery --whatprovides /krikri-metadata-probe"*) exit 0 ;;
      esac
      if [ "$1" = "list" ]; then
        echo "Error: No matching Packages to list" >&2
        exit 1
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "list"         => "no-such-pkg",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("")
    result["results"].as_a.must_equal([] of JSON::Any)
    result.as_h.has_key?("rc").must_equal(false)
  end

  it "dnf treats a literal '[]' name as one package spec, like ansible" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log, <<-B)
      if [ "$1" = "install" ]; then
        echo "No match for argument: []"
        echo "Error: Unable to find a match: []" >&2
        exit 1
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => "[]",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to install some of the specified packages")
    result["failures"].as_a.map(&.as_s).must_equal(["No package [] available."])
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"].as_i.must_equal(1)
  end

  it "dnf no-ops a native empty-list name" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => Krikri::NON_STRING_PARAM_PREFIX + "[]",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"].as_i.must_equal(0)
  end

  it "dnf reports one ' No match for argument' per empty comma segment without invoking dnf" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => ",",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to install some of the specified packages")
    result["failures"].as_a.map(&.as_s).must_equal([" No match for argument", " No match for argument"])
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"].as_i.must_equal(1)
    calls = File.exists?(log) ? File.read(log) : ""
    calls.includes?("install").must_equal(false)
  end

  it "dnf reports exclude filtering for an installed spec" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log, <<-B)
      case "$*" in
        *--exclude*) echo "All matches were filtered out by exclude filtering for argument: gzip"
                     echo "Error: Unable to find a match: gzip" >&2
                     exit 1 ;;
      esac
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim("gzip=gzip-1.12-2.el9_8.x86_64"))
    result = PluginSpecHelper.run("dnf", {
      "name"         => "gzip",
      "exclude"      => "gzip",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to install some of the specified packages")
    result["failures"].as_a.map(&.as_s).must_equal(["gzip All matches were filtered out by exclude filtering for argument: gzip"])
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"].as_i.must_equal(1)
  end

  it "dnf no-ops an installed spec when every repo is disabled, and reports No package for an uninstalled one" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log, <<-B)
      case "$*" in
        *--disablerepo=*) echo 'Error: There are no enabled repositories in "/etc/yum.repos.d", "/etc/yum/repos.d", "/etc/distro.repos.d".' >&2
                          exit 1 ;;
      esac
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim("gzip=gzip-1.12-2.el9_8.x86_64"))
    ok = PluginSpecHelper.run("dnf", {
      "name"         => "gzip",
      "disablerepo"  => "*",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    falsey?(ok["failed"]?.try(&.as_bool)).must_equal(true)
    ok["changed"].as_bool.must_equal(false)
    ok["msg"].as_s.must_equal("Nothing to do")
    ok["results"].as_a.must_equal([] of JSON::Any)

    bad = PluginSpecHelper.run("dnf", {
      "name"         => "tree",
      "disablerepo"  => "*",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    bad["failed"].as_bool.must_equal(true)
    bad["msg"].as_s.must_equal("Failed to install some of the specified packages")
    bad["failures"].as_a.map(&.as_s).must_equal(["No package tree available."])
    bad["results"].as_a.must_equal([] of JSON::Any)
    bad["rc"].as_i.must_equal(1)
  end

  it "dnf rejects an unreadable conf_file and a missing installroot with 2.21.6's messages" do
    conf = PluginSpecHelper.run("dnf", {
      "name"      => "tree",
      "state"     => "present",
      "conf_file" => "/nonexistent/fb3203-dnf.conf",
    })
    conf["failed"].as_bool.must_equal(true)
    conf["changed"].as_bool.must_equal(false)
    conf["msg"].as_s.must_equal("cannot read configuration file: /nonexistent/fb3203-dnf.conf")
    conf["results"].as_a.must_equal([] of JSON::Any)
    conf["rc"].as_i.must_equal(1)
    conf.as_h.has_key?("failures").must_equal(false)

    root = PluginSpecHelper.run("dnf", {
      "name"        => "tree",
      "state"       => "present",
      "installroot" => "/nonexistent/fb3203-root",
    })
    root["failed"].as_bool.must_equal(true)
    root["changed"].as_bool.must_equal(false)
    root["msg"].as_s.must_equal("Installroot /nonexistent/fb3203-root must be a directory")
    root["results"].as_a.must_equal([] of JSON::Any)
    root["rc"].as_i.must_equal(1)
    root.as_h.has_key?("failures").must_equal(false)
  end

  it "package's dnf no-op result carries the full response dict" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("package", {
      "name"         => "",
      "state"        => "present",
      "use"          => "dnf",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"].as_i.must_equal(0)
  end

  it "package forwards dnf options on the install command" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log, <<-'B')
      if [ "$1" = "-q" ] && [ "$2" = "list" ]; then
        printf 'Available Packages\\ntree.x86_64 1.8.0-10.el9 baseos\\n'
        exit 0
      fi
      if [ "$1" = "-q" ] && [ "$2" = "repoquery" ]; then exit 0; fi
      if [ "$1" = "install" ]; then
        echo "Nothing to do."
        exit 0
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("package", {
      "name"              => "tree",
      "state"             => "present",
      "use"               => "dnf",
      "enablerepo"        => "extra",
      "disablerepo"       => "base",
      "exclude"           => "foo",
      "install_weak_deps" => "false",
      "skip_broken"       => "true",
      "releasever"        => "9",
      "_environment"      => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    calls = File.read(log)
    install_line = calls.lines.find { |line| line.includes?("install") } || ""
    install_line.includes?("--enablerepo=extra").must_equal(true, install_line)
    install_line.includes?("--disablerepo=base").must_equal(true, install_line)
    install_line.includes?("--exclude=foo").must_equal(true, install_line)
    install_line.includes?("--setopt=install_weak_deps=False").must_equal(true, install_line)
    install_line.includes?("--skip-broken").must_equal(true, install_line)
    install_line.includes?("--releasever=9").must_equal(true, install_line)
  end

  it "package update_only skips an uninstalled package and reports the update_only message" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", "#!/bin/sh\nprintf '%s\\n' '{\"results\": [\"Packages providing bc not installed due to update_only specified\"]}'\n")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("package", {
      "name"         => "bc",
      "state"        => "present",
      "use"          => "dnf",
      "update_only"  => "true",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
    result["results"].as_a.map(&.as_s).must_equal(["Packages providing bc not installed due to update_only specified"])
    result["rc"].as_i.must_equal(0)
    calls = File.exists?(log) ? File.read(log) : ""
    calls.includes?("install").must_equal(false)
  end

  it "dnf check mode absent preserves the replay's no-match results when nothing changes" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", "#!/bin/sh\nprintf '%s\\n' '{\"ok\": true, \"changed\": false, \"failed_any\": false, \"results\": [\"No match for argument: tree\"]}'\n")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"                => "tree",
      "state"               => "absent",
      "_ansible_check_mode" => "true",
      "_environment"        => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
    result["rc"].as_i.must_equal(0)
    result["results"].as_a.map(&.as_s).must_equal(["No match for argument: tree"])
  end

  it "dnf absent reports the replay's depsolve error with rc 1 and no failures key" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", "#!/bin/sh\nprintf '%s\\n' '{\"error\": \"\\n Problem: protected systemd\", \"results\": [\"No match for argument: never-here\"], \"depsolve_error\": \"Depsolve Error occurred: \\n Problem: protected systemd\"}'\n")
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", <<-SH)
      #!/bin/sh
      if [ "$1" = "-e" ]; then
        echo "error: Failed dependencies:" >&2
        exit 1
      fi
      if [ "$2" = "--whatprovides" ]; then exit 1; fi
      qarg="$4"
      [ -n "$qarg" ] || qarg="$2"
      if [ "$qarg" = "gzip" ]; then printf 'gzip-1.12-2.el9_8.x86_64'; exit 0; fi
      exit 1
      SH
    result = PluginSpecHelper.run("dnf", {
      "name"                => "gzip,never-here",
      "state"               => "absent",
      "_ansible_check_mode" => "true",
      "_environment"        => fb_env(dir, log),
    })
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Depsolve Error occurred: \n Problem: protected systemd")
    result["rc"].as_i.must_equal(1)
    result["results"].as_a.map(&.as_s).must_equal(["No match for argument: never-here"])
    result.as_h.has_key?("failures").must_equal(false)
  end

  it "dnf reports a malformed metadata lock once with the module's msg and rc 1" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    body = fb_dnf_shim(log, <<-B)
      if [ "$1" = "install" ]; then
        echo "Malformed lock file found: /var/cache/dnf/metadata_lock.pid."
        echo "Ensure no other dnf/yum process is running and remove the lock file manually or run systemd-tmpfiles --remove dnf.conf."
        exit 200
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => "tree",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["rc"].as_i.must_equal(1)
    result["results"].as_a.must_equal([] of JSON::Any)
    result.as_h.has_key?("failures").must_equal(false)
    result["msg"].as_s.must_equal(
      "Malformed lock file found: /var/cache/dnf/metadata_lock.pid.\n" \
      "Ensure no other dnf/yum process is running and remove the lock file manually or run systemd-tmpfiles --remove dnf.conf.")
  end

  it "package forwards list: to the dnf list query and reports its rows" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", <<-PY)
      #!/bin/sh
      printf '%s\n' '{"results": [{"name": "gzip", "arch": "x86_64", "epoch": "0", "release": "2.el9_8", "version": "1.12", "repo": "@System", "envra": "0:gzip-1.12-2.el9_8.x86_64", "nevra": "0:gzip-1.12-2.el9_8.x86_64", "yumstate": "installed"}], "warnings": []}'
      PY
    body = fb_dnf_shim(log)
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("package", {
      "list"         => "gzip",
      "use"          => "dnf",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    result.as_h.has_key?("rc").must_equal(false)
    row = result["results"].as_a.first.as_h
    row["name"].as_s.must_equal("gzip")
    row["envra"].as_s.must_equal("0:gzip-1.12-2.el9_8.x86_64")
    row["repo"].as_s.must_equal("@System")
  end

  it "dnf skips the CLI when the replay says the goal makes no change (an older spec without allow_downgrade)" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", "#!/bin/sh\nprintf '%s\\n' '{\"ok\": true, \"changed\": false, \"failed_any\": false, \"results\": []}'\n")
    body = fb_dnf_shim(log, <<-B)
      if [ "$1" = "install" ]; then
        echo "Installed:"
        exit 0
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => "expat-2.5.0-9.el9_9_8",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
    result["results"].as_a.must_equal([] of JSON::Any)
    calls = File.exists?(log) ? File.read(log) : ""
    calls.includes?("install").must_equal(false)
  end

  it "dnf reports the marking replay's dependency closure as the successful install results" do
    dir = fb_test_shim_dir
    log = File.join(dir, "dnf.log")
    fb_write_shim(dir, "python3", "#!/bin/sh\nprintf '%s\\n' '{\"results\": [\"Installed: nmap-ncat-3:7.92-5.el9.x86_64\", \"Installed: nmap-3:7.92-5.el9.x86_64\"]}'\n")
    body = fb_dnf_shim(log, <<-'B')
      if [ "$1" = "-q" ] && [ "$2" = "list" ]; then
        printf 'Available Packages\\nnmap.x86_64 3:7.92-5.el9 appstream\\n'
        exit 0
      fi
      if [ "$1" = "install" ]; then
        echo "Installed:"
        exit 0
      fi
      exit 0
      B
    fb_write_shim(dir, "dnf", body)
    fb_write_shim(dir, "yum", body)
    fb_write_shim(dir, "rpm", fb_rpm_shim)
    result = PluginSpecHelper.run("dnf", {
      "name"         => "nmap",
      "state"        => "present",
      "_environment" => fb_env(dir, log),
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["results"].as_a.map(&.as_s).must_equal([
      "Installed: nmap-ncat-3:7.92-5.el9.x86_64",
      "Installed: nmap-3:7.92-5.el9.x86_64",
    ])
  end
end
