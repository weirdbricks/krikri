require "../minitest_helper"
require "file_utils"
require "digest/sha1"
require "../../src/krikri/task_executor"

describe "copy plugin - __precomputed_match" do
  it "reports unchanged and applies attributes without ever touching src" do
    # Real bug/inefficiency found via round 25-27's benchmark rounds:
    # TaskExecutor#stage_large_copy_source unconditionally SCP'd a large
    # src file to the remote host on every single run, even when the
    # destination already held identical content - Ansible's own
    # copy: checksums the destination first and skips the transfer
    # entirely on a match. The fix lives mostly in TaskExecutor (a
    # remote md5sum check before ever staging anything, not testable
    # here without a real SSH connection - PluginSpecHelper always runs
    # locally), but this spec covers the plugin-side half of the
    # contract: when __precomputed_match is set, the plugin must report
    # changed: false and apply file attributes WITHOUT ever reading
    # src - proven here by pointing src at a path that doesn't exist at
    # all (a real remote staging skip means src, still the
    # controller-only original path, is never present on the remote
    # filesystem the plugin actually runs on).
    dest = File.tempname("copy-precomputed-match-spec")
    File.write(dest, "already here\n")

    result = PluginSpecHelper.run("copy", {
      "dest"                    => dest,
      "src"                     => "/nonexistent/path/should-never-be-read",
      "__precomputed_match"     => "true",
      "__precomputed_checksum"  => "deadbeef",
      "__original_src_basename" => "should-never-be-read",
    })

    result["changed"].as_bool.must_equal(false)
    expect(result["failed"]?.try(&.as_bool)).wont_equal(true)
    # real copy reports no msg for an identical destination
    result["msg"]?.must_be_nil
    result["checksum"]?.try(&.as_s).must_equal("deadbeef")
    File.read(dest).must_equal("already here\n")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "check mode reports unchanged without touching src or dest" do
    dest = File.tempname("copy-precomputed-match-check-spec")
    File.write(dest, "original\n")

    result = PluginSpecHelper.run("copy", {
      "dest"                => dest,
      "src"                 => "/nonexistent/path/should-never-be-read",
      "__precomputed_match" => "true",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(false)
    File.read(dest).must_equal("original\n")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  # The precomputed match reaches the same equal-content branch as a local
  # src:, so check mode still resolves group:/owner: and fails an unknown
  # name (the checksum match sends real to the FILE module, whose
  # set_group_if_different looks the name up even under --check) - issue
  # #1678. Nothing may be written.
  it "check mode fails an unknown group with the file-module shape" do
    dest = File.tempname("copy-precomputed-match-check-group-spec")
    File.write(dest, "original\n")
    File.chmod(dest, 0o600)

    result = PluginSpecHelper.run("copy", {
      "dest"                => dest,
      "src"                 => "/nonexistent/path/should-never-be-read",
      "__precomputed_match" => "true",
      "group"               => "no-such-group-krikri-spec",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group no-such-group-krikri-spec")
    result["path"].as_s.must_equal(dest)
    result["warnings"].as_a.map(&.as_s).must_equal([
      "failed to look up group no-such-group-krikri-spec. Create group up to this point in real play",
    ])
    File.info(dest).permissions.value.to_s(8).must_equal("600")
    File.read(dest).must_equal("original\n")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end
end

describe "copy plugin - content: converted from a small src: file, dest: is an existing directory" do
  it "appends __original_src_basename instead of writing straight to the directory" do
    # Real bug found benchmarking juju4.brim's own "Add Brim applications
    # desktop shortcut" task: `copy: {src: brim.desktop, dest: /usr/
    # share/applications/}` (dest already an existing directory) failed
    # live over SSH ("Failed to write file: ... 'Is a directory'") even
    # though handle_file_copy's OWN dest-is-directory basename-append
    # logic works correctly - because TaskExecutor#
    # inline_copy_source_content reads a small src: file's content on
    # the controller and forwards it as content: instead (a real,
    # deliberate optimization, only for a non-local connection - which
    # is exactly why a `connection: local` repro never hit this), and
    # only handle_file_copy's src:-based path had the directory-append
    # logic; the content:-based handle_content_copy never got it. Fixed
    # by having inline_copy_source_content ALSO set
    # __original_src_basename (the same param stage_large_copy_source's
    # own precomputed-match path above already relies on) when it
    # rewrites src: into content:, and having the content: dispatch
    # point in copy.cr's own #execute append it to an existing-directory
    # dest before ever reaching handle_content_copy.
    dest_dir = File.tempname("copy-content-dir-spec")
    Dir.mkdir_p(dest_dir)

    result = PluginSpecHelper.run("copy", {
      "content"                 => "shortcut file contents\n",
      "dest"                    => dest_dir,
      "__original_src_basename" => "brim.desktop",
    })

    expect(result["failed"]?.try(&.as_bool)).wont_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest_dir, "brim.desktop")).must_equal("shortcut file contents\n")
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir
  end
end

private class PrecomputedCopyMatchBecomeProbeExecutor < Krikri::TaskExecutor
  def probe(task : Krikri::Task, params : Hash(String, String), host : Krikri::Host, vars_context : Hash(String, JSON::Any), substitutor : Krikri::VarSubstitutor) : Hash(String, String)?
    precomputed_copy_match(params, params["src"], host, vars_context, nil, task, substitutor)
  end
end

private def write_copy_probe_ssh(path : String, sha1 : String) : Nil
  File.write(path, <<-SH)
    #!/bin/bash
    target=0
    remote=()
    for a in "$@"; do
      if [ "$target" -eq 1 ]; then remote+=("$a"); continue; fi
      if [ "$a" = "127.0.0.1" ]; then target=1; fi
    done
    last="${remote[${#remote[@]}-1]}"
    if [ "$last" = "-s" ]; then
      script=$(cat)
    else
      script="${remote[*]}"
    fi
    case "$script" in
      *sudo*) echo "#{sha1}" ;;
      *) echo NOFILE ;;
    esac
    SH
  File.chmod(path, 0o755)
