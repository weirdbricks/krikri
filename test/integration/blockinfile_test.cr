require "../minitest_helper"

describe "blockinfile plugin" do
  # 2.21 opens the file in text mode with the task's encoding: (default
  # utf-8), so the block is inserted into decoded text and the file keeps
  # its own encoding.
  it "inserts its block in the task's encoding: and keeps the file's bytes (2.21)" do
    path = PluginSpecHelper.tmp_path("blockinfile-latin1.txt")
    # "café\n" in iso-8859-1 (0xe9 for the e-acute)
    File.open(path, "wb") { |file| file.write(Bytes[0x63, 0x61, 0x66, 0xe9, 0x0a]) }

    result = PluginSpecHelper.run("blockinfile", {
      "path"     => path,
      "block"    => "naïve",
      "encoding" => "iso-8859-1",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(path).to_slice.hexstring.includes?("6e61ef7665").must_equal(true)
    File.read(path).to_slice.hexstring.includes?("636166e90a").must_equal(true)
  end

  # ansible-core 2.21.5 stages the new content first and applies mode: to
  # the file afterwards, so a plain non-root user can create a 0440
  # managed file. Settling the staging temp to 0440 BEFORE writing it made
  # the write's open fail EACCES and left the read-only .tmp in the dest
  # directory (issue #1385).
  it "creates a 0440 file as the non-root run user, leaving no temp file" do
    path = PluginSpecHelper.tmp_path("blockinfile-readonly.conf")

    result = PluginSpecHelper.run("blockinfile", {
      "path"   => path,
      "create" => "true",
      "block"  => "x",
      "mode"   => "0440",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.info(path).permissions.value.must_equal(0o440)
    File.read(path).must_include("x")
    Dir.children(File.dirname(path)).count { |name| name.includes?(".krikri-playbook-") }.must_equal(0)
  end

  # Ansible's atomic_move keeps an existing dest's mode (shutil.copystat)
  # and check_file_attrs then applies mode: and records the drift, so a
  # mode-changing blockinfile carries a "(file attributes)" diff entry.
  # Pre-applying mode: to the staged temp made that pass a no-op and
  # dropped the entry (issue #1469, live-verified vs ansible-core
  # 2.21.6).
  it "reports the mode change in the file-attributes diff entry" do
    path = PluginSpecHelper.tmp_path("blockinfile-attr-diff.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("blockinfile", {
      "path" => path, "block" => "beta", "mode" => "0440", "_ansible_diff" => "true",
    })

    entry = result["diff"].as_a[1].as_h
    entry.keys.must_equal(["before", "after", "before_header", "after_header"])
    entry["before"].as_h["mode"].as_s.must_equal("0644")
    entry["after"].as_h["mode"].as_s.must_equal("0440")
    entry["before_header"].as_s.must_equal("#{path} (file attributes)")
    File.info(path).permissions.value.must_equal(0o440)
  end

  it "keeps the file-attributes diff entry header-only when the mode already matches" do
    path = PluginSpecHelper.tmp_path("blockinfile-attr-diff-noop.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("blockinfile", {
      "path" => path, "block" => "beta", "mode" => "0644", "_ansible_diff" => "true",
    })

    entry = result["diff"].as_a[1].as_h
    entry.has_key?("before").must_equal(false)
    entry["before_header"].as_s.must_equal("#{path} (file attributes)")
  end

  it "fails on content its encoding: cannot decode, with CPython's message (2.21)" do
    path = PluginSpecHelper.tmp_path("blockinfile-undecodable.txt")
    File.open(path, "wb") { |file| file.write(Bytes[0x6f, 0x6b, 0x0a, 0xff, 0xfe, 0x0a]) }

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "added"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("'utf-8' codec can't decode byte 0xff in position 3: invalid start byte")
  end

  it "inserts a new block at EOF and is idempotent on rerun" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\nline2\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "hello\nworld"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\nline2\n# BEGIN ANSIBLE MANAGED BLOCK\nhello\nworld\n# END ANSIBLE MANAGED BLOCK\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "hello\nworld"})
    result["changed"].as_bool.must_equal(false)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "updates an existing block's content without moving it" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\n# BEGIN ANSIBLE MANAGED BLOCK\nold\n# END ANSIBLE MANAGED BLOCK\nline2\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "new"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\n# BEGIN ANSIBLE MANAGED BLOCK\nnew\n# END ANSIBLE MANAGED BLOCK\nline2\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "removes an existing block on state: absent" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\n# BEGIN ANSIBLE MANAGED BLOCK\nx\n# END ANSIBLE MANAGED BLOCK\nline2\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "state" => "absent"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\nline2\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "treats an empty block as absent regardless of state" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\n# BEGIN ANSIBLE MANAGED BLOCK\nx\n# END ANSIBLE MANAGED BLOCK\nline2\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => ""})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\nline2\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "supports custom markers" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\n")

    result = PluginSpecHelper.run("blockinfile", {
      "path" => path, "block" => "custom", "marker" => "// {mark} MYBLOCK", "marker_begin" => "START", "marker_end" => "STOP",
    })
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\n// START MYBLOCK\ncustom\n// STOP MYBLOCK\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "inserts before a regexp match via insertbefore" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\nline2\nline3\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "x", "insertbefore" => "^line2"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\n# BEGIN ANSIBLE MANAGED BLOCK\nx\n# END ANSIBLE MANAGED BLOCK\nline2\nline3\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "creates a missing file when create: true, reporting File created" do
    path = File.tempname("blockinfile-spec")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "create" => "true", "block" => "alpha\nbeta"})
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("File created")
    File.read(path).must_equal("# BEGIN ANSIBLE MANAGED BLOCK\nalpha\nbeta\n# END ANSIBLE MANAGED BLOCK\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "fails clearly when the file is missing and create is not given" do
    path = File.tempname("blockinfile-spec")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "x"})
    result["failed"].as_bool.must_equal(true)
  end

  it "reports check mode without writing" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "line1\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "x", "_ansible_check_mode" => "true"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("line1\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # Unlike lineinfile (whose key is `backup`), Ansible's blockinfile
  # exits with `backup_file` (blockinfile.py: exit_json(..., backup_file=...),
  # key omitted entirely when no backup was made). Live-verified against
  # ansible-core 2.19.11 - pinned here so nobody "unifies" the two names.
  it "reports the backup path under the 'backup_file' key with backup: yes" do
    path = File.tempname("blockinfile-spec")
    File.write(path, "old\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "new", "backup" => "yes"})
    backup = result["backup_file"].as_s

    backup.wont_be_empty
    File.exists?(backup).must_equal(true)
    File.read(backup).must_equal("old\n")

    File.delete(path) if File.exists?(path)
    File.delete(backup)
  end

  # An empty block: (Ansible's default) means "remove the block", but the
  # task is still state: present - and real gates prepend_newline /
  # append_newline on that alone, not on there being a block to insert.
  # Folding the two together dropped the blank line they add and
  # reported ok; real adds it and reports changed with "Block removed"
  # (live-verified against ansible-core 2.19.11 with a task carrying
  # only create/marker/prepend_newline/append_newline).
  it "still pads the file with prepend_newline/append_newline when the block is empty" do
    path = PluginSpecHelper.tmp_path("blockinfile-empty-block-padding.txt")
    File.write(path, "key = value\nkpg setting = on\n")

    result = PluginSpecHelper.run("blockinfile", {
      "path"            => path,
      "create"          => "true",
      "marker"          => "# {mark} KPG BLOCK",
      "marker_begin"    => "BEGIN",
      "marker_end"      => "END",
      "prepend_newline" => "true",
      "append_newline"  => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Block removed")
    File.read(path).must_equal("key = value\nkpg setting = on\n\n")
  end

  it "is idempotent on a second run of the empty-block padding case" do
    path = PluginSpecHelper.tmp_path("blockinfile-empty-block-padding-rerun.txt")
    File.write(path, "key = value\n")

    PluginSpecHelper.run("blockinfile", {"path" => path, "prepend_newline" => "true"})
    result = PluginSpecHelper.run("blockinfile", {"path" => path, "prepend_newline" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    File.read(path).must_equal("key = value\n\n")
  end

  it "creates a missing file even with an empty block, reporting File created" do
    dir = PluginSpecHelper.tmp_path("blockinfile-empty-block-create")
    FileUtils.rm_rf(dir)
    path = File.join(dir, "new.txt")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "create" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("File created")
    File.read(path).must_equal("")
  end

  # Issue #1769 (pgkehle.hosts): the role's blockinfile onto /etc/hosts hit
  # the round's bind-mounted dest, whose final rename fails EBUSY. Real
  # crashes the whole MODULE there with "Unable to make ... failed final
  # rename from ..." - krikri's own "Failed to move file to destination"
  # wording diverged from real on exactly that crash. This spec reproduces
  # the same ladder-and-crash shape without root or a bind mount, on the
  # sticky dir's other workaround errno: in a root-owned sticky directory
  # (/tmp) a rename over a dest NEITHER we NOR the directory owns fails
  # EPERM, so the whole ladder runs and its final rename fails the same
  # way. Preparing such a dest needs a foreign uid, which podman's --user
  # mapping provides without root (live-verified side by side with real
  # ansible 2.21.6 on the same dest: byte-identical modulo tmp names).
  it "crashes with real's failed-final-rename wording when the final rename cannot land (sticky-dir EPERM)" do
    skip "root owns every sticky dir, so root never sees this EPERM" if PluginSpecHelper.running_as_root?

    podman = Process.run("podman", ["--version"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "needs podman to prepare a foreign-owned dest in root-owned sticky /tmp" unless podman.success?

    name = "krikri-spec-foreign-#{Process.pid}-#{Random::Secure.hex(4)}"
    dest = File.join("/tmp", name)
    prepared = Process.run("podman",
      ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
       "sh", "-c", "echo stale > /hosttmp/#{name} && chmod 644 /hosttmp/#{name}"],
      output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "podman could not prepare the foreign dest" unless prepared.success? && File.exists?(dest)

    begin
      result = PluginSpecHelper.run("blockinfile", {
        "path"  => dest,
        "block" => "krikri ladder test",
      })

      result["failed"].as_bool.must_equal(true)
      msg = result["msg"].as_s
      # Real's crash chain, ": "-joined by the module crash wrapper: the
      # raise's own text (its trailing period stripped by the join) + the
      # final rename's OSError, whose repr carries both byte paths. The
      # echoed source keeps real's remote-tmp mkstemp shape and the stage
      # its .ansible_tmp + 8-random + basename shape.
      msg.starts_with?("Task failed: Module failed: Unable to make '").must_equal(true)
      msg.includes?("/.ansible/tmp/ansible-tmp-").must_equal(true)
      msg.includes?("into to '#{dest}', failed final rename from '/tmp/.ansible_tmp").must_equal(true)
      msg.includes?("[Errno 1] Operation not permitted: b'").must_equal(true)
      msg.includes?("-> b'#{dest}'").must_equal(true)
      # The failed ladder left dest untouched.
      File.read(dest).must_equal("stale\n")
    ensure
      # Neither we nor /tmp owns the file, so the sticky bit blocks our
      # own unlink - the foreign uid cleans up after itself.
      Process.run("podman",
        ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
         "rm", "-f", "/hosttmp/#{name}"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  # blockinfile runs basic.py's set_fs_attributes_if_different after the
  # write, and every setter there answers with fail_json(path=..., ...) -
  # whose _return_formatted -> add_path_info grafts the path's stat block
  # onto the result. This used to `rescue nil` the chown and report
  # changed, so a play real Ansible stopped ran on here (issue #2546; the
  # same gap lineinfile had in #2652).
  it "fails a refused chown with basic.py's msg, exception and stat block" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    path = PluginSpecHelper.tmp_path("blockinfile-chown-refused.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("blockinfile", {
      "path"  => path,
      "block" => "beta",
      "owner" => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    # fail_json(exception=ex) keeps the OSError in the [ERROR] block only;
    # the registered result carries the controller's placeholder.
    result["exception"].as_s.must_match(/Operation not permitted/)
    result["path"].as_s.must_equal(path)
    info = File.info(path)
    result["uid"].as_i64.must_equal(info.owner_id.to_i64)
    result["gid"].as_i64.must_equal(info.group_id.to_i64)
    result["mode"].as_s.must_equal("0#{info.permissions.value.to_s(8).rjust(3, '0')}")
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal(File.size(path))
  end

  it "fails an unresolvable owner with the path's stat block" do
    path = PluginSpecHelper.tmp_path("blockinfile-owner-lookup.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("blockinfile", {
      "path"  => path,
      "block" => "beta",
      "owner" => "kpg_nosuchuser_2546",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user kpg_nosuchuser_2546")
    result["path"].as_s.must_equal(path)
    result["uid"].as_i64.must_equal(LibC.getuid.to_i64)
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal(File.size(path))
  end

  # basic.py's set_mode_if_different resolves a symbolic mode against the
  # file's CURRENT bits; the octal-only check this replaces dropped it and
  # reported ok with the file untouched (lineinfile's #983 was the same bug).
  it "applies a symbolic mode like chmod(1)" do
    path = PluginSpecHelper.tmp_path("blockinfile-symbolic-mode.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "beta", "mode" => "go-rwx"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
  end

  # basic.py's _symbolic_mode_to_octal rejects a clause its USERS_RE/PERMS_RE
  # do not accept ("u+q" here) with "mode must be in octal or symbolic
  # form"; the symbolic-mode support above must not turn that into a crash
  # or a silent no-op (lineinfile carries the same msg from #983).
  it "fails a symbolic mode its grammar rejects like basic.py's msg" do
    path = PluginSpecHelper.tmp_path("blockinfile-bad-mode.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("blockinfile", {"path" => path, "block" => "beta", "mode" => "u+q"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
  end
end
