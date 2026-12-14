require "file_utils"
require "../minitest_helper"

# Runs the compiled binary against real playbooks (this is about
# persisted, cross-PROCESS fact caching - ANSIBLE_CACHE_PLUGIN=jsonfile
# + ANSIBLE_CACHE_PLUGIN_CONNECTION - which by definition can't be
# observed from a single in-process unit spec). See KNOWN_MISSING.md's
# (now-fixed) "No fact-caching support" entry and FactCache's own
# comment: the cache is read into every play's vars and written after
# every gather regardless of gathering mode (as Ansible's VariableManager
# and gather_facts action plugin do), while SKIPPING the gather itself is
# gated on --gathering smart - verified live against ansible-core 2.21.6,
# where default `implicit` gathering re-gathers over a warm cache.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run(playbook : String, extra_args : Array(String), cache_dir : String, prefix : String? = nil, inventory : String = INVENTORY) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(
    BINARY,
    ["-i", inventory] + extra_args + [playbook],
    output: output,
    error: output,
    env: {
      "ANSIBLE_CACHE_PLUGIN"            => "jsonfile",
      "ANSIBLE_CACHE_PLUGIN_CONNECTION" => cache_dir,
      "ANSIBLE_CACHE_PLUGIN_PREFIX"     => prefix,
      "ANSIBLE_GATHERING"               => nil,
    }
  )
  {status, output.to_s}
end

