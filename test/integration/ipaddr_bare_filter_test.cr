require "../minitest_helper"

# ansible-core's own runtime data redirects the BARE `ipaddr`/`ipv4`/`ipv6`
# names to ansible.utils: ansible_builtin_runtime.yml binds them to
# ansible.netcommon, whose meta/runtime.yml redirects them onward (live-
# verified on ansible-core 2.21.6 - `network | ipaddr('netmask')` renders
# 255.255.255.0). The REST of the family has no hop in either runtime file,
# so bare `ipsubnet`/`ipwrap`/... stay unknown filters exactly like real
# (issues #134/#335), NOT the "succeed-then-crash" shape the old bare
# registration produced (`ipaddr(1)`'s integer query died in an
# Int64->String cast).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "bare ipaddr family resolves through ansible-core's redirect chain" do
  it "renders bare ipaddr/ipv4/ipv6 in a task-arg template" do
    playbook = File.tempname("ipaddr-bare-filter", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          network: 192.168.7.0/24
          network6: 2001:db8::/32
          first: 192.168.7.0/24
        tasks:
          - debug:
              msg: "{{ network | ipaddr('netmask') }}|{{ network | ipv4('netmask') }}|{{ network6 | ipv6('netmask') }}|{{ first | ipaddr(1) | ipaddr('address') }}"
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true)
    text.must_include("255.255.255.0|255.255.255.0|ffff:ffff::|192.168.7.1")
    text.wont_include("No filter named")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "renders the bertvv.bind revdns idiom from a template file" do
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

    status.success?.must_equal(true)
    text.wont_include("No filter named")
    File.read(dest).must_equal(
      %(zone "0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.ip6.arpa." IN {\n)
    )
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "still rejects a bare family name with no redirect chain" do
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
end
