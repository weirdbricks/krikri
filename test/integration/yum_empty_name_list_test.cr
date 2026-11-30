require "../minitest_helper"

# trombik.redhat_repo's "Install extra packages" task (round 601447,
# batch 601000-601999): `name: "{{ redhat_repo_extra_packages }}"` with
# the var defaulting to `[]` templates to the literal string "[]", which
# parses down to an empty package list. A `name:`/`pkg:` KEY that IS
# present (so the "no name: at all" branch never fires) but resolves to
# nothing is exactly as "nothing to install" as no name: at all -
# ansible-core's yum/dnf module reports ok/changed: false for it, not a
# missing-parameter failure. Mirrors apt.cr's identical fix for the same
# bug class (round 84000, see apt_cache_updated_spec.cr).
describe "yum: empty name: list (name: key present, resolves to [])" do
  it "is a no-op, not a missing-parameter failure" do
    result = PluginSpecHelper.run("yum", {"name" => "[]"}, vars: {"ansible_pkg_mgr" => "dnf"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
  end

  it "still fails when name:/pkg: is missing entirely" do
    result = PluginSpecHelper.run("yum", {"state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})

    result["failed"].as_bool.must_equal(true)
  end

  # inverse_inc.gitlab_buildpkg_tools' "install packages from RPM repos" task
  # (round 29933981, issue #2090) templates `name` from an UNSET
  # lookup("env", ...), so the param arrives as the empty STRING. Real's
  # yumdnf#listify_comma_sep_strings_in_list collapses [""] to no names at
  # all, so with update_cache set the module only refreshes the cache; this
  # plugin kept the empty string as a package and ran `yum install` with no
  # PACKAGE argument, failing the task where ansible-playbook reported ok.
  it "is a cache refresh, not a nameless yum install, for an empty name: string" do
    shim_dir = PluginSpecHelper.tmp_path("yum-empty-name-2090")
    Dir.mkdir_p(shim_dir)
    yum_log = "#{shim_dir}/yum.log"
    File.write("#{shim_dir}/yum", "#!/bin/sh\necho \"$*\" >> #{yum_log}\nexit 0\n")
    File.chmod("#{shim_dir}/yum", 0o755)

    result = PluginSpecHelper.run("yum",
      {"name" => "", "update_cache" => "true", "state" => "present", "disable_gpg_check" => "true"},
      vars: {"ansible_pkg_mgr" => "dnf"},
      env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Cache updated")
    File.read(yum_log).split("\n").reject(&.empty?).must_equal(["makecache"])
  end
end
