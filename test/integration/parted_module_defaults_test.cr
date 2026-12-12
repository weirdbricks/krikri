require "../minitest_helper"
require "file_utils"

# community.general.parted's argument_spec defaults and its Python
# truthiness tests, driven through a stub `parted` on the PATH so the
# module's own control flow decides the script (no block device is
# touched). Each expectation below was captured from real ansible-core
# 2.21.6 + community.general 12.5.0; the full transcripts live in the
# 2609-parted-defaults-empties-and-resize corpus case.
private def with_parted_shim(extra_env : Hash(String, String) = {} of String => String, &)
  dir = PluginSpecHelper.tmp_path("parted-shim-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  log = File.join(dir, "calls.log")
  shim = <<-'SHIM'
    #!/bin/sh
    printf '%s\n' "$*" >> "$KRIKRI_PARTED_LOG"
    case "$1" in
      --version)
        [ "$KRIKRI_PARTED_VERSION_FAIL" = "1" ] && exit 1
        echo "parted (GNU parted) 3.6"
        exit 0
        ;;
    esac
    device=""
    prev=""
    for arg in "$@"; do
      if [ "$arg" = "--" ]; then
        device="$prev"
        break
      fi
      prev="$arg"
    done
    case "$device" in
      /dev/krikri-part-boot)
        printf 'BYT;\n/dev/krikri-part-boot:21474836480B:scsi:512:512:msdos:FAKE DISK;\n1:1048576B:10737418240B:10736369664B:ext4::boot;\n'
        ;;
      /dev/krikri-part-name)
        printf 'BYT;\n/dev/krikri-part-name:21474836480B:scsi:512:512:gpt:FAKE GPT;\n1:1048576B:10737418240B:10736369664B::data:;\n'
        ;;
      /dev/krikri-part-pct)
        printf 'BYT;\n/dev/krikri-part-pct:10B:scsi:512:512:msdos:FAKE DISK;\n1:0B:3B:3B:ext4::;\n'
        ;;
      /dev/krikri-part-exponent)
        printf 'BYT;\n/dev/krikri-part-exponent:10737418240B:scsi:512:512:msdos:FAKE DISK;\n1:0B:1024B:1024B:ext4::;\n'
        ;;
      *)
        printf 'Error: Could not stat device %s - No such file or directory.\n' "$device" >&2
        exit 1
        ;;
    esac
    exit 0
    SHIM
  File.write(File.join(dir, "parted"), shim)
  File.chmod(File.join(dir, "parted"), 0o755)
  env = {
    "PATH"              => "#{dir}:/usr/bin:/bin",
    "KRIKRI_PARTED_LOG" => log,
  }.merge(extra_env)
  yield env.to_json, log
ensure
  FileUtils.rm_rf(dir) if dir
end

describe "parted plugin defaults and invocations" do
  it "defaults an omitted state to info and only prints" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "_environment" => env,
      })

      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["script"].as_a.map(&.as_s).must_equal(["unit", "KiB", "print"])
      result["disk"]["table"].as_s.must_equal("msdos")
    end
  end

  it "probes parted --version on every device read" do
    with_parted_shim do |env, log|
      PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "_environment" => env,
      })

      # Real's get_device_info starts with check_parted_label, which probes
      # the version, and a plain info task reads the device twice (before
      # and after the branch) - so two probes, not a single cached one.
      File.read_lines(log).count { |line| line == "--version" }.must_equal(2)
    end
  end

  it "fails a plain info task when parted --version cannot run" do
    with_parted_shim({"KRIKRI_PARTED_VERSION_FAIL" => "1"}) do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to get parted version.")
      result["rc"].as_i64.must_equal(1)
    end
  end

  it "takes no action for a literal empty flags list" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "number"       => "1",
        "state"        => "present",
        "flags"        => "[]",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result["script"].as_a.must_be_empty
    end
  end

  it "treats an explicitly empty flags value as one empty flag" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run_raw("parted", {
        "device"       => JSON::Any.new("/dev/krikri-part-boot"),
        "number"       => JSON::Any.new("1"),
        "state"        => JSON::Any.new("present"),
        "flags"        => JSON::Any.new(""),
        "_environment" => JSON::Any.new(env),
      })

      result["changed"].as_bool.must_equal(true)
      result["script"].as_a.map(&.as_s).must_equal(
        ["unit", "KiB", "set", "1", "", "on", "set", "1", "boot", "off"])
    end
  end

  it "treats an explicit null flags value as no flags at all" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run_raw("parted", {
        "device"       => JSON::Any.new("/dev/krikri-part-boot"),
        "number"       => JSON::Any.new("1"),
        "state"        => JSON::Any.new("present"),
        "flags"        => JSON::Any.new(nil),
        "_environment" => JSON::Any.new(env),
      })

      result["changed"].as_bool.must_equal(false)
      result["script"].as_a.must_be_empty
    end
  end

  it "splits a flags string only on commas, never on whitespace" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "number"       => "1",
        "state"        => "present",
        "flags"        => "lvm boot",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result["script"].as_a.map(&.as_s).must_equal(
        ["unit", "KiB", "set", "1", "lvm boot", "on", "set", "1", "boot", "off"])
    end
  end

  it "passes an explicitly empty fs_type to mkpart" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-boot",
        "number"       => "2",
        "state"        => "present",
        "fs_type"      => "",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result["script"].as_a.map(&.as_s).must_equal(
        ["unit", "KiB", "mkpart", "primary", "", "0%", "100%"])
    end
  end

  it "passes an explicitly empty name through to the name script" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-name",
        "number"       => "1",
        "state"        => "present",
        "label"        => "gpt",
        "name"         => "",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result["script"].as_a.map(&.as_s).must_equal(["unit", "KiB", "name", "1", "\"\""])
    end
  end

  it "truncates a percentage part_end to an int before the byte conversion" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-pct",
        "number"       => "1",
        "state"        => "present",
        "unit"         => "B",
        "resize"       => "true",
        "part_end"     => "33%",
        "_environment" => env,
      })

      # 10B disk * 33% -> int(3.3) -> 3B, which is exactly the current end.
      result["changed"].as_bool.must_equal(false)
      result["script"].as_a.must_be_empty
    end
  end

  it "converts SI and IEC sizes with real's asymmetric exponents" do
    with_parted_shim do |env, _log|
      result = PluginSpecHelper.run("parted", {
        "device"       => "/dev/krikri-part-exponent",
        "number"       => "1",
        "state"        => "present",
        "unit"         => "B",
        "resize"       => "true",
        "part_end"     => "1KiB",
        "_environment" => env,
      })

      # In unit B the current end is 1024B and 1KiB is 1024 bytes: equal.
      # krikri's old SI exponent (index + 1) scaled the current end by 1000.
      result["changed"].as_bool.must_equal(false)
      result["script"].as_a.must_be_empty
    end
  end
end
