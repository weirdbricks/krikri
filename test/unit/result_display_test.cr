require "../minitest_helper"
require "../../src/krikri/task_executor/result_display"
require "../../src/krikri/task_executor/output_routing"

private def fresh_stats : Hash(String, Int32)
  {"ok" => 0, "changed" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0, "ignored" => 0}
end

private def capture_output(&)
  io = IO::Memory.new
  Krikri::OutputRouting.redirect_current_fiber_to(io)
  begin
    yield
  ensure
    Krikri::OutputRouting.clear_current_fiber_redirect
  end
  io.to_s
end

private def write_conditional_origin_file(name : String, lines : Array(String)) : String
  dir = PluginSpecHelper.tmp_path(name)
  FileUtils.mkdir_p(dir)
  path = File.join(dir, "main.yml")
  File.write(path, lines.join('\n'))
  path
end

describe Krikri::ResultDisplay do
  describe ".update_stats" do
    # Ansible's own PLAY RECAP counters overlap rather than being
    # mutually exclusive: "ok" counts every successful task (changed or
    # not), and "changed" is a separate tally on top of that - verified
    # against a ansible-playbook run (2 changed + 1 unchanged
    # successful task produced ok=3 changed=2, not ok=1 changed=2).
    it "counts a changed task toward both ok and changed" do
      stats = fresh_stats
      result = JSON.parse(%({"changed": true, "failed": false}))
      Krikri::ResultDisplay.update_stats(stats, result)
      stats["ok"].must_equal(1)
      stats["changed"].must_equal(1)
    end

    it "counts an unchanged successful task toward ok only" do
      stats = fresh_stats
      result = JSON.parse(%({"changed": false, "failed": false}))
      Krikri::ResultDisplay.update_stats(stats, result)
      stats["ok"].must_equal(1)
      stats["changed"].must_equal(0)
    end

    it "counts a failed task toward failed only, not ok or changed" do
      stats = fresh_stats
      result = JSON.parse(%({"changed": true, "failed": true}))
      Krikri::ResultDisplay.update_stats(stats, result)
      stats["failed"].must_equal(1)
      stats["ok"].must_equal(0)
      stats["changed"].must_equal(0)
    end

    it "counts an ignored failure toward ok (and changed if set), not failed" do
      stats = fresh_stats
      result = JSON.parse(%({"changed": true, "failed": true}))
      Krikri::ResultDisplay.update_stats(stats, result, ignore_errors: true)
      stats["failed"].must_equal(0)
      stats["ok"].must_equal(1)
      stats["changed"].must_equal(1)
      stats["ignored"].must_equal(1)
    end

    it "accumulates ok and changed independently across several tasks" do
      stats = fresh_stats
      Krikri::ResultDisplay.update_stats(stats, JSON.parse(%({"changed": true, "failed": false})))
      Krikri::ResultDisplay.update_stats(stats, JSON.parse(%({"changed": false, "failed": false})))
      Krikri::ResultDisplay.update_stats(stats, JSON.parse(%({"changed": true, "failed": false})))
      stats["ok"].must_equal(3)
      stats["changed"].must_equal(2)
    end
  end

  describe ".shorten_event_source" do
    # ansible-core renders an Origin-less segment body with
    # textwrap.shorten(str(value), width=120): whitespace collapsed, then
    # whole words kept only while the joined text plus the ' [...]'
    # placeholder still fits 120 columns (live-captured from 2.21.6 on
    # issue #2452's environment: value, which is the long dict below).
    it "truncates a value to whole words that leave room for the placeholder" do
      value = "[{'CONFIGURE_OPTS': '--disable-install-doc', 'RBENV_ROOT': '{{ rbenv_root }}', " \
              "'PATH': '{{ rbenv_root }}/bin:{{ rbenv_root }}/shims:{{ rbenv_plugins }}/ruby-build/bin:" \
              "{{ ansible_env.PATH }}'}]"
      Krikri::ResultDisplay.shorten_event_source(value).must_equal(
        "[{'CONFIGURE_OPTS': '--disable-install-doc', 'RBENV_ROOT': '{{ rbenv_root }}', 'PATH': " \
        "'{{ rbenv_root }}/bin:{{ [...]")
    end

    it "collapses whitespace and keeps a value that already fits" do
      Krikri::ResultDisplay.shorten_event_source("  a   b \n c  ").must_equal("a b c")
      Krikri::ResultDisplay.shorten_event_source("x" * 120).must_equal("x" * 120)
    end

    it "prints only the placeholder for a value whose first word overflows" do
      Krikri::ResultDisplay.shorten_event_source("x" * 121).must_equal("[...]")
    end

    it "renders an empty value as empty" do
      Krikri::ResultDisplay.shorten_event_source("   ").must_equal("")
    end

    # The Origin-less segments whose body is a value DUMP (a failed task's
    # args, an environment: keyword's value, from_yaml's non-string input)
    # shorten the python repr, not the raw text - a one-word repr cut back
    # to nothing but its first token plus the placeholder.
    it "shortens a container's python repr as one value" do
      value = JSON.parse(%([{"PATH": "#{"x" * 200}"}]))
      Krikri::ResultDisplay.shorten_event_repr(value).must_equal("[{'PATH': [...]")
    end
  end

  describe ".adhoc_state_and_color" do
    # Codes must match ansible.constants' COLOR_CODES byte-for-byte
    # (verified against ansible-core 2.19.4): yellow=0;33, green=0;32,
    # red=0;31, and bright red=1;31 for unreachable - a distinct bold
    # variant, NOT plain red.
    it "maps unreachable to bright red 1;31, not plain red" do
      Krikri::ResultDisplay.adhoc_state_and_color(false, false, true).must_equal({"UNREACHABLE!", "1;31"})
    end

    it "maps failed to red 0;31" do
      Krikri::ResultDisplay.adhoc_state_and_color(false, true, false).must_equal({"FAILED!", "0;31"})
    end

    it "prefers unreachable over failed" do
      Krikri::ResultDisplay.adhoc_state_and_color(false, true, true).must_equal({"UNREACHABLE!", "1;31"})
    end

    it "maps changed to yellow 0;33" do
      Krikri::ResultDisplay.adhoc_state_and_color(true, false, false).must_equal({"CHANGED", "0;33"})
    end

    it "maps plain success to green 0;32" do
      Krikri::ResultDisplay.adhoc_state_and_color(false, false, false).must_equal({"SUCCESS", "0;32"})
    end
  end

  # Issue #1746: the display's dedupe keys are claimed through
  # ResultDisplay.claim_dedupe, under the same mutex the print it licenses
  # takes - a bare `Set#add?` ahead of the print would let two worker
  # fibers of a --forks run both win one key and each print the block where
  # ansible prints once.
  describe ".claim_dedupe" do
    it "claims a key once and loses every later claim of it" do
      dedupe = Set(String).new
      Krikri::ResultDisplay.claim_dedupe(dedupe, "claim-once-test").must_equal(true)
      Krikri::ResultDisplay.claim_dedupe(dedupe, "claim-once-test").must_equal(false)
    end

    it "holds the claim mutex across the whole block, not just the add" do
      dedupe = Set(String).new
      order = [] of String
      holding = Channel(Nil).new
      release = Channel(Nil).new
      second_done = Channel(Nil).new
      spawn do
        Krikri::ResultDisplay.claim_dedupe(dedupe, "claim-held-a") do
          order << "a-start"
          holding.send(nil)
          release.receive
          order << "a-end"
        end
      end
      holding.receive
      spawn do
        Krikri::ResultDisplay.claim_dedupe(dedupe, "claim-held-b") do
          order << "b-start"
        end
        second_done.send(nil)
      end
      Fiber.yield
      order << "while-held"
      release.send(nil)
      second_done.receive
      order.must_equal(["a-start", "while-held", "a-end", "b-start"])
    end
  end

  describe ".display_diff" do
    # lineinfile's no-change wire result (state=absent with no match,
    # or an idempotent re-run) carries a diff LIST whose content entry
    # has headers but empty before/after text. Ansible's callback takes
    # the ---/+++ headers from difflib's unified_diff, which yields
    # nothing when both sides are identical, so it prints no diff block
    # at all - krikri used to print the bare header pair (issue #691).
    it "prints nothing for an empty content diff with headers" do
      diff = JSON.parse(%([{"before": "", "after": "", "before_header": "/tmp/conf (content)", "after_header": "/tmp/conf (content)"}, {"before_header": "/tmp/conf (file attributes)", "after_header": "/tmp/conf (file attributes)"}]))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("")
    end

    it "still prints the header pair and body for a real content diff" do
      diff = JSON.parse(%({"before": "old\\n", "after": "new\\n", "before_header": "/tmp/conf (content)", "after_header": "/tmp/conf (content)"}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_include("--- before: /tmp/conf (content)")
      out.must_include("+++ after: /tmp/conf (content)")
      out.must_include("-old")
      out.must_include("+new")
    end

    # Ansible's callback _get_diff prints one "diff skipped: ..." line per
    # skip marker and NO content diff for the side the marker replaced
    # (live-verified vs 2.21.6 --diff, issue #1064): a binary-source copy
    # prints just the source line even when the dest side was read.
    it "prints only the skip line when a marker replaced one diff side" do
      diff = JSON.parse(%([{"before_header": "/tmp/blob.bin", "before": "old\\n", "src_binary": 1}]))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("diff skipped: source file appears to be binary\n")
    end

    # _get_diff's marker order is dst_binary, src_binary, dst_larger,
    # src_larger regardless of dict order, and the size lines quote the
    # limit carried in the marker (live-verified vs 2.21.6 --diff).
    it "prints the marker lines in _get_diff order with the size limit" do
      diff = JSON.parse(%({"dst_larger": 104448, "src_binary": 1}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("diff skipped: source file appears to be binary\ndiff skipped: destination file size is greater than 104448\n")
    end

    # A module that builds its own diff text hands it back under
    # "prepared" (apt, community.general.sefcontext); Ansible's callback
    # appends that string verbatim - no ---/+++ headers, and no blank
    # line between it and the task's status line (live-verified vs
    # ansible-core 2.21.6 --check --diff on sefcontext's substitution
    # branch, issue #1383).
    it "prints a prepared diff verbatim with no added blank line" do
      diff = JSON.parse(%({"prepared": "# Addition to semanage file context path substitutions\\n+defaub = nmgmed\\n"}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("# Addition to semanage file context path substitutions\n+defaub = nmgmed\n")
    end

    it "terminates a prepared diff that lacks its own final newline" do
      diff = JSON.parse(%({"prepared": "just this"}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("just this\n")
    end

    it "prints nothing for an empty prepared diff" do
      diff = JSON.parse(%({"prepared": ""}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("")
    end
  end

  describe ".display_diff attribute diffs" do
    # Ansible serializes dict diffs with a trailing "\n" appended to each
    # side (callback __init__.py _serialize_diff), so the unified differ
    # never sees a final line lacking a terminator and never emits a
    # "\ No newline at end of file" marker - which the system `diff -u`
    # krikri shells out to used to add on every file-attribute diff
    # (issue #687).
    it "renders a file-attribute diff without a no-newline marker" do
      diff = JSON.parse(%({"before": {"path": "/tmp/f", "mode": "0664"}, "after": {"path": "/tmp/f", "mode": "0640"}}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_include("-    \"mode\": \"0664\"")
      out.must_include("+    \"mode\": \"0640\"")
      out.wont_include("No newline at end of file")
    end

    # difflib's unified_diff yields no lines when the two sides are
    # identical and the callback prints only when it produced at least
    # one - so a dict diff whose entries all cancelled out prints
    # nothing, ---/+++ headers included.
    it "prints nothing for an attribute diff with identical sides" do
      diff = JSON.parse(%({"before": {"path": "/tmp/f"}, "after": {"path": "/tmp/f"}}))
      out = capture_output { Krikri::ResultDisplay.display_diff(diff) }
      out.must_equal("")
    end
  end

  describe ".assert_that_position" do
    # A `that:` written as ONE folded plain scalar has no "- " items at
    # all: the whole block is condition 0, and real pins its Origin on the
    # scalar's first line at its first character (metno.chrony's preflight
    # assert, issue #2273, live-verified against 2.21.6). The scan used to
    # walk past the scalar's continuation lines into the NEXT task's
    # `- name:` line, which is what krikri then reported.
    it "places an itemless folded scalar on its own first line" do
      lines = [
        "- name: Check if we are running supported os",
        "  assert:",
        "    that:",
        "      ( ansible_os_family|length > 0 and",
        "        ansible_distribution|length > 0 )",
        "",
        "- name: the next task",
        "  debug:",
        "    msg: hi",
      ]
      Krikri::ResultDisplay.assert_that_position(lines, 0, 0).must_equal({4, 7})
      Krikri::ResultDisplay.assert_that_position(lines, 0, 1).must_be_nil
    end

    # The list form still indexes its items, including the undented shape
    # (`that:` with its "- " entries at the key's own column) that a lower
    # indent would otherwise read as the next task.
    it "indexes undented and indented that: list items" do
      indented = [
        "- name: preflight",
        "  assert:",
        "    that:",
        "      - ansible_os_family == 'Debian'",
        "      - ansible_distribution == 'Ubuntu'",
      ]
      Krikri::ResultDisplay.assert_that_position(indented, 0, 1).must_equal({5, 9})

      undented = [
        "- name: preflight",
        "  assert:",
        "    that:",
        "    - ansible_os_family == 'Debian'",
        "    - ansible_distribution == 'Ubuntu'",
        "- name: the next task",
        "  debug:",
        "    msg: hi",
      ]
      Krikri::ResultDisplay.assert_that_position(undented, 0, 0).must_equal({4, 7})
      Krikri::ResultDisplay.assert_that_position(undented, 0, 1).must_equal({5, 7})
      Krikri::ResultDisplay.assert_that_position(undented, 0, 2).must_be_nil
    end
  end

  describe ".conditional_value_origin" do
    # A `when:` written as ONE plain multi-line scalar - nothing after the
    # colon, the expression on the lines below - is a single YAML node in
    # real, whose start mark is the FIRST content line's own first
    # character (veselahouba.docker's `(ansible_distribution == 'Debian'
    # and ... or` over two lines, issue #2372, live-verified against
    # 2.21.6). The scan used to report the `when:` key line's
    # just-past-the-colon column instead.
    it "places an itemless plain multi-line scalar on its first content line" do
      path = write_conditional_origin_file("when-plain-scalar-origin", [
        "---",
        "- name: Determine package name",
        "  set_fact:",
        "    _gpg_package: gpg",
        "  when:",
        "    (ansible_distribution == 'Debian' and ansible_distribution_major_version is version('9','>') or",
        "    ansible_distribution == 'Ubuntu' and ansible_distribution_major_version is version('16','>'))",
        "",
      ])
      Krikri::ResultDisplay.conditional_value_origin(path, 2, "when", "ansible_distribution").must_equal(
        "Origin: #{path}:6:5\n\n" \
        "4     _gpg_package: gpg\n" \
        "5   when:\n" \
        "6     (ansible_distribution == 'Debian' and ansible_distribution_major_version is version('9','>') or\n" \
        "      ^ column 5")
    end

    # The whole scalar is one templating operation, so a fact named only on
    # a LATER continuation line is still Origin'd at the scalar's first
    # content line - not at the line that spells the name (live-verified
    # against 2.21.6).
    it "keeps the first content line when the fact is named on a later line" do
      path = write_conditional_origin_file("when-plain-scalar-later-name", [
        "- name: gated",
        "  debug:",
        "    msg: hi",
        "  when:",
        "    ansible_os_family == 'DebianPool' or",
        "    ansible_distribution == 'Debian'",
        "",
      ])
      Krikri::ResultDisplay.conditional_value_origin(path, 1, "when", "ansible_distribution").must_equal(
        "Origin: #{path}:5:5\n\n" \
        "3     msg: hi\n" \
        "4   when:\n" \
        "5     ansible_os_family == 'DebianPool' or\n" \
        "      ^ column 5")
    end

    # A module param whose value is a block SCALAR keeps its text on the
    # indented lines below the indicator, so the key line's own inline text
    # never equalled the value being rendered and the scan fell back to the
    # task's own `- name:` line. Real tags the scalar's VALUE NODE, whose
    # start mark is that indicator (davidalger.repo_ius' `yum: name: |` URL,
    # issue #2428, live-verified against 2.21.6: 10:11 where krikri said
    # 8:9).
    it "places a block scalar param value on its own indicator line" do
      path = write_conditional_origin_file("block-scalar-param-origin", [
        "---",
        "- name: Install IUS repo",
        "  yum:",
        "    name: |",
        "      https://repo.ius.io/ius-release-el{{ ansible_distribution_major_version }}.rpm",
        "    state: present",
        "",
      ])
      text = "https://repo.ius.io/ius-release-el{{ ansible_distribution_major_version }}.rpm\n"
      Krikri::ResultDisplay.conditional_value_origin(path, 2, "name", "ansible_distribution_major_version",
        text, text: text).must_equal(
        "Origin: #{path}:4:11\n\n" \
        "2 - name: Install IUS repo\n" \
        "3   yum:\n" \
        "4     name: |\n" \
        "            ^ column 11")
    end
  end

  describe ".python_repr_string" do
    # Python's repr escapes control characters, so a string nested in a
    # rendered container never carries a raw newline (issue #2683).
    it "escapes newline, tab, carriage return and backslash" do
      Krikri::ResultDisplay.python_repr_string("a\nb").must_equal(%('a\\nb'))
      Krikri::ResultDisplay.python_repr_string("a\tb").must_equal(%('a\\tb'))
      Krikri::ResultDisplay.python_repr_string("a\rb").must_equal(%('a\\rb'))
      Krikri::ResultDisplay.python_repr_string("a\\b").must_equal(%('a\\\\b'))
    end

    it "escapes other control characters as lowercase hex" do
      Krikri::ResultDisplay.python_repr_string("a\u0001\u007Fb").must_equal(%('a\\x01\\x7fb'))
    end

    it "keeps Python's quote choice and escapes the chosen quote" do
      Krikri::ResultDisplay.python_repr_string("a'b").must_equal(%("a'b"))
      Krikri::ResultDisplay.python_repr_string(%q(a'b"c)).must_equal(%('a\\'b"c'))
      Krikri::ResultDisplay.python_repr_string(%q(a"b)).must_equal(%('a"b'))
    end

    it "escapes control characters inside container members and keys" do
      Krikri::ResultDisplay.python_repr(JSON.parse(%(["a\\nb"]))).must_equal(%(['a\\nb']))
      Krikri::ResultDisplay.python_repr(JSON.parse(%({"k\\n": ["v\\t"]}))).must_equal(%({'k\\n': ['v\\t']}))
    end
  end
end
