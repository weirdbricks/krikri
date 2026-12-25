require "../minitest_helper"
require "file_utils"

# Issue #3444: the bare rescues in executor_task_exec.cr used to hide real
# failures behind a fallback. Each spec below pins the krikri behaviour that
# matched real ansible-core 2.21.6 when probed on the same playbook (the
# probes are noted per spec). The corpus case 3444-controller-src-unreadable
# covers the copy:/unarchive:/script: read failure; these cover what a
# corpus transcript cannot: values that only exist at run time (inventory
# vars), and byte-level results.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private record RunResult, stdout : String, stderr : String, code : Int32

# Runs one playbook in a fresh scratch dir with its own inventory. The host
# is a local connection; *host_vars* become host variables, which a
# vars_files path can only see at run time (not at play load). *modes* are
# applied to the written files before the run.
private def run_play(name : String, playbook : String, host_vars : String = "",
                     files : Hash(String, String) = {} of String => String,
                     modes : Hash(String, Int32) = {} of String => Int32) : RunResult
  dir = PluginSpecHelper.tmp_path("exec-rescue-#{name}")
  FileUtils.rm_rf(dir)
  FileUtils.mkdir_p(dir)
  files.each do |rel, body|
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
  modes.each { |rel, mode| File.chmod(File.join(dir, rel), mode) }
  File.write(File.join(dir, "inventory.ini"), "[local]\nlocalhost ansible_connection=local #{host_vars}\n")
  File.write(File.join(dir, "playbook.yml"), playbook)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(BINARY, ["-i", "inventory.ini", "playbook.yml"], output: stdout, error: stderr, chdir: dir)
  RunResult.new(stdout.to_s, stderr.to_s, status.exit_code)
end

describe "executor staging and vars_files rescues (issue #3444)" do
  # Probe: vars_files: "{{ f | nosuchfilter }}.yml" with f a host var. Real
  # refuses the run with rc=1 and the template error (no skip).
  it "refuses a runtime vars_files template error instead of skipping the entry" do
    result = run_play("vf-filter", <<-YAML, "f=good", {"good.yml" => "marker: loaded\n"})
      - hosts: localhost
        gather_facts: false
        vars_files:
          - "{{ f | nosuchfilter }}.yml"
        tasks:
          - debug: msg="marker={{ marker | default('UNSET') }}"
      YAML

    result.code.must_equal(1)
    result.stderr.must_include("[ERROR]: Syntax error in template: No filter named 'nosuchfilter'.")
    result.stdout.wont_include("marker=")
    result.stderr.wont_include("Unhandled exception")
  end

  # Probe: vars_files item with an undefined name. Real skips the whole item
  # (its later candidates are not tried) and prints the warning once.
  it "skips a runtime vars_files item with an undefined name and warns once" do
    result = run_play("vf-undef", <<-YAML, "f=good", {"good.yml" => "marker: loaded\n"})
      - hosts: localhost
        gather_facts: false
        vars_files:
          - ["{{ f }}_{{ nosuch }}.yml", "good.yml"]
        tasks:
          - debug: msg="marker={{ marker | default('UNSET') }}"
          - debug: msg="again={{ marker | default('UNSET') }}"
      YAML

    result.code.must_equal(0)
    result.stdout.must_include("marker=UNSET")
    result.stdout.must_include("again=UNSET")
    result.stderr.scan("[WARNING]: skipping vars_files item due to an undefined variable").size.must_equal(1)
  end

  # Probe: a runtime vars_files entry that is not valid YAML. Real refuses the
  # run with rc=4 and the YAML error.
  it "refuses the run when a runtime vars_files entry is not valid YAML" do
    result = run_play("vf-badyaml", <<-YAML, "f=bad", {"bad.yml" => "a: [\n"})
      - hosts: localhost
        gather_facts: false
        vars_files:
          - "{{ f }}.yml"
        tasks:
          - debug: msg="ran"
      YAML

    result.code.must_equal(4)
    result.stderr.must_include("[ERROR]: YAML parsing failed:")
  end

  # Probe: a runtime vars_files entry that is found but unreadable. Real
  # refuses the run with rc=4 and the read error. A root user reads any file,
  # so the spec only applies when the chmod really makes the file unreadable.
  it "refuses the run when a runtime vars_files entry cannot be read" do
    result = run_play("vf-unreadable", <<-YAML, "f=secret", {"secret.yml" => "marker: secret\n"}, {"secret.yml" => 0o000})
      - hosts: localhost
        gather_facts: false
        vars_files:
          - "{{ f }}.yml"
        tasks:
          - debug: msg="ran"
      YAML
    # The mode only locks the file out for a non-root user; root reads it
    # anyway, and then the run is a normal one, so the refusal is not checked.
    unless File::Info.readable?(File.join(PluginSpecHelper.tmp_path("exec-rescue-vf-unreadable"), "secret.yml"))
      result.code.must_equal(4)
      result.stderr.must_include("An error occurred while trying to read the file")
      result.stderr.must_include("[Errno 13] Permission denied")
    end
  end

  # Probe: assemble of a fragment that is not valid UTF-8. Real copies the
  # bytes through unchanged (changed: true).
  it "assembles a fragment that is not valid UTF-8 byte for byte" do
    # An absolute dest: a relative one fails in the module, for valid
    # UTF-8 fragments too (a separate, existing gap).
    dest = File.join(PluginSpecHelper.tmp_path("exec-rescue-assemble-utf8"), "out.txt")
    result = run_play("assemble-utf8", <<-YAML, "", {"frags/a.frag" => "ok\xff\xfe\n", "frags/b.frag" => "two\n"})
      - hosts: localhost
        gather_facts: false
        tasks:
          - assemble:
              src: frags
              dest: #{dest}
      YAML

    result.code.must_equal(0)
    result.stdout.must_include("changed: [localhost]")
    File.read(dest).to_slice.must_equal("ok\xff\xfe\ntwo\n".to_slice)
  end

  # Probe: assemble delimiter 'a\x4' (a truncated \x escape). Real fails the
  # task with "invalid \x escape at position 1" (the decode check reads the
  # two bytes after \x as hex digits, and a short escape is no escape).
  it "reports a truncated \\x escape in an assemble delimiter" do
    result = run_play("assemble-delim", <<-YAML, "", {"frags/a.frag" => "one\n", "frags/b.frag" => "two\n"})
      - hosts: localhost
        gather_facts: false
        tasks:
          - assemble:
              src: frags
              dest: out.txt
              delimiter: 'a\\x4'
            ignore_errors: true
      YAML

    (result.stdout + result.stderr).must_include("Module failed: invalid \\x escape at position 1")
  end
end
