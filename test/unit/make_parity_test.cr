require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "make plugin parity details" do
  it "coerces params string forms into the dict it echoes and executes" do
    dir = PluginSpecHelper.tmp_path("make-params-coerce")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "show:\n\t@printf 'A=[%s] B=[%s]\\n' \"$(A)\" \"$(B)\"\n")

    kv = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "params" => "A='two words' B=buzz"})
    kv["failed"].as_bool.must_equal(false)
    kv["stdout"].as_s.must_equal("A=[two words] B=[buzz]")
    kv["params"]["A"].as_s.must_equal("two words")
    kv["params"]["B"].as_s.must_equal("buzz")
    kv["command"].as_s.must_equal("/usr/bin/gmake show 'A=two words' B=buzz")

    literal = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "params" => "{'A': True, 'B': 3}"})
    literal["failed"].as_bool.must_equal(false)
    literal["params"]["A"].as_bool.must_equal(true)
    literal["params"]["B"].as_i.must_equal(3)
    literal["stdout"].as_s.must_equal("A=[True] B=[3]")

    nested = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "params" => %({"A": ["x", 1]})})
    nested["failed"].as_bool.must_equal(false)
    nested["stdout"].as_s.must_equal("A=[['x', 1]] B=[]")

    quoted = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "params" => %({"A": "it's"})})
    quoted["command"].as_s.must_equal("/usr/bin/gmake show 'A=it'\"'\"'s'")
  end

  it "coerces jobs to AnsibleModule's int and feeds the same value to -j and the result" do
    dir = PluginSpecHelper.tmp_path("make-jobs-coerce")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "show:\n\t@echo show-ok\nTrue:\n\t@echo true-ok\n")

    decimal = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "jobs" => "3.0"})
    decimal["jobs"].as_i.must_equal(3)
    decimal["command"].as_s.must_equal("/usr/bin/gmake -j 3 show")

    padded = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "jobs" => " 4 "})
    padded["jobs"].as_i.must_equal(4)
    padded["command"].as_s.must_equal("/usr/bin/gmake -j 4 show")

    leading = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "show", "jobs" => "02"})
    leading["jobs"].as_i.must_equal(2)
    leading["command"].as_s.must_equal("/usr/bin/gmake -j 2 show")

    float = PluginSpecHelper.run_raw("make", {
      "chdir"  => JSON::Any.new(dir),
      "target" => JSON::Any.new("show"),
      "jobs"   => JSON::Any.new(2.0),
    })
    float["jobs"].as_i.must_equal(2)
    float["command"].as_s.must_equal("/usr/bin/gmake -j 2 show")

    bool = PluginSpecHelper.run("make", {
      "chdir"  => dir,
      "target" => "show",
      "jobs"   => Krikri::NON_STRING_PARAM_PREFIX + "true",
    })
    bool["failed"].as_bool.must_equal(false)
    bool["jobs"].as_bool.must_equal(true)
    bool["command"].as_s.must_equal("/usr/bin/gmake -j True show")
  end

  it "treats explicit-null target, file, jobs and params as absent" do
    dir = PluginSpecHelper.tmp_path("make-null-fields")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "all:\n\t@echo all-done\n")

    nulls = PluginSpecHelper.run_raw("make", {
      "chdir"  => JSON::Any.new(dir),
      "target" => JSON::Any.new(nil),
      "file"   => JSON::Any.new(nil),
      "jobs"   => JSON::Any.new(nil),
      "params" => JSON::Any.new(nil),
    })
    nulls["failed"].as_bool.must_equal(false)
    nulls["target"].raw.must_be_nil
    nulls["file"].raw.must_be_nil
    nulls["jobs"].raw.must_be_nil
    nulls["params"].raw.must_be_nil
    nulls["command"].as_s.must_equal("/usr/bin/gmake")
  end

  it "expands ~ and $VARS in executed args while command stays the base command and cmd is expanded" do
    dir = PluginSpecHelper.tmp_path("make-arg-expand")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"),
      "expanded-value:\n\t@printf 'A=[%s]\\n' '$(A)'\n")

    ok = PluginSpecHelper.run("make", {
      "chdir"  => dir,
      "target" => "$MK_VAR",
      "params" => %({"A": "$MK_VAR"}),
    }, env: {"MK_VAR" => "expanded-value"})
    ok["failed"].as_bool.must_equal(false)
    ok["stdout"].as_s.must_equal("A=[expanded-value]")
    ok["target"].as_s.must_equal("$MK_VAR")
    ok["params"]["A"].as_s.must_equal("$MK_VAR")
    ok["command"].as_s.must_equal("/usr/bin/gmake '$MK_VAR' 'A=$MK_VAR'")

    missing = PluginSpecHelper.run("make", {
      "chdir"  => dir,
      "target" => "$MK_VAR",
    }, env: {"MK_VAR" => "missing-target"})
    missing["failed"].as_bool.must_equal(true)
    missing["cmd"].as_s.must_equal("/usr/bin/gmake missing-target")
    missing["msg"].as_s.must_include("No rule to make target 'missing-target'")

    home = PluginSpecHelper.tmp_path("make-expand-home")
    Dir.mkdir_p(home)
    tilde = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "~/missing"}, env: {"HOME" => home})
    tilde["failed"].as_bool.must_equal(true)
    tilde["cmd"].as_s.must_equal("/usr/bin/gmake #{home}/missing")
  end

  it "refuses invalid UTF-8 stdout and stderr like ansible-core's strict response check" do
    dir = PluginSpecHelper.tmp_path("make-invalid-utf8")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"),
      "bytes:\n\t@printf 'ok\\377end\\n'\n" \
      "badfail:\n\t@printf 'out\\377x\\n'\n\t@printf 'err\\376y\\n' >&2\n\t@exit 4\n")

    bytes = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "bytes"})
    bytes["failed"].as_bool.must_equal(true)
    bytes["msg"].as_s.must_equal("Task failed: Refusing to deserialize an invalid UTF8 string value: 'utf-8' codec can't encode character '\\udcff' in position 2: surrogates not allowed")

    badfail = PluginSpecHelper.run("make", {"chdir" => dir, "target" => "badfail"})
    badfail["failed"].as_bool.must_equal(true)
    badfail["msg"].as_s.must_include("Refusing to deserialize an invalid UTF8 string value:")
    badfail["msg"].as_s.must_include("in position 3: surrogates not allowed")
  end
