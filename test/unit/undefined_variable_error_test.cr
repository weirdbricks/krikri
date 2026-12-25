require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
# The round-812045 specs below evaluate a real `regex_search` filter chain
# through the engine-first delegation path - without jinja_filters's own
# require-time `register_default_filter` registration, the Jinja engine raises
# UnknownFeatureError and the evaluator silently falls back to its
# hand-rolled path (the same bare-env gap filter_batch2_spec.cr documents).
require "../../src/krikri/krikri_jinja_filters"

# Real bug found benchmarking robertdebock.bios_update on Rocky 9.6 (round
# 161): Ansible's Jinja2 templating for module args is
# strict-undefined by default - `debug: msg: "Error: {{ some_var }}"`
# where some_var is genuinely never set anywhere raises "Finalization of
# task args ... failed: 'some_var' is undefined" and fails the task. This
# engine otherwise renders a missing lookup as the literal string
# "undefined" and continues (a deliberate, pervasive leniency used
# throughout when:/changed_when:/failed_when: evaluation and most of
# VariableSubstitutor - NOT changed). `VarSubstitutor#substitute`'s new
# `strict:` parameter (used only by #substitute_task_params, the one
# place that assembles a task's final module-arg hash) narrowly re-adds
# Ansible's strictness for the single most common, unambiguous
# shape of this bug: a BARE variable reference (`foo`, `foo.bar`,
# `foo['bar'][0]` - no filters/operators/function calls) that resolves to
# nothing.
describe "Krikri::VarSubstitutor (undefined_variable_error_test.cr)" do
  describe "#substitute with strict: true" do
    it "raises UndefinedVariableError for a bare undefined top-level variable" do
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /'totally_undefined_var' is undefined/) do
        sub.substitute("Value: {{ totally_undefined_var }}", strict: true)
      end
    end

    it "raises UndefinedVariableError for a bare undefined dotted reference" do
      vars = {"bios_update_url" => JSON::Any.new("http://example.com")}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /'bios_update_download_bios_update_bootable_cd' is undefined/) do
        sub.substitute("Error: {{ bios_update_download_bios_update_bootable_cd }}", strict: true)
      end
    end

    it "does not raise when the variable is genuinely defined" do
      vars = {"name" => JSON::Any.new("alpha")}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("Value: {{ name }}", strict: true).must_equal("Value: alpha")
    end

    it "does not raise when a dict key exists but is missing an attribute (evaluator-shape fallback, not a bare reference)" do
      # Deliberately narrow scope: only a *bare* {{ var }} span is
      # checked - a value going through any filter/operator/function
      # still uses the lenient path regardless of strict:, since this
      # hand-rolled evaluator's own known syntax gaps already fall back
      # to the same "undefined" sentinel for reasons unrelated to the
      # variable genuinely being undefined.
      vars = {"existing" => JSON.parse(%({"foo": "bar"}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("Value: {{ existing.missing | default('fallback') }}", strict: true).must_equal("Value: fallback")
    end

    it "does not raise under plain (non-strict) substitute - matches when:/vars-file/etc. semantics unchanged" do
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      sub.substitute("Value: {{ totally_undefined_var }}").must_equal("Value: undefined")
    end

    # Issue #3248: output: true callers (task-name banners, set_fact mixed
    # leaves) must honor an inline conditional's lazy arm selection too -
    # the guard is false and the else arm is defined, so no access-arm
    # probe may blame user_group before the evaluator picks the else arm.
    it "honors the selected inline-conditional arm under output: true" do
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      sub.substitute(
        "pre {{ user_group.base if user_group is defined and 'base' in user_group else 'ok' }} post",
        strict: true, output: true
      ).must_equal("pre ok post")

      begin
        sub.substitute(
          "pre {{ user_group.base if user_group is defined and 'base' in user_group else user_name }} post",
          strict: true, output: true
        )
        raise "expected UndefinedVariableError for the undefined else arm"
      rescue e : Krikri::UndefinedVariableError
        e.message.to_s.must_include("'user_name' is undefined")
        e.message.to_s.wont_include("'user_group' is undefined")
      end
    end
  end

  # Round 812045 (pluggero.bibata_cursor): a bracket index applied to a
  # FILTER-CHAIN base (`(cmd.stdout | regex_search('...', '\\1',
  # multiline=True))[0]`) whose base resolves to Python None (regex_search
  # with no match at all - the role's own configured package wasn't a real
  # apt package, so `apt show` never printed a "Version:" line) silently
  # rendered the "undefined" sentinel and the whole play ran green, where
  # ansible-playbook (2.19.11) hard-fails the task with
  # "Error while resolving value for '...': None has no element 0".
  # Indexing past the end of a real-but-too-short list is a DIFFERENT
  # Python error shape ("object of type 'list' has no attribute 5",
  # live-verified) and must not be collapsed into the None message (or
  # into one lenient no-op).
  describe "strict bracket-index failures (round 812045)" do
    it "raises 'None has no element 0' indexing into a no-match regex_search result" do
      vars = {"cmd_out" => JSON.parse(%({"stdout": "no version here"}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /None has no element 0/) do
        sub.substitute(%({{ (cmd_out.stdout | regex_search('Version:\\ ([\\d\\.]{2,})', '\\1', multiline=True))[0] }}), strict: true)
      end
    end

    it "raises 'None has no element 0' indexing into a JSON-null variable, parenthesized" do
      vars = {"none_var" => JSON.parse(%(null))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /None has no element 0/) do
        sub.substitute("{{ (none_var)[0] }}", strict: true)
      end
    end

    it "raises the undefined-base message, not the None-index one, when the indexed chain never resolves (round 5300004)" do
      # Round 5300004 (SathiyarajPeriyannan.vsphere): `hw_eth0` set
      # nowhere and `{{ hw_eth0.ipaddresses[0] }}` reported "None has no
      # element 0" - the bracket-index probe treated a genuinely
      # UNDEFINED base like a real JSON-null one. Live-verified against
      # ansible-core 2.19.11: an undefined base fails with "'hw_eth0'
      # is undefined" (the generic strict probe's own wording); only an
      # actual None value keeps the None-index message above.
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /'hw_eth0' is undefined/) do
        sub.substitute("IP address {{ hw_eth0.ipaddresses[0] }}", strict: true)
      end
    end

    it "raises 'None has no element 0' indexing into a JSON-null variable, plain bracket shape" do
      vars = {"none_var" => JSON.parse(%(null))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /None has no element 0/) do
        sub.substitute("{{ none_var[0] }}", strict: true)
      end
    end

    it "raises the list-out-of-range message indexing past the end of a real list" do
      vars = {"short_list" => JSON.parse(%(["a", "b"]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 5/) do
        sub.substitute("{{ (short_list)[5] }}", strict: true)
      end
    end

    it "raises the list-out-of-range message for the plain bracket shape too" do
      vars = {"short_list" => JSON.parse(%(["a", "b"]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 5/) do
        sub.substitute("{{ short_list[5] }}", strict: true)
      end
    end

    it "raises the list-out-of-range message for an index the chain keeps reading past (issue #2152)" do
      # wcm_io_devops.aem_dispatcher under --check: the `apachectl -v`
      # shell task is skipped, so the registered stdout is "" and
      # `.split()[2]` runs off the end of the list. Live-verified against
      # ansible-core 2.21.6: the same "object of type 'list' has no
      # attribute 2" wording a TRAILING index gets, because further chain
      # steps after the index don't defer the failure.
      vars = {"_apache_version" => JSON.parse(%({"stdout": ""}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 2/) do
        sub.substitute(%({{ _apache_version.stdout.split()[2].split('/')[1] }}), strict: true)
      end
    end

    it "keeps an `is defined` test lenient over the same mid-chain index (issue #2152)" do
      # Ansible answers False here rather than failing: the undefined
      # index only PROPAGATES to the tested value.
      vars = {"short_list" => JSON.parse(%(["a", "b"]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ short_list[5].path is defined }}", strict: true).must_equal("False")
    end

    it "words an empty bare-identifier list's index 0 with ansible's lazy list class (issue #582)" do
      # Play/role/set_fact lists reach ansible's evaluator wrapped in
      # _AnsibleLazyTemplateList, and its index-0 miss carries Jinja's
      # "no element" wording rather than the attribute-error shape -
      # live-verified against 2.19.11.
      vars = {"empty_list" => JSON.parse(%([]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ empty_list[0] }}", strict: true)
      end
    end

    it "words an empty dict member's mid-chain index 0 with the lazy list class (issue #515)" do
      # A registered find result's `r.files` is empty, and the task arg
      # keeps reading AFTER the index (`r.files[0].path`): real 2.19.11
      # fails with the lazy template list's "no element 0" wording, not
      # "'r' is undefined" - the wrapper owns the list, so the miss is
      # the wrapper's element error, whoever indexed it.
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ d.files[0].path }}", strict: true)
      end
    end

    it "words an empty dict member's bracket-key mid-chain index 0 the same way (issue #515)" do
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ d.files[0]['path'] }}", strict: true)
      end
    end

    it "words an empty dict member's trailing index 0 with the lazy list class too (issue #515)" do
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ d.files[0] }}", strict: true)
      end
    end

    it "keeps a default() guard lenient over a mid-chain empty-list index 0 (issue #515)" do
      # The `| default(...)` after the index is not part of the failing
      # chain: ansible answers the guarded form leniently (the undefined
      # index never reaches arg finalization), so this probe must not
      # start failing guarded forms it never guarded before.
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ d.files[0].path | default('x') }}", strict: true).must_equal("x")
    end

    it "still extracts the captured group when the regex genuinely matches" do
      # This leading-paren shape delegates to the Jinja engine internally
      # (`evaluate_leading_paren_jinja_first`), which re-encodes the
      # expression's string literals so the engine's lexer-level escape
      # decoding (crystal-play-0.9.52+) round-trips back to the original
      # text: ansible-playbook 2.19.11 does NOT decode string
      # escapes in inline YAML templating (live-verified - a single
      # backslash `'\1'` works as the group backreference there and a
      # doubled `'\\1'` FAILS with "NoneType' object has no attribute
      # 'group'"; the decode is .j2 template-FILE behavior only, which
      # never reaches this evaluator). A prior change asserted the
      # doubled-backslash form here instead of fixing the delegation;
      # that was the wrong behavior and this spec pins the real one.
      vars = {"cmd_out" => JSON.parse(%({"stdout": "Version: 2.11.9"}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute(%({{ (cmd_out.stdout | regex_search('Version:\\ ([\\d\\.]{2,})', '\\1', multiline=True))[0] }}), strict: true).must_equal("2.11.9")
    end

    it "keeps backslash escapes undecoded across the leading-paren engine delegation" do
      # Narrow for-else-of-the-bug guard, same live-verified real-Ansible
      # wording: `{{ ('x\ny' | b64encode) }}` with parens (the Jinja engine
      # delegation) must render the backslash verbatim, exactly like
      # ansible-playbook 2.19.11 inline ("eFxueQ==" - the b64 of
      # the 4 characters x\ny, NOT the b64 of a real newline, "eAp5").
      # Before the delegation re-encoded string literals, the Jinja engine decoded
      # `\n` into a real newline here.
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      sub.substitute("{{ ('x\\ny' | b64encode) }}", strict: true).must_equal("eFxueQ==")
    end

    it "keeps the default() guard lenient over a None-index miss" do
      # live-verified against ansible-core 2.19.11: none_var[0] is
      # Jinja-Undefined, not an exception, so a trailing | default('x')
      # answers 'x' - only the UNGUARDED index is the hard failure.
      vars = {"none_var" => JSON.parse(%(null)), "lst" => JSON.parse(%(["a", "b"]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ (none_var)[0] | default('x') }}", strict: true).must_equal("x")
      sub.substitute("{{ lst[5] | default('x') }}", strict: true).must_equal("x")
    end

    it "keeps an undefined BASE lenient (Ansible's 'x is undefined' shape, not a None-index)" do
      sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
      sub.substitute("{{ (no_such_var)[0] | default('y') }}", strict: true).must_equal("y")
    end

    it "keeps a negative in-range index working" do
      vars = {"lst" => JSON.parse(%(["a", "b"]))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ lst[-1] }}", strict: true).must_equal("b")
    end

    # Issue #1581 (live-verified vs 2.21.6): the chain continues with a
    # method call, so the empty-list index-0 probe declined and the whole
    # expression fell back to the "undefined" sentinel. Ansible evaluates
    # the chain left to right and fails on the index before the call ever
    # runs, so the lazy-list wording must survive the tail.
    it "words a mid-chain empty-list index 0 that a method call follows (issue #1581)" do
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ d.files[0].path.split('/') }}", strict: true)
      end
    end

    it "words the role's trailing-index form the same way (issue #1581)" do
      vars = {"d" => JSON.parse(%({"files": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /_AnsibleLazyTemplateList object has no element 0/) do
        sub.substitute("{{ d.files[0].path.split('/')[-1] }}", strict: true)
      end
    end

    it "still resolves an in-range index followed by a method call (issue #1581)" do
      vars = {"d" => JSON.parse(%({"files": [{"path": "/iso/vcsa/a-b-c.ova"}]}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ d.files[0].path.split('/')[-1] }}", strict: true).must_equal("a-b-c.ova")
    end

    # Issue #2221 (live-verified vs 2.21.6): danielrolls.nix reads a
    # `--check`-skipped shell task's `stdout_lines[0]` inside a
    # parenthesized filter chain. Real ansible's lazy list wrapper owns
    # that list however deeply the chain is nested, so the failure names
    # the wrapper's class path - not Jinja2's plain "list object has no
    # element 0", which the engine also prefixes with "line N: ".
    it "words a parenthesized filter chain's empty-list index 0 with the lazy list class (issue #2221)" do
      vars = {"nix_version_output" => JSON.parse(%({"stdout_lines": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /\Aansible\._internal\._templating\._lazy_containers\._AnsibleLazyTemplateList object has no element 0\z/) do
        sub.substitute(%({{ (nix_version_output.stdout_lines[0] | split(' '))[2] }}), strict: true)
      end
    end

    it "words a parenthesized chain's own trailing index 0 the same way (issue #2221)" do
      vars = {"nix_version_output" => JSON.parse(%({"stdout_lines": []}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /\Aansible\._internal\._templating\._lazy_containers\._AnsibleLazyTemplateList object has no element 0\z/) do
        sub.substitute("{{ (nix_version_output.stdout_lines[0])[0] }}", strict: true)
      end
    end
  end

  # Issue #101 (live-verified against ansible-core 2.19): indexing past
  # the end of a list a METHOD call produced (`s.split(':')[1]` with
  # s="a", the same shape a registered `r.stdout.split(':')[1]` hits)
  # failed real arg finalization with "object of type 'list' has no
  # attribute 1", but here it silently rendered the "undefined" sentinel
  # and the task succeeded - the strict probe's bracket-index machinery
  # was only ever reached from the bare-reference branch, which parens
  # rule out, and a defined root passed the access-chain probe by.
  describe "strict bracket-index failures on a method-call base (issue #101)" do
    it "raises the list-out-of-range message indexing past the split result's end" do
      vars = {"s" => JSON.parse(%("a"))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 1/) do
        sub.substitute("{{ s.split(':')[1] }}", strict: true)
      end
    end

    it "raises the same message for a registered-result dotted base" do
      vars = {"r" => JSON.parse(%({"stdout": "a"}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 1/) do
        sub.substitute("{{ r.stdout.split(':')[1] }}", strict: true)
      end
    end

    it "still resolves the in-range method-call index" do
      vars = {"s" => JSON.parse(%("a:b"))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ s.split(':')[1] }}", strict: true).must_equal("b")
    end

    it "keeps the default() guard lenient over a method-call index miss" do
      vars = {"s" => JSON.parse(%("a"))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ s.split(':')[1] | default('x') }}", strict: true).must_equal("x")
    end

    # Issue #2320 (githubixx.harden_linux, live-verified vs ansible-core
    # 2.21.6): the role pipes the index through `| trim`, and a top-level
    # filter chain does not save the miss - only a tolerant filter does.
    it "raises the same message when a filter chain follows the index" do
      vars = {"r" => JSON.parse(%({"stdout": ""}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 1/) do
        sub.substitute("{{ r.stdout.split()[1] | trim }}", strict: true)
      end
    end

    it "raises for a non-stringifying filter chain step after the index" do
      vars = {"r" => JSON.parse(%({"stdout": ""}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'list' has no attribute 1/) do
        sub.substitute("{{ r.stdout.split()[1] | string }}", strict: true)
      end
    end

    it "stays lenient when a tolerant filter answers the miss later in the chain" do
      vars = {"r" => JSON.parse(%({"stdout": ""}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ r.stdout.split()[1] | trim | default('x') }}", strict: true).must_equal("x")
      sub.substitute("{{ r.stdout.split()[1] | default('x') | trim }}", strict: true).must_equal("x")
    end
  end

  # Issue #2354 (azavea.terraform, live-verified vs ansible-core 2.21.6): a
  # check-mode-skipped `uri` registers a result with no `content` key, and the
  # role's `checksums.content.split('\n') | select('search', 'linux_amd64') |
  # list | first` then built an EMPTY list out of the lenient undefined
  # sentinel, so `first` raised "No first item, sequence was empty." and that
  # hard failure preempted the strict probe. Real ansible stops at the miss:
  # its undefined marker never reaches `first`.
  describe "a filter chain that raises over a consumed miss" do
    it "reports the missing attribute instead of the sequence failure" do
      vars = {"terraform_checksums" => JSON.parse(%({"skipped": true}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'dict' has no attribute 'content'/) do
        sub.substitute("{{ terraform_checksums.content.split('\\n') | select('search', 'linux_amd64') | list | first }}", strict: true)
      end
    end

    it "keeps the sequence failure when nothing in the span missed" do
      vars = {"r" => JSON.parse(%({"content": ""}))}
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, /No first item, sequence was empty\./) do
        sub.substitute("{{ r.content.split('\\n') | select('search', 'linux_amd64') | list | first }}", strict: true)
      end
    end
  end

  # Issue #2432 (amtega.gitlab_mr_fact, live-verified vs ansible-core 2.21.6):
  # a check-mode-skipped `uri` registers a result with no `link` key, and the
  # loop source `range(pages | int) | list` reads `pages`, a `vars:` value
  # whose own template answers that miss with a tolerant filter
  # (`last | regex_replace(...)`). The lenient evaluation therefore
  # fabricated an empty string, `int` saw 0 and the task SKIPPED where real
  # fails it. The shared verdict now resolves the names it reads strictly,
  # exactly like the use site where real re-renders the value.
  describe "a lenient evaluation that reads a nested templated value" do
    it "reports the miss the nested value consumed" do
      vars = {
        "r"     => JSON.parse(%({"skipped": true})),
        "last"  => JSON::Any.new(%({{ r.link.split('<') | list | last }})),
        "pages" => JSON::Any.new(%({{ last | regex_replace('.*', '\\1') }})),
      }
      Krikri.consumed_miss_message("range(pages | int) | list", vars, KrikriJinja.miss_count)
        .must_equal("object of type 'dict' has no attribute 'link'")
    end
  end

  # Round 952063 (christiangda.amazon_cloudwatch_agent): the strict
  # undefined probes matched Jinja2's bare boolean/null literal spellings
  # against REGEX_BARE_VAR_REF as if they were variable NAMES, so both a
  # bare `{{ true }}` and a filter-chain `{{ true | bool }}` failed the
  # task with "'true' is undefined" where ansible-playbook
  # (live-verified, 2.19.11) renders the literal. The role-level symptom
  # was `cwa_need_credentials: "{{ true | bool if cwa_agent_mode ==
  # 'onPremise' else cwa_use_credentials }}"` behind a bare `when:` - the
  # strict re-render of that ternary split it at the `|` and probed its
  # unselected branch's source as a variable lookup.
  describe "strict undefined probes vs Jinja literal barewords (round 952063)" do
    private def sub
      Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
    end

    it "renders a bare boolean literal in both spellings instead of raising" do
      sub.substitute("{{ true }}", strict: true).must_equal("True")
      sub.substitute("{{ True }}", strict: true).must_equal("True")
      sub.substitute("{{ false }}", strict: true).must_equal("False")
      sub.substitute("{{ False }}", strict: true).must_equal("False")
    end

    it "renders a bare null literal in both spellings instead of raising" do
      sub.substitute("{{ none }}", strict: true).must_equal("")
      sub.substitute("{{ None }}", strict: true).must_equal("")
    end

    it "renders a literal as a filter-chain target instead of raising" do
      sub.substitute("{{ true | bool }}", strict: true).must_equal("True")
      sub.substitute("{{ false | bool }}", strict: true).must_equal("False")
      sub.substitute("{{ none | bool }}", strict: true).must_equal("False")
      sub.substitute("{{ True | bool }}", strict: true).must_equal("True")
    end

    it "keeps a ternary with a literal-filter branch strict-renderable behind a bare when: var" do
      vars = {
        "cwa_agent_mode"       => JSON::Any.new("ec2"),
        "cwa_use_credentials"  => JSON::Any.new(false),
        "cwa_need_credentials" => JSON::Any.new(
          "{{ true | bool if cwa_agent_mode == 'onPremise' else cwa_use_credentials }}"),
      }
      sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
      sub.substitute("{{ cwa_need_credentials }}", strict: true).must_equal("False")
    end

    it "still raises for a genuinely undefined bare variable" do
      assert_raises_message(Krikri::UndefinedVariableError, /'nope_literal' is undefined/) do
        sub.substitute("{{ nope_literal }}", strict: true)
      end
    end

    it "still raises for an undefined source piped into a non-tolerant filter" do
      assert_raises_message(Krikri::UndefinedVariableError, /'nope_literal' is undefined/) do
        sub.substitute("{{ nope_literal | bool }}", strict: true)
      end
    end
  end

  # Issue #1616 (wabumike.k3s): the role registers a check-mode-skipped
  # result (no `content` key) and pipes it through from_json. Ansible's
  # Jinja evaluates `k3s_latest_release.content` before the filter runs, so
  # it reports the dict-attribute miss and the filter never executes; this
  # engine rendered the miss as empty text and failed with from_json's own
  # "Expecting value: line 1 column 1 (char 0)" instead.
  describe "strict undefined in a parenthesized filter-chain head (issue #1616)" do
    private def sub_with(r : String)
      Krikri::VarSubstitutor.new(vars: {"r" => JSON.parse(r)}, host_name: "h1")
    end

    it "raises the dict-attribute miss instead of the filter's own input error" do
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'dict' has no attribute 'content'/) do
        sub_with(%({"changed": false, "failed": false, "skipped": true}))
          .substitute(%({{ (r.content | from_json).tag_name }}), strict: true)
      end
    end

    it "words the bracket-subscript form the same way" do
      assert_raises_message(Krikri::UndefinedVariableError, /object of type 'dict' has no attribute 'content'/) do
        sub_with(%({"skipped": true}))
          .substitute(%({{ (r['content'] | from_json).tag_name }}), strict: true)
      end
    end

    it "keeps a tolerant first filter lenient" do
      sub_with(%({"skipped": true}))
        .substitute(%({{ (r.content | default('fallback')) }}), strict: true).must_equal("fallback")
    end

    it "still renders the chain when the key exists" do
      sub_with(%({"content": "{\\"tag_name\\":\\"v2\\"}"}))
        .substitute(%({{ (r.content | from_json).tag_name }}), strict: true).must_equal("v2")
    end
  end
end
