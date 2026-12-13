require "../minitest_helper"

# ansible-core's builtin runtime redirects the BARE `ipaddr`/`ipv4`/`ipv6`
# names to ansible.netcommon, but the release krikri pins (8.1.0) ships no
# ipaddr plugin and no onward redirect to ansible.utils, so real
# ansible-core fails the bare spelling ("No filter named 'ipaddr'.") and
# krikri must too (issue #2064, bertvv.bind's Main BIND config file task).
# A newer netcommon (8.7.1) added that onward redirect, which is why a
# bare-name check on an unpinned controller renders. The REST of the
# family has no redirect hop behind its netcommon spelling either, so bare
# `ipsubnet`/`ipwrap`/... stay unknown exactly like real (issues
# #134/#335). The ansible.utils FQCN spellings resolve; the
# ansible.netcommon spellings of ipaddr/ipv4/ipv6 stay unknown, since the
# pinned release ships neither the plugin nor a redirect for them (issue
# #2499, udienz.bind).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "bare ipaddr family needs a collection that routes it" do
  it "rejects bare ipaddr in a task-arg template" do
    playbook = File.tempname("ipaddr-bare-filter", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 192.168.7.0/24
        tasks:
          - debug:
              msg: "{{ network | ipaddr('netmask') }}"
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("No filter named 'ipaddr'")
    text.must_include("Finalization of task args for 'ansible.builtin.debug' failed")
    status.success?.must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "rejects the bertvv.bind revdns idiom in a template file" do
    src = File.tempname("ipaddr-bare-src", ".j2")
    dest = File.tempname("ipaddr-bare-dest")
    playbook = File.tempname("ipaddr-bare-template", ".yml")
    File.write(src, %(zone "{{ (network | ipaddr('revdns')) }}" IN {\n))

    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 2001:db8::/32
        tasks:
          - template:
              src: #{src}
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("Syntax error in template: No filter named 'ipaddr'.")
    status.success?.must_equal(false)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "still rejects a bare family name with no plugin behind its redirect" do
    playbook = File.tempname("ipsubnet-unknown-filter", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 192.168.7.0/24
        tasks:
          - debug:
              msg: "{{ network | ipsubnet(26) }}"
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("No filter named 'ipsubnet'")
    text.must_include("Finalization of task args for 'ansible.builtin.debug' failed")
    status.success?.must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "renders the ansible.utils FQCN spelling, including the integer ipaddr(1) query" do
    src = File.tempname("ipaddr-fqcn-src", ".j2")
    dest = File.tempname("ipaddr-fqcn-dest")
    playbook = File.tempname("ipaddr-fqcn-template", ".yml")
    # The dddns role's own idiom, under the spelling real resolves
    # against the installed ansible.utils collection (live-verified:
    # netmask 255.255.255.0, ipaddr(1) -> 192.168.7.1/24 whose address
    # query is 192.168.7.1).
    File.write(src, "{{ network | ansible.utils.ipaddr('netmask') }}\n{{ network | ansible.utils.ipaddr(1) | ansible.utils.ipaddr('address') }}\n")

    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 192.168.7.0/24
        tasks:
          - template:
              src: #{src}
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.read(dest).must_equal("255.255.255.0\n192.168.7.1\n")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "rejects the ansible.netcommon FQCN spelling too" do
    src = File.tempname("ipaddr-netcommon-src", ".j2")
    dest = File.tempname("ipaddr-netcommon-dest")
    playbook = File.tempname("ipaddr-netcommon-template", ".yml")
    File.write(src, %(zone "{{ (network | ansible.netcommon.ipaddr('revdns')) }}" IN {\n))

    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 2001:db8::/32
        tasks:
          - template:
              src: #{src}
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(false)
    text.must_include("Syntax error in template: No filter named 'ansible.netcommon.ipaddr'.")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end
end
