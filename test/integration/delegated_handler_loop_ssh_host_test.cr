require "../minitest_helper"
require "file_utils"

# Issue #2241: a looped HANDLER whose `delegate_to:` templates from the loop
# variable. The delegate is only nameable once the loop binds the item, so the
# build-time render of `{{ item }}` answers with this codebase's unresolved
# sentinel "undefined" - which must not be filled in as if it named a host.
# The fill stamped `ansible_ssh_host: undefined` into the handler's own
# variables (the origin rarely defines the legacy spelling, so it was not
# skipped), and the connection resolves that spelling first: alvistack.podman's
# restart handler dialled a host literally named "undefined" and went
# UNREACHABLE where ansible restarted the service.
#
# A regular looped task re-resolves its delegate per item and overwrites the
# value; a handler never does, so this spec pins the handler shape. Nothing
# here needs a transport: the handler only reports its own `ansible_ssh_host`.
private def delegated_handler_project_root : String
  File.expand_path("../..", __DIR__)
end

private def delegated_handler_binary : String
  File.join(delegated_handler_project_root, "bin", "krikri-playbook")
end

describe "a looped handler's templated delegate_to: (issue #2241)" do
  it "resolves the delegated host's ansible_ssh_host, not the unresolved sentinel" do
    root = PluginSpecHelper.tmp_path("delegated-handler-loop-ssh-host")
    Dir.mkdir_p(root)
    File.write(File.join(root, "inv.ini"), <<-INI)
      [local]
      localhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3

      [target]
      testhost ansible_host=unreachable.example.invalid ansible_user=root
      INI
    File.write(File.join(root, "pb.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - name: notify the handler
            ansible.builtin.command: /bin/true
            delegate_to: localhost
            changed_when: true
            notify: restart the service
        handlers:
          - name: restart the service
            ansible.builtin.debug:
              msg: "delegate ssh host={{ ansible_ssh_host }}"
            loop: "{{ ansible_play_hosts }}"
            delegate_to: "{{ item }}"
            run_once: true
            changed_when: false
            failed_when: false
      YAML

    output = IO::Memory.new
    status = Process.run(delegated_handler_binary, ["-i", File.join(root, "inv.ini"), File.join(root, "pb.yml")],
      output: output, error: output, chdir: root)
    transcript = output.to_s

    status.success?.must_equal(true, transcript)
    transcript.must_include("delegate ssh host=unreachable.example.invalid", transcript)
    transcript.wont_include("undefined", transcript)
  ensure
    FileUtils.rm_rf(root) if root
  end
end
