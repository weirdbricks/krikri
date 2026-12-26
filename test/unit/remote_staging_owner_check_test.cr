require "../minitest_helper"
require "file_utils"
require "../../src/krikri/remote_staging"

# Issue #3583: the staging-dir ownership/symlink check must work on BSD/macOS
# stat (`-f %u`, no `-c`) and GNU coreutils/busybox (`-c %u`), and must fail
# closed when the owner cannot be read or the answer is not numeric.
private def staging_unsafe_exit(path : String, path_env : String = ENV["PATH"]? || "/usr/bin:/bin") : Int32
  script = "#{Krikri::RemoteStaging.staging_check_functions}\nkrikri_staging_unsafe \"$1\"\n"
  status = Process.run("/bin/sh", ["-c", script, "krikri-staging-check", path],
    output: Process::Redirect::Close,
    error: Process::Redirect::Close,
    env: {"PATH" => path_env})
  status.exit_code
end

private def with_fake_stat(body : String, & : String ->)
  dir = PluginSpecHelper.tmp_path("fake-stat-#{Random::Secure.hex(4)}")
  bin = File.join(dir, "bin")
  FileUtils.mkdir_p(bin)
  stat = File.join(bin, "stat")
  File.write(stat, body)
  File.chmod(stat, 0o755)
  yield "#{bin}:#{ENV["PATH"]? || "/usr/bin:/bin"}"
ensure
  PluginSpecHelper.force_rm_rf(dir) if dir
end

describe "RemoteStaging portable owner/symlink check (issue #3583)" do
  it "accepts a directory owned by the current user" do
    dir = PluginSpecHelper.tmp_path("owner-check-own-#{Random::Secure.hex(4)}")
    begin
      FileUtils.mkdir_p(dir)
      staging_unsafe_exit(dir).must_equal(1)
    ensure
      PluginSpecHelper.force_rm_rf(dir)
    end
  end

  it "refuses a symlink even when it points at an owned directory" do
    base = PluginSpecHelper.tmp_path("owner-check-link-#{Random::Secure.hex(4)}")
    target = File.join(base, "target")
    link = File.join(base, "link")
    begin
      FileUtils.mkdir_p(target)
      File.symlink(target, link)
      staging_unsafe_exit(link).must_equal(0)
    ensure
      PluginSpecHelper.force_rm_rf(base)
    end
  end

  it "refuses a foreign-owned directory reported by a BSD-style stat -f %u" do
    dir = PluginSpecHelper.tmp_path("owner-check-foreign-#{Random::Secure.hex(4)}")
    begin
      FileUtils.mkdir_p(dir)
      fake = <<-SH
        #!/bin/sh
        case "$1" in
          -c) echo "stat: illegal option -- c" >&2; exit 1 ;;
          -f) echo 4242; exit 0 ;;
        esac
        exit 1
        SH
      with_fake_stat(fake) do |path_env|
        staging_unsafe_exit(dir, path_env).must_equal(0)
      end
    ensure
      PluginSpecHelper.force_rm_rf(dir)
    end
  end

  it "fails closed when the owner cannot be read" do
    dir = PluginSpecHelper.tmp_path("owner-check-unreadable-#{Random::Secure.hex(4)}")
    begin
      FileUtils.mkdir_p(dir)
      fake = <<-SH
        #!/bin/sh
        exit 1
        SH
      with_fake_stat(fake) do |path_env|
        staging_unsafe_exit(dir, path_env).must_equal(0)
      end
    ensure
      PluginSpecHelper.force_rm_rf(dir)
    end
  end

  it "fails closed when the owner answer is not numeric (GNU stat -f prose)" do
    dir = PluginSpecHelper.tmp_path("owner-check-garbage-#{Random::Secure.hex(4)}")
    begin
      FileUtils.mkdir_p(dir)
      fake = <<-SH
        #!/bin/sh
        case "$1" in
          -c) echo "stat: illegal option -- c" >&2; exit 1 ;;
          -f) echo "File: /var/tmp"; exit 0 ;;
        esac
        exit 1
        SH
      with_fake_stat(fake) do |path_env|
        staging_unsafe_exit(dir, path_env).must_equal(0)
      end
    ensure
      PluginSpecHelper.force_rm_rf(dir)
    end
  end

  it "fails closed when stat succeeds with an empty answer" do
    dir = PluginSpecHelper.tmp_path("owner-check-empty-#{Random::Secure.hex(4)}")
    begin
      FileUtils.mkdir_p(dir)
      fake = <<-SH
        #!/bin/sh
        exit 0
        SH
      with_fake_stat(fake) do |path_env|
        staging_unsafe_exit(dir, path_env).must_equal(0)
      end
    ensure
      PluginSpecHelper.force_rm_rf(dir)
    end
  end
end
