require "../minitest_helper"
require "file_utils"

# Issue #2365 (darkwizard242.keybase, round29941459): apt.py's get_cache()
# builds the python-apt cache at the top of its main loop, and Cache()'s
# construction parses apt's own source list - so a list apt refuses fails the
# task with the exception's text and nothing else, in every mode, before the
# check-mode cache pass or any install shell. This engine only ever noticed
# such a list through an `apt-get update` it had been asked to run.
#
# The failure is set up with APT_CONFIG, exactly as issues #2163/#2166's cases
# do: python-apt honours it while opening the cache, so the machine's real
# /etc/apt is never touched. The config's only source list carries two entries
# for one repo whose Signed-By values conflict - the shape the role's warm run
# left on the round's host.
private APT_CACHE_OPEN_NO_BINDINGS = "python3-apt is not installed on this box, so the cache never opens"

private def apt_cache_open_bindings_present? : Bool
  Process.run("/usr/bin/python3", ["-c", "import apt"],
    output: Process::Redirect::Close,
    error: Process::Redirect::Close).success?
end

private def apt_cache_open_conflicting_list_path : String
  dir = PluginSpecHelper.tmp_path("apt-cache-open-conflict")
  parts = File.join(dir, "sources.list.d")
  Dir.mkdir_p(parts)
  sources = File.join(dir, "sources.list")
  File.write(sources,
    "deb [signed-by=/usr/share/keyrings/keybase.asc] http://prerelease.keybase.io/deb stable main\n" \
    "deb [signed-by=/usr/share/keyrings/other.asc] http://prerelease.keybase.io/deb stable main\n")
  conf = File.join(dir, "apt.conf")
  File.write(conf, %(Dir::Etc::sourcelist "#{sources}";\nDir::Etc::sourceparts "#{parts}";\n))
  conf
end

describe "apt: an unreadable source list fails the cache open (issue #2365)" do
  it "fails a check-mode install with the exception's own text and no cache keys" do
    skip APT_CACHE_OPEN_NO_BINDINGS unless apt_cache_open_bindings_present?
    conf = apt_cache_open_conflicting_list_path

    result = PluginSpecHelper.run("apt",
      {"name"                => "gnupg",
       "state"               => "present",
       "force_apt_get"       => "yes",
       "update_cache"        => "yes",
       "_ansible_check_mode" => "true"},
      env: {"APT_CONFIG" => conf})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    # get_cache()'s fail_json(msg=to_native(e)): the exception's text is the
    # whole msg. The "Task failed: Module failed:" prefix belongs to a module
    # that DIED on the exception (an import-time apt_pkg.Error, see issue
    # #2163's case), not to this fail_json.
    result["msg"].as_s.must_include("Conflicting values set for option Signed-By")
    result["msg"].as_s.must_include("The list of sources could not be read")
    result["msg"].as_s.wont_include("Task failed")
    # main()'s retvals assignment never runs on a get_cache() failure
    result["cache_updated"]?.must_be_nil
    result["stdout"]?.must_be_nil
    result["stderr"]?.must_be_nil
  end

  # The same host, no --check and no cache flag: real's cache open fails before
  # its install shell runs, where this engine used to install off the broken
  # list and report apt-mark's failure instead.
  it "fails a plain name install the same way, with no cache flag involved" do
    skip APT_CACHE_OPEN_NO_BINDINGS unless apt_cache_open_bindings_present?
    conf = apt_cache_open_conflicting_list_path

    result = PluginSpecHelper.run("apt",
      {"name" => "gnupg", "state" => "present", "force_apt_get" => "yes"},
      env: {"APT_CONFIG" => conf})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("The list of sources could not be read")
    result["msg"].as_s.wont_include("apt-mark")
  end

  # The SECOND call site of the same failure: ansible's `package:` action
  # plugin delegates to the apt module, so its get_cache() open happens ahead of
  # this engine's own package backend work too - the check-mode cache pass there
  # claims a refresh without ever opening a cache, exactly like apt.cr's.
  it "fails a package: task the same way, through the delegated apt module" do
    skip APT_CACHE_OPEN_NO_BINDINGS unless apt_cache_open_bindings_present?
    conf = apt_cache_open_conflicting_list_path

    result = PluginSpecHelper.run("package",
      {"name" => "gnupg", "state" => "present", "_ansible_check_mode" => "true"},
      env: {"APT_CONFIG" => conf})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("The list of sources could not be read")
    result["msg"].as_s.wont_include("Task failed")
    result["cache_updated"]?.must_be_nil
  end
end
