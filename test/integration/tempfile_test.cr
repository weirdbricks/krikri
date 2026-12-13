require "../minitest_helper"

describe "tempfile plugin" do
  it "creates a temporary file by default and reports changed" do
    result = PluginSpecHelper.run("tempfile", {} of String => String)

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    path = result["path"].as_s
    File.exists?(path).must_equal(true)
    File.file?(path).must_equal(true)
    File.delete(path)
  end

  it "creates a temporary directory when state: directory" do
    result = PluginSpecHelper.run("tempfile", {"state" => "directory"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    path = result["path"].as_s
    Dir.exists?(path).must_equal(true)
    Dir.delete(path)
  end

  it "honors prefix and suffix" do
    result = PluginSpecHelper.run("tempfile", {"prefix" => "myapp.", "suffix" => ".conf"})

    path = result["path"].as_s
    File.basename(path).starts_with?("myapp.").must_equal(true)
    File.basename(path).ends_with?(".conf").must_equal(true)
    File.delete(path)
  end

  it "fails a prefix containing a path separator with 2.21's wording" do
    result = PluginSpecHelper.run("tempfile", {"prefix" => "sub/dir."})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("prefix must be a valid file name component, got 'sub/dir.'")
  end

  it "fails a suffix containing a path separator with 2.21's wording" do
    result = PluginSpecHelper.run("tempfile", {"suffix" => ".conf/x"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("suffix must be a valid file name component, got '.conf/x'")
  end

  it "accepts an empty prefix/suffix (Python truthiness)" do
    result = PluginSpecHelper.run("tempfile", {"prefix" => "", "suffix" => ""})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.delete(result["path"].as_s)
  end

  it "names the file like Python's mkstemp: prefix plus 8 lowercase/digit/underscore chars" do
    result = PluginSpecHelper.run("tempfile", {} of String => String)

    path = result["path"].as_s
    File.basename(path).must_match(/\Aansible\.[a-z0-9_]{8}\z/)
    File.delete(path)
  end

  it "creates the file under path: when given" do
    dir = File.join(PluginSpecHelper::PROJECT_ROOT, "test", "tmp")
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("tempfile", {"path" => dir})

    path = result["path"].as_s
    File.dirname(path).must_equal(dir)
    File.delete(path)
  end

  # The kpg state oracle (issue #1803) compares the created file's own line in
  # its file-tree snapshot - `f <uid> <gid> 600 0` plus an empty-content hash -
  # so what both engines must leave on disk is pinned here: only mkstemp's
  # random name between the requested prefix and suffix may differ per run.
  it "leaves the created file empty with mkstemp's 0600 mode" do
    dir = PluginSpecHelper.tmp_path("tempfile-state-shape")
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("tempfile", {"path" => dir, "prefix" => "kpg.", "suffix" => ".tmp"})

    path = result["path"].as_s
    File.basename(path).must_match(/\Akpg\.[a-z0-9_]{8}\.tmp\z/)
    File.size(path).must_equal(0)
    File.info(path).permissions.value.must_equal(0o600)
    File.delete(path)
  end

  # The kpg multi-tempfile-chaos case (issue #1812) asks for state: file with
  # an existing directory as path: and the module's DEFAULT prefix, and the
  # oracle then lists one `ansible.<random>` entry on each engine: an empty
  # 0600 file under the requested directory. Pin that shape, and that a second
  # run draws a fresh name - which is why the two engines' state lines can
  # never agree.
  it "leaves one default-prefix mkstemp file under an explicit path: directory" do
    dir = PluginSpecHelper.tmp_path("tempfile-default-prefix-path")
    Dir.mkdir_p(dir)

    paths = [
      PluginSpecHelper.run("tempfile", {"path" => dir, "state" => "file"})["path"].as_s,
      PluginSpecHelper.run("tempfile", {"path" => dir, "state" => "file"})["path"].as_s,
    ]

    paths.each do |path|
      File.dirname(path).must_equal(dir)
      File.basename(path).must_match(/\Aansible\.[a-z0-9_]{8}\z/)
      File.size(path).must_equal(0)
      File.info(path).permissions.value.must_equal(0o600)
    end
    paths.uniq.size.must_equal(2)
    Dir.children(dir).size.must_equal(2)
    paths.each { |path| File.delete(path) }
  end

  # The kpg multi-tempfile-happy case (issue #2357) asks for a custom prefix and
  # NO suffix at all, so mkstemp's eight random characters run straight into the
  # end of the name (`kpg.<rnd>`) and that name is the only field the two
  # engines' state deltas disagree on. Pin the shape and a fresh name per run,
  # like the two cases above.
  it "leaves a prefix-only mkstemp file when no suffix is requested" do
    dir = PluginSpecHelper.tmp_path("tempfile-prefix-only-shape")
    Dir.mkdir_p(dir)

    paths = [
      PluginSpecHelper.run("tempfile", {"path" => dir, "prefix" => "kpg.", "state" => "file"})["path"].as_s,
      PluginSpecHelper.run("tempfile", {"path" => dir, "prefix" => "kpg.", "state" => "file"})["path"].as_s,
    ]

    paths.each do |path|
      File.dirname(path).must_equal(dir)
      File.basename(path).must_match(/\Akpg\.[a-z0-9_]{8}\z/)
      File.size(path).must_equal(0)
      File.info(path).permissions.value.must_equal(0o600)
    end
    paths.uniq.size.must_equal(2)
    Dir.children(dir).size.must_equal(2)
    paths.each { |path| File.delete(path) }
  end

  # The same oracle section reports a created directory as `d <uid> <gid> 700 0`,
  # so the directory state leaves the same private mode on both engines: Python's
  # mkdtemp creates 0700, and only its random name may differ per run.
  it "leaves the created directory private with mkdtemp's 0700 mode" do
    dir = PluginSpecHelper.tmp_path("tempfile-state-dir-shape")
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("tempfile", {"state" => "directory", "path" => dir, "prefix" => "kpg.", "suffix" => ".tmp"})

    path = result["path"].as_s
    File.basename(path).must_match(/\Akpg\.[a-z0-9_]{8}\.tmp\z/)
    File.info(path).permissions.value.must_equal(0o700)
    Dir.delete(path)
  end

  it "fails for an invalid state" do
    result = PluginSpecHelper.run("tempfile", {"state" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: file, directory, got: bogus")
  end

  it "fails when path: doesn't exist" do
    result = PluginSpecHelper.run("tempfile", {"path" => "/no/such/dir/at/all"})

    result["failed"].as_bool.must_equal(true)
  end

  # Ansible's tempfile module hands `path` straight to Python's
  # tempfile.mkstemp/mkdtemp and reports the resulting OSError verbatim, so
  # a missing directory yields an errno-shaped message quoting the full
  # path it tried to create - not a module-specific sentence. Only
  # mkstemp's own 8 random characters differ per run (the parity harness
  # masks exactly those); everything around them is fixed.
  it "reports a missing directory as Ansible's Errno 2, quoting the full path" do
    result = PluginSpecHelper.run("tempfile", {"path" => "/no/such/dir/at/all", "suffix" => ".txt"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '\/no\/such\/dir\/at\/all\/ansible\.[a-z0-9_]{8}\.txt'$/)
  end

  it "uses the default prefix and an empty suffix in the missing-directory message" do
    result = PluginSpecHelper.run("tempfile", {"path" => "/no/such/dir/at/all"})

    result["msg"].as_s.must_match(/'\/no\/such\/dir\/at\/all\/ansible\.[a-z0-9_]{8}'$/)
  end

  it "honors a custom prefix in the missing-directory message" do
    result = PluginSpecHelper.run("tempfile", {"path" => "/no/such/dir/at/all", "prefix" => "pre_"})

    result["msg"].as_s.must_match(/'\/no\/such\/dir\/at\/all\/pre_[a-z0-9_]{8}'$/)
  end

  it "reports a missing directory the same way for state: directory" do
    result = PluginSpecHelper.run("tempfile", {"path" => "/no/such/dir/at/all", "state" => "directory", "suffix" => ".cfg"})

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '\/no\/such\/dir\/at\/all\/ansible\.[a-z0-9_]{8}\.cfg'$/)
  end

  it "reports a path that exists but is not a directory as Errno 20" do
    dir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-not-a-dir")
    Dir.mkdir_p(dir)
    file = File.join(dir, "plain-file")
    File.write(file, "")

    result = PluginSpecHelper.run("tempfile", {"path" => file})

    result["msg"].as_s.must_match(/^\[Errno 20\] Not a directory: '#{Regex.escape(file)}\/ansible\.[a-z0-9_]{8}'$/)
    File.delete(file)
  end

  # AnsibleModule's type='path' only expands ~ and $VARS, but Ansible's
  # tempfile applies os.path.abspath to `dir` for state: file - so that
  # state's error quotes the resolved, normalized absolute path.
  it "resolves a relative path: against the working directory in the error" do
    dir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-rel")
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("tempfile", {"path" => "./no_such_dir_here", "suffix" => ".txt"}, chdir: dir)

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '#{Regex.escape(File.realpath(dir))}\/no_such_dir_here\/ansible\.[a-z0-9_]{8}\.txt'$/)
  end

  # Ansible's local connection plugin runs every module with cwd = the
  # playbook's directory, not the shell's cwd the playbook was launched
  # from - so with a `playbook_dir` in scope, that (not the plugin
  # process's own cwd) is what a relative path resolves against.
  it "resolves a relative path: against playbook_dir, not the process cwd" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-pbdir")
    Dir.mkdir_p(basedir)
    elsewhere = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-elsewhere")
    Dir.mkdir_p(elsewhere)

    result = PluginSpecHelper.run("tempfile", {"path" => "no_such_dir_here"}, {"playbook_dir" => basedir}, chdir: elsewhere)

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '#{Regex.escape(File.realpath(basedir))}\/no_such_dir_here\/ansible\.[a-z0-9_]{8}'$/)
  end

  it "normalizes . and .. in path: like Ansible's unfrackpath" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-norm")
    Dir.mkdir_p(File.join(basedir, "sub"))

    result = PluginSpecHelper.run("tempfile", {"path" => "./sub/../no_such_dir_here/"}, {"playbook_dir" => basedir})

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '#{Regex.escape(File.realpath(basedir))}\/no_such_dir_here\/ansible\.[a-z0-9_]{8}'$/)
  end

  # Python's tempfile splits the two states here: mkstemp (state: file)
  # does dir = os.path.abspath(dir) before it ever opens anything, while
  # mkdtemp (state: directory) only does os.path.join(dir, name) - so a
  # relative `path` reaches os.mkdir() exactly as the user wrote it and
  # the OSError names that string, never an absolute form. Getting this
  # wrong made krikri quote an absolute path real could never produce.
  it "quotes the path verbatim, unresolved, for state: directory" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-verbatim")
    Dir.mkdir_p(basedir)

    result = PluginSpecHelper.run("tempfile", {"path" => "./no_such_dir_here", "state" => "directory", "suffix" => ".txt"}, {"playbook_dir" => basedir})

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '\.\/no_such_dir_here\/ansible\.[a-z0-9_]{8}\.txt'$/)
  end

  it "keeps a relative numeric-looking path verbatim for state: directory" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-verbatim-77")
    Dir.mkdir_p(basedir)

    result = PluginSpecHelper.run("tempfile", {"path" => "77", "state" => "directory", "prefix" => "tmp_", "suffix" => ".txt"}, {"playbook_dir" => basedir})

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '77\/tmp_[a-z0-9_]{8}\.txt'$/)
  end

  # os.path.join collapses the doubled separator a trailing slash would
  # otherwise produce ('77/' + name is '77/name', not '77//name').
  it "collapses a trailing slash in the state: directory error" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-trailing")
    Dir.mkdir_p(basedir)

    result = PluginSpecHelper.run("tempfile", {"path" => "77/", "state" => "directory"}, {"playbook_dir" => basedir})

    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '77\/ansible\.[a-z0-9_]{8}'$/)
  end

  # ENOENT vs ENOTDIR must keep the same split: the errno comes from the
  # directory, the directory part of the message from the state's own
  # Python helper.
  it "quotes the path verbatim for state: directory errno 20 too" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-verbatim-enotdir")
    Dir.mkdir_p(basedir)
    File.write(File.join(basedir, "plain-file"), "")

    result = PluginSpecHelper.run("tempfile", {"path" => "./plain-file", "state" => "directory"}, {"playbook_dir" => basedir})

    result["msg"].as_s.must_match(/^\[Errno 20\] Not a directory: '\.\/plain-file\/ansible\.[a-z0-9_]{8}'$/)
  end

  # Only the message is verbatim: the tempfile itself is still created
  # relative to the module's working directory (playbook_dir under a
  # local connection), and both states return an absolute path.
  it "creates under a relative path: and returns an absolute path for state: directory" do
    basedir = File.join(PluginSpecHelper::TEST_TMP_BASE, "tempfile-rel-dir")
    Dir.mkdir_p(File.join(basedir, "ex"))

    result = PluginSpecHelper.run("tempfile", {"path" => "ex", "state" => "directory"}, {"playbook_dir" => basedir})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    path = result["path"].as_s
    File.dirname(path).must_equal(File.realpath(File.join(basedir, "ex")))
    Dir.delete(path)
  end

  # An explicitly empty prefix reaches tempfile.mkstemp as '' - Python's
  # _sanitize_params only substitutes its own "ansible." template for a None -
  # so the name is the 8 random characters and the suffix, nothing else.
  it "leaves an explicit empty prefix out of the name entirely" do
    result = PluginSpecHelper.run("tempfile", {"prefix" => "", "suffix" => ".emp"})

    File.basename(result["path"].as_s).must_match(/\A[a-z0-9_]{8}\.emp\z/)
  ensure
    path = result && result["path"]?.try(&.as_s)
    File.delete(path) if path && File.exists?(path)
  end

  # A null prefix is the same '': basic.py's check_type_str turns None into ''
  # for an option that HAS a default, so the type check runs and prefix becomes
  # an empty string rather than the "ansible." default.
  it "treats a null prefix like an empty one" do
    result = PluginSpecHelper.run("tempfile", {"prefix" => Krikri::NONE_SENTINEL, "suffix" => ".nul"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.basename(result["path"].as_s).must_match(/\A[a-z0-9_]{8}\.nul\z/)
  ensure
    path = result && result["path"]?.try(&.as_s)
    File.delete(path) if path && File.exists?(path)
  end

  # path has NO default, so basic.py's type check skips its None and mkstemp
  # receives dir=None: Python's default temp dir, never the module's own
  # working directory - which is where the demoted "" used to land.
  it "treats a null path as the default temp dir, not the working directory" do
    basedir = PluginSpecHelper.tmp_path("tempfile-null-path")
    Dir.mkdir_p(basedir)

    result = PluginSpecHelper.run("tempfile", {"path" => Krikri::NONE_SENTINEL}, {"playbook_dir" => basedir}, chdir: basedir)

    path = result["path"].as_s
    File.dirname(path).must_equal(Dir.tempdir)
    File.delete(path)
  end

  # os.path.expandvars, which AnsibleModule's type='path' applies before
  # expanduser: `$VAR` and `${VAR}` come from the task's `environment:`
  # overlay, which reaches the module process but not this plugin's own ENV.
  it "expands $VAR and ${VAR} in path from the task environment" do
    dir = PluginSpecHelper.tmp_path("tempfile-env-path")
    Dir.mkdir_p(dir)

    dollar = PluginSpecHelper.run("tempfile", {"path" => "$TFDIR"}, env: {"TFDIR" => dir})
    braced = PluginSpecHelper.run("tempfile", {"path" => "${TFDIR}"}, env: {"TFDIR" => dir})

    File.dirname(dollar["path"].as_s).must_equal(dir)
    File.dirname(braced["path"].as_s).must_equal(dir)
  ensure
    [dollar, braced].each do |result|
      next unless result
      path = result["path"]?.try(&.as_s)
      File.delete(path) if path && File.exists?(path)
    end
  end

  # os.path.expandvars leaves a name it cannot resolve in place verbatim -
  # never an error, so the path simply does not exist.
  it "leaves an unset $VAR in path verbatim" do
    result = PluginSpecHelper.run("tempfile", {"path" => "$KRIKRI_2582_UNSET/nodir"}, {"playbook_dir" => "/tmp"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/^\[Errno 2\] No such file or directory: '\/tmp\/\$KRIKRI_2582_UNSET\/nodir\/ansible\.[a-z0-9_]{8}'$/)
  end

  # The module reports str(OSError) from the failed os.open/os.mkdir.
  # Crystal's own File::Error text ("Failed to create temporary file:
  # Error opening file with mode 'w' ...") is not something real can print.
  it "reports an unwritable directory as Errno 13 with the mkstemp name" do
    skip "root can write into a 0555 directory" if PluginSpecHelper.running_as_root?

    dir = PluginSpecHelper.tmp_path("tempfile-not-writable")
    Dir.mkdir_p(dir)
    File.chmod(dir, 0o555)
    begin
      result = PluginSpecHelper.run("tempfile", {"path" => dir})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_match(/^\[Errno 13\] Permission denied: '#{Regex.escape(dir)}\/ansible\.[a-z0-9_]{8}'$/)
    ensure
      File.chmod(dir, 0o755)
    end
  end

  # A name longer than NAME_MAX fails in the syscall - real never gets to
  # report it as a missing directory, which the old stat pre-check did.
  it "reports an over-long file name as Errno 36" do
    dir = PluginSpecHelper.tmp_path("tempfile-too-long")
    Dir.mkdir_p(dir)
    prefix = "p" * 300

    result = PluginSpecHelper.run("tempfile", {"path" => dir, "prefix" => prefix})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/^\[Errno 36\] File name too long: '#{Regex.escape(dir)}\/#{prefix}[a-z0-9_]{8}'$/)
  end

  it "reports an over-long directory name as Errno 36" do
    dir = PluginSpecHelper.tmp_path("tempfile-too-long-dir")
    Dir.mkdir_p(dir)
    prefix = "p" * 300

    result = PluginSpecHelper.run("tempfile", {"path" => dir, "prefix" => prefix, "state" => "directory"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/^\[Errno 36\] File name too long: '#{Regex.escape(dir)}\/#{prefix}[a-z0-9_]{8}'$/)
  end

  # Python's tempfile.gettempdir() accepts a candidate only after a probe
  # write succeeds there, so a TMPDIR that does not exist is skipped and
  # /tmp wins; Crystal's Dir.tempdir returned it unconditionally.
  it "falls back to /tmp when TMPDIR does not exist" do
    result = PluginSpecHelper.run("tempfile", {} of String => String, env: {"TMPDIR" => "/no-such-krikri-tmpdir"})

    path = result["path"].as_s
    File.dirname(path).must_equal("/tmp")
    File.delete(path)
  end

  # gettempdir abspaths the candidate it picks, and mkstemp abspaths `dir`
  # again - a relative TMPDIR must still return an absolute path.
  it "makes a relative TMPDIR absolute" do
    base = PluginSpecHelper.tmp_path("tempfile-tmpdir-rel")
    Dir.mkdir_p(File.join(base, "rel-tmp"))

    result = PluginSpecHelper.run("tempfile", {} of String => String, {"playbook_dir" => base}, env: {"TMPDIR" => "rel-tmp"})

    path = result["path"].as_s
    File.dirname(path).must_equal(File.join(base, "rel-tmp"))
    File.delete(path)
  end

  # The 2.21 gate interpolates {prefix!r}: Python's repr, with its quote
  # choice and escapes - never the raw value inside hand-written quotes.
  it "renders a rejected prefix and suffix with Python's repr" do
    PluginSpecHelper.run("tempfile", {"prefix" => "a\nb/c"})["msg"].as_s
      .must_equal("prefix must be a valid file name component, got 'a\\nb/c'")
    PluginSpecHelper.run("tempfile", {"prefix" => "a\\b/c"})["msg"].as_s
      .must_equal("prefix must be a valid file name component, got 'a\\\\b/c'")
    PluginSpecHelper.run("tempfile", {"prefix" => "a\"b'c/d"})["msg"].as_s
      .must_equal(%(prefix must be a valid file name component, got 'a"b\\'c/d'))
    PluginSpecHelper.run("tempfile", {"suffix" => "a'b/z"})["msg"].as_s
      .must_equal(%(suffix must be a valid file name component, got "a'b/z"))
  end
end