# A cache entry shaped exactly as ansible-core 2.21's jsonfile interposer
# writes one (the payload is a JSON STRING under __payload__), so the
# engine under test reads the seed the same way it reads real's own entry.
private def seed_cache_entry(cache_dir : String, host : String) : Nil
  Dir.mkdir_p(cache_dir)
  payload = %({"ansible_system": "SeedOS"})
  File.write(File.join(cache_dir, "s1_#{host}"), %({"__payload__": #{payload.to_json}}))
end

describe "ANSIBLE_CACHE_PLUGIN=jsonfile fact caching" do
  it "honors ANSIBLE_CACHE_PLUGIN_PREFIX like ansible's jsonfile plugin" do
    cache_dir = File.tempname("fact-cache-prefix")
    playbook = File.tempname("fact-cache-prefix", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - ansible.builtin.debug:
              msg: hi
      YAML

    status, _ = run(playbook, [] of String, cache_dir, prefix: "pfx-")
    status.success?.must_equal(true)
    # The user prefix goes before the interposer's schema marker, exactly
    # where ansible-core 2.21 puts it (`_get_cache_file_name`).
    Dir.children(cache_dir).must_equal(["pfx-s1_localhost"])

    # The prefixed entry is the one a warm rerun reads.
    status2, output2 = run(playbook, ["--gathering", "smart"], cache_dir, prefix: "pfx-")
    status2.success?.must_equal(true)
    output2.wont_include("TASK [Gathering Facts]")
  ensure
    FileUtils.rm_rf(cache_dir) if cache_dir
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "still gathers under the default implicit gathering (matches Ansible: cache alone never skips gathering)" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-implicit", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML

    status1, output1 = run(playbook, [] of String, cache_dir)
    status1.success?.must_equal(true)
    output1.must_include("TASK [Gathering Facts]")
    # Ansible's gather_facts action plugin persists every gather into a
    # configured cache, implicit gathering included (2.21.6), so a later
    # run - of either gathering mode - starts warm.
    Dir.children(cache_dir).wont_be_empty

    status2, output2 = run(playbook, [] of String, cache_dir)
    status2.success?.must_equal(true)
    output2.must_include("TASK [Gathering Facts]")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "skips re-gathering on a warm rerun under --gathering smart" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-smart", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML

    status1, output1 = run(playbook, ["--gathering", "smart"], cache_dir)
    status1.success?.must_equal(true)
    output1.must_include("TASK [Gathering Facts]")
    Dir.children(cache_dir).wont_be_empty

    status2, output2 = run(playbook, ["--gathering", "smart"], cache_dir)
    status2.success?.must_equal(true)
    output2.wont_include("TASK [Gathering Facts]")
    output2.must_include("ok=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "populated vars from the cached facts are usable by a task (not just skipped bookkeeping)" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-usable", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: show a fact
            ansible.builtin.debug:
              msg: "os is {{ ansible_system }}"
      YAML

    status1, _ = run(playbook, ["--gathering", "smart"], cache_dir)
    status1.success?.must_equal(true)

    status2, output2 = run(playbook, ["--gathering", "smart"], cache_dir)
    status2.success?.must_equal(true)
    output2.must_include("os is Linux")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "makes cached facts available to a play that sets gather_facts: false" do
    cache_dir = File.tempname("fact-cache")
    gathering_playbook = File.tempname("fact-cache-gathers", ".yml")
    idle_playbook = File.tempname("fact-cache-idle", ".yml")
    File.write(gathering_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML
    # Ansible's VariableManager merges the fact cache into every host's
    # vars on every play, so a play that skips gathering still reads the
    # facts an earlier run cached (live-verified vs 2.21.6).
    File.write(idle_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: show a cached fact
            ansible.builtin.debug:
              msg: "os is {{ ansible_facts.system }}"
      YAML

    status1, _ = run(gathering_playbook, [] of String, cache_dir)
    status1.success?.must_equal(true)
    Dir.children(cache_dir).wont_be_empty

    status2, output2 = run(idle_playbook, [] of String, cache_dir)
    status2.success?.must_equal(true)
    output2.wont_include("TASK [Gathering Facts]")
    output2.must_include("os is Linux")
  ensure
    File.delete(gathering_playbook) if gathering_playbook && File.exists?(gathering_playbook)
    File.delete(idle_playbook) if idle_playbook && File.exists?(idle_playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "drops the persisted entry on meta: clear_facts, so a later play cannot resurrect it" do
    cache_dir = File.tempname("fact-cache")
    gathering_playbook = File.tempname("fact-cache-gathers", ".yml")
    clearing_playbook = File.tempname("fact-cache-clears", ".yml")
    File.write(gathering_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML
    File.write(clearing_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: clear
            ansible.builtin.meta: clear_facts
      YAML

    status1, _ = run(gathering_playbook, [] of String, cache_dir)
    status1.success?.must_equal(true)
    Dir.children(cache_dir).wont_be_empty

    status2, _ = run(clearing_playbook, [] of String, cache_dir)
    status2.success?.must_equal(true)
    Dir.children(cache_dir).must_be_empty
  ensure
    File.delete(gathering_playbook) if gathering_playbook && File.exists?(gathering_playbook)
    File.delete(clearing_playbook) if clearing_playbook && File.exists?(clearing_playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "drops a warm cache under --flush-cache instead of seeding from it" do
    cache_dir = File.tempname("fact-cache")
    gathering_playbook = File.tempname("fact-cache-gathers", ".yml")
    idle_playbook = File.tempname("fact-cache-idle", ".yml")
    File.write(gathering_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML
    File.write(idle_playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: show a cached fact
            ansible.builtin.debug:
              msg: "os is {{ ansible_facts.system }}"
      YAML

    status1, _ = run(gathering_playbook, [] of String, cache_dir)
    status1.success?.must_equal(true)
    Dir.children(cache_dir).wont_be_empty

    # Real's --flush-cache deletes every host's cache entry before the
    # run, so this play must see no facts at all and fail on the
    # undefined one rather than reading the warm cache.
    status2, _ = run(idle_playbook, ["--flush-cache"], cache_dir)
    status2.success?.must_equal(false)
    Dir.children(cache_dir).must_be_empty
  ensure
    File.delete(gathering_playbook) if gathering_playbook && File.exists?(gathering_playbook)
    File.delete(idle_playbook) if idle_playbook && File.exists?(idle_playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2838: real's CLI._flush_cache deletes the IMPLICIT localhost
  # entry explicitly (inventory.list_hosts() never returns it) and then
  # every inventory host's, targeted or not. The test above only covers a
  # NAMED localhost inventory entry, which is already an inventory host;
  # this one seeds an implicit-localhost entry plus two inventory hosts
  # and targets neither of the latter.
  it "deletes the implicit localhost and every inventory host entry under --flush-cache" do
    cache_dir = File.tempname("fact-cache")
    inventory = File.tempname("fact-cache-flush-inv", ".ini")
    playbook = File.tempname("fact-cache-flush-implicit", ".yml")
    File.write(inventory, <<-INI)
      [web]
      web1 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
      web2 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
      INI
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: nothing
            ansible.builtin.command: /bin/true
      YAML
    seed_cache_entry(cache_dir, "localhost")
    seed_cache_entry(cache_dir, "web1")
    seed_cache_entry(cache_dir, "web2")
    Dir.children(cache_dir).sort.must_equal(["s1_localhost", "s1_web1", "s1_web2"])

    status, _ = run(playbook, ["--flush-cache"], cache_dir, inventory: inventory)
    status.success?.must_equal(true)
    Dir.children(cache_dir).must_be_empty
  ensure
    File.delete(inventory) if inventory && File.exists?(inventory)
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  it "writes the entry real ansible 2.21 reads, so the cache is shared rather than duplicated" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-shared", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
      YAML

    status, _ = run(playbook, ["--gathering", "smart"], cache_dir)
    status.success?.must_equal(true)

    # One entry, under the schema key ansible-core 2.21 uses (`s1_`) and
    # wrapped in its payload envelope - a bare <host> file is invisible to it.
    File.exists?(File.join(cache_dir, "localhost")).must_equal(false)
    envelope = JSON.parse(File.read(File.join(cache_dir, "s1_localhost"))).as_h
    payload = JSON.parse(envelope["__payload__"].as_s).as_h
    # ansible's smart gathering only skips the gather when the cached facts
    # carry its stamp, and it warns "Removed restricted key" for an entry
    # that keeps the flat interpreter var.
    payload["_ansible_facts_gathered"].as_bool.must_equal(true)
    payload.has_key?("ansible_python_interpreter").must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end
end
