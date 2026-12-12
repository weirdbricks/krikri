require "../minitest_helper"
require "file_utils"

# Issue #2618 - lvg parity: the probes real lvg.py runs on an existing VG
# (vgchange/lv_attr, pvdisplay/pvresize, pvs -o uuid/pvchange), the
# get_bin_path gates in front of every tool, the pvs type=list/elements=str
# conversion, os.path.realpath's missing-path semantics and parse_pvs's
# /dev/dm-N -> dmsetup mapping.
#
# Every case pins real's exact argv (a fake LVM tool set logs each call) and
# the registered result shape; the transcripts live in the divergence corpus
# (test/fixtures/divergence/2618-lvg-*). Live-verified against
# ansible-playbook 2.21.6 with community.general 12.5.0 (krikri's baked
# collection pin) by running both engines over the same fake tool set.
private LVG_FAKE = <<-SH
#!/bin/sh
d="$LVG_TEST_DIR"
name=${0##*/}
{ printf '%s' "$name"; for arg in "$@"; do printf '\t%s' "$arg"; done; printf '\n'; } >> "$d/cmds.log"
if [ -f "$d/$name.rc" ]; then
  [ -f "$d/$name.out" ] && cat "$d/$name.out"
  [ -f "$d/$name.err" ] && cat "$d/$name.err" >&2
  exit "$(cat "$d/$name.rc")"
fi
case "$*" in
  *"--help"*) [ -f "$d/$name.help" ] && cat "$d/$name.help"; exit 0 ;;
  *"-o lv_attr"*) [ -f "$d/vgs.lvattr" ] && cat "$d/vgs.lvattr"; exit 0 ;;
  "-o uuid"*|*"-o uuid"*) c="$d/pvs.uuid.count"; n=$(cat "$c" 2>/dev/null || echo 0); echo $((n+1)) > "$c"
    if [ "$n" -ge 1 ]; then cat "$d/pvs.uuid2" 2>/dev/null; else cat "$d/pvs.uuid" 2>/dev/null; fi; exit 0 ;;
  *"--units b"*) c="$d/pvdisplay.count"; n=$(cat "$c" 2>/dev/null || echo 0); echo $((n+1)) > "$c"
    if [ "$n" -ge 1 ]; then cat "$d/pvdisplay2" 2>/dev/null; else cat "$d/pvdisplay" 2>/dev/null; fi; exit 0 ;;
esac
[ -f "$d/$name.out" ] && cat "$d/$name.out"
exit 0
SH

private LVG_TOOLS = %w[vgs pvs pvcreate pvchange pvdisplay pvresize vgcreate
  vgchange vgextend vgreduce vgremove dmsetup]

private def lvg_fake_dir : String
  dir = PluginSpecHelper.tmp_path("lvg-2618-#{Random::Secure.hex(4)}")
  bin = File.join(dir, "bin")
  FileUtils.mkdir_p(bin)
  File.write(File.join(bin, "fake_lvm"), LVG_FAKE)
  File.chmod(File.join(bin, "fake_lvm"), 0o755)
  LVG_TOOLS.each { |tool| File.symlink("fake_lvm", File.join(bin, tool)) }
  dir
end

private def lvg_fake_env(dir : String) : Hash(String, String)
  {"PATH" => "#{File.join(dir, "bin")}:#{ENV["PATH"]? || ""}", "LVG_TEST_DIR" => dir}
end

# One argv per line, tab-separated: an argument may itself contain spaces
# (the pvs --select filter does).
private def lvg_commands(dir : String) : Array(Array(String))
  log = File.join(dir, "cmds.log")
  File.exists?(log) ? File.read_lines(log).map(&.split('\t')) : [] of Array(String)
end

private def lvg_run(dir : String, params : Hash(String, String), chdir : String? = nil,
                    env : Hash(String, String)? = nil) : JSON::Any
  PluginSpecHelper.run("lvg", params, env: lvg_fake_env(dir).merge(env || {} of String => String),
    chdir: chdir || dir)
end

# A successful module result never carries a `failed` key on the plugin wire
# (AnsibleModule only adds it on fail_json; the controller backfills false for
# the registered copy).
private def lvg_failed?(result : JSON::Any) : Bool
  result["failed"]?.try(&.as_bool) == true
end

# real's pvs --select filter, built from itertools.chain(dev_list,
# module.params["pvs"]) - the resolved name and the given name both appear.
private def lvg_pvs_select(pv : String, vg : String = "vg1") : Array(String)
  ["pvs", "--noheadings", "-o", "pv_name,vg_name", "--separator", ";",
   "--select", "pv_name = #{pv} || pv_name = #{pv} || vg_name = #{vg}"]
