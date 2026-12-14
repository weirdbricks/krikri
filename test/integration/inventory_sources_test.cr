require "../minitest_helper"
require "file_utils"

# The three inventory SOURCE shapes Ansible accepts beyond a single
# file: a directory of sources, a comma-separated host list, and no
# usable inventory at all (implicit localhost). All differentialed
# against ansible-core 2.19.4.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# The classic suite built this directory-of-sources tree once in
# before_suite under a shared spec/tmp root; the minitest suite rebuilds
# it per test under that test's own tmp_path subtree.
private def inv_dir : String
  dir = PluginSpecHelper.tmp_path("inventory_sources", "dir")
  FileUtils.mkdir_p(dir)

  File.write(File.join(dir, "01-web.ini"), <<-INI)
    [web]
    web1 ansible_connection=local
    web2 ansible_connection=local

    [web:vars]
    role_var=fromweb
    INI

  File.write(File.join(dir, "02-db.ini"), <<-INI)
    [db]
    db1 ansible_connection=local

    [all:vars]
    shared=shared_value
    INI

  File.write(File.join(dir, "03-extra.yml"), <<-YAML)
    all:
      children:
        cache:
          hosts:
            cache1:
              ansible_connection: local
    YAML

  # Must be ignored: an editor backup, and a hidden file.
  File.write(File.join(dir, "04-old.ini~"), "[ignored]\nghost1\n")
  File.write(File.join(dir, ".hidden.ini"), "[hidden]\nghost2\n")
  File.write(File.join(dir, "notes.md"), "[docs]\nghost3\n")
  dir
end

