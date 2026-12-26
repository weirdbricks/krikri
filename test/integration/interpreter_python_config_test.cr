require "../minitest_helper"
require "file_utils"

# INTERPRETER_PYTHON's env/ini sources (issue #3582): krikri only read the
# ansible_python_interpreter variable. A configured path must skip
# discovery (no warning, no discovered_interpreter_python fact) and run a
# python module under that interpreter; auto_silent discovers silently;
# auto warns; the variable still outranks env, which outranks the ini.
private INTERP_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private INTERP_BINARY       = File.join(INTERP_PROJECT_ROOT, "bin", "krikri-playbook")

private def write_interp_tree(cfg : String?, playbook : String) : String
  dir = PluginSpecHelper.tmp_path("interp-python-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(File.join(dir, "library"))
  FileUtils.mkdir_p(File.join(dir, "home"))
  if cfg
    File.write(File.join(dir, "ansible.cfg"), cfg)
  end
  File.write(File.join(dir, "library", "sysinfo.py"), <<-PYTHON)
    #!/usr/bin/python
    from ansible.module_utils.basic import AnsibleModule
    import sys

    def main():
        module = AnsibleModule(argument_spec=dict())
        module.exit_json(changed=False, executable=sys.executable)

    if __name__ == '__main__':
        main()
    PYTHON
  File.write(File.join(dir, "inv.ini"), "[all]\nhost1 ansible_connection=local\n")
  File.write(File.join(dir, "pb.yml"), playbook)
  dir
end

private def run_interp_tree(dir : String, extra_env : Hash(String, String)? = nil) : {Process::Status, String}
  output = IO::Memory.new
  env = {
    "HOME"                            => File.join(dir, "home"),
    "PATH"                            => "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    "LANG"                            => "C.UTF-8",
    "LC_ALL"                          => "C.UTF-8",
    "ANSIBLE_NOCOLOR"                 => "1",
    "ANSIBLE_GATHERING"               => nil,
    "ANSIBLE_CACHE_PLUGIN"            => nil,
    "ANSIBLE_CACHE_PLUGIN_CONNECTION" => nil,
    "PYTHONHASHSEED"                  => "0",
  }
  extra_env.try &.each { |key, value| env[key] = value }
  status = Process.run(INTERP_BINARY, ["-i", "inv.ini", "-c", "local", "pb.yml"],
    output: output, error: output, chdir: dir, env: env, clear_env: true)
  {status, output.to_s}
end

private INTERP_PLAIN_PLAYBOOK = <<-YAML
  - hosts: host1
    gather_facts: false
    tasks:
      - name: run module
        sysinfo:
        register: r
      - name: show
        debug:
          msg: "exe={{ r.executable }} disc={{ ansible_facts.discovered_interpreter_python | default('NONE') }}"
  YAML

describe "INTERPRETER_PYTHON config sources" do
  it "runs under a path from [defaults] interpreter_python with no discovery warning" do
    dir = write_interp_tree("[defaults]\ninterpreter_python = /usr/bin/python3\n", INTERP_PLAIN_PLAYBOOK)
    status, output = run_interp_tree(dir)
    status.success?.must_equal(true, output)
    output.must_include(%("msg": "exe=/usr/bin/python3 disc=NONE"))
    output.wont_include("is using the discovered Python interpreter")
  end

  it "lets ANSIBLE_PYTHON_INTERPRETER outrank the ini value" do
    dir = write_interp_tree("[defaults]\ninterpreter_python = auto_silent\n", INTERP_PLAIN_PLAYBOOK)
    status, output = run_interp_tree(dir, {"ANSIBLE_PYTHON_INTERPRETER" => "/usr/bin/python3"})
    status.success?.must_equal(true, output)
    output.must_include(%("msg": "exe=/usr/bin/python3 disc=NONE"))
    output.wont_include("is using the discovered Python interpreter")
  end

  it "discovers silently for auto_silent and warns for auto" do
    dir = write_interp_tree("[defaults]\ninterpreter_python = auto_silent\n", INTERP_PLAIN_PLAYBOOK)
    status, output = run_interp_tree(dir)
    status.success?.must_equal(true, output)
    output.wont_include("is using the discovered Python interpreter")
    match = output.match(/exe=([^\s"]+) disc=([^\s"]+)/)
    match.nil?.must_equal(false, output)
    match.not_nil![1].must_equal(match.not_nil![2], output)
    match.not_nil![2].wont_equal("NONE", output)

    dir2 = write_interp_tree("[defaults]\ninterpreter_python = auto\n", INTERP_PLAIN_PLAYBOOK)
    status2, output2 = run_interp_tree(dir2)
    status2.success?.must_equal(true, output2)
    output2.must_include("is using the discovered Python interpreter")
  end

  it "lets the ansible_python_interpreter variable outrank env and ini" do
    dir = write_interp_tree("[defaults]\ninterpreter_python = /usr/bin/python3\n", <<-YAML)
      - hosts: host1
        gather_facts: false
        vars:
          ansible_python_interpreter: auto_silent
        tasks:
          - sysinfo:
            register: r
          - debug:
              msg: "exe={{ r.executable }} disc={{ ansible_facts.discovered_interpreter_python | default('NONE') }}"
      YAML
    status, output = run_interp_tree(dir, {"ANSIBLE_PYTHON_INTERPRETER" => "/usr/bin/python3"})
    status.success?.must_equal(true, output)
    output.wont_include("is using the discovered Python interpreter")
    output.wont_include("exe=/usr/bin/python3 disc=NONE")
    output.wont_include("disc=NONE")
  end

  it "treats a removed legacy auto_legacy value as a missing interpreter path" do
    dir = write_interp_tree("[defaults]\ninterpreter_python = auto_legacy\n", INTERP_PLAIN_PLAYBOOK)
    status, output = run_interp_tree(dir)
    status.success?.must_equal(false, output)
    output.must_include("module interpreter 'auto_legacy' was not found")
  end
end