end

private VGS_DISCOVERY = ["vgs", "--noheadings", "-o", "vg_name,pv_count,lv_count", "--separator", ";"]
private PVS_PROBE_ALL = ["pvs", "--noheadings", "-o", "pv_name,vg_name", "--separator", ";"]

describe "lvg plugin - issue 2618 probes and argument conversion" do
  it "runs vgs without the vg argument and reports a non-zero exit like run_command(check_rc=True)" do
    dir = lvg_fake_dir
    File.write(File.join(dir, "vgs.rc"), "5")
    File.write(File.join(dir, "vgs.err"), "  /run/lock/lvm/P_global:aux: open failed: Permission denied\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "/dev/loop0"})

    lvg_failed?(result).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["rc"].as_i64.must_equal(5)
    result["msg"].as_s.must_equal("  /run/lock/lvm/P_global:aux: open failed: Permission denied")
    result["stderr"].as_s.must_equal("  /run/lock/lvm/P_global:aux: open failed: Permission denied\n")
    result["stdout"].as_s.must_equal("")
    result["stderr_lines"].as_a.map(&.as_s).must_equal(["  /run/lock/lvm/P_global:aux: open failed: Permission denied"])
    result["stdout_lines"].as_a.size.must_equal(0)
    # basic.py's _clean_args: the resolved absolute binary, shlex-quoted args.
    result["cmd"].as_s.must_equal("#{File.join(dir, "bin", "vgs")} --noheadings -o vg_name,pv_count,lv_count --separator ';'")
    # No vg argument - real lists every group and filters in Python.
    lvg_commands(dir).must_equal([VGS_DISCOVERY])
  end

  it "treats a present-state call without pvs on an existing VG as a no-op (never vgreduce)" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")

    result = lvg_run(dir, {"vg" => "vg1"})

    lvg_failed?(result).must_equal(false)
    result["changed"].as_bool.must_equal(false)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, PVS_PROBE_ALL])
  end

  it "probes with real's vgs argv (no vg argument, Python-side filtering)" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "other;1;0\nvg1;0;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv})

    result["changed"].as_bool.must_equal(false)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, lvg_pvs_select(pv)])
  end

  it "runs vgchange for state active, driven by --help and the lv_attr column" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "vgs.lvattr"), "  -wi-------;disabled\n")
    File.write(File.join(dir, "vgchange.help"), "  --activate | -a\n  --setautoactivation\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")

    result = lvg_run(dir, {"vg" => "vg1", "state" => "active"})

    lvg_failed?(result).must_equal(false)
    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, PVS_PROBE_ALL,
                                  ["vgchange", "--help"],
                                  ["vgs", "--noheadings", "-o", "lv_attr,autoactivation", "--separator", ";", "vg1"],
                                  ["vgchange", "--setautoactivation", "y", "vg1"],
                                  ["vgchange", "--activate", "y", "vg1"]])
  end

  it "runs vgchange --activate for state inactive and skips autoactivation when unsupported" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "vgs.lvattr"), "  -wi-ao----\n")
    File.write(File.join(dir, "vgchange.help"), "  --activate | -a\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")

    result = lvg_run(dir, {"vg" => "vg1", "state" => "inactive"})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, PVS_PROBE_ALL,
                                  ["vgchange", "--help"],
                                  ["vgs", "--noheadings", "-o", "lv_attr", "--separator", ";", "vg1"],
                                  ["vgchange", "--activate", "n", "vg1"]])
  end

  it "leaves state inactive unchanged when every LV is already inactive" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "vgs.lvattr"), "  -wi-------\n")
    File.write(File.join(dir, "vgchange.help"), "  --activate | -a\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")

    result = lvg_run(dir, {"vg" => "vg1", "state" => "inactive"})

    result["changed"].as_bool.must_equal(false)
    lvg_commands(dir).wont_include(["vgchange", "--activate", "n", "vg1"])
  end

  it "runs vgchange -u for reset_vg_uuid outside check mode and only reports it inside" do
    dir = lvg_fake_dir
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")

    result = lvg_run(dir, {"vg" => "vg1", "reset_vg_uuid" => "true"})
    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, PVS_PROBE_ALL, ["vgchange", "-u", "vg1"]])

    check_dir = lvg_fake_dir
    File.write(File.join(check_dir, "vgs.out"), "vg1;1;0\n")
    result = lvg_run(check_dir, {"vg" => "vg1", "reset_vg_uuid" => "true", "_ansible_check_mode" => "true"})
    result["changed"].as_bool.must_equal(true)
    lvg_commands(check_dir).wont_include(["vgchange", "-u", "vg1"])
  end

  it "resets a PV's UUID with pvs -o uuid, pvchange -u, pvs -o uuid" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvs.uuid"), "  U1\n")
    File.write(File.join(dir, "pvs.uuid2"), "  U2\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "reset_pv_uuid" => "true"})

    result["changed"].as_bool.must_equal(true)
    lvg_failed?(result).must_equal(false)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, lvg_pvs_select(pv),
                                  ["pvs", "--noheadings", "-o", "uuid", pv],
                                  ["pvchange", "-u", pv],
                                  ["pvs", "--noheadings", "-o", "uuid", pv]])
  end

  it "still reads the original PV UUID in check mode but never runs pvchange" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvs.uuid"), "  U1\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "reset_pv_uuid" => "true",
                           "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).wont_include(["pvchange", "-u", pv])
    lvg_commands(dir).must_include(["pvs", "--noheadings", "-o", "uuid", pv])
  end

  it "fails with pvchange's rc/err/out when the UUID did not change" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvs.uuid"), "  SAME\n")
    File.write(File.join(dir, "pvs.uuid2"), "  SAME\n")
    File.write(File.join(dir, "pvchange.rc"), "7")
    File.write(File.join(dir, "pvchange.err"), "pvchange boom\n")
    File.write(File.join(dir, "pvchange.out"), "pvchange out\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "reset_pv_uuid" => "true"})

    lvg_failed?(result).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("PV (#{pv}) UUID change failed")
    result["rc"].as_i64.must_equal(7)
    result["err"].as_s.must_equal("pvchange boom\n")
    result["out"].as_s.must_equal("pvchange out\n")
  end

  it "resizes a PV with pvdisplay -> pvresize -> pvdisplay and reports changed" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvdisplay"), "10485760;1048576;1048576;4194304\n")
    File.write(File.join(dir, "pvdisplay2"), "10485760;9437184;1048576;4194304\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "pvresize" => "true"})

    result["changed"].as_bool.must_equal(true)
    lvg_failed?(result).must_equal(false)
    pvdisplay_argv = ["pvdisplay", pv, "--units", "b", "--columns", "--noheadings",
                      "--nosuffix", "--separator", ";", "-o", "dev_size,pv_size,pe_start,vg_extent_size"]
    lvg_commands(dir).must_equal([VGS_DISCOVERY, lvg_pvs_select(pv),
                                  pvdisplay_argv, ["pvresize", pv], pvdisplay_argv])
  end

  it "fails with the pvresize command's rc/err/out when the PV size did not grow" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvdisplay"), "10485760;1048576;1048576;4194304\n")
    File.write(File.join(dir, "pvdisplay2"), "10485760;1048576;1048576;4194304\n")
    File.write(File.join(dir, "pvresize.rc"), "3")
    File.write(File.join(dir, "pvresize.err"), "pvresize boom\n")
    File.write(File.join(dir, "pvresize.out"), "pvresize out\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "pvresize" => "true"})

    lvg_failed?(result).must_equal(true)
    result["msg"].as_s.must_equal("Failed executing pvresize command.")
    result["rc"].as_i64.must_equal(3)
    result["err"].as_s.must_equal("pvresize boom\n")
    result["out"].as_s.must_equal("pvresize out\n")
  end

  it "only reads the PV sizes in check mode" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;0\n")
    File.write(File.join(dir, "pvs.out"), "#{pv};vg1\n")
    File.write(File.join(dir, "pvdisplay"), "10485760;1048576;1048576;4194304\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "pvresize" => "true",
                           "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).wont_include(["pvresize", pv])
  end

  it "expands $name/${name} and a leading ~ in every argv element like run_command" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "")
    File.write(File.join(dir, "pvs.out"), "")

    result = lvg_run(dir, {"vg" => "$LVGVG", "pvs" => pv,
                           "pv_options" => "--foo $LVGOPT", "vg_options" => "--bar ${LVGOPT}"},
      env: {"LVGVG" => "vgx", "LVGOPT" => "optval"})

    lvg_failed?(result).must_equal(false)
    lvg_commands(dir).must_include(["pvcreate", "--foo", "optval", "-f", pv])
    lvg_commands(dir).must_include(["vgcreate", "--bar", "optval", "-s", "4", "vgx", pv])
  end

  it "skips the vgs lookup entirely when vg is the empty string" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "pvs.out"), "")

    result = lvg_run(dir, {"vg" => "", "pvs" => pv})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).wont_include(VGS_DISCOVERY)
    lvg_commands(dir).must_include(["pvcreate", "-f", pv])
  end

  it "adds --setautoactivation to vgcreate for active/inactive new VGs when supported" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "")
    File.write(File.join(dir, "pvs.out"), "")
    File.write(File.join(dir, "vgcreate.help"), "  --activate | -a\n  --setautoactivation\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "state" => "inactive"})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, lvg_pvs_select(pv),
                                  ["vgcreate", "--help"],
                                  ["pvcreate", "-f", pv],
                                  ["vgcreate", "--setautoactivation", "n", "-s", "4", "vg1", pv]])
  end

  it "does not duplicate --setautoactivation already given in vg_options" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "")
    File.write(File.join(dir, "pvs.out"), "")
    File.write(File.join(dir, "vgcreate.help"), "  --setautoactivation\n")

    lvg_run(dir, {"vg" => "vg1", "pvs" => pv, "state" => "active",
                  "vg_options" => "--setautoactivation y"})

    lvg_commands(dir).must_include(["vgcreate", "--setautoactivation", "y", "-s", "4", "vg1", pv])
    lvg_commands(dir).wont_include(["vgcreate", "--setautoactivation", "y", "--setautoactivation", "y", "-s", "4", "vg1", pv])
  end

  it "maps a /dev/dm-N PV name through dmsetup before diffing" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "pvs.out"), "/dev/dm-0;vg1\n")
    File.write(File.join(dir, "dmsetup.out"), "vg1-lv\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv})

    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_equal([VGS_DISCOVERY, lvg_pvs_select(pv),
                                  ["dmsetup", "info", "-C", "--noheadings", "-o", "name", "/dev/dm-0"],
                                  ["pvcreate", "-f", pv],
                                  ["vgextend", "vg1", pv],
                                  ["vgreduce", "--force", "vg1", "/dev/mapper/vg1-lv"]])
  end

  it "fails with dmsetup's rc/err when the mapper lookup fails" do
    dir = lvg_fake_dir
    pv = File.join(dir, "pv0")
    File.touch(pv)
    File.write(File.join(dir, "vgs.out"), "vg1;1;1\n")
    File.write(File.join(dir, "pvs.out"), "/dev/dm-0;vg1\n")
    File.write(File.join(dir, "dmsetup.rc"), "9")
    File.write(File.join(dir, "dmsetup.err"), "dm boom\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => pv})

    lvg_failed?(result).must_equal(true)
    result["msg"].as_s.must_equal("Failed executing dmsetup command.")
    result["rc"].as_i64.must_equal(9)
    result["err"].as_s.must_equal("dm boom\n")
  end

  it "converts pvs like check_type_list/elements=str" do
    # A space-separated STRING is one device: split(",") only.
    dir = lvg_fake_dir
    FileUtils.mkdir_p(File.join(dir, "dev"))
    File.touch(File.join(dir, "dev", "a"))
    File.touch(File.join(dir, "dev", "b"))
    File.write(File.join(dir, "vgs.out"), "")
    File.write(File.join(dir, "pvs.out"), "")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "dev/a dev/b"})
    result["msg"].as_s.must_equal("Device #{dir}/dev/a dev/b not found.")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "dev/a, dev/b"})
    result["msg"].as_s.must_equal("Device #{dir}/ dev/b not found.")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "[]"})
    result["msg"].as_s.must_equal("No physical volumes given.")

    # An empty string is ONE empty device, which realpath resolves to the cwd.
    result = lvg_run(dir, {"vg" => "vg1", "pvs" => ""})
    result["changed"].as_bool.must_equal(true)
    lvg_commands(dir).must_include(["pvcreate", "-f", dir])
    lvg_commands(dir).must_include(["vgcreate", "-s", "4", "vg1", dir])
  end

  it "resolves a relative path with missing components like os.path.realpath" do
    dir = lvg_fake_dir
    File.write(File.join(dir, "vgs.out"), "")
    File.write(File.join(dir, "pvs.out"), "")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "no/such/dev"})

    lvg_failed?(result).must_equal(true)
    result["msg"].as_s.must_equal("Device #{dir}/no/such/dev not found.")
  end

  it "crashes on a malformed vgs row like real's parse_vgs int()" do
    dir = lvg_fake_dir
    File.write(File.join(dir, "vgs.out"), "vg1;x;0\n")

    result = lvg_run(dir, {"vg" => "vg1", "pvs" => "/dev/loop0"})
    result["msg"].as_s.must_equal("Task failed: Module failed: invalid literal for int() with base 10: 'x'")

    short = lvg_fake_dir
    File.write(File.join(short, "vgs.out"), "vg1;1\n")
    result = lvg_run(short, {"vg" => "vg1", "pvs" => "/dev/loop0"})
    result["msg"].as_s.must_equal("Task failed: Module failed: list index out of range")
  end
end
