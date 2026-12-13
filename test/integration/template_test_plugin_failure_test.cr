require "../minitest_helper"

# A test plugin that fails inside a template FILE (`is version(...)` with
# operands LooseVersion cannot order) is an uncaught exception in real's
# template action plugin: the task prints the crash shape, the plugin wrapper
# as its caused-by stanza pinned at the template file, and the wrapper's own
# cause as one more record (issue #2511, diodonfrost.ssh_hardening's
# sshd_config.j2). Both the chained shape (the version comparison) and the
# inline one (a validation error the plugin raises directly) are pinned here.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_template_plugin_failure(playbook : String) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

private def write_plugin_failure_case(template_body : String) : {String, String, String}
  src = File.tempname("plugin-failure-src", ".j2")
  dest = File.tempname("plugin-failure-dest")
  playbook = File.tempname("plugin-failure", ".yml")
  File.write(src, template_body)
  File.write(playbook, <<-YAML)
    - name: repro
      hosts: localhost
      connection: local
      gather_facts: false
      vars:
        openssh_version:
          stdout: "OpenSSH_8.7p1, OpenSSL 3.0.7 1 Nov 2022"
      tasks:
        - name: render
          ansible.builtin.template:
            src: #{src}
            dest: #{dest}
    YAML
  {playbook, src, dest}
end

describe "a test plugin failing inside a template file" do
  it "reports the crash shape with the plugin wrapper and its cause chained" do
    playbook, src, dest = write_plugin_failure_case(
      "{% if openssh_version.stdout is version('7.5', '<') %}\nProtocol 2\n{% endif %}\n")

    status, text = run_template_plugin_failure(playbook)

    status.success?.must_equal(false)
    wrapper = "The test plugin 'ansible.builtin.version' failed."
    cause = "Version comparison failed: '<' not supported between instances of 'str' and 'int'"
    # The fatal msg and the block's header flatten the chain; the block keeps
    # the wrapper stanza (Origin the template FILE) and the cause apart.
    text.must_include("[ERROR]: Task failed: #{wrapper.rstrip(". ")}: #{cause}")
    text.must_include("<<< caused by >>>\n\n#{wrapper}\nOrigin: #{src}")
    text.must_include("<<< caused by >>>\n\n#{cause}")
    text.must_include(%("msg": "Task failed: #{wrapper.rstrip(". ")}: #{cause}"))
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "keeps a validation error the plugin raised directly in one record" do
    playbook, src, dest = write_plugin_failure_case(
      "{% if '1' is version('2', 'bogus') %}\nProtocol 2\n{% endif %}\n")

    status, text = run_template_plugin_failure(playbook)

    status.success?.must_equal(false)
    text.must_include("<<< caused by >>>\n\nThe test plugin 'ansible.builtin.version' failed: Invalid operator type (bogus).")
    # A directly raised cause stays inline: no second plugin-failure record.
    text.wont_include("<<< caused by >>>\n\nInvalid operator type")
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end
end
