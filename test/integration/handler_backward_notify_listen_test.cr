require "../minitest_helper"
require "file_utils"

# A handler that notifies a handler sitting EARLIER in definition order makes
# Ansible run that one in a second pass. The notification is resolved exactly
# like one from a regular task: by rendered name, by block order, and through
# `listen:` topics. Matching only the raw handler names missed a
# listen:-topic target entirely, and a name shared by two handler copies made
# the second pass run both.
private HANDLER_BACKWARD_ROOT   = File.expand_path("../..", __DIR__)
private HANDLER_BACKWARD_BINARY = File.join(HANDLER_BACKWARD_ROOT, "bin", "krikri-playbook")

private def handler_playbook_output(play_yaml : String) : String
  dir = File.tempname("handler-backward")
  Dir.mkdir_p(dir)
  inventory = File.join(dir, "inventory.ini")
  File.write(inventory, "localhost ansible_connection=local\n")
  playbook = File.join(dir, "site.yml")
  File.write(playbook, play_yaml)
  output = IO::Memory.new
  status = Process.run(HANDLER_BACKWARD_BINARY, ["-i", inventory, playbook], output: output, error: output)
  raise "playbook failed: #{output}" unless status.success?
  output.to_s
ensure
  FileUtils.rm_rf(dir) if dir
end

describe "backward handler notifications" do
  it "runs an earlier handler notified through a listen: topic" do
    text = handler_playbook_output(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: notify
            changed_when: true
            notify: last
        handlers:
          - name: listening
            listen: restart-all
            ansible.builtin.debug:
              msg: RUN-listening
          - name: middle
            ansible.builtin.debug:
              msg: RUN-middle
          - name: last
            ansible.builtin.debug:
              msg: RUN-last
            changed_when: true
            notify: restart-all
      YAML

    text.must_include("RUNNING HANDLER [last]", text)
    text.must_include("RUNNING HANDLER [listening]", text)
    text.wont_include("RUNNING HANDLER [middle]", text)
  end

  it "runs only the one copy of a duplicated handler name in the second pass" do
    text = handler_playbook_output(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: notify
            changed_when: true
            notify: other
        handlers:
          - name: dup
            ansible.builtin.debug:
              msg: RUN-dup-first
          - name: other
            ansible.builtin.debug:
              msg: RUN-other
            changed_when: true
            notify: dup
          - name: dup
            ansible.builtin.debug:
              msg: RUN-dup-second
      YAML

    text.must_include("RUNNING HANDLER [other]", text)
    text.must_include("RUN-dup-first", text)
    text.wont_include("RUN-dup-second", text)
  end
end
