require "../minitest_helper"
require "file_utils"

# A handler whose own `when:` raises prints the same two-level
# `[ERROR]: Task failed:` chain a regular task's does: under its
# RUNNING HANDLER banner and ahead of the fatal line (live-verified
# against ansible-core 2.21.6, issue #2181 - lean_delivery.sonarqube's
# "Show logs" handler in check mode). The handler path returned the
# when-failure result without ever emitting the chain, so only the fatal
# line showed.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "handler when: failure error chain (handler_when_error_chain_test.cr)" do
  it "prints the two-level chain before a failing handler's fatal line" do
    playbook = File.tempname("handler-when-chain", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              uri_result:
                skipped: true
            changed_when: true
            notify: Show logs
        handlers:
          - name: Show logs
            shell: 'cat /tmp/handler-when-chain-nonexistent/*'
            register: logs
            changed_when: logs.rc != 0
            when: "'UP' not in uri_result.content"
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("RUNNING HANDLER [Show logs]")
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: " \
                      "Error while evaluating conditional: object of type 'dict' has no attribute 'content'")
    text.must_include("Task failed.\nOrigin: ")
    text.must_include("<<< caused by >>>")
    text.must_include("when: \"'UP' not in uri_result.content\"")
    text.must_include("fatal: [localhost]: FAILED! => " \
                      "{\"changed\": false, \"msg\": \"Task failed: A 'when' expression failed: " \
                      "Error while evaluating conditional: object of type 'dict' has no attribute 'content'\"}")
    banner_at = text.index!("RUNNING HANDLER [Show logs]")
    cause_at = text.index!("<<< caused by >>>")
    fatal_at = text.index!("fatal: [localhost]")
    (banner_at < cause_at).must_equal(true)
    (cause_at < fatal_at).must_equal(true)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "prints the arg-finalization chain before a failing handler's fatal line" do
    playbook = File.tempname("handler-arg-finalization-chain", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: "true"
            changed_when: true
            notify: Restart php-fpm
        handlers:
          - name: Restart php-fpm
            service:
              name: php{{ php_version }}-fpm
              state: restarted
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("RUNNING HANDLER [Restart php-fpm]")
    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.service' " \
                      "failed: Error while resolving value for 'name': 'php_version' is undefined")
    text.must_include("Task failed.\nOrigin: ")
    text.scan("<<< caused by >>>").size.must_equal(2)
    text.must_include("Finalization of task args for 'ansible.builtin.service' failed.")
    banner_at = text.index!("RUNNING HANDLER [Restart php-fpm]")
    first_cause_at = text.index!("<<< caused by >>>")
    fatal_at = text.index!("fatal: [localhost]")
    (banner_at < first_cause_at).must_equal(true)
    (first_cause_at < fatal_at).must_equal(true)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "prints a looped handler's chain once, before its per-item failed lines" do
    playbook = File.tempname("handler-loop-when-chain", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              uri_result:
                skipped: true
            changed_when: true
            notify: Show logs
        handlers:
          - name: Show logs
            shell: 'echo {{ item }}'
            loop:
              - {"a": 1}
              - {"b": 2}
            when: "'UP' not in item.content"
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(false)
    text.scan("[ERROR]: Task failed: A 'when' expression failed:").size.must_equal(1)
    cause_at = text.index!("<<< caused by >>>")
    first_item_at = text.index!("failed: [localhost] (item={'a': 1})")
    (cause_at < first_item_at).must_equal(true)
    text.scan("failed: [localhost] (item=").size.must_equal(2)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