private def run_playbook(yaml : String, args : Array(String))
  playbook = File.tempname("inventory-sources", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, args + [playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

private REPORT = <<-YAML
  - hosts: all
    gather_facts: false
    tasks:
      - name: report
        ansible.builtin.debug:
          msg: "HOST=[{{ inventory_hostname }}] GROUPS=[{{ group_names | sort | join(',') }}] SHARED=[{{ shared | default('-') }}] ROLE=[{{ role_var | default('-') }}]"
  YAML

private SOURCE_REPORT = <<-YAML
  - hosts: all
    gather_facts: false
    tasks:
      - name: report source
        ansible.builtin.debug:
          msg: "HOST=[{{ inventory_hostname }}] IF=[{{ inventory_file }}] ID=[{{ inventory_dir }}]"
  YAML

describe "inventory sources" do
  it "merges every source in an inventory directory" do
    status, output = run_playbook(REPORT, ["-i", inv_dir])

    status.exit_code.must_equal(0)
    output.must_include("HOST=[web1] GROUPS=[web]")
    output.must_include("HOST=[web2] GROUPS=[web]")
    output.must_include("HOST=[db1] GROUPS=[db]")
    # From the YAML source in the same directory, alongside the two INI ones.
    output.must_include("HOST=[cache1] GROUPS=[cache]")
  end

  # An [all:vars] block in one file has to reach hosts defined in
  # another - each file's own parse only ever sees its own hosts.
  it "applies group vars across file boundaries" do
    _, output = run_playbook(REPORT, ["-i", inv_dir])

    output.scan(/SHARED=\[shared_value\]/).size.must_equal(4)
    # A group's own vars still reach only that group.
    output.must_include("HOST=[web1] GROUPS=[web] SHARED=[shared_value] ROLE=[fromweb]")
    output.must_include("HOST=[db1] GROUPS=[db] SHARED=[shared_value] ROLE=[-]")
  end

  it "skips backup, hidden and ignored-extension files in the directory" do
    _, output = run_playbook(REPORT, ["-i", inv_dir])

    output.wont_include("ghost1")
    output.wont_include("ghost2")
    output.wont_include("ghost3")
  end

  it "accepts a comma-separated host list" do
    status, output = run_playbook(REPORT, ["-i", "alpha,beta,"])

    status.exit_code.must_equal(0)
    output.must_include("HOST=[alpha]")
    output.must_include("HOST=[beta]")
  end

  # Real's host_list plugin parses each entry with allow_ranges=False and
  # adds a bracketed one verbatim, so it is ONE literal host (issue #2718).
  it "keeps a bracketed host-list entry as one literal host" do
    _, output = run_playbook(REPORT, ["-i", "web[01:03],"])

    output.must_include("HOST=[web[01:03]]")
    output.wont_include("HOST=[web01]")
  end

  # Ansible does not abort for an unusable inventory
  # (INVENTORY_UNPARSED_IS_FAILED is false): it warns and leaves the
  # implicit localhost as the only reachable host.
  it "runs a localhost play with no inventory at all" do
    status, output = run_playbook(<<-YAML, [] of String)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: report
            ansible.builtin.debug:
              msg: "RAN=[{{ inventory_hostname }}]"
      YAML

    status.exit_code.must_equal(0)
    output.must_include("RAN=[localhost]")
    output.must_include("No inventory was parsed, only implicit localhost is available")
  end

  it "warns and continues when the named inventory source cannot be read" do
    status, output = run_playbook(<<-YAML, ["-i", "/nonexistent/hosts.ini"])
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: report
            ansible.builtin.debug:
              msg: "RAN=[{{ inventory_hostname }}]"
      YAML

    status.exit_code.must_equal(0)
    output.must_include("Unable to parse /nonexistent/hosts.ini as an inventory source")
    output.must_include("RAN=[localhost]")
  end

  # Real's script plugin validates _meta before using it and rejects the
  # WHOLE source when _meta.hostvars is not a dict, so even the hosts its
  # groups listed stay unreachable (issue #2740); krikri silently kept them.
  it "rejects a dynamic script whose _meta has no hostvars dict" do
    script = PluginSpecHelper.tmp_path("bad-meta.sh")
    File.write(script, <<-SH)
      #!/bin/sh
      [ "$1" = "--list" ] && echo '{"web": {"hosts": ["w1"]}, "_meta": {}}'
      SH
    File.chmod(script, 0o755)

    status, output = run_playbook(REPORT, ["-i", script])

    status.exit_code.must_equal(0)
    # The failure block real prints ahead of its source-level warning (the
    # source line itself carries no exception text, issue #2722).
    output.must_include("Failed to parse inventory with 'script' plugin: Value contains '_meta.hostvars' which is 'NoneType' instead of 'dict'.")
    output.must_include("Unable to parse #{script} as an inventory source")
    output.must_include("No inventory was parsed, only implicit localhost is available")
    output.wont_include("HOST=[w1]")
  end

  # The implicit localhost deliberately does not match 'all' -
  # Ansible skips the play and exits 0.
  it "matches no hosts for `hosts: all` with an empty inventory" do
    status, output = run_playbook(<<-YAML, [] of String)
      - hosts: all
        gather_facts: false
        tasks:
          - name: report
            ansible.builtin.debug:
              msg: "SHOULD-NOT-RUN"
      YAML

    status.exit_code.must_equal(0)
    output.wont_include("SHOULD-NOT-RUN")
  end

  # Ansible reports ["ungrouped"] for a host that belongs to no
  # other group - genuine membership, unlike "all", which is always
  # excluded.
  it "reports ungrouped in group_names for a host with no group of its own" do
    inventory = PluginSpecHelper.tmp_path("bare.ini")
    File.write(inventory, "bare1 ansible_connection=local\n")

    _, output = run_playbook(REPORT, ["-i", inventory])
    output.must_include("HOST=[bare1] GROUPS=[ungrouped]")
  end

  it "applies an [all:vars] block to every host of a single INI file" do
    inventory = PluginSpecHelper.tmp_path("single.ini")
    File.write(inventory, <<-INI)
      [web]
      only1 ansible_connection=local

      [all:vars]
      shared=shared_value
      INI

    _, output = run_playbook(REPORT, ["-i", inventory])
    output.must_include("HOST=[only1] GROUPS=[web] SHARED=[shared_value]")
  end

  # `-i` is repeatable and real parses EVERY source into one merged
  # inventory (live-verified against ansible-core 2.21.6). It used to keep
  # only the last -i value, so the earlier sources' hosts never ran.
  it "merges the hosts of repeated -i sources" do
    first = PluginSpecHelper.tmp_path("multi-a.ini")
    second = PluginSpecHelper.tmp_path("multi-b.ini")
    File.write(first, "[a]\na1 ansible_connection=local\n")
    File.write(second, "[b]\nb1 ansible_connection=local\n")

    status, output = run_playbook(REPORT, ["-i", first, "-i", second])

    status.exit_code.must_equal(0)
    output.must_include("HOST=[a1] GROUPS=[a]")
    output.must_include("HOST=[b1] GROUPS=[b]")
  end

  # One host declared twice is one host; a var both sources set takes the
  # LATER source's value, and both sources' groups stay on it.
  it "lets a later -i source win a duplicated host's var" do
    first = PluginSpecHelper.tmp_path("dup-a.ini")
    second = PluginSpecHelper.tmp_path("dup-b.ini")
    File.write(first, "[one]\nh1 ansible_connection=local shared=from_first\n")
    File.write(second, "[two]\nh1 ansible_connection=local shared=from_second\n")

    _, output = run_playbook(REPORT, ["-i", first, "-i", second])

    output.scan(/HOST=\[h1\]/).size.must_equal(1)
    output.must_include("HOST=[h1] GROUPS=[one,two] SHARED=[from_second]")
  end

  # A group split across sources is unioned, and its [group:vars] blocks
  # merge with the later source winning a shared key.
  it "unions a group declared in two -i sources" do
    first = PluginSpecHelper.tmp_path("grp-a.ini")
    second = PluginSpecHelper.tmp_path("grp-b.ini")
    File.write(first, "[web]\nw1 ansible_connection=local\n\n[web:vars]\nrole_var=from_first\n")
    File.write(second, "[web]\nw2 ansible_connection=local\n\n[web:vars]\nrole_var=from_second\n")

    _, output = run_playbook(REPORT, ["-i", first, "-i", second])

    output.must_include("HOST=[w1] GROUPS=[web] SHARED=[-] ROLE=[from_second]")
    output.must_include("HOST=[w2] GROUPS=[web] SHARED=[-] ROLE=[from_second]")
  end

  it "merges an inventory directory with a file source" do
    dir = inv_dir
    file = PluginSpecHelper.tmp_path("extra-file.ini")
    File.write(file, "[extra]\nextra1 ansible_connection=local\n")

    _, output = run_playbook(REPORT, ["-i", dir, "-i", file])

    output.must_include("HOST=[web1]")
    output.must_include("HOST=[extra1]")
  end

  # An unreadable source is a per-source warning, not a reason to discard
  # the sources that DID parse (INVENTORY_UNPARSED_IS_FAILED is false).
  it "keeps the readable sources when one repeated -i source is missing" do
    first = PluginSpecHelper.tmp_path("keep-a.ini")
    File.write(first, "[a]\na1 ansible_connection=local\n")
    missing = File.join(PluginSpecHelper.tmp_path("keep-missing.ini"), "missing.ini")

    status, output = run_playbook(REPORT, ["-i", first, "-i", missing])

    status.exit_code.must_equal(0)
    output.must_include("Unable to parse #{missing} as an inventory source")
    output.must_include("HOST=[a1] GROUPS=[a]")
  end

  it "lists every -i source in ansible_inventory_sources" do
    first = PluginSpecHelper.tmp_path("src-a.ini")
    second = PluginSpecHelper.tmp_path("src-b.ini")
    File.write(first, "[a]\na1 ansible_connection=local\n")
    File.write(second, "[b]\nb1 ansible_connection=local\n")

    _, output = run_playbook(<<-YAML, ["-i", first, "-i", second])
      - hosts: a1
        gather_facts: false
        tasks:
          - name: report
            ansible.builtin.debug:
              msg: "SRC=[{{ ansible_inventory_sources | join(',') }}]"
      YAML

    output.must_include("SRC=[#{first},#{second}]")
  end

  # inventory_file/inventory_dir are PER HOST: real's
  # InventoryData.add_host stamps the declaring source onto a host the
  # first time it sees it (inventory/data.py, "first source in which host
  # was encountered"), so two -i sources give two different answers
  # (live-verified against ansible-core 2.21.6, issue #2792).
  it "reports each host's own inventory_file and inventory_dir" do
    first = PluginSpecHelper.tmp_path("if-a.ini")
    second = PluginSpecHelper.tmp_path("if-b.ini")
    File.write(first, "[a]\na1 ansible_connection=local\n")
    File.write(second, "[b]\nb1 ansible_connection=local\n")

    status, output = run_playbook(SOURCE_REPORT, ["-i", first, "-i", second])

    status.exit_code.must_equal(0)
    output.must_include("HOST=[a1] IF=[#{first}] ID=[#{File.dirname(first)}]")
    output.must_include("HOST=[b1] IF=[#{second}] ID=[#{File.dirname(second)}]")
  end

  # A host declared by a file INSIDE an inventory directory reports that
  # file, not the directory argument - real recurses into the directory
  # and stamps each child source on its own hosts (issue #2792).
  it "reports the declaring file for hosts from an inventory directory" do
    dir = inv_dir

    _, output = run_playbook(SOURCE_REPORT, ["-i", dir])

    output.must_include("HOST=[web1] IF=[#{File.join(dir, "01-web.ini")}] ID=[#{dir}]")
    output.must_include("HOST=[db1] IF=[#{File.join(dir, "02-db.ini")}] ID=[#{dir}]")
  end

  # A host declared in two sources keeps the FIRST one's inventory_file,
  # even though the later source still wins its ordinary vars (see the
  # duplicated-host var test above) - the same split real makes.
  it "keeps the first source's inventory_file for a duplicated host" do
    first = PluginSpecHelper.tmp_path("dup-if-a.ini")
    second = PluginSpecHelper.tmp_path("dup-if-b.ini")
    File.write(first, "[one]\nh1 ansible_connection=local\n")
    File.write(second, "[two]\nh1 ansible_connection=local\n")

    _, output = run_playbook(SOURCE_REPORT, ["-i", first, "-i", second])

    output.must_include("HOST=[h1] IF=[#{first}] ID=[#{File.dirname(first)}]")
  end
end
