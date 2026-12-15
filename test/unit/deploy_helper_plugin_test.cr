require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/deploy_helper.cr, the native port of
# community.general.deploy_helper added for issue #2003 (mbaran0v
# .ansible_role_prometheus_nginxlog_exporter).
#
# Before the port krikri dropped the role's "initialize the deploy root and
# gather facts" task as an unimplemented plugin, so the `deploy_helper` fact
# the role's install.yml is written around never existed and the next
# `file: dest: "{{ deploy_helper.new_release_path }}"` task failed with
# "'deploy_helper' is undefined" (exit 4 where real exits 0).
#
# The shapes pinned here come from community.general 13.2.0's module source
# (deploy_helper.py) run live against ansible-core 2.21.6:
# - state=present returns the fact (absolute project/current/releases/
#   shared paths and new_release_path) and is a no-op on the second run;
# - state=finalize removes the unfinished file, switches the `current`
#   symlink and prunes releases by ctime, keeping keep_releases of them;
# - finalize without release is required_if's failure;
# - a non-symlink `current` path fails state=present.
describe "deploy_helper plugin" do
  private def root(name : String) : String
    File.join(PluginSpecHelper.tmp_path("deploy-helper-#{name}"), "root")
  end

  it "creates the deploy tree and returns the fact, then converges" do
    deploy_root = root("present")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"    => deploy_root,
      "release" => "1.9.2",
      "state"   => "present",
    })

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("failed").must_equal(false)
    fact = result["ansible_facts"]["deploy_helper"]
    fact["project_path"].as_s.must_equal(deploy_root)
    fact["current_path"].as_s.must_equal("#{deploy_root}/current")
    fact["releases_path"].as_s.must_equal("#{deploy_root}/releases")
    fact["shared_path"].as_s.must_equal("#{deploy_root}/shared")
    fact["new_release"].as_s.must_equal("1.9.2")
    fact["new_release_path"].as_s.must_equal("#{deploy_root}/releases/1.9.2")
    fact["previous_release"].raw.must_be_nil
    fact["unfinished_filename"].as_s.must_equal("DEPLOY_UNFINISHED")

    File.directory?(deploy_root).must_equal(true)
    File.directory?("#{deploy_root}/releases").must_equal(true)
    File.directory?("#{deploy_root}/shared").must_equal(true)

    again = PluginSpecHelper.run("deploy_helper", {
      "path"    => deploy_root,
      "release" => "1.9.2",
      "state"   => "present",
    })
    again["changed"].as_bool.must_equal(false)
  end

  it "changes nothing in check mode but still reports the missing tree" do
    deploy_root = root("check")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => deploy_root,
      "release"             => "1.9.2",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?(deploy_root).must_equal(false)
  end

  it "finalizes the deploy onto the current symlink" do
    deploy_root = root("finalize")
    PluginSpecHelper.run("deploy_helper", {
      "path"    => deploy_root,
      "release" => "1.9.2",
      "state"   => "present",
    })
    release_path = "#{deploy_root}/releases/1.9.2"
    FileUtils.mkdir_p(release_path)
    File.write("#{release_path}/DEPLOY_UNFINISHED", "")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"    => deploy_root,
      "release" => "1.9.2",
      "state"   => "finalize",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?("#{release_path}/DEPLOY_UNFINISHED").must_equal(false)
    File.readlink("#{deploy_root}/current").must_equal(release_path)
  end

  it "fails finalize without a release" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"  => root("no-release"),
      "state" => "finalize",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("state is finalize but all of the following are missing: release")
  end

  it "fails present when current exists but is not a symbolic link" do
    deploy_root = root("bad-current")
    FileUtils.mkdir_p(deploy_root)
    File.write("#{deploy_root}/current", "")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"    => deploy_root,
      "release" => "1.9.2",
      "state"   => "present",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("#{deploy_root}/current exists but is not a symbolic link")
  end

  it "keeps only keep_releases newest releases when cleaning" do
    deploy_root = root("clean")
    releases = "#{deploy_root}/releases"
    FileUtils.mkdir_p("#{releases}/20200101000000")
    sleep 10.milliseconds
    FileUtils.mkdir_p("#{releases}/20200102000000")
    sleep 10.milliseconds
    FileUtils.mkdir_p("#{releases}/20200103000000")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"          => deploy_root,
      "keep_releases" => "1",
      "state"         => "clean",
    })

    result["changed"].as_bool.must_equal(true)
    Dir.children(releases).sort.must_equal(["20200103000000"])

    again = PluginSpecHelper.run("deploy_helper", {
      "path"          => deploy_root,
      "keep_releases" => "1",
      "state"         => "clean",
    })
    again["changed"].as_bool.must_equal(false)
  end

  it "rejects an unsupported state with the argument-spec wording" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"  => root("bad-state"),
      "state" => "bogus",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, clean, finalize, query, got: bogus")
  end

  # manala.deploy's defaults leave `manala_deploy_dir: ~`, so the task's
  # `path:` renders to Python None. Real's required check is key PRESENCE
  # (the key is there, the value is not) and its path-typed coercion then
  # turns that None into '' - so the module runs and crashes at
  # os.makedirs('') instead of being rejected as an argument error
  # (issue #2286, round round29938549).
  it "runs, and crashes in os.makedirs, when path is empty or null" do
    ["", Krikri::NONE_SENTINEL].each do |raw_path|
      result = PluginSpecHelper.run("deploy_helper", {
        "path"  => raw_path,
        "state" => "present",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 2] No such file or directory: ''")
    end

    # dest: is path:'s alias, so a null spelling of it counts as supplied too.
    aliased = PluginSpecHelper.run("deploy_helper", {
      "dest"  => Krikri::NONE_SENTINEL,
      "state" => "present",
    })
    aliased["msg"].as_s.must_equal("Task failed: Module failed: [Errno 2] No such file or directory: ''")

    # Check mode reaches no os.makedirs at all, so the same blank path is a
    # change rather than a failure.
    check = PluginSpecHelper.run("deploy_helper", {
      "path"                => "",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    })
    check["changed"].as_bool.must_equal(true)
    check.as_h.has_key?("failed").must_equal(false)
  end

  it "rejects a task that carries no path key at all" do
    result = PluginSpecHelper.run("deploy_helper", {"state" => "present"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: path")
  end

  # `unsafe_writes` is not deploy_helper's own option: add_file_common_args
  # merges it in as type=bool, so real fails at module setup on a value
  # check_type_bool rejects - before the module body runs and regardless of
  # which state the task asked for (issue #2522, the kpg chaos playbook's
  # `unsafe_writes: tfgboe` in check mode, where krikri reported `changed`).
  it "fails module setup on an unconvertible bool from the file-common args" do
    deploy_root = root("unsafe-writes")

    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => deploy_root,
      "unsafe_writes"       => "tfgboe",
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include(
      "argument 'unsafe_writes' is of type str and we were unable to convert to bool: " \
      "The value 'tfgboe' is not a valid boolean.")
    File.exists?(deploy_root).must_equal(false)

    # clean is the module's own bool and validates through the same pass, so
    # it also reports its own name first when both are supplied unconvertibly.
    both = PluginSpecHelper.run("deploy_helper", {
      "path"          => deploy_root,
      "clean"         => "xfudnw",
      "unsafe_writes" => "tfgboe",
    })
    both["msg"].as_s.must_include(
      "argument 'clean' is of type str and we were unable to convert to bool: " \
      "The value 'xfudnw' is not a valid boolean.")
  end

  # Real's AnsibleModule names itself after the task's action string, not
  # after the plugin its loader resolved (issue #2159): the generated
  # playbook's `community.general.deploy_helper:` task with a typo'd
  # `shraed_path` key failed with "(community.general.deploy_helper)"
  # while krikri said "(deploy_helper)".
  it "names an FQCN task's module by the spelling the task wrote" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                 => root("unsupported-fqcn"),
      "_ansible_action_name" => "community.general.deploy_helper",
      "_module_name"         => "community.general.deploy_helper",
      "shraed_path"          => "/tmp/krikri-spec-shared",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "Unsupported parameters for (community.general.deploy_helper) module: shraed_path.")
  end

  it "names a bare scoped task's module by the bare spelling it wrote" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                 => root("unsupported-bare"),
      "_ansible_action_name" => "deploy_helper",
      "_module_name"         => "community.general.deploy_helper",
      "shraed_path"          => "/tmp/krikri-spec-shared",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "Unsupported parameters for (deploy_helper) module: shraed_path.")
    result["msg"].as_s.wont_include("(community.general.deploy_helper)")
  end

  # community.general.deploy_helper's state=absent removes the deploy root
  # through shutil.rmtree and reports "rmtree failed: <OSError>", so the
  # failing entry's name follows the target interpreter exactly like
  # ansible.builtin.file's state=absent (issue #2942): 3.12's fd-relative
  # syscall sees the bare name, 3.13 names the failing frame's path.
  it "names the failing rmtree entry the way the target's Python does" do
    skip "root unlinks inside a 0555 parent" if PluginSpecHelper.running_as_root?

    deploy_root = root("absent-locked")
    Dir.mkdir_p(deploy_root)
    File.write(File.join(deploy_root, "authorized_keys"), "x")

    begin
      File.chmod(deploy_root, 0o555)

      {"12" => "authorized_keys", "13" => deploy_root}.each do |minor, reported|
        result = PluginSpecHelper.run("deploy_helper", {
          "path"  => deploy_root,
          "state" => "absent",
        }, {"ansible_python_interpreter" => fake_python(minor)})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal(
          "rmtree failed: [Errno 13] Permission denied: '#{reported}'")
      end
    ensure
      File.chmod(deploy_root, 0o755)
    end
  end

  private def fake_python(minor : String) : String
    path = PluginSpecHelper.tmp_path("python3-#{minor}-fake")
    File.write(path, "#!/bin/sh\nprintf '3 #{minor}\\n'\n")
    File.chmod(path, 0o755)
    path
  end
end
