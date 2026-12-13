require "../minitest_helper"
require "file_utils"

# Ansible's variable precedence ladder puts play `vars:` ABOVE inventory
# host/group vars for every key, not just the connection ones: a play-level
# `vars: {foo: from_play}` overrides `foo` from group_vars/host_vars and from
# an inline `foo=` on the inventory line.
private PLAY_VARS_ROOT   = File.expand_path("../..", __DIR__)
private PLAY_VARS_BINARY = File.join(PLAY_VARS_ROOT, "bin", "krikri-playbook")

describe "play vars override inventory host and group vars" do
  it "wins for a plain (non-connection) key over the inline host var and the group var" do
    dir = File.tempname("play-vars-precedence")
    Dir.mkdir_p(dir)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [grp]
      h1 ansible_connection=local from_host=inventory baz=inventory
      [grp:vars]
      from_group=inventory
      INI
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: all
        gather_facts: false
        vars:
          from_host: play
          from_group: play
        tasks:
          - ansible.builtin.debug:
              msg: "host={{ from_host }} group={{ from_group }} untouched={{ baz }}"
      YAML

    output = IO::Memory.new
    status = Process.run(PLAY_VARS_BINARY, ["-i", inventory, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true, text)
    text.must_include(%("msg": "host=play group=play untouched=inventory"), text)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
