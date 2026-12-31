require "../minitest_helper"
require "file_utils"

# Runs the compiled binary against a real playbook - ansible_host inside a
# template is prepared by TemplateActionPlugin's controller-side rendering
# path, which needs the real `template:` action end to end to exercise.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "template:'s ansible_host magic var" do
  it "keeps the inventory ansible_host instead of the execution host alias" do
    dir = File.tempname("template-ansible-host")
    Dir.mkdir_p(dir)
    src = File.join(dir, "tpl.j2")
    dest = File.join(dir, "rendered-out.conf")
    inventory = File.join(dir, "inventory")
    playbook = File.join(dir, "site.yml")
    File.write(src, "ansible_host={{ ansible_host }}\n")
    File.write(inventory, "web1 ansible_host=127.0.0.1 ansible_connection=local\n")
    File.write(playbook, <<-YAML)
      - hosts: web1
        gather_facts: false
        tasks:
          - ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.read(dest).must_equal("ansible_host=127.0.0.1\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "keeps the origin host's inventory ansible_host under delegate_to" do
    dir = File.tempname("template-delegated-ansible-host")
    Dir.mkdir_p(dir)
    src = File.join(dir, "tpl.j2")
    dest = File.join(dir, "rendered-out.conf")
    inventory = File.join(dir, "inventory")
    playbook = File.join(dir, "site.yml")
    File.write(src, "ansible_host={{ ansible_host }}\n")
    File.write(inventory, <<-INI)
      [web]
      web1 ansible_host=127.0.0.1 ansible_connection=local

      [helpers]
      helper ansible_host=127.0.0.2 ansible_connection=local
      INI
    File.write(playbook, <<-YAML)
      - hosts: web1
        gather_facts: false
        tasks:
          - ansible.builtin.template:
              src: #{src}
              dest: #{dest}
            delegate_to: helper
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.read(dest).must_equal("ansible_host=127.0.0.1\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
