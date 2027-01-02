require "../minitest_helper"

# Param-coverage tests for template:'s file-common args (SELinux context
# parts, attributes:/unsafe_writes:, follow:/force:) and template-only
# rendering params (trim_blocks:, lstrip_blocks:, newline_sequence:,
# output_encoding:, delimiter strings), mirroring
# test/integration/file_test.cr's conventions.
#
# Rendering params live in the controller-side action plugin (src/krikri/
# template_action_plugin.cr), so those specs run the compiled binary against
# a real playbook. The file-common args live in plugins/template.cr itself,
# so those use PluginSpecHelper.run like file_test.cr does.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# Each test gets its own temp subtree through PluginSpecHelper.tmp_path.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

private def delete_files(*paths : String?) : Nil
  paths.each { |path| File.delete?(path) if path }
end

# Runs the compiled binary against a real playbook and returns the raw
# output (stdout and stderr, for asserting task failures/message text).
private def run_playbook(playbook : String) : String
  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  output.to_s
end

# A playbook rendering src: to dest: with an optional extra task arg appended.
private def render_playbook(src : String, dest : String, extra_args : String = "") : String
  File.tempname("template-param-spec", ".yml").tap do |playbook|
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      #{extra_args.empty? ? "" : "        " + extra_args}
      YAML
  end
end

# Renders *body* as a `.j2` at *name*, runs it through the compiled
# template path, and returns the rendered file contents. Used by the
# Python-%-formatting specs below.
private def render_pct(name : String, body : String) : String
  src = tmp_path(name + ".j2")
  dest = tmp_path(name + ".out")
  File.write(src, body)
  playbook = render_playbook(src, dest)
  run_playbook(playbook)
  File.read(dest)
ensure
  delete_files(src, dest, playbook)
end

