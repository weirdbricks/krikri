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

  # Issue #2841: a cacheable set_fact's values reach the cache as real's
  # serialized tagged objects, with the value token's own Origin - real
  # writes them through the cache-persistence interposer, so the entry's
  # bytes (tagged encoding and key order included) are reproducible.
  it "persists a cacheable set_fact as real's tagged value" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-cacheable", ".yml")
    File.write(playbook, <<-YAML)
- hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - name: write
      ansible.builtin.set_fact:
        x: 1
        cacheable: true
YAML

    status, output = run(playbook, [] of String, cache_dir)
    status.success?.must_equal(true, output)

    # line 7 / column 12 is the `1` token of `        x: 1`.
    payload = JSON.parse(File.read(File.join(cache_dir, "s1_localhost"))).as_h["__payload__"].as_s
    expected = %({"x": {"value": 1, "tags": [{"path": "#{File.expand_path(playbook)}", "line_num": 7, "col_num": 12, "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"}})
    payload.must_equal(expected)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2841: an explicit `setup:` task's result is a CACHEABLE_FACT
  # layer like any other action's `ansible_facts` - real persists it even
  # with no implicit gather in the play. These arguments collect nothing,
  # so the payload is deterministic (module facts are plain JSON: no tags).
  it "persists an explicit setup task's facts as plain JSON" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-setup", ".yml")
    # The interpreter pin keeps both engines from discovering (and then
    # persisting) one, so the payload is machine-independent.
    inventory = File.tempname("fact-cache-setup-inventory", ".ini")
    File.write(inventory, <<-INI)
[local]
localhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3
INI
    File.write(playbook, <<-YAML)
- hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - name: setup with no collectors
      ansible.builtin.setup:
        gather_subset: ['!all', '!min']
YAML

    status, output = run(playbook, [] of String, cache_dir, inventory: inventory)
    status.success?.must_equal(true, output)

    entry = File.read(File.join(cache_dir, "s1_localhost"))
    entry.must_equal(%({"__payload__": "{\\"gather_subset\\": [\\"!all\\", \\"!min\\"], \\"module_setup\\": true}"}))
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(inventory) if inventory && File.exists?(inventory)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2841: real's strategy fans a run_once task's pending fact
  # layers out over every host in the play, so both entries appear even
  # though only the elected host executed the task.
  it "applies a run_once debug's empty layer to every play host" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-runonce", ".yml")
    inventory = File.tempname("fact-cache-runonce-inventory", ".ini")
    File.write(inventory, <<-INI)
[twoplay]
h1 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
h2 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
INI
    File.write(playbook, <<-YAML)
- hosts: twoplay
  gather_facts: false
  tasks:
    - name: once
      ansible.builtin.debug:
        msg: once
      run_once: true
YAML

    status, output = run(playbook, [] of String, cache_dir, inventory: inventory)
    status.success?.must_equal(true, output)

    Dir.children(cache_dir).sort!.must_equal(["s1_h1", "s1_h2"])
    ["h1", "h2"].each do |host|
      File.read(File.join(cache_dir, "s1_#{host}")).must_equal(%({"__payload__": "{}"}))
    end
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(inventory) if inventory && File.exists?(inventory)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2841: the same fan-out carries a NON-empty layer - the tagged
  # value lands on both hosts' entries, byte for byte identical.
  it "applies a run_once cacheable set_fact to every play host" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-runonce-cacheable", ".yml")
    inventory = File.tempname("fact-cache-runonce-cacheable-inventory", ".ini")
    File.write(inventory, <<-INI)
[twoplay]
h1 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
h2 ansible_connection=local ansible_python_interpreter=/usr/bin/python3
INI
    File.write(playbook, <<-YAML)
- hosts: twoplay
  gather_facts: false
  tasks:
    - name: once
      ansible.builtin.set_fact:
        cached: 9
        cacheable: true
      run_once: true
YAML

    status, output = run(playbook, [] of String, cache_dir, inventory: inventory)
    status.success?.must_equal(true, output)

    entries = ["h1", "h2"].map { |host| File.read(File.join(cache_dir, "s1_#{host}")) }
    entries[0].must_equal(entries[1])
    payload = JSON.parse(entries[0]).as_h["__payload__"].as_s
    expected = %({"cached": {"value": 9, "tags": [{"path": "#{File.expand_path(playbook)}", "line_num": 6, "col_num": 17, "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"}})
    payload.must_equal(expected)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(inventory) if inventory && File.exists?(inventory)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2841: a gather re-merges the entry as real's `host_cache |=
  # facts` does, so a tagged value the entry already held keeps its tags
  # while the fresh module facts land plain.
  it "keeps a warm entry's tagged value across a re-gather" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-regather", ".yml")
    Dir.mkdir_p(cache_dir)
    tagged = %({"value": 1, "tags": [{"path": "/real/wrote/this.yml", "line_num": 6, "col_num": 12, "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"})
    File.write(File.join(cache_dir, "s1_localhost"), %({"__payload__": #{%({"x": #{tagged}}).to_json}}))
    File.write(playbook, <<-YAML)
- hosts: localhost
  connection: local
  tasks:
    - name: show a warm fact and a fresh one
      ansible.builtin.debug:
        msg: "x={{ x }} os={{ ansible_system }}"
YAML

    status, output = run(playbook, [] of String, cache_dir)
    status.success?.must_equal(true, output)
    output.must_include("x=1 os=Linux")

    payload = JSON.parse(File.read(File.join(cache_dir, "s1_localhost"))).as_h["__payload__"].as_s
    payload.must_include(%("x": #{tagged}))
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end

  # Issue #2841: a warm entry real ansible wrote carries serialized tagged
  # objects; this engine has to decode them into the native values a play
  # reads, and keep them tagged when an empty layer re-writes the entry.
  it "decodes real's tagged entry and keeps it tagged across a rewrite" do
    cache_dir = File.tempname("fact-cache")
    playbook = File.tempname("fact-cache-warm-tagged", ".yml")
    Dir.mkdir_p(cache_dir)
    seeded_payload = %({"x": {"value": 1, "tags": [{"path": "/real/wrote/this.yml", "line_num": 6, "col_num": 12, "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"}})
    entry = %({"__payload__": #{seeded_payload.to_json}})
    File.write(File.join(cache_dir, "s1_localhost"), entry)
    File.write(playbook, <<-YAML)
- hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - name: read the warm fact
      ansible.builtin.debug:
        msg: "x={{ x }}"
YAML

    status, output = run(playbook, [] of String, cache_dir)
    status.success?.must_equal(true, output)
    output.must_include(%("msg": "x=1"))

    # The play's own debug registered an empty layer, which re-reads and
    # re-writes the entry - the tagged value has to survive unchanged.
    File.read(File.join(cache_dir, "s1_localhost")).must_equal(entry)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    FileUtils.rm_rf(cache_dir) if cache_dir
  end
end