end

describe "make plugin through the local daemon" do
  it "gives recipes EOF stdin instead of the daemon protocol pipe" do
    dir = PluginSpecHelper.tmp_path("make-stdin-eof")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "all:\n\t@read line || line=EOF; echo \"STDIN=[$$line]\"\n")
    playbook = PluginSpecHelper.tmp_path("make-stdin-eof.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: read stdin
            community.general.make:
              chdir: #{dir}
              target: all
            register: r
          - ansible.builtin.debug:
              msg: "{{ r.stdout }}"
      YAML

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(BINARY, ["-i", "localhost,", "-c", "local", playbook], output: stdout, error: stderr)
    status.success?.must_equal(true)
    stdout.to_s.must_include("STDIN=[EOF]")
  end

  it "does not stamp discovered_interpreter_python on a strict UTF-8 refusal" do
    dir = PluginSpecHelper.tmp_path("make-invalid-utf8-facts")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "bytes:\n\t@printf 'ok\\377end\\n'\n")
    playbook = PluginSpecHelper.tmp_path("make-invalid-utf8-facts.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: odd bytes
            community.general.make:
              chdir: #{dir}
              target: bytes
            register: r
            ignore_errors: true
          - ansible.builtin.debug:
              msg: "{{ r | to_json }}"
      YAML

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(BINARY, ["-i", "localhost,", "-c", "local", playbook], output: stdout, error: stderr)
    status.success?.must_equal(true)
    output = stdout.to_s
    output.must_include("Refusing to deserialize an invalid UTF8 string value")
    output.must_include("warnings")
    output.includes?("discovered_interpreter_python").must_equal(false)
  end
end
