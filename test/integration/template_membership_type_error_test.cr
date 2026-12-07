require "../minitest_helper"

# A membership test (`in`) whose container is a defined-but-null variable is
# Python's own TypeError, and ansible-core reports it as the failed template
# RENDER (issue #2427, andrewrothstein.sshd's sshd_config.j2 testing
# `'Port' in sshd_config` over the role's null default) - not as one of the
# generic render failures. Where the failing render is a `.j2` FILE the
# action plugin prints the crash shape, and where it is a file another
# template reads through `lookup('template', ...)` the calling task fails
# with the same wording, so both emitters are pinned here.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_membership_playbook(playbook : String) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

describe "a membership test over a defined-but-null variable" do
  it "fails with real Ansible's TypeError crash, cause pointed at the template file" do
    src = File.tempname("membership-null-src", ".j2")
    dest = File.tempname("membership-null-dest")
    playbook = File.tempname("membership-null", ".yml")
    File.write(src, "{% if 'Port' in sshd_config -%}\nPort {{ sshd_config.Port }}\n{% endif %}\n")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        vars:
          sshd_config:
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML

    status, text = run_membership_playbook(playbook)

    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: Error rendering template: argument of type 'NoneType' is not iterable")
    text.must_include("<<< caused by >>>")
    text.must_include("Error rendering template: argument of type 'NoneType' is not iterable\nOrigin: #{src}")
    text.must_include(%("msg": "Task failed: Error rendering template: argument of type 'NoneType' is not iterable"))
    # The engine's Crystal type name and the old generic wording must not
    # surface anywhere.
    text.wont_include("argument of type Nil")
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails the same way when the file is rendered through lookup('template')" do
    inner = File.tempname("membership-null-inner", ".j2")
    outer = File.tempname("membership-null-outer", ".j2")
    dest = File.tempname("membership-null-lookup-dest")
    playbook = File.tempname("membership-null-lookup", ".yml")
    File.write(inner, "{% if 'Port' in sshd_config -%}\nPort {{ sshd_config.Port }}\n{% endif %}\n")
    File.write(outer, "{{ lookup('template', '#{inner}') }}\n")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        vars:
          sshd_config:
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{outer}
              dest: #{dest}
      YAML

    status, text = run_membership_playbook(playbook)

    # Real fails the calling task rather than degrading the lookup to None
    # (live-verified vs 2.21.6, issue #2427).
    status.success?.must_equal(false)
    text.must_include(%("msg": "Task failed: Error rendering template: argument of type 'NoneType' is not iterable"))
    text.wont_include("argument of type Nil")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(outer) if outer && File.exists?(outer)
    File.delete(inner) if inner && File.exists?(inner)
    File.delete(dest) if dest && File.exists?(dest)
  end
end
