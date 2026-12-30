require "../minitest_helper"
require "file_utils"

# The template action must not bind the controller process's environment as
# the `environment` template variable - real only exposes the task's own
# `environment:` keyword (via its magic var) - and must not clobber that
# keyword's value either. Both paths need the real template: action end to end.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "template:'s environment variable" do
  it "does not expose controller environment variables in a template" do
    dir = File.tempname("template-env-no-leak")
    Dir.mkdir_p(File.join(dir, "templates"))
    File.write(File.join(dir, "templates", "e.j2"),
      "env={{ environment.AUDIT_SECRET | default('MISSING') }}\n")
    dest = File.join(dir, "out.txt")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: template env
            ansible.builtin.template:
              src: e.j2
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(
      BINARY,
      ["-i", "/dev/null", playbook],
      output: output,
      error: output,
      env: ENV.to_h.merge({"AUDIT_SECRET" => "topsecret123"}))

    status.success?.must_equal(true, output.to_s)
    File.read(dest).must_equal("env=MISSING\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "exposes the task's environment keyword as the environment magic var" do
    dir = File.tempname("template-env-keyword")
    Dir.mkdir_p(File.join(dir, "templates"))
    File.write(File.join(dir, "templates", "e.j2"),
      "env={{ environment[0].AUDIT_SECRET | default('MISSING') }}\n")
    dest = File.join(dir, "out.txt")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: template env
            ansible.builtin.template:
              src: e.j2
              dest: #{dest}
            environment:
              AUDIT_SECRET: fromtaskenv
      YAML

    output = IO::Memory.new
    status = Process.run(
      BINARY,
      ["-i", "/dev/null", playbook],
      output: output,
      error: output,
      env: ENV.to_h.merge({"AUDIT_SECRET" => "topsecret123"}))

    status.success?.must_equal(true, output.to_s)
    File.read(dest).must_equal("env=fromtaskenv\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
