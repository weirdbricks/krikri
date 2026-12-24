require "../minitest_helper"
require "file_utils"

# #3453: detect_handler probes the five tar flags with `tar --list`,
# and handler_failure_reasons used to re-run the same five probes to
# build the failure reasons (10+ commands, and the two passes could
# disagree). The probe results are now reused, so a non-archive costs
# exactly five `tar --list` probes. A stub tar on a private PATH logs
# every invocation; the real `unzip` stays on PATH so the zip handlers
# decline exactly as they do on a real host.
describe "unarchive tar handler probe reuse (#3453)" do
  serial!

  it "probes each tar flag once when no handler fits" do
    dir = PluginSpecHelper.tmp_path("unarchive-probe-count-3453")
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    log = File.join(dir, "tar.log")
    stub = <<-'SHIM'
      #!/bin/sh
      echo "$@" >> "$KRIKRI_TAR_CALLS"
      case "$*" in
        *--version*)
          echo "tar (GNU tar) 1.35"
          exit 0
          ;;
        *--list*)
          echo "stub tar: cannot list" >&2
          exit 2
          ;;
      esac
      exit 0
    SHIM
    tar_stub = File.join(dir, "tar")
    File.write(tar_stub, stub)
    File.chmod(tar_stub, 0o755)

    src = PluginSpecHelper.tmp_path("unarchive-probe-src-3453.tar.gz")
    File.write(src, "not an archive\n")
    dest = PluginSpecHelper.tmp_path("unarchive-probe-dest-3453")
    Dir.mkdir_p(dest)

    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"},
      env: {"PATH" => "#{dir}:#{ENV["PATH"]?}", "KRIKRI_TAR_CALLS" => log})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(%(Failed to find handler for "#{src}"))
    result["msg"].as_s.must_include("stub tar: cannot list")
    # Five flags (-z, plain, -j, -J, zstd), one probe each: the
    # failure reasons reuse detect_handler's results instead of
    # re-running the probes.
    list_probes = File.read(log).lines.count { |line| line.includes?("--list") }
    list_probes.must_equal(5)
  end
end
