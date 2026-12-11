require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/gem.cr's `state: absent` handling (issue
# #2643), live-diffed against ansible-core 2.21.6 + community.general
# 13.2.0 on a debian trixie host with rubygems 3.6.7.
#
# Real gem.py's main() re-runs exists() on the uninstall's own output:
#
#   command_output = uninstall(module)
#   if command_output is not None and exists(module):
#       module.fail_json(msg="Failed to uninstall gem '<name>': it is still
#           present after 'gem uninstall'. ...", rc=..., stdout=..., stderr=...)
#   else:
#       changed = True
#
# `gem uninstall` exits 0 for a gem it refuses to touch - a default or
# OS-packaged gem prints "Gem bundler-2.5.22 cannot be uninstalled because
# it is a default gem" and leaves itself listed - so ansible fails that
# task where krikri reported `changed`.
#
# The same spec pins real's get_rubygems_environ overlay: every command
# except the `<gem> --version` probe runs with GEM_HOME=install_dir, which
# is what makes a gem living only in a private install_dir visible to the
# module's `gem list` idempotency probe.
describe "gem plugin state=absent (issue 2643)" do
  # `--version` feeds the RubyGems probe (>= 2.5.2 enables --norc), `list`
  # reports `gemtest` as an OS-provided DEFAULT gem unless GEM_HOME is set
  # (in which case a private copy is reported instead), and `uninstall`
  # records its argv and answers the way rubygems does for a default gem:
  # the refusal text on stdout with exit status 0.
  GEM_SHIM = <<-SH
    #!/bin/sh
    DB="${KRIKRI_FAKE_GEM_DB:?}"
    case "$1" in
      --version)
        echo "probe gem_home=${GEM_HOME-unset}" >> "$DB.env"
        echo "3.6.7"
        exit 0;;
      list)
        echo "$* gem_home=${GEM_HOME-unset}" >> "$DB.env"
        if [ -n "$GEM_HOME" ]; then
          grep '^gemtest (' "$DB" 2>/dev/null
        else
          echo "gemtest (default: 1.0)"
        fi
        exit 0;;
      uninstall)
        echo "$*" >> "$DB.mutations"
        if [ -n "$GEM_HOME" ]; then
          grep -v '^gemtest (' "$DB" > "$DB.next" 2>/dev/null
          mv "$DB.next" "$DB"
          exit 0
        fi
        echo "Gem gemtest-1.0 cannot be uninstalled because it is a default gem"
        exit 0;;
    esac
    exit 0
    SH

  private def with_gem_shim(&)
    bin_dir = PluginSpecHelper.tmp_path("krikri-gem-uninstall-shim")
    FileUtils.rm_r(bin_dir) if File.exists?(bin_dir)
    Dir.mkdir_p(bin_dir)
    gem = File.join(bin_dir, "gem")
    File.write(gem, GEM_SHIM)
    File.chmod(gem, 0o755)

    db = PluginSpecHelper.tmp_path("krikri-gem-uninstall-db")
    File.delete(db) if File.exists?(db)
    begin
      yield gem, db
    ensure
      FileUtils.rm_r(bin_dir) if File.exists?(bin_dir)
      [db, "#{db}.mutations", "#{db}.env", "#{db}.next"].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  private def lines(path : String) : Array(String)
    File.exists?(path) ? File.read(path).lines.map(&.strip).reject(&.empty?) : [] of String
  end

  # Real's fail_json(msg=..., rc=..., stdout=..., stderr=...) - no cmd key,
  # because the uninstall itself succeeded and the failure is the module's
  # own follow-up verdict.
  it "fails with real's still-present message when a default gem survives uninstall" do
    with_gem_shim do |gem, db|
      result = PluginSpecHelper.run("gem", {
        "name"         => "gemtest",
        "state"        => "absent",
        "executable"   => gem,
        "_environment" => %({"KRIKRI_FAKE_GEM_DB": "#{db}"}),
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to uninstall gem 'gemtest': it is still present after 'gem uninstall'. " \
        "This usually happens with default or system gems provided by the OS, " \
        "which cannot be removed with the gem command."
      )
      result["rc"].as_i.must_equal(0)
      result["stdout"].as_s.must_equal("Gem gemtest-1.0 cannot be uninstalled because it is a default gem\n")
      result["stderr"].as_s.must_equal("")
      result["stdout_lines"].as_a.map(&.as_s).must_equal(
        ["Gem gemtest-1.0 cannot be uninstalled because it is a default gem"]
      )
      result["stderr_lines"].as_a.size.must_equal(0)
    end
  end

  # The private gem is only listed once GEM_HOME points at install_dir, so
  # a module that skipped the environ_update reported ok here.
  it "exports GEM_HOME for the list/uninstall commands (and never for the --version probe)" do
    with_gem_shim do |gem, db|
      File.write(db, "gemtest (2.0)\n")
      result = PluginSpecHelper.run("gem", {
        "name"         => "gemtest",
        "state"        => "absent",
        "executable"   => gem,
        "_environment" => %({"KRIKRI_FAKE_GEM_DB": "#{db}"}),
        "install_dir"  => "/opt/private-gems",
        "user_install" => "false",
        "bindir"       => "/opt/private-gems/bin",
      })

      result.as_h.has_key?("failed").must_equal(false)
      result["changed"].as_bool.must_equal(true)

      env = lines("#{db}.env")
      env.first.must_equal("probe gem_home=unset")
      env.skip(1).each { |line| line.must_include("gem_home=/opt/private-gems") }

      # Real uninstall's argv: --install-dir and --bindir ride between
      # --norc and the version/--all flag.
      lines("#{db}.mutations").must_equal(
        ["uninstall --norc --install-dir /opt/private-gems --bindir /opt/private-gems/bin --all --executable gemtest"]
      )
    end
  end
end
