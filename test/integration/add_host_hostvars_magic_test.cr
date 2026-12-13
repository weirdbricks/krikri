require "../minitest_helper"

# Pins the hostvars entry of an add_host-created host against
# ansible-core 2.21.6 (live-verified via
# `{{ hostvars['dyn1'] | dictsort | to_json }}`): the entry carries the
# play-INDEPENDENT magic variables real defines there -
# inventory_hostname/_short, group_names (THE NEW HOST's groups, not the
# reading host's), groups, playbook_dir, inventory_dir/inventory_file,
# ansible_version, ansible_check_mode/diff_mode, ansible_forks,
# ansible_inventory_sources, ansible_run_tags/ansible_skip_tags,
# ansible_verbosity, ansible_playbook_python, ansible_config_file -
# alongside the host's own vars. The PLAY-scoped half (ansible_play_name,
# ansible_play_hosts_all/ansible_play_hosts/ansible_play_batch, play_hosts)
# is NOT in the entry: 2.21.6's HostVars.raw_get() calls
# get_vars(host=host, include_hostvars=False) with no play, so
# _get_magic_variables skips its `if play:` blocks (issue #2290; until then
# this pinned 2.19.11's behaviour of carrying them).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_two_play_and_dump : JSON::Any
  dump = PluginSpecHelper.tmp_path("addhost-hostvars-#{Random::Secure.hex(4)}.json")
  inventory = PluginSpecHelper.tmp_path("addhost-hostvars.inv")
  File.write(inventory, "control1 ansible_connection=local\n")
  playbook = PluginSpecHelper.tmp_path("addhost-hostvars.yml")
  File.write(playbook, <<-YAML)
    - hosts: control1
      gather_facts: false
      connection: local
      tasks:
        - ansible.builtin.add_host:
            name: dyn1.example.com
            groups: newgrp
            ansible_host: 1.2.3.4

    - hosts: control1
      gather_facts: false
      connection: local
      tasks:
        - name: dump
          ansible.builtin.copy:
            content: |-
              {{ hostvars['dyn1.example.com'] | to_json }}
            dest: #{dump}
    YAML
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output)
  unless status.success?
    raise "krikri-playbook failed: #{output}"
  end
  JSON.parse(File.read(dump))
end

describe "add_host hostvars magic variables" do
  it "carries the new host's own per-host magic vars, not the reading host's" do
    entry = run_two_play_and_dump.as_h

    entry["inventory_hostname"].as_s.must_equal("dyn1.example.com")
    entry["inventory_hostname_short"].as_s.must_equal("dyn1")
    entry["group_names"].as_a.map(&.as_s).must_equal(["newgrp"])
    entry["ansible_host"].as_s.must_equal("1.2.3.4")
  end

  it "carries the play-independent magic vars" do
    entry = run_two_play_and_dump.as_h

    groups = entry["groups"].as_h
    groups["newgrp"].as_a.map(&.as_s).must_equal(["dyn1.example.com"])
    groups.has_key?("all").must_equal(true)

    entry.has_key?("playbook_dir").must_equal(true)
    # A host add_host CREATED has no inventory source behind it, so real's
    # InventoryData.add_host leaves both path vars at None - re-measured on
    # ansible-core 2.21.6 with this playbook (issue #2630; the entry used to
    # carry this inventory's own path here).
    entry["inventory_dir"].raw.must_be_nil
    entry["inventory_file"].raw.must_be_nil

    version = entry["ansible_version"].as_h
    version.has_key?("full").must_equal(true)
    version.has_key?("major").must_equal(true)

    entry["ansible_check_mode"].as_bool.must_equal(false)
    entry["ansible_diff_mode"].as_bool.must_equal(false)
    entry["ansible_verbosity"].as_i.must_equal(0)
    entry["ansible_forks"].as_i.must_equal(5)
    # Real carries the ansible_facts dict form even when nothing was
    # gathered (empty dict) - live-verified vs 2.21.6.
    entry["ansible_facts"].as_h.size.must_equal(0)
    entry["ansible_run_tags"].as_a.map(&.as_s).must_equal(["all"])
    entry["ansible_skip_tags"].as_a.size.must_equal(0)
    entry.has_key?("ansible_inventory_sources").must_equal(true)
    # 2.21.6 sets these two unconditionally, hostvars view included.
    entry.has_key?("ansible_playbook_python").must_equal(true)
    entry.has_key?("ansible_config_file").must_equal(true)
  end

  it "leaves the play-scoped magic vars out of the hostvars entry" do
    entry = run_two_play_and_dump.as_h

    # 2.21.6's HostVars.raw_get() builds the entry from
    # get_vars(host=host, include_hostvars=False), where play is None and
    # _get_magic_variables never reaches the play-scoped block - so a
    # hostvars read of any of these is undefined, exactly as in real.
    {"ansible_play_name", "ansible_play_hosts_all", "ansible_play_hosts",
     "ansible_play_batch", "play_hosts"}.each do |key|
      entry.has_key?(key).must_equal(false)
    end
  end
end

# groups['all'] ordering once a play has add_host'ed hosts (issue #835,
# bloxberg.corosync_pacemaker's `query('inventory_hostnames', 'all')` loop
# printed its skipping lines in the opposite item order). Real
# add_dynamic_host adds the new host DIRECTLY to the 'all' group while
# inventory-parsed hosts live in 'ungrouped', and the 'all' group's host
# enumeration lists its direct members before its children's - so the magic
# var reads [added hosts in add order, then the inventory's own hosts]
# (live-verified vs ansible-core 2.19.11: two inventory hosts plus two
# add_host calls read all=[zeta, alpha, zhost, ahost] while ungrouped stayed
# [zhost, ahost, zeta, alpha]; re-adding an EXISTING host name does not move
# it, add_dynamic_host only adds a missing name to 'all').
describe "add_host groups['all'] ordering" do
  it "lists dynamically added hosts before the inventory's own hosts" do
    inventory = PluginSpecHelper.tmp_path("addhost-group-order.inv")
    File.write(inventory, "zhost ansible_connection=local\nahost ansible_connection=local\n")
    playbook = PluginSpecHelper.tmp_path("addhost-group-order.yml")
    dump = PluginSpecHelper.tmp_path("addhost-group-order.json")
    File.write(playbook, <<-YAML)
      - hosts: zhost
        gather_facts: false
        connection: local
        tasks:
          - ansible.builtin.add_host:
              name: zeta
          - ansible.builtin.add_host:
              name: alpha
              groups: web
          - ansible.builtin.add_host:
              name: zhost

      - hosts: zhost
        gather_facts: false
        connection: local
        tasks:
          - name: dump
            ansible.builtin.copy:
              content: |
                all={{ groups['all'] }}
                ungrouped={{ groups['ungrouped'] }}
                query={{ query('inventory_hostnames', 'all') }}
              dest: #{dump}
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output)
    unless status.success?
      raise "krikri-playbook failed: #{output}"
    end
    dumped = File.read(dump)

    dumped.must_equal("all=['zeta', 'alpha', 'zhost', 'ahost']\n" +
                      "ungrouped=['zhost', 'ahost', 'zeta']\n" +
                      "query=['zeta', 'alpha', 'zhost', 'ahost']\n")
  ensure
    File.delete(inventory) if inventory && File.exists?(inventory)
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dump) if dump && File.exists?(dump)
  end
end