describe "template plugin param coverage" do
  describe "trim_blocks: (default True - Ansible's template module overrides Jinja2's own False)" do
    # Real behavior live-verified against ansible-core 2.19.4: the
    # newline after a block tag is removed by default ("A\n{% if %}\nB"
    # renders "A\nB\nC\n", no blank lines), and trim_blocks=false keeps
    # them ("A\n\nB\n\nC\n").
    it "removes the first newline after a block tag by default" do
      src = tmp_path("trim_default.j2")
      dest = tmp_path("trim_default.out")
      File.write(src, "A\n{% if true %}\nB\n{% endif %}\nC\n")

      playbook = render_playbook(src, dest)
      run_playbook(playbook)

      File.read(dest).must_equal("A\nB\nC\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "keeps the newline after a block tag with trim_blocks: false" do
      src = tmp_path("trim_off.j2")
      dest = tmp_path("trim_off.out")
      File.write(src, "A\n{% if true %}\nB\n{% endif %}\nC\n")

      playbook = render_playbook(src, dest, "trim_blocks: false")

      run_playbook(playbook)

      File.read(dest).must_equal("A\n\nB\n\nC\n")
    ensure
      delete_files(src, dest, playbook)
    end
  end

  describe "lstrip_blocks: (default False)" do
    # Real behavior live-verified against ansible-core 2.19.4:
    # lstrip_blocks=true strips whitespace from the start of the line
    # up to a BLOCK tag ({% %}/{# #} - not {{ }}); the default leaves
    # the indentation in the output.
    it "leaves indentation before block tags in place by default" do
      src = tmp_path("lstrip_off.j2")
      dest = tmp_path("lstrip_off.out")
      File.write(src, "A\n    {% if true %}\nB\n    {% endif %}\nC\n")

      playbook = render_playbook(src, dest)
      run_playbook(playbook)

      File.read(dest).must_equal("A\n    B\n    C\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "strips indentation before block tags with lstrip_blocks: true" do
      src = tmp_path("lstrip_on.j2")
      dest = tmp_path("lstrip_on.out")
      File.write(src, "A\n    {% if true %}\nB\n    {% endif %}\nC\n")

      playbook = render_playbook(src, dest, "lstrip_blocks: true")

      run_playbook(playbook)

      File.read(dest).must_equal("A\nB\nC\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "honors a #jinja2: directive override over the task param" do
      # Ansible's own per-template directive takes precedence over
      # the task args (the action plugin's directive_overrides.fetch) -
      # same precedence trim_blocks: already had.
      src = tmp_path("lstrip_directive.j2")
      dest = tmp_path("lstrip_directive.out")
      File.write(src, "#jinja2: lstrip_blocks: False\nA\n    {% if true %}\nB\n    {% endif %}\nC\n")

      playbook = render_playbook(src, dest, "lstrip_blocks: true")

      run_playbook(playbook)

      File.read(dest).must_equal("A\n    B\n    C\n")
    ensure
      delete_files(src, dest, playbook)
    end
  end

  # Minitest interpolates describe names into generated code, so name LF
  # as text rather than embedding a backslash escape.
  describe "newline_sequence: (default LF)" do
    # Real behavior live-verified against ansible-core 2.19.4 (byte
    # level): newline_sequence="\r\n" turns the ENTIRE rendered output
    # into CRLF (every newline, not just Jinja-emitted ones), and an
    # invalid value fails the task with "newline_sequence needs to be
    # one of: \n, \r or \r\n" before any template is touched.
    it "writes \\n line endings by default" do
      src = tmp_path("nl_default.j2")
      dest = tmp_path("nl_default.out")
      File.write(src, "A\nB\n")

      playbook = render_playbook(src, dest)
      run_playbook(playbook)

      File.read(dest).must_equal("A\nB\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "converts the whole rendered output to CRLF with newline_sequence: \"\\r\\n\"" do
      src = tmp_path("nl_crlf.j2")
      dest = tmp_path("nl_crlf.out")
      File.write(src, "A\n{% if true %}\nB\n{% endif %}\nC\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\\n\"")

      run_playbook(playbook)

      File.read(dest).must_equal("A\r\nB\r\nC\r\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "converts the whole rendered output to CR with newline_sequence: \"\\r\"" do
      src = tmp_path("nl_cr.j2")
      dest = tmp_path("nl_cr.out")
      # The body has to hold template syntax: Ansible hands a source with
      # none back untouched (no Jinja compile, so no newline
      # normalization) - see the marker-free spec below.
      File.write(src, "A\nB {{ 1 }}\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\"")

      run_playbook(playbook)

      File.read(dest).must_equal("A\rB 1\r")
    ensure
      delete_files(src, dest, playbook)
    end

    it "keeps variable-value newlines while converting template-source newlines (issue #3738)" do
      src = tmp_path("nl_var.j2")
      dest = tmp_path("nl_var.out")
      File.write(src, "{{ v }}\n")
      playbook = File.tempname("template-newline-var-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          vars:
            v: "a\\nb"
          tasks:
            - name: render
              ansible.builtin.template:
                src: #{src}
                dest: #{dest}
                newline_sequence: "\\r\\n"
        YAML

      run_playbook(playbook)

      File.read(dest).must_equal("a\nb\r\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "normalizes literal newlines past a balanced nested dict tag (issue #3988)" do
      src = tmp_path("nl_nested_dict.j2")
      dest = tmp_path("nl_nested_dict.out")
      File.write(src, "{{ {'a': {'b': 1}} ~ \"x\ny\" }}\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\\n\"")
      run_playbook(playbook)

      File.read(dest).must_equal("{'a': {'b': 1}}x\r\ny\r\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "normalizes raw newlines inside string literals but keeps escaped ones (issue #3914)" do
      raw_src = tmp_path("nl_raw_lit.j2")
      raw_dest = tmp_path("nl_raw_lit.out")
      esc_src = tmp_path("nl_esc_lit.j2")
      esc_dest = tmp_path("nl_esc_lit.out")
      bs_src = tmp_path("nl_bs_lit.j2")
      bs_dest = tmp_path("nl_bs_lit.out")
      File.write(raw_src, "{{ \"a\nb\" }}\n")
      File.write(esc_src, "{{ \"a\\nb\" }}\n")
      File.write(bs_src, "{{ \"a\\\nb\" }}\n")
      playbook = File.tempname("template-literal-newline-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: raw
              ansible.builtin.template:
                src: #{raw_src}
                dest: #{raw_dest}
                newline_sequence: "\\r\\n"
            - name: escaped
              ansible.builtin.template:
                src: #{esc_src}
                dest: #{esc_dest}
                newline_sequence: "\\r\\n"
            - name: backslash newline
              ansible.builtin.template:
                src: #{bs_src}
                dest: #{bs_dest}
                newline_sequence: "\\r\\n"
        YAML

      run_playbook(playbook)

      File.read(raw_dest).must_equal("a\r\nb\r\n")
      File.read(esc_dest).must_equal("a\nb\r\n")
      File.read(bs_dest).must_equal("a\\\r\nb\r\n")
    ensure
      delete_files(raw_src, raw_dest, esc_src, esc_dest, bs_src, bs_dest, playbook)
    end

    it "keeps a literal marker in a string literal verbatim (issue #3913)" do
      src = tmp_path("nl_expr_mark.j2")
      dest = tmp_path("nl_expr_mark.out")
      File.write(src, "{{ \"\u{F8FF}N\" }}\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\\n\"")
      run_playbook(playbook)

      File.read(dest).must_equal("\u{F8FF}N\r\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "keeps a literal marker in an included template verbatim (issue #3913)" do
      inc = tmp_path("nl_mark_inc.j2")
      src = tmp_path("nl_include_mark.j2")
      dest = tmp_path("nl_include_mark.out")
      File.write(inc, "\u{F8FF}N\n")
      File.write(src, "{% include 'nl_mark_inc.j2' %}\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\\n\"")
      run_playbook(playbook)

      File.read(dest).must_equal("\u{F8FF}N\r\n")
    ensure
      delete_files(inc, src, dest, playbook)
    end

    it "keeps a literal marker in template text verbatim (issue #3913)" do
      src = tmp_path("nl_text_mark.j2")
      dest = tmp_path("nl_text_mark.out")
      File.write(src, "\u{F8FF}N {{ 1 }}\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\\n\"")
      run_playbook(playbook)

      File.read(dest).must_equal("\u{F8FF}N 1\r\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "leaves a source with no template syntax untouched (issue #1072)" do
      # Verified against ansible-core 2.21.6 (issue #1072): a source with
      # neither a `#jinja2:` header nor a variable/block/comment marker is
      # copied verbatim, so newline_sequence does not apply and the result
      # reports the source's own checksum.
      src = tmp_path("nl_plain.j2")
      dest = tmp_path("nl_plain.out")
      File.write(src, "A\nB\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\\r\"")

      run_playbook(playbook)

      File.read(dest).must_equal("A\nB\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "accepts the YAML-escaped literal \"\\n\" form" do
      # Ansible's own wrong_sequences normalization: a literal
      # backslash-n (what CLI -e style passing or sloppy quoting often
      # hands over) means the same as a real newline.
      src = tmp_path("nl_escaped.j2")
      dest = tmp_path("nl_escaped.out")
      File.write(src, "A\nB\n")

      # Single-quoted so YAML keeps the literal two-character backslash-n
      # instead of turning it into a literal newline.
      playbook = render_playbook(src, dest, "newline_sequence: '\\n'")
      run_playbook(playbook)

      File.read(dest).must_equal("A\nB\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "fails the task with Ansible's message on an invalid value" do
      src = tmp_path("nl_bad.j2")
      dest = tmp_path("nl_bad.out")
      File.write(src, "A\nB\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"bogus\"")

      output = run_playbook(playbook)

      output.must_include("newline_sequence needs to be one of")
      File.exists?(dest).must_equal(false)
    ensure
      delete_files(src, dest, playbook)
    end

    it "fails the task on an explicitly empty newline_sequence" do
      # Verified against ansible-core 2.21.6 (issue #3739): only a MISSING
      # key defaults to "\n"; an explicit "" fails the allowed-value check.
      src = tmp_path("nl_empty.j2")
      dest = tmp_path("nl_empty.out")
      File.write(src, "A\nB\n")

      playbook = render_playbook(src, dest, "newline_sequence: \"\"")

      output = run_playbook(playbook)

      output.must_include("newline_sequence needs to be one of")
      File.exists?(dest).must_equal(false)
    ensure
      delete_files(src, dest, playbook)
    end
  end

  describe "output_encoding: (default utf-8)" do
    # Real behavior live-verified against ansible-core 2.19.4 (byte
    # level): output_encoding=latin-1 with a template containing "é"
    # writes the single byte 0xe9 (not UTF-8's 0xc3 0xa9), the default
    # writes UTF-8, and an unknown codec name fails the task with
    # "unknown encoding: ...". The source template is always READ as
    # utf-8; this only shapes the write.
    it "writes UTF-8 by default" do
      result = PluginSpecHelper.run("template", {
        "content" => "Héllo\n",
        "dest"    => tmp_path("enc_default.txt"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.open(tmp_path("enc_default.txt"), "rb", &.getb_to_end).must_equal("Héllo\n".encode("UTF-8"))
    end

    it "transcodes the written bytes with output_encoding: latin-1" do
      result = PluginSpecHelper.run("template", {
        "content"         => "Héllo\n",
        "dest"            => tmp_path("enc_latin.txt"),
        "output_encoding" => "latin-1",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.open(tmp_path("enc_latin.txt"), "rb", &.getb_to_end).must_equal("Héllo\n".encode("ISO-8859-1"))
    end

    it "re-runs as ok/changed: false against a non-UTF-8-written file (byte-level idempotency)" do
      PluginSpecHelper.run("template", {
        "content"         => "Héllo\n",
        "dest"            => tmp_path("enc_idem.txt"),
        "output_encoding" => "latin-1",
      })
      result = PluginSpecHelper.run("template", {
        "content"         => "Héllo\n",
        "dest"            => tmp_path("enc_idem.txt"),
        "output_encoding" => "latin-1",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end

    it "fails the task on an unknown codec name" do
      result = PluginSpecHelper.run("template", {
        "content"         => "x\n",
        "dest"            => tmp_path("enc_bad.txt"),
        "output_encoding" => "not-a-codec",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("unknown encoding: not-a-codec")
      File.exists?(tmp_path("enc_bad.txt")).must_equal(false)
    end

    it "fails the task when a character is unencodable in the target encoding" do
      # Ansible writes with errors='surrogate_or_strict' - "é"
      # under the ascii codec raises and fails the task (the message
      # text differs between Python's UnicodeEncodeError and iconv's,
      # so only the failure itself is pinned).
      result = PluginSpecHelper.run("template", {
        "content"         => "Héllo\n",
        "dest"            => tmp_path("enc_unencodable.txt"),
        "output_encoding" => "ascii",
      })

      result["failed"].as_bool.must_equal(true)
      File.exists?(tmp_path("enc_unencodable.txt")).must_equal(false)
    end
  end

  describe "follow: (default False)" do
    # Real behavior live-verified against ansible-core 2.19.4:
    # follow=true writes THROUGH a symlink at dest (target gets the
    # content, the link stays a link); the default replaces the symlink
    # with a regular file - even when the target already has identical
    # content (copy.py's `checksum != checksum_dest or os.path.islink`
    # write condition forces the write branch for any symlink).
    it "writes through a symlink at dest with follow: true" do
      target = tmp_path("follow_target.txt")
      link = tmp_path("follow_link.txt")
      File.write(target, "OLD\n")
      File.symlink(target, link)

      result = PluginSpecHelper.run("template", {
        "content" => "NEW\n",
        "dest"    => link,
        "follow"  => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(true)
      File.read(target).must_equal("NEW\n")
    end

    it "reports ok without touching anything on a rerun with follow: true" do
      target = tmp_path("follow_idem_target.txt")
      link = tmp_path("follow_idem_link.txt")
      File.write(target, "SAME\n")
      File.symlink(target, link)

      result = PluginSpecHelper.run("template", {
        "content" => "SAME\n",
        "dest"    => link,
        "follow"  => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      File.symlink?(link).must_equal(true)
    end

    it "replaces a symlink at dest with a regular file by default (even with identical content)" do
      target = tmp_path("replace_target.txt")
      link = tmp_path("replace_link.txt")
      File.write(target, "SAME\n")
      File.symlink(target, link)

      result = PluginSpecHelper.run("template", {
        "content" => "SAME\n",
        "dest"    => link,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(false)
      File.read(link).must_equal("SAME\n")
    end
  end

  describe "force: (default True)" do
    # Real behavior live-verified against ansible-core 2.19.4:
    # force=false with dest existing under different content leaves the
    # file untouched and reports plain ok/changed: false - NOT a
    # failure.
    it "overwrites an existing differing dest by default" do
      dest = tmp_path("force_default.txt")
      File.write(dest, "OLD\n")

      result = PluginSpecHelper.run("template", {
        "content" => "NEW\n",
        "dest"    => dest,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("NEW\n")
    end

    it "leaves an existing differing dest untouched with force: false" do
      dest = tmp_path("force_off.txt")
      File.write(dest, "OLD\n")

      result = PluginSpecHelper.run("template", {
        "content" => "NEW\n",
        "dest"    => dest,
        "force"   => "false",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      File.read(dest).must_equal("OLD\n")
    end

    it "still creates a brand-new dest with force: false" do
      # force: false only guards overwriting an existing file -
      # Ansible's copy.py takes its force-skip branch only inside an
      # `os.path.exists(dest)` check, so a missing dest is still created.
      dest = tmp_path("force_off_new_file.txt")

      result = PluginSpecHelper.run("template", {
        "content" => "NEW\n",
        "dest"    => dest,
        "force"   => "false",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("NEW\n")
    end
  end

  describe "unsafe_writes:" do
    # Real behavior live-verified against ansible-core 2.19.4: the copy
    # module (template: shares it) pre-checks the DESTINATION
    # DIRECTORY's writability and fails with "Destination <dir> not
    # writable"; unsafe_writes=true bypasses the check and falls back
    # to a direct, non-atomic in-place write (atomic_move's
    # _unsafe_writes), which preserves dest's inode - a hardlink to it
    # sees the new content. A read-only directory is the one case where
    # the atomic temp-file+rename genuinely cannot work (rename needs
    # directory write permission; writing the file itself doesn't).
    # These specs are meaningless under root (a root process ignores
    # the 0555 directory mode entirely), so they pass through silently
    # there.
    it "fails with Ansible's message when the dest directory is not writable" do
      skip "needs a non-root environment" if `id -u`.strip == "0"

      dir = tmp_path("unsafe_ro_dir")
      Dir.mkdir_p(dir)
      dest = File.join(dir, "f.txt")
      File.write(dest, "BEFORE\n")
      File.chmod(dir, 0o555)

      result = PluginSpecHelper.run("template", {
        "content" => "A\nB\nC\n",
        "dest"    => dest,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination #{dir} not writable")
      File.read(dest).must_equal("BEFORE\n")
    ensure
      File.chmod(dir, 0o755) if dir && Dir.exists?(dir)
    end

    it "succeeds via a non-atomic in-place write when the dest directory is not writable" do
      skip "needs a non-root environment" if `id -u`.strip == "0"

      dir = tmp_path("unsafe_go_dir")
      Dir.mkdir_p(dir)
      dest = File.join(dir, "f.txt")
      File.write(dest, "BEFORE\n")
      hardlink = tmp_path("unsafe_hardlink.txt")
      File.link(dest, hardlink)
      File.chmod(dir, 0o555)

      result = PluginSpecHelper.run("template", {
        "content"       => "A\nB\nC\n",
        "dest"          => dest,
        "unsafe_writes" => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("A\nB\nC\n")
      # The in-place write preserves dest's inode - the hardlink sees
      # the new content (the atomic default path would replace the
      # inode and leave the hardlink showing the old content).
      File.read(hardlink).must_equal("A\nB\nC\n")
    ensure
      File.chmod(dir, 0o755) if dir && Dir.exists?(dir)
    end
  end

  describe "seuser:/serole:/setype:/selevel: (SELinux context params)" do
    # Same semantics as file_test.cr's matching section (see plugins/file.cr
    # for the Ansible module grounding): Ansible accepts these params on
    # every host but only acts when SELinux is enabled, so a non-SELinux
    # host is a graceful no-op.
    it "accepts all four params as a graceful no-op on a non-SELinux host" do
      dest = tmp_path("se_nop.txt")

      result = PluginSpecHelper.run("template", {
        "content" => "x\n",
        "dest"    => dest,
        "seuser"  => "unconfined_u",
        "serole"  => "object_r",
        "setype"  => "httpd_sys_content_t",
        "selevel" => "s0",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("secontext").must_equal(false)
      File.exists?(dest).must_equal(true)
    end

    it "accepts the params on the identical-content rerun path too" do
      dest = tmp_path("se_rerun.txt")
      PluginSpecHelper.run("template", {"content" => "x\n", "dest" => dest})
      result = PluginSpecHelper.run("template", {
        "content" => "x\n",
        "dest"    => dest,
        "setype"  => "httpd_sys_content_t",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      File.read(dest).must_equal("x\n")
    end
  end

  describe "attributes: (chattr flags)" do
    # Mirrors file_test.cr's chattr coverage (Ansible's
    # set_attributes_if_different, applied via the real chattr binary and
    # failing the task when chattr does). Flags like +i need
    # CAP_LINUX_IMMUTABLE (root), so non-root hosts pin failure
    # propagation; root environments skip.
    it "fails the task when chattr cannot apply the requested flags (non-root)" do
      skip "needs a non-root environment" if `id -u`.strip == "0"
      chattr_path = `/bin/sh -c 'command -v chattr'`.strip
      skip "no chattr binary on this host" if chattr_path.empty?

      dest = tmp_path("attr_immutable.txt")

      result = PluginSpecHelper.run("template", {
        "content"    => "x\n",
        "dest"       => dest,
        "attributes" => "+i",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("chattr failed")
    end

    it "fails the task without reporting changed when chattr rejects the flags" do
      skip "needs a non-root environment" if `id -u`.strip == "0"
      chattr_path = `/bin/sh -c 'command -v chattr'`.strip
      skip "no chattr binary on this host" if chattr_path.empty?

      dest = tmp_path("attr_untouched.txt")

      result = PluginSpecHelper.run("template", {
        "content"    => "PAYLOAD\n",
        "dest"       => dest,
        "attributes" => "+i",
      })

      result["failed"].as_bool.must_equal(true)
      # Content may or may not have landed before the attribute step
      # (Ansible writes first, applies attrs after) - but the task
      # must fail and never report success with unapplied flags.
      result["changed"].as_bool.must_equal(false)
    end
  end

  describe "delimiter-string params (block/variable/comment start+end strings)" do
    # krikri-jinja matches the six configured delimiter strings instead of
    # hard-coded `{%`/`%}`/`{{`/`}}`/`{#`/`#}` tokens, and the action plugin
    # reads the six task params into the render environment.
    #
    # Verified against ansible-core 2.19.4: customized `<%`/`%>` blocks,
    # `<<`/`>>` variables and `<#`/`#>` comments render while classic
    # `{{ }}`/`{% %}` shapes stay literal, and the delimiter pairs are
    # independent.
    it "renders a template end-to-end with all six delimiters customized" do
      src = tmp_path("delimiters_all.j2")
      dest = tmp_path("delimiters_all.out")
      File.write(src, <<-'TEMPLATE')
        <% for item in items %>
        << item >> {{ also_literal }} {% if also_literal %}X{% endif %}
        <% endfor %>
        <# a comment #>
        TEMPLATE

      playbook = File.tempname("template-param-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: render
              ansible.builtin.template:
                src: #{src}
                dest: #{dest}
                block_start_string: '<%'
                block_end_string: '%>'
                variable_start_string: '<<'
                variable_end_string: '>>'
                comment_start_string: '<#'
                comment_end_string: '#>'
          vars:
            items: [a, b]
        YAML

      run_playbook(playbook)

      File.read(dest).must_equal(
        "a {{ also_literal }} {% if also_literal %}X{% endif %}\n" +
        "b {{ also_literal }} {% if also_literal %}X{% endif %}\n"
      )
    ensure
      delete_files(src, dest, playbook)
    end

    it "honors a partial override (only the variable delimiter pair) independently" do
      src = tmp_path("delimiters_var_only.j2")
      dest = tmp_path("delimiters_var_only.out")
      File.write(src, "GREETING = << greeting }}\nserver {{ also_literal }}\n")

      playbook = File.tempname("template-param-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: render
              ansible.builtin.template:
                src: #{src}
                dest: #{dest}
                variable_start_string: '<<'
                variable_end_string: '}}'
          vars:
            greeting: hello
        YAML

      run_playbook(playbook)

      File.read(dest).must_equal("GREETING = hello\nserver {{ also_literal }}\n")
    ensure
      delete_files(src, dest, playbook)
    end

    it "fails with the bare equal-start-strings error for plain content" do
      src = tmp_path("delimiters_equal_plain.txt")
      dest = tmp_path("delimiters_equal_plain.out")
      File.write(src, "plain text\n")

      playbook = File.tempname("template-param-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: render
              ansible.builtin.template:
                src: #{src}
                dest: #{dest}
                block_start_string: '<%'
                variable_start_string: '<%'
        YAML

      output = run_playbook(playbook)

      output.must_include("[ERROR]: Task failed: Block, variable and comment start strings must be different.")
      output.must_include(%("msg": "Task failed: Block, variable and comment start strings must be different."))
      output.wont_include("Syntax error in template")
      File.exists?(dest).must_equal(false)
    ensure
      delete_files(src, dest, playbook)
    end

    it "keeps the task-param equal-start-strings error unwrapped for rendered content" do
      src = tmp_path("delimiters_equal_rendered.j2")
      dest = tmp_path("delimiters_equal_rendered.out")
      File.write(src, "<% if true %>body<% endif %>\n")

      playbook = File.tempname("template-param-spec", ".yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: render
              ansible.builtin.template:
                src: #{src}
                dest: #{dest}
                block_start_string: '<%'
                variable_start_string: '<%'
        YAML

      output = run_playbook(playbook)

      output.must_include("[ERROR]: Task failed: Block, variable and comment start strings must be different.")
      output.wont_include("Syntax error in template")
    ensure
      delete_files(src, dest, playbook)
    end
  end

  describe "mode: (read-only, as the non-root run user)" do
    # Ansible writes the staged bytes first and only then applies mode:
    # (atomic_move), so a 0440 template is createable by a non-root user
    # without leaving a read-only temp file behind (issue #1385).
    it "renders a 0440 dest and leaves no temp file behind" do
      dest = tmp_path("readonly.conf")
      result = PluginSpecHelper.run("template", {
        "content" => "read only\n",
        "dest"    => dest,
        "mode"    => "0440",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.info(dest).permissions.value.must_equal(0o440)
      File.read(dest).must_equal("read only\n")
      Dir.children(File.dirname(dest)).count { |name| name.includes?(".krikri-playbook-") }.must_equal(0)
    end
  end
end

describe "Python %-formatting in krikri-jinja (the `str % args` operator)" do
  # Jinja2 overloads `%` by left-operand type: a string is printf-style
  # formatting and a number is modulo. Expected values below were verified
  # against ansible-core 2.19.4 on the same templates.
  it "renders the coredns service.j2 idiom (' -dns.port=%d' % port)" do
    render_pct("pct_dnsport", %({{ " -dns.port=%d" % (53) }}\n)).must_equal(" -dns.port=53\n")
  end

  it "renders the common conversions with the same output as Jinja2" do
    tpl = <<-TPL
      %s: {{ "%s" % "hello" }}
      %d: {{ "%d" % 42 }}
      %x: {{ "%x" % 255 }}
      %.2f: {{ "%.2f" % 3.14159 }}
      %05d: {{ "%05d" % 42 }}
      ljust: {{ "[%-10s]" % "ab" }}
      combo: {{ "%8.3f" % 3.14159 }}
      tuple: {{ "%s-%s" % ("a", "b") }}
      plus: {{ "%+d" % 7 }}
      modulo: {{ 17 % 5 }}
      TPL
    expected = <<-EXP
      %s: hello
      %d: 42
      %x: ff
      %.2f: 3.14
      %05d: 00042
      ljust: [ab        ]
      combo:    3.142
      tuple: a-b
      plus: +7
      modulo: 2
      EXP
    render_pct("pct_battery", tpl).rstrip.must_equal(expected.rstrip)
  end

  it "collapses %% in %-formatting and leaves numeric modulo unchanged" do
    render_pct("pct_lit", %(percent: {{ "100%% done" % () }}\nmod: {{ 10 % 3 }}\n))
      .must_equal("percent: 100% done\nmod: 1\n")
  end
end

describe "template plugin final rename failure" do
  it "crashes like atomic_move when the final rename onto dest fails" do
    dest = tmp_path("rename_busy_dir")
    Dir.mkdir_p(File.join(dest, "child"))
    result = PluginSpecHelper.run("template", {"content" => "x\n", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\ATask failed: Module failed: Unable to make b'[^']*\/source' into to '#{Regex.escape(dest)}', failed final rename from '.*\/\.ansible_tmp\w{8}rename_busy_dir': \[Errno 21\] Is a directory: /)
    result["checksum"]?.wont_be_nil
  end
end

describe "template source that is not valid UTF-8" do
  # Verified against ansible-core 2.21.6 (issue #1531): the template action's
  # DataLoader read decodes strictly, falls back to surrogateescape with a
  # deprecation, and the result is written with surrogateescape, so the
  # undecodable bytes reach dest unchanged and the task reports changed.
  it "renders the file and writes the undecodable bytes back verbatim" do
    src = tmp_path("binary_src.j2")
    dest = tmp_path("binary_dest.out")
    source = IO::Memory.new
    source.write(Bytes[0x41_u8, 0xfe_u8])
    source << "{{ 'X' }}"
    source.write(Bytes[0xff_u8, 0x42_u8, 0x0a_u8])
    File.write(src, source.to_slice)

    playbook = render_playbook(src, dest)
    output = run_playbook(playbook)

    File.open(dest, "rb", &.getb_to_end).must_equal(Bytes[0x41_u8, 0xfe_u8, 0x58_u8, 0xff_u8, 0x42_u8, 0x0a_u8])
    output.must_include("changed: [localhost]")
    output.must_include(
      "[DEPRECATION WARNING]: File '#{src}' could not be decoded as 'utf-8'. Invalid content has been escaped. " \
      "This feature will be removed from ansible-core version 2.23. This file must be UTF-8 encoded."
    )
  ensure
    delete_files(src, dest, playbook)
  end
end

describe "template vars with an unresolvable lookup" do
  # Verified against ansible-core 2.21.6 (issue #1531): variables are
  # templated only at use, so a play-level var naming a lookup this host
  # cannot find must not fail a render that never reads it.
  it "ignores the lookup in a variable the template never reads" do
    src = tmp_path("lazy_unused.j2")
    dest = tmp_path("lazy_unused.out")
    File.write(src, "plain\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          kpg_lookup_value: "{{ query('kpg_list') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    output = run_playbook(playbook)

    File.read(dest).must_equal("plain\n")
    output.must_include("changed: [localhost]")
    output.wont_include("kpg_list")
  ensure
    delete_files(src, dest, playbook)
  end

  it "fails with real's crash shape when the template does read the variable" do
    src = tmp_path("lazy_used.j2")
    dest = tmp_path("lazy_used.out")
    File.write(src, "value={{ kpg_lookup_value }}\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          kpg_lookup_value: "{{ query('kpg_list') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    output = run_playbook(playbook)

    File.exists?(dest).must_equal(false)
    output.must_include("Task failed: The lookup plugin 'kpg_list' was not found.")
    output.must_include("Origin: #{src}")
    output.wont_include("Failed to render template")
  ensure
    delete_files(src, dest, playbook)
  end
end

describe "template vars holding a side-effecting lookup" do
  # Verified against ansible-core 2.21.6 (issue #2049): a lookup runs where
  # the template reads its variable, so a play var this render never reads
  # must not run it either.
  it "does not run a lookup held by a variable the template never reads" do
    src = tmp_path("side_effect_unread.j2")
    dest = tmp_path("side_effect_unread.out")
    marker = tmp_path("side_effect_unread.marker")
    File.write(src, "plain\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          unread_lookup: "{{ lookup('pipe', 'printf ran > #{marker}') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    output = run_playbook(playbook)

    File.read(dest).must_equal("plain\n")
    output.must_include("changed: [localhost]")
    File.exists?(marker).must_equal(false)
  ensure
    delete_files(src, dest, marker, playbook)
  end

  it "runs the lookup of a variable the template reads" do
    src = tmp_path("side_effect_read.j2")
    dest = tmp_path("side_effect_read.out")
    File.write(src, "value={{ read_lookup }}\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          read_lookup: "{{ lookup('pipe', 'printf read') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    run_playbook(playbook)

    File.read(dest).must_equal("value=read\n")
  ensure
    delete_files(src, dest, playbook)
  end
end

describe "template vars a lookup reads by name" do
  # Verified against ansible-core 2.21.6 (issue #2945): a lookup in the
  # template makes the render reach stored names by STRING, but real still
  # templates only the name that lookup actually reads - every other variable
  # stays lazy, so a lookup held by one of them never runs.
  it "does not run a lookup held by a variable only lookup('vars') could reach" do
    src = tmp_path("vars_lookup_unread.j2")
    dest = tmp_path("vars_lookup_unread.out")
    marker = tmp_path("vars_lookup_unread.marker")
    File.write(src, "{{ lookup('ansible.builtin.vars', 'b_value', default=false) }}\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          a_unused: "{{ lookup('pipe', 'printf ran > #{marker}') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    output = run_playbook(playbook)

    File.read(dest).must_equal("False")
    output.must_include("changed: [localhost]")
    File.exists?(marker).must_equal(false)
  ensure
    delete_files(src, dest, marker, playbook)
  end

  it "renders the stored value the lookup reads by name" do
    src = tmp_path("vars_lookup_named.j2")
    dest = tmp_path("vars_lookup_named.out")
    File.write(src, "{{ lookup('ansible.builtin.vars', 'named_tmpl') }}\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          named_tmpl: "{{ 'a' ~ 'b' }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    run_playbook(playbook)

    File.read(dest).must_equal("ab\n")
  ensure
    delete_files(src, dest, playbook)
  end

  it "templates the value again on a second read, like real" do
    src = tmp_path("vars_lookup_twice.j2")
    dest = tmp_path("vars_lookup_twice.out")
    marker = tmp_path("vars_lookup_twice.marker")
    File.write(src, "{{ lookup('ansible.builtin.vars', 'named_pipe') }}-" \
                    "{{ lookup('ansible.builtin.vars', 'named_pipe') }}\n")

    playbook = File.tempname("template-param-spec", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          named_pipe: "{{ lookup('pipe', 'printf x >> #{marker}; printf val') }}"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML
    run_playbook(playbook)

    File.read(dest).must_equal("val-val\n")
    File.read(marker).must_equal("xx")
  ensure
    delete_files(src, dest, marker, playbook)
  end
end

describe "template file that does not compile" do
  # Real hands the source to its Jinja environment before any of it runs, so
  # a syntax error is an uncaught TemplateSyntaxError - Jinja2's own wording
  # - and the [ERROR] block's cause is tagged with the template file at the
  # parser's line, excerpt and full-line caret run included. Verified against
  # ansible-core 2.21.6 on buluma.common's `hosts.j2` shape (issue #2109).
  it "fails with real's template-syntax crash shape and inner Origin" do
    src = tmp_path("uncompilable.j2")
    dest = tmp_path("uncompilable.out")
    bad_line = "{% if hostvars[host]['ansible_facts['default_ipv4']'] is defined %}"
    File.write(src, "{% for host in common_hosts | sort %}\n" \
                    "{% if host != \"localhost\" %}\n" \
                    "#{bad_line}\n" \
                    "{% endif %}\n{% endif %}\n{% endfor %}\n")

    playbook = render_playbook(src, dest)
    output = run_playbook(playbook)

    output.must_include("[ERROR]: Task failed: Syntax error in template: expected token ',', got 'default_ipv4'")
    output.must_include("<<< caused by >>>\n\n" \
                        "Syntax error in template: expected token ',', got 'default_ipv4'\n" \
                        "Origin: #{src}:3")
    output.must_include("3 #{bad_line}\n  #{"^" * bad_line.size}")
    output.must_include(%("msg": "Task failed: Syntax error in template: expected token ',', got 'default_ipv4'"))
    output.wont_include("Failed to render template")
  ensure
    delete_files(src, dest, playbook)
  end
end
