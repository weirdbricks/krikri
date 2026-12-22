require "../minitest_helper"
require "file_utils"
require "json"

# `security:`/`bugfix:` are advisory filters: ansible's dnf module applies
# them as resolver filters (module_utils/_embed/dnf.py's
# _add_security_filters, dnf5.py's settings.set_advisory_filter) to every
# goal - install, upgrade and remove - and dnf5 additionally sets
# conf.skip_unavailable for backwards compatibility whenever either is on.
# The CLI reproduces that with --security/--bugfix (and --skip-unavailable on
# the dnf5 backend); these cases pin that mapping, so a policy change here
# cannot silently stop filtering advisories on a host that has them.
#
# dnf/rpm are not on the spec host, so every case runs against shimmed
# binaries on PATH through the plugin's _environment - no process-wide ENV
# mutation, so no exclusive!.
private def with_advisory_dnf_shims(&)
  bin_dir = PluginSpecHelper.tmp_path("krikri-dnf-advisory")
  log = File.join(bin_dir, "calls.log")
  Dir.mkdir_p(bin_dir)

  {"dnf", "dnf5"}.each do |bin|
    shim = [
      "#!/bin/sh",
      %(printf "#{bin} %s\\n" "$*" >> "${KRIKRI_CALL_LOG:?}"),
      %(echo "Nothing to do."),
      "exit 0",
    ].join('\n') + "\n"
    File.write(File.join(bin_dir, bin), shim)
  end
  File.write(File.join(bin_dir, "rpm"), [
    "#!/bin/sh",
    %(printf 'rpm %s\\n' "$*" >> "${KRIKRI_CALL_LOG:?}"),
    %(case "$*" in),
    "  *krikri-uninstalled*) exit 1 ;;",
    %(esac),
    %(printf 'bash-5.2.26-1.x86_64\\n'),
    "exit 0",
  ].join('\n') + "\n")
  {"rpm", "dnf", "dnf5"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"            => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_CALL_LOG" => log,
  }.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(bin_dir)
  end
end

private def advisory_run(env : String, backend : String, params : Hash(String, String))
  full = {"name" => "bash", "state" => "latest", "_environment" => env}
  params.each { |key, value| full[key] = value }
  if backend == "dnf5"
    full["_libdnf5_probe"] = "present"
  else
    full["use_backend"] = "dnf"
    full["_dnf_probe"] = "present"
  end
  PluginSpecHelper.run("dnf", full, vars: {"ansible_pkg_mgr" => backend})
end

private def command_line(log : String, verb : String) : String
  line = File.read(log).lines.reverse_each.find { |entry| entry.starts_with?("#{verb} ") }
  raise "no #{verb} command was run" unless line
  line
end

describe "dnf plugin - security/bugfix advisory filters" do
  it "passes --security to the dnf4 update and nothing advisory when unset" do
    with_advisory_dnf_shims do |env, log|
      advisory_run(env, "dnf", {"security" => "yes"})
      line = command_line(log, "dnf update")
      line.includes?("--security").must_equal(true)
      line.includes?("--bugfix").must_equal(false)
      line.includes?("--skip-unavailable").must_equal(false)

      File.write(log, "")
      advisory_run(env, "dnf", {} of String => String)
      line = command_line(log, "dnf update")
      line.includes?("--security").must_equal(false)
      line.includes?("--bugfix").must_equal(false)
    end
  end

  it "passes both flags in ansible's own order when both are set" do
    with_advisory_dnf_shims do |env, log|
      advisory_run(env, "dnf", {"security" => "yes", "bugfix" => "yes"})

      line = command_line(log, "dnf update")
      line.matches?(/--security .*--bugfix|--security --bugfix/).must_equal(true)
    end
  end

  it "passes --bugfix alone without --security" do
    with_advisory_dnf_shims do |env, log|
      advisory_run(env, "dnf", {"bugfix" => "yes"})

      line = command_line(log, "dnf update")
      line.includes?("--bugfix").must_equal(true)
      line.includes?("--security").must_equal(false)
    end
  end

  # dnf5.py sets conf.skip_unavailable for the advisory-filtered path only
  # (`conf.skip_unavailable = True  # ignore packages that are of a different
  # type, for backwards compat`), so the CLI flag must ride only that path.
  it "adds --skip-unavailable on the dnf5 backend only for advisory goals" do
    with_advisory_dnf_shims do |env, log|
      advisory_run(env, "dnf5", {"security" => "yes"})
      line = command_line(log, "dnf5 upgrade")
      line.includes?("--security").must_equal(true)
      line.includes?("--skip-unavailable").must_equal(true)

      File.write(log, "")
      advisory_run(env, "dnf5", {} of String => String)
      line = command_line(log, "dnf5 upgrade")
      line.includes?("--skip-unavailable").must_equal(false)
    end
  end

  # dnf5.py passes the same `settings` to goal.add_install/add_upgrade/
  # add_remove, so an advisory filter constrains installs and removals too,
  # not just upgrades.
  it "applies the advisory filter to installs and removals on dnf5" do
    with_advisory_dnf_shims do |env, log|
      advisory_run(env, "dnf5", {"name" => "krikri-uninstalled", "state" => "present", "security" => "yes"})
      line = command_line(log, "dnf5 install")
      line.includes?("--security").must_equal(true)
      line.includes?("--skip-unavailable").must_equal(true)

      File.write(log, "")
      advisory_run(env, "dnf5", {"state" => "absent", "bugfix" => "yes"})
      line = command_line(log, "dnf5 remove")
      line.includes?("--bugfix").must_equal(true)
    end
  end
end