end

describe "copy plugin - checksum-first probe honors become" do
  it "runs the remote sha1sum probe through the task's become escalation" do
    src = File.tempname("copy-probe-become-src")
    File.write(src, "root-only copy source\n")
    sha1 = Digest::SHA1.new.file(src).hexfinal
    ssh = PluginSpecHelper.tmp_path("copy-probe-become-ssh")
    write_copy_probe_ssh(ssh, sha1)

    host = Krikri::Host.new("127.0.0.1", "admin", 1)
    host.vars = {
      "ansible_host"           => JSON::Any.new("127.0.0.1"),
      "ansible_ssh_executable" => JSON::Any.new(ssh),
    } of String => JSON::Any
    vars_context = host.vars.dup
    params = {"src" => src, "dest" => "/root/copy-probe-become.tar.gz"}
    executor = PrecomputedCopyMatchBecomeProbeExecutor.new([host] of Krikri::Host, [] of Krikri::Task)

    become_task = Krikri::Task.new("Copy as root", "ansible.builtin.copy")
    become_task.become_kw.value = true
    become_task.become_kw.explicit = true
    matched = executor.probe(become_task, params, host, vars_context,
      Krikri::VarSubstitutor.new(vars: vars_context, host_name: host.name))
    matched.wont_be_nil
    matched.not_nil!["__precomputed_match"].must_equal("true")

    plain_task = Krikri::Task.new("Copy unprivileged", "ansible.builtin.copy")
    raw = executor.probe(plain_task, params, host, vars_context,
      Krikri::VarSubstitutor.new(vars: vars_context, host_name: host.name))
    raw.must_be_nil
  ensure
    File.delete(src) if src && File.exists?(src)
  end
end
