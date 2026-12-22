require "../minitest_helper"

# The classic suite used a fixed shared spec/tmp/make_spec dir; every test
# now gets its own tmp_path subtree (concurrent make tests clobbered each
# other's Makefile/output.txt under -p 4).
describe "make plugin" do
  it "runs the default target, then reports unchanged on a second identical run (Ansible's own -q idempotency check)" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), <<-MAKEFILE)
      all: output.txt

      output.txt:
      \ttouch output.txt
      MAKEFILE
    File.delete(File.join(PluginSpecHelper.tmp_path("make"), "output.txt")) if File.exists?(File.join(PluginSpecHelper.tmp_path("make"), "output.txt"))

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make")})
    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(PluginSpecHelper.tmp_path("make"), "output.txt")).must_equal(true)

    result2 = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make")})
    result2["changed"].as_bool.must_equal(false)
  end

  it "runs a specific target: " do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), <<-MAKEFILE)
      all: output.txt

      output.txt:
      \ttouch output.txt

      clean:
      \trm -f output.txt
      MAKEFILE
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "output.txt"), "")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "clean"})
    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(PluginSpecHelper.tmp_path("make"), "output.txt")).must_equal(false)
  end

  it "requires chdir, with parameters.py's plural wording" do
    result = PluginSpecHelper.run("make", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: chdir")
  end

  it "rejects target and targets together with Ansible's mutually-exclusive wording" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "all", "targets" => "all"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: target|targets")
  end

  it "carries the shlex-quoted base command in `command` (no msg), resolving gmake first like real get_bin_path" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "all"})

    result["changed"].as_bool.must_equal(true)
    result["msg"]?.must_be_nil
    result["command"].as_s.must_equal("/usr/bin/gmake all")
    result["stdout"].as_s.must_equal("built-all")
  end

  it "uses an explicit make: binary path verbatim" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "all", "make" => "/usr/bin/make"})

    result["command"].as_s.must_equal("/usr/bin/make all")
  end

  it "places jobs before the target and str()-formats params (bare key for None)" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")

    result = PluginSpecHelper.run("make", {
      "chdir"  => PluginSpecHelper.tmp_path("make"),
      "target" => "all",
      "jobs"   => "2",
      "params" => %({"NUM_THREADS": 4, "EXTRA": "y"}),
    })

    result["command"].as_s.must_equal("/usr/bin/gmake -j 2 all NUM_THREADS=4 EXTRA=y")
  end

  it "fails a failing target with check_rc's shape: the sanitized stderr as msg plus rc" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "fail:\n\t@echo about-to-fail >&2\n\t@exit 2\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "fail"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["rc"].as_i.must_equal(2)
    result["msg"].as_s.must_include("about-to-fail")
    result["msg"].as_s.must_include("Error 2")
  end

  it "expands a ~-led chdir against HOME before the isdir check (issue #789)" do
    home = PluginSpecHelper.tmp_path("make_tilde_home")
    Dir.mkdir_p(File.join(home, "proj"))
    File.write(File.join(home, "proj", "Makefile"), "boom:\n\t@echo tilde-marker >&2\n\t@exit 3\n")

    result = PluginSpecHelper.run("make", {"chdir" => "~/proj", "target" => "boom"}, env: {"HOME" => home})

    result["failed"].as_bool.must_equal(true)
    # The marker proves make reached the repo's own Makefile: unexpanded,
    # the literal "~/proj" isdir check fails and make runs in the engine's
    # cwd, failing with "No rule to make target 'boom'" instead.
    result["msg"].as_s.must_include("tilde-marker")
  end

  it "carries cmd plus raw stdout/stderr and their *_lines in a check_rc failure (issue #789)" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make_fail_shape"))
    File.write(File.join(PluginSpecHelper.tmp_path("make_fail_shape"), "Makefile"), "boom:\n\t@echo about-to-fail >&2\n\t@exit 2\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make_fail_shape"), "target" => "boom"})

    result["failed"].as_bool.must_equal(true)
    result["cmd"].as_s.must_equal("/usr/bin/gmake boom")
    # fail_json gets run_command's RAW stdout/stderr - stderr keeps its
    # trailing newline while msg (stderr rstripped) loses it.
    result["stderr"].as_s.must_match(/about-to-fail\n.*Error 2\n\z/m)
    result["msg"].as_s.must_equal(result["stderr"].as_s.rstrip)
    result["stdout_lines"].as_a.size.must_equal(0)
    result["stderr_lines"].as_a.size.must_equal(2)
  end

  it "check mode reports changed from the -q probe with no msg" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")

    stale = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "all", "_ansible_check_mode" => "true"})
    stale["changed"].as_bool.must_equal(true)
    stale["msg"]?.must_be_nil

    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "out.txt:\n\t@echo rebuilt > out.txt\nall:\n\t@echo built-all\n")
    PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "out.txt"})
    fresh = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "out.txt", "_ansible_check_mode" => "true"})
    fresh["changed"].as_bool.must_equal(false)
    fresh["msg"]?.must_be_nil
  end

  # Issue #2612: AnsibleModule expands a `path`-typed option (expandvars then
  # expanduser) before the module body reads it, and the result echoes that
  # expanded text.
  it "expands $VARS and ~ in the path-typed chdir, in both the run and the echo" do
    root = PluginSpecHelper.tmp_path("make_path_params")
    Dir.mkdir_p(File.join(root, "proj"))
    File.write(File.join(root, "proj", "Makefile"), "all:\n\t@echo built-all\n")
    home = PluginSpecHelper.tmp_path("make_path_home")
    Dir.mkdir_p(File.join(home, "proj"))
    File.write(File.join(home, "proj", "Makefile"), "all:\n\t@echo tilde-all\n")

    env = PluginSpecHelper.run("make", {"chdir" => "$MKROOT/proj", "target" => "all"}, env: {"MKROOT" => root})
    env["changed"].as_bool.must_equal(true)
    env["stdout"].as_s.must_equal("built-all")
    env["chdir"].as_s.must_equal(File.join(root, "proj"))

    tilde = PluginSpecHelper.run("make", {"chdir" => "~/proj", "target" => "all"}, env: {"HOME" => home})
    tilde["stdout"].as_s.must_equal("tilde-all")
    tilde["chdir"].as_s.must_equal(File.join(home, "proj"))
  end

  it "echoes the int-coerced jobs, not the string the task spelled" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "all", "jobs" => "2"})

    result["jobs"].raw.must_be_instance_of(Int64)
    result["jobs"].as_i.must_equal(2)
    result["command"].as_s.must_equal("/usr/bin/gmake -j 2 all")
  end

  # Ansible's check_type_list splits a STRING on ',' with no trimming, so
  # "one, two" asks make for a target named " two" - stripping it here ran a
  # build real never ran (issue #2612).
  it "splits a comma-string targets list without trimming, and keeps empty members" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "one:\n\t@echo one-done\ntwo:\n\t@echo two-done\n")

    untrimmed = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "targets" => "one, two"})
    untrimmed["failed"].as_bool.must_equal(true)
    untrimmed["cmd"].as_s.must_equal("/usr/bin/gmake one ' two'")

    empty_member = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "targets" => "one,,two"})
    empty_member["targets"].as_a.map(&.as_s).must_equal(["one", "", "two"])
    empty_member["command"].as_s.must_equal("/usr/bin/gmake one '' two")

    blank = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "targets" => ""})
    blank["targets"].as_a.map(&.as_s).must_equal([""])
    blank["command"].as_s.must_equal("/usr/bin/gmake ''")
  end

  # The wire carries a literal empty list as the text "[]"; a native list (a
  # whole-span template) arrives as a real array. Both mean "no targets" to
  # real, which ran the Makefile's default goal instead of a target "[]".
  it "treats an empty targets list, native or wire-encoded, as no targets" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "default:\n\t@echo default-done\n")

    encoded = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "targets" => "[]"})
    encoded["changed"].as_bool.must_equal(true)
    encoded["command"].as_s.must_equal("/usr/bin/gmake")
    encoded["targets"].as_a.must_be_empty

    native = PluginSpecHelper.run_raw("make", {
      "chdir"   => JSON::Any.new(PluginSpecHelper.tmp_path("make")),
      "targets" => JSON::Any.new([] of JSON::Any),
    })
    native["command"].as_s.must_equal("/usr/bin/gmake")
    native["targets"].as_a.must_be_empty
  end

  it "uses a native list targets (a templated value) as the targets themselves" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "one:\n\t@echo one-done\ntwo:\n\t@echo two-done\n")

    result = PluginSpecHelper.run_raw("make", {
      "chdir"   => JSON::Any.new(PluginSpecHelper.tmp_path("make")),
      "targets" => JSON::Any.new([JSON::Any.new("one"), JSON::Any.new("two")]),
    })

    result["changed"].as_bool.must_equal(true)
    result["command"].as_s.must_equal("/usr/bin/gmake one two")
    result["targets"].as_a.map(&.as_s).must_equal(["one", "two"])
  end

  # run_command Popen's the binary: an existing but non-executable make: (or a
  # directory) fails the spawn with EACCES, it never reaches a shell. Running it
  # through `cd ... && ...` reported bash's rc 126 and its own wording instead
  # (issue #2612).
  it "fails a non-executable make: binary with EACCES and the -q command" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")
    bogus = File.join(PluginSpecHelper.tmp_path("make"), "notmake.txt")
    File.write(bogus, "not a make binary\n")
    File.chmod(bogus, 0o644)

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "make" => bogus, "target" => "all"})

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(13)
    result["msg"].as_s.must_equal("Error executing command.")
    result["cmd"].as_s.must_equal("#{bogus} all -q")
    result["stderr"].as_s.must_equal("")
  end

  it "resolves a bare make: name through PATH and a relative one against chdir" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"), "all:\n\t@echo built-all\n")
    stub = File.join(PluginSpecHelper.tmp_path("make"), "mklocal")
    File.write(stub, "#!/bin/sh\necho stub-make \"$@\"\n")
    File.chmod(stub, 0o755)

    bare = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "make" => "gmake", "target" => "all"})
    bare["failed"].as_bool.must_equal(false)
    bare["command"].as_s.must_equal("gmake all")

    relative = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "make" => "./mklocal", "target" => "all"})
    relative["failed"].as_bool.must_equal(false)
    relative["changed"].as_bool.must_equal(false)
    # The stub answers make's own -q probe with rc 0, so that probe's output
    # is what the module reports (no rebuild).
    relative["stdout"].as_s.must_equal("stub-make all -q")
  end

  # run_command composes a check_rc failure's msg as
  # heuristic_log_sanitize(stderr.rstrip), whose crude user:pass@host scrubbing
  # mangles text that merely looks like a credential.
  it "sanitizes a failing rebuild's msg like heuristic_log_sanitize" do
    Dir.mkdir_p(PluginSpecHelper.tmp_path("make"))
    File.write(File.join(PluginSpecHelper.tmp_path("make"), "Makefile"),
      "boom:\n\t@echo 'connect user:https://example.com@host' >&2\n\t@exit 2\n")

    result = PluginSpecHelper.run("make", {"chdir" => PluginSpecHelper.tmp_path("make"), "target" => "boom"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.lines.first.must_equal("connect user:********@host")
    result["stderr"].as_s.must_include("connect user:https://example.com@host")
  end

  # Real community.general.make is an AnsibleModule, whose __init__ always
  # runs _check_locale: an unavailable locale inherited from the task's
  # environment is replaced with the best parsable locale before
  # run_command spawns gmake. Without the same fallback make's /bin/bash
  # recipe shells start under the invalid locale and print bash's setlocale
  # warning to stderr (issue #3187).
  it "replaces an unavailable task locale before spawning gmake's recipe shells" do
    dir = PluginSpecHelper.tmp_path("make_locale_fallback")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "SHELL := /bin/bash\nall:\n\t@echo built-all\n")

    result = PluginSpecHelper.run("make", {
      "chdir"        => dir,
      "target"       => "all",
      "_environment" => %q({"LC_ALL":"xx_YY.UTF-8"}),
    })

    result["changed"].as_bool.must_equal(true)
    result["stdout"].as_s.must_equal("built-all")
    result["stderr"].as_s.must_equal("")
  end
end
