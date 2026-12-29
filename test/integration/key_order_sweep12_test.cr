require "../minitest_helper"
require "file_utils"

# Registered-result key orders for the storage plugins (lvg, lvol,
# parted, mount), pinned to the orders live-captured against
# ansible-core on a real Ubuntu 22.04 host in round 992003
# (kop_storage): every probed task registered r and a following debug
# emitted `{{ r | to_json }}`, and krikri-role-tester's keyorder report
# compared the two engines' registered top-level key orders.
#
# Root-free verification boundary on this dev box (no passwordless
# sudo; no loop devices): only the shapes below are pinned
# end-to-end here. The remaining probe shapes - lvg_create/lvg_exists
# (vgcreate needs root), lvol_create/lvol_exists/lvol_check/lvol_fail
# (a real VG), and mount's mounted-state shapes - are verified against
# the captured
# real outputs only; they need privileges this suite must not assume.
# Their wire shapes are built from the same code paths these pins
# exercise (the same PluginResult constructions with the same
# key_order lists).
#
# The single shared-fix pin: ansible-core 2.21 rebuilds every registered
# result on its UnifiedTaskResult dataclass, so the collected
# `deprecations` lead the module's own keys (mount registers changed,
# failed, deprecations, name, opts, ... - live-verified vs 2.21.6; 2.19
# appended them after the module's keys instead).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# Same harness as key_order_sweep_test.cr (distinct name so the files
# can coexist in the generated minitest entrypoint): runs a playbook,
# then returns the dumped registered result's key order.
# Same harness as key_order_sweep_test.cr (distinct name so the files
# can coexist in the generated minitest entrypoint): runs a playbook,
# then returns the dumped registered result's key order. An explicit
# posix_version pins a playbook-adjacent ansible.posix MANIFEST.json so a
# spec can ask for the 2.1.x deprecation-bearing result shape.
private def run_registered_dump12(yaml : String, posix_version : String? = nil) : JSON::Any
  dump = PluginSpecHelper.tmp_path("key-order-dump12.json")
  root = PluginSpecHelper.tmp_path("key-order-sweep12-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(root)
  playbook = File.join(root, "playbook.yml")
  if version = posix_version
    posix = File.join(root, "collections", "ansible_collections", "ansible", "posix")
    FileUtils.mkdir_p(posix)
    File.write(File.join(posix, "MANIFEST.json"),
      %({"collection_info": {"namespace": "ansible", "name": "posix", "version": "#{version}"}}))
  end
  File.write(playbook, yaml.gsub("KRIKRI_DUMP_PATH", dump))
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  status.success?.must_equal(true)
  JSON.parse(File.read(dump))
ensure
  FileUtils.rm_rf(root) if root
end

private def lvm_tool_available?(name : String) : Bool
  !Process.find_executable(name).nil?
end

describe "storage plugin registered key order (round 992003 kop_storage)" do
  it "parted create registers [changed, disk, partitions, script, failed] on an unlabeled device" do
    # The loop-device state the round's probe starts from: a blank
    # device whose `parted -s -m ... print` exits non-zero with
    # "unrecognised disk label". Ansible parses the BYT; header anyway
    # (table "unknown"), builds the mklabel+mkpart script and succeeds -
    # krikri previously failed the task outright (the round's parted
    # recap divergence, py changed=17 vs cr changed=16).
    tmp = PluginSpecHelper.tmp_path("parted-create")
    FileUtils.mkdir_p(tmp)

    dump = run_registered_dump12(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: "truncate -s 200M #{tmp}/disk.img"
            args:
              creates: #{tmp}/disk.img
            changed_when: false
          - community.general.parted:
              device: #{tmp}/disk.img
              number: 1
              state: present
              label: msdos
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    dump.as_h.keys.must_equal(["changed", "failed", "disk", "partitions", "script"])
    dump["changed"].as_bool.must_equal(true)
    dump["script"].as_a.map(&.as_s).must_equal(["unit", "KiB", "mklabel", "msdos", "mkpart", "primary", "0%", "100%"])
    dump["disk"].as_h.keys.must_equal(["dev", "size", "unit", "table", "model", "logical_block", "physical_block"])
    dump["disk"]["table"].as_s.must_equal("msdos")
    dump["partitions"].as_a.size.must_equal(1)
    dump["partitions"][0].as_h.keys.must_equal(["num", "begin", "end", "size", "fstype", "name", "flags", "unit"])
    dump["partitions"][0]["num"].as_i64.must_equal(1)
    dump["partitions"][0]["begin"].as_f.must_equal(0.5)
    dump["failed"].as_bool.must_equal(false)
  end

  it "parted idempotent rerun registers the same key order with an empty script" do
    tmp = PluginSpecHelper.tmp_path("parted-exists")
    FileUtils.mkdir_p(tmp)

    keys = run_registered_dump12(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: "truncate -s 200M #{tmp}/disk.img"
            args:
              creates: #{tmp}/disk.img
            changed_when: false
          - community.general.parted:
              device: #{tmp}/disk.img
              number: 1
              state: present
              label: msdos
            changed_when: false
          - community.general.parted:
              device: #{tmp}/disk.img
              number: 1
              state: present
              label: msdos
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "disk", "partitions", "script"])
    keys["changed"].as_bool.must_equal(false)
    keys["script"].as_a.must_be_empty
    keys["partitions"][0]["num"].as_i64.must_equal(1)
  end

  it "parted failure on a missing device registers [rc, out, err, failed, msg, changed, exception]" do
    tmp = PluginSpecHelper.tmp_path("parted-fail")
    FileUtils.mkdir_p(tmp)

    keys = run_registered_dump12(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - community.general.parted:
              device: #{tmp}/nosuch.img
              number: 1
              state: present
            register: r
            ignore_errors: true
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "exception", "msg", "rc", "out", "err"])
    keys["failed"].as_bool.must_equal(true)
    keys["msg"].as_s.starts_with?("Error while getting device information with parted script:").must_equal(true)
    keys["exception"].as_s.must_equal("(traceback unavailable)")
  end

  it "rejects a number below 1 with Ansible's exact message" do
    result = PluginSpecHelper.run("parted", {"device" => "/dev/null", "number" => "0", "state" => "present"})

    # Direct plugin run: the module's own wire emission order (fail_json's
    # failed,msg,changed,exception); the 2.21 registered shape comes from
    # the controller's normalization, which a bare plugin run never sees.
    result.as_h.keys.must_equal(["failed", "msg", "changed", "exception"])
    result["msg"].as_s.must_equal("The partition number must be greater then 0.")
  end

  it "lvg failure on a missing PV device registers [failed, msg, changed, exception] with Ansible's Device not found. message" do
    # real lvg.py checks every requested PV for existence (after
    # realpath) before any LVM command runs - the round's lvg_fail
    # capture. Previously krikri marched into vgcreate and invented its
    # own "Failed to create volume group ..." wording.
    # The lookup has to succeed for the device check to be reached: real
    # lvg runs vgs (check_rc=True) first, and on this box the host's own
    # vgs fails with the non-root metadata-lock error, which real reports
    # as the task failure instead of "Device ... not found.".
    tmp = PluginSpecHelper.tmp_path("lvg-fail")
    FileUtils.mkdir_p(File.join(tmp, "bin"))
    File.write(File.join(tmp, "bin", "vgs"), "#!/bin/sh\nexit 0\n")
    File.chmod(File.join(tmp, "bin", "vgs"), 0o755)
    missing_pv = File.join(tmp, "nosuch_pv.img")

    keys = run_registered_dump12(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - community.general.lvg:
              vg: kop_vg_keyorder
              pvs: #{missing_pv}
              state: present
            environment:
              PATH: #{File.join(tmp, "bin")}:/usr/local/bin:/usr/bin:/bin
            register: r
            ignore_errors: true
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "exception", "msg"])
    keys["failed"].as_bool.must_equal(true)
    keys["msg"].as_s.must_equal("Device #{missing_pv} not found.")
  end

  it "lvol failure on a missing VG registers [rc, err, failed, msg, changed, exception] (fail_json rc/err kwargs lead)" do
    skip("no lvm binary") unless lvm_tool_available?("lvm")

    keys = run_registered_dump12(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - community.general.lvol:
              vg: kop_vg_definitely_not_here
              lv: kop_lv
              size: 64M
              state: present
            register: r
            ignore_errors: true
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "exception", "msg", "rc", "err"])
    keys["failed"].as_bool.must_equal(true)
    keys["msg"].as_s.must_equal("Volume group kop_vg_definitely_not_here does not exist.")
    (keys["rc"].as_i64 > 0).must_equal(true)
    keys["changed"].as_bool.must_equal(false)
  end

  it "mount success registers [changed, failed, deprecations, name, ..., fstype]" do
    fstab = PluginSpecHelper.tmp_path("mount-keyorder.fstab")

    keys = run_registered_dump12(<<-YAML, "2.1.0")
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.posix.mount:
              path: /var/tmp/kop-mnt-keyorder
              src: tmpfs
              fstype: tmpfs
              opts: size=16m
              state: present
              fstab: #{fstab}
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "warnings", "deprecations", "ansible_facts", "name", "opts", "dump", "passno", "fstab", "boot", "backup_file", "src", "fstype"])
    keys["changed"].as_bool.must_equal(true)
    # The mount module's ansible.module_utils._text imports still deprecate
    # under ansible-core 2.21 (mount.py:229); 2.21 collects every
    # deprecation the task raised into the registered result's leading
    # field block, so those entries precede the module's own keys (issue
    # #1000) - followed by the exit_json `warnings`-kwarg deprecation the
    # ansible.posix 2.1.x module line triggers on every success (issue
    # #1027). Live-verified vs 2.21.6.
    keys["deprecations"].as_a.map(&.["msg"].as_s).must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
      "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
    ])
  end

  it "mount unmounted registers [changed, failed, deprecations, name, ..., backup_file] (no src/fstype)" do
    fstab = PluginSpecHelper.tmp_path("mount-unmounted-keyorder.fstab")
    File.write(fstab, "tmpfs /var/tmp/kop-mnt-keyorder2 tmpfs defaults 0 0\n")

    keys = run_registered_dump12(<<-YAML, "2.1.0")
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.posix.mount:
              path: /var/tmp/kop-mnt-keyorder2
              state: unmounted
              fstab: #{fstab}
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML

    keys.as_h.keys.must_equal(["changed", "failed", "warnings", "deprecations", "ansible_facts", "name", "opts", "dump", "passno", "fstab", "boot", "backup_file"])
    # An unmounted against a path that is not mounted (all this sandbox
    # can do) is the round's mount_unmounted_again capture: changed
    # false, same key order - the changed-true umount variant differs
    # only in the changed value.
    keys["changed"].as_bool.must_equal(false)
    keys["backup_file"].as_s.must_equal("")
  end
end
