require "../minitest_helper"
require "file_utils"

# `package:` (apt backend) state=present with a MIXED name list - one
# already installed, one missing - handed apt-get the WHOLE requested
# list, and `apt-get install` UPGRADES an installed package named on its
# command line to the candidate version. Ansible's apt.py install()
# appends to its apt-get list only the specs that still need installing
# (`version_installable and ((not installed and not only_upgrade) or
# upgrade or not installed_version)`), so its already-installed half
# never reaches the command. hifis.gitlab's dependency task
# (apt-transport-https, curl, gnupg, openssh-server, openssl, tzdata,
# with gnupg missing) therefore left openssl and libssl3t64 upgraded on
# krikri's host where ansible's still had them pending, and the role's
# next apt call read "11 not upgraded" against ansible's 13 (issue
# #2216). The plugin binary is exercised for real against shimmed
# dpkg-query/apt-get on the `_environment` PATH, the same pattern as
# package_apt_absent_mixed_test.cr and apt_locale_env_test.cr.

PRESENT_INSTALLED_NAME = "krikri-present-installed-2216"
PRESENT_MISSING_NAME   = "krikri-present-missing-2216"

# dpkg-query reports only PRESENT_INSTALLED_NAME as installed ("ii") at
# 1.0-1, and apt-cache answers with a BETTER candidate (2.0-1) for every
# name: the scenario is one package apt.py's install() skips for
# state=present (installed, only specs that still need installing reach
# the command) but appends for state=latest (its version_installable is
# the better candidate, so `upgrade=True` pins it onto the line) and one
# resolvable-but-uninstalled package (issue #2216's gnupg). The
# pre-apt-get resolution sees both names as cache-known (issue #3107),
# and the virtual-provider walk finds no lone provider. apt-mark is a
# no-op so the trailing mark_installed() cannot
# touch the box the suite runs on; apt-get records its argv so the spec
# can assert which package names the plugin actually passed.
private def with_present_mixed_shims(shim_dir : String, &)
  Dir.mkdir_p(shim_dir)
  record = "#{shim_dir}/apt-get-args"
  File.write("#{shim_dir}/dpkg-query", <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{PRESENT_INSTALLED_NAME}" ]; then
        printf 'ii  1.0-1 %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write("#{shim_dir}/apt-get", <<-SH)
    #!/bin/sh
    printf '%s\\n' "$*" >> '#{record}'
    echo '0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.'
    exit 0
    SH
  File.write("#{shim_dir}/apt-cache", "#!/bin/sh\nprintf '%s:\\n  Installed: (none)\\n  Candidate: 2.0-1\\n' \"$2\"\n")
  File.write("#{shim_dir}/apt-mark", "#!/bin/sh\nexit 0\n")
  ["dpkg-query", "apt-get", "apt-cache", "apt-mark"].each do |name|
    File.chmod(File.join(shim_dir, name), 0o755)
  end
  begin
    yield record, {"PATH" => "#{shim_dir}:/usr/bin:/bin"}.to_json
  ensure
    FileUtils.rm_r(shim_dir) if File.exists?(shim_dir)
  end
end

describe "package:/apt present mixed-list install (missing names only)" do
  it "passes only the unsatisfied names to apt-get install" do
    with_present_mixed_shims(PluginSpecHelper.tmp_path("present-mixed-shims")) do |record, env|
      result = PluginSpecHelper.run("package", {
        "name"         => "#{PRESENT_INSTALLED_NAME},#{PRESENT_MISSING_NAME}",
        "state"        => "present",
        "use"          => "apt",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)

      command_line = File.read(record)
      command_line.includes?(PRESENT_MISSING_NAME).must_equal(true)
      command_line.includes?(PRESENT_INSTALLED_NAME).must_equal(false)
    end
  end

  # state=latest is apt.py's install(upgrade=True), which appends EVERY
  # spec - narrowing that list to the missing names would stop krikri
  # upgrading anything at all.
  it "keeps every requested name for state: latest" do
    with_present_mixed_shims(PluginSpecHelper.tmp_path("present-mixed-latest-shims")) do |record, env|
      PluginSpecHelper.run("package", {
        "name"         => "#{PRESENT_INSTALLED_NAME},#{PRESENT_MISSING_NAME}",
        "state"        => "latest",
        "use"          => "apt",
        "_environment" => env,
      })

      command_line = File.read(record)
      command_line.includes?(PRESENT_INSTALLED_NAME).must_equal(true)
      command_line.includes?(PRESENT_MISSING_NAME).must_equal(true)
    end
  end
end
