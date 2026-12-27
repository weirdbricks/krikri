require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# Round 194 regression cover (andrewrothstein.openjdk on Ubuntu 22.04).
# vars/main.yml defines openjdk_install_subdir as
#   "{{ openjdk_install_dir }}/jdk-...{% if openjdk_app == \"jre\" %}
#    -jre{% endif %}"
# and a stat task uses `path: "{{ openjdk_install_subdir }}"`.
# ansible-core 2.19's strict Jinja2 environment raises on the
# undefined `openjdk_app` inside the `{% if %}` comparison (the `==`
# propagates the UndefinedError), aborting the task with rc=2 at
# "Finalization of task args for 'ansible.builtin.stat' failed:
# 'openjdk_app' is undefined". Crystal's the Jinja engine-based render used to
# be lenient there - undefined == \"jre\" was falsy, the value
# rendered to the non-jre path, the stat succeeded, the block ran,
# and two more tasks failed with the same undefined (round-194
# marathon, role 5).
#
# The strict {% %}-block scan (scan_strict_block_tags_for_undefined
# in variable_substitutor.cr) now raises on an undefined bare ref
# inside a {% if %}/{% elif %}/{% for %}/{% set %} condition before
# the Jinja engine is invoked. Loop-variables, `is defined`/`is failed` tests,
# filter names, and string literals are all carved out so normal
# playbooks don't false-positive.
describe "Krikri::VarSubstitutor (variable_substitutor_blocktag_undefined_test.cr)" do
  describe "strict block-tag undefined scan (round 194 openjdk)" do
    it "raises on undefined bare ref inside {% if %} with strict: true" do
      v = {
        "openjdk_install_dir"    => JSON::Any.new("/usr/local/openjdk"),
        "openjdk_install_subdir" => JSON::Any.new("{{ openjdk_install_dir }}/jdk-16.0.1+9{% if openjdk_app == \"jre\" %}-jre{% endif %}"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      # The outer value chains through the {% %} path at strict time.
      assert_raises_message(Krikri::UndefinedVariableError, /'openjdk_app' is undefined/) do
        sub.substitute("{{ openjdk_install_subdir }}", strict: true)
      end
    end

    it "renders fine when the if-referenced var is defined" do
      v = {
        "openjdk_install_dir"    => JSON::Any.new("/usr/local/openjdk"),
        "openjdk_app"            => JSON::Any.new("jre"),
        "openjdk_install_subdir" => JSON::Any.new("{{ openjdk_install_dir }}/jdk-16.0.1+9{% if openjdk_app == \"jre\" %}-jre{% endif %}"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{{ openjdk_install_subdir }}", strict: true).must_include("-jre")
    end

    it "does not false-positive on is defined tests" do
      v = {
        "ssl_protocols" => JSON::Any.new("TLSv1.2"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% if ssl_protocols is defined %}use-{{ ssl_protocols }}{% endif %}", strict: true).must_equal("use-TLSv1.2")
    end

    it "does not false-positive on for-loop variables" do
      v = {
        "items" => JSON.parse(%(["a", "b"])),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      # The loop var `item` is not in @vars, but must not be flagged.
      sub.substitute("{% for item in items %}{{ item }}{% endfor %}", strict: true).must_equal("ab")
    end

    it "does not false-positive on string literals inside the condition" do
      v = {
        "mode" => JSON::Any.new("0644"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% if mode == \"0644\" %}ok{% endif %}", strict: true).must_equal("ok")
    end

    it "non-strict render still treats undefined-in-if as falsy (no false-negative)" do
      v = {
        "openjdk_install_dir" => JSON::Any.new("/usr/local/openjdk"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      # Lenient path unchanged: undefined == \"jre\" is falsy, no raise.
      sub.substitute("{{ openjdk_install_dir }}/{% if openjdk_app == \"jre\" %}-jre{% endif %}", strict: false).must_equal("/usr/local/openjdk/")
    end

    it "does not raise when an undefined ref inside {% if %} is piped through | default(...)" do
      # Found via geerlingguy.mysql's own vars/setup-Debian.yml:
      # `deb_mysql_python_package: "{% if 'python3' in
      # ansible_python_interpreter|default('') %}python3-mysqldb{% else
      # %}python-mysqldb{% endif %}"`. Jinja2's `default` filter
      # exists specifically to suppress Undefined - `x | default(y)`
      # never raises regardless of x's own definedness, even under a
      # strict environment. This scan previously only carved out an
      # identifier BEING a filter's own name (preceded by `|`), not an
      # identifier immediately FOLLOWED by `| default(...)` - the far
      # more common real shape, and the one this idiom uses.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        %({% if 'python3' in ansible_python_interpreter|default('') %}python3-mysqldb{% else %}python-mysqldb{% endif %}),
        strict: true
      ).must_equal("python-mysqldb")
    end

    it "does not raise when an undefined ref inside {% if %} is piped through | d(...) (issue #358)" do
      # `d` is Jinja2's exact alias of the `default` filter (same
      # registered filter, same never-raises-under-strict-undefined
      # behavior), so the {% if %} carve-out above must recognize it
      # too - `{% if nosuch|d(false) %}...{% endif %}` renders "present"
      # under ansible-playbook, and this scan used to raise "'nosuch'
      # is undefined" for the alias spelling only (the `default(`
      # spelling already passed).
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        "{% if nosuch|d(false) %}latest{% else %}present{% endif %}",
        strict: true
      ).must_equal("present")
    end

    it "still raises for a filter name that merely starts with 'd' (not the d alias)" do
      # Guards against a prefix-based carve-out: only the exact names
      # `default` and `d` suppress Undefined - `dict_thing` is just an
      # ordinary filter name, and an undefined operand piped through it
      # must still raise.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'nosuch' is undefined/) do
        sub.substitute("{% if nosuch|dict_thing(false) %}latest{% else %}present{% endif %}", strict: true)
      end
    end

    it "still raises for an undefined ref inside {% if %} with NO default() filter" do
      # Same shape as the openjdk case above, phrased as a direct
      # regression check that the new default()-carve-out doesn't
      # accidentally swallow the general case too.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'some_var' is undefined/) do
        sub.substitute("{% if some_var == \"x\" %}yes{% endif %}", strict: true)
      end
    end
    it "does not raise for a bare ref guarded by the SAME condition's own leading `X is defined` and-clause (round 900944, noobient.github_release)" do
      # Found via noobient.github_release's headers: param (round 900944):
      # "{% if github_token is defined and github_token | length %}Bearer
      # {{ github_token }}{% else %}None{% endif %}" with github_token
      # genuinely undefined. ansible-playbook renders "None" - `and`
      # short-circuits left-to-right, so the `is defined` clause being
      # false means the later `github_token | length` clause never runs.
      # the engine's own `and` operator already does this correctly; the strict
      # pre-scan raised "'github_token' is undefined" because it only fed
      # a condition's guard set to NESTED tags, never to the condition's
      # own same-clause references.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        "{% if github_token is defined and github_token | length %}Bearer {{ github_token }}{% else %}None{% endif %}",
        strict: true
      ).must_equal("None")
    end

    it "still takes the true branch when the same-clause-guarded var is defined and truthy" do
      v = {
        "github_token" => JSON::Any.new("s3cr3t"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        "{% if github_token is defined and github_token | length %}Bearer {{ github_token }}{% else %}None{% endif %}",
        strict: true
      ).must_equal("Bearer s3cr3t")
    end

    it "does not raise for `false and undefined_var` (literal decider, #3449)" do
      # Jinja/Python `and` short-circuits on a literal false first
      # conjunct exactly as on a falsy variable: real ansible-core
      # 2.21.6 renders the else branch without evaluating the second
      # operand. (Supersedes the earlier deliberate-limit test, which
      # pinned the scan's no-literal-analysis scope; #3449 extends the
      # decided-outcome proof to literal operands.)
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% if false and github_token %}yes{% else %}no{% endif %}", strict: true).must_equal("no")
    end

    it "does not false-positive on a for-loop variable referenced inside a nested {% set %} tag (round 813222, pluggero.burpsuite)" do
      # Found via pluggero.burpsuite's
      # tasks/noauto_extensions_sort_by_priority.yml (round 813222): a
      # set_fact value shaped
      # `{% set result = [] %}{% for ext in unsorted %}{% if 'priority'
      # in ext %}{% set _ = result.append(ext) %}{% else %}...{% endif
      # %}{% endfor %}{{ result }}`. The for tag's OWN condition
      # correctly exempted its loop var `ext`, but that exemption never
      # reached the enclosing frame's stack entry - so a NESTED `{% set
      # y = ext.name %}` inside the loop body was scanned with only its
      # own set-target carved out, and the scanner raised "'ext' is
      # undefined" where Ansible/Jinja2 scopes `ext` over the
      # loop's whole body and renders fine.
      v = {
        "items" => JSON.parse(%(["a", "b"])),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% for item in items %}{% set y = item %}{{ y }}{% endfor %}", strict: true).must_equal("ab")
    end

    it "does not false-positive on tuple-unpacking for-loop vars referenced inside a nested {% if %} (round 813228, HanXHX.php)" do
      # Found via HanXHX.php's tasks/main.yml "SET_FACT | Transform data"
      # (round 813228): a set_fact value with a `{% for k, v in
      # p.items() | list %}{% if k not in [...] %}{{ k }}: "{{ v }}"{%
      # endif %}{% endfor %}` shape - a tuple-unpacking for-loop with a
      # nested {% if %} referencing BOTH loop-bound names. The prior fix
      # for round 813222 (see above) carried a for-loop's variable(s)
      # forward onto the BlockTagFrame stack by splitting `loop_var` on
      # "," specifically so this shape would be covered too - this pins
      # that tuple-unpacking case with its own repro rather than relying
      # on the single-variable case above to exercise the split path.
      # Confirmed live: krikri v0.9.1066 failed this task with
      # "'k' is undefined" while ansible-playbook renders fine;
      # current krikri renders identically to ansible-playbook.
      v = {
        "d" => JSON.parse(%({"a": 1, "b": 2})),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        "{% for k,v in d.items()|list %}{% if k not in ['x'] %}{{ k }}={{ v }};{% endif %}{% endfor %}",
        strict: true
      ).must_equal("a=1;b=2;")
    end

    it "does not false-positive on a {% set %} target used as a later for-iterable (issue #1685)" do
      # ansible-core renders `{% set n = ['a','b'] %}{% for p in n %}{{ p
      # }}{% endfor %}` as one template - Jinja keeps the assignment
      # visible to every later tag. The scan tracked if/for structure but
      # dropped the set target, so the later `{% for p in n %}` raised
      # "'n' is undefined" where ansible renders "ab" (issue #1685, live
      # vs ansible-core 2.21.6).
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% set n = ['a','b'] %}{% for p in n %}{{ p }}{% endfor %}", strict: true).must_equal("ab")
    end

    it "does not false-positive on a {% set %} target used in a later if condition (issue #1685)" do
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% set n = 3 %}{% if n > 2 %}big{% endif %}", strict: true).must_equal("big")
    end

    it "does not false-positive on a {% set %} target referenced by a later set's RHS" do
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% set n = 2 %}{% set m = n + 1 %}{{ m }}", strict: true).must_equal("3")
    end

    it "does not false-positive on a block-assign {% set x %} target (issue #1685)" do
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% set x %}ab{% endset %}{% for p in x %}{{ p }}{% endfor %}", strict: true).must_equal("ab")
    end

    it "does not false-positive on a tuple-form {% set a, b %} target (issue #1685)" do
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% set a, b = 'x', 'y' %}{% if a + b == 'xy' %}ok{% endif %}", strict: true).must_equal("ok")
    end

    it "still raises for a name used as a for-iterable BEFORE its {% set %}" do
      # The binding starts at the set tag: a reference EARLIER in the text
      # is genuinely undefined, exactly as in ansible-core.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'n' is undefined/) do
        sub.substitute("{% for p in n %}{{ p }}{% endfor %}{% set n = ['a'] %}", strict: true)
      end
    end

    it "still raises for a genuinely undefined var inside a nested {% set %} tag with no enclosing for-loop" do
      # Companion to the round 813222 fix above: the loop-var carry-over
      # must not swallow every future undefined-inside-{% set %} case.
      # With no enclosing {% for %} frame binding it, a bare reference
      # to a var that is neither in @vars nor a loop var still raises.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'genuinely_undefined_var' is undefined/) do
        sub.substitute("{% set y = genuinely_undefined_var %}{{ y }}", strict: true)
      end
    end

    it "does not raise for an undefined ref inside a for-loop over an empty list (issue #1205)" do
      # dtoch56.test's own defaults set cpu_flags_to_check: [], and its
      # debug task renders `{% for flag in cpu_flags_to_check %}...{% if
      # flag in cpu_flags.stdout %}` while cpu_flags is registered nowhere
      # (the registering task is skipped). Jinja never runs that body, so
      # ansible-playbook renders the element as null; this scan used to
      # raise "'cpu_flags' is undefined" and fail the whole task.
      v = {
        "cpu_flags_to_check" => JSON.parse("[]"),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute(
        "{% for flag in cpu_flags_to_check %}CPU flag {{ flag }}: {% if flag in cpu_flags.stdout %}yes{% else %}no{% endif %}{% endfor %}",
        strict: true
      ).must_equal("")
    end

    it "does not raise for an empty list literal as a for-loop iterable" do
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% for flag in [] %}{% if flag in nosuch.stdout %}y{% endif %}{% endfor %}", strict: true)
        .must_equal("")
    end

    it "still raises for that same ref when the for-loop's list is not empty" do
      # The carve-out above must not swallow the real case: a loop that
      # does run evaluates its body, so ansible-playbook fails exactly
      # like this scan does.
      v = {
        "cpu_flags_to_check" => JSON.parse(%(["sse3"])),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'cpu_flags' is undefined/) do
        sub.substitute(
          "{% for flag in cpu_flags_to_check %}{% if flag in cpu_flags.stdout %}yes{% endif %}{% endfor %}",
          strict: true
        )
      end
    end

    it "still scans an empty for-loop's {% else %} branch, which is the branch that runs" do
      # Live-verified vs ansible-core 2.21.6: `{% for x in [] %}...{% else
      # %}{% if nosuch %}...{% endif %}{% endfor %}` fails the task with
      # "'nosuch' is undefined" - the else body is exactly what renders.
      v = {} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      assert_raises_message(Krikri::UndefinedVariableError, /'nosuch' is undefined/) do
        sub.substitute("{% for x in [] %}y{% else %}{% if nosuch %}n{% endif %}{% endfor %}", strict: true)
      end
    end

    it "does not scan a non-empty for-loop's {% else %} branch" do
      # Mirror case, live-verified vs ansible-core 2.21.6: with a non-empty
      # iterable the else body never renders, so its undefined ref is fine
      # and the loop renders its body instead.
      v = {
        "nonempty" => JSON.parse(%([1])),
      } of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% for x in nonempty %}y{% else %}{% if nosuch %}n{% endif %}{% endfor %}", strict: true)
        .must_equal("y")
    end
  end

  describe "strict block-tag missing dict key consumed by a slice (issue #113)" do
    # Issue #113: a set_fact arg like
    #   "{% if inventory_hostname in groups['mdm'][::2] %}1{% else %}0{% endif %}"
    # (and the same with `groups['mdm']` / `groups.mdm[::2]`) consumed a
    # MISSING dict key inside a block tag. ansible-core 2.19.11 fails the
    # arg finalization with "Error while resolving value for 'im': object
    # of type 'dict' has no attribute 'mdm'"; krikri rendered the block
    # leniently (or fell back to the literal text) and reported ok. The
    # bare-identifier pre-scan deliberately skips attribute/key access,
    # so the strict template probe now owns these shapes.
    def issue113_vars : Hash(String, JSON::Any)
      groups = JSON.parse(%({"all": ["localhost", "hostb"], "ungrouped": ["localhost", "hostb"]}))
      {"groups" => groups} of String => JSON::Any
    end

    it "raises the dict-attribute message for a bracket key sliced with [::2] inside {% if %}" do
      sub = Krikri::VarSubstitutor.new(vars: issue113_vars)
      assert_raises_message(Krikri::UndefinedVariableError, /^object of type 'dict' has no attribute 'mdm'$/) do
        sub.substitute("{% if inventory_hostname in groups['mdm'][::2] %}1{% else %}0{% endif %}", strict: true)
      end
    end

    it "raises the dict-attribute message for a plain bracket key inside {% if %}" do
      sub = Krikri::VarSubstitutor.new(vars: issue113_vars)
      assert_raises_message(Krikri::UndefinedVariableError, /^object of type 'dict' has no attribute 'mdm'$/) do
        sub.substitute("{% if inventory_hostname in groups['mdm'] %}1{% else %}0{% endif %}", strict: true)
      end
    end

    it "raises the dict-attribute message for a dotted attribute sliced with [::2] inside {% if %}" do
      sub = Krikri::VarSubstitutor.new(vars: issue113_vars)
      assert_raises_message(Krikri::UndefinedVariableError, /^object of type 'dict' has no attribute 'mdm'$/) do
        sub.substitute("{% if inventory_hostname in groups.mdm[::2] %}1{% else %}0{% endif %}", strict: true)
      end
    end

    it "renders the true branch when the sliced key IS defined" do
      sub = Krikri::VarSubstitutor.new(vars: issue113_vars)
      sub.substitute("{% if inventory_hostname in groups['all'][::2] %}1{% else %}0{% endif %}", strict: true)
        .must_equal("1")
    end

    it "does not raise for a missing dict key guarded by is defined" do
      sub = Krikri::VarSubstitutor.new(vars: issue113_vars)
      sub.substitute("{% if groups.mdm is defined %}1{% else %}0{% endif %}", strict: true).must_equal("0")
    end

    it "does not raise for a missing key on a defined dict guarded by is defined" do
      v = {"d" => JSON.parse(%({"k": 1}))} of String => JSON::Any
      sub = Krikri::VarSubstitutor.new(vars: v)
      sub.substitute("{% if d.missing is defined %}1{% else %}0{% endif %}", strict: true).must_equal("0")
    end
  end
end

describe "Krikri::VarSubstitutor strict short-circuit precedence (3449 review)" do
  def precedence_vars
    {
      "t" => JSON::Any.new(true),
      "f" => JSON::Any.new(false),
      "a" => JSON::Any.new(1_i64),
      "b" => JSON::Any.new(1_i64),
    } of String => JSON::Any
  end

  it "fails f and t or missing (and binds tighter than or)" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if f and t or missing %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "renders t or missing and f without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if t or missing and f %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "renders f and missing or t without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if f and missing or t %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "fails t and missing or t" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if t and missing or t %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "fails f or t and missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if f or t and missing %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "renders (f or t) or missing without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if (f or t) or missing %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "renders not (f and missing) without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if not (f and missing) %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "fails not t or missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if not t or missing %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "renders (f) and (missing) without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if (f) and (missing) %}yes{% else %}no{% endif %}", strict: true).must_equal("no")
  end

  it "fails a reached undefined name after an operator before a line break" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if f and t or\nmissing %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "fails a reached undefined name after an operator with no space beside it" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if f and t or(missing) %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  # Jinja parses an `{% if %}` test without inline ifs, so this never reaches
  # `missing` (ansible-core 2.21.6 says the same).
  it "rejects an inline if in a block tag's test" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::VariableSubstitutor::TemplateSyntaxError, /expected token 'end of statement block', got 'if'/) do
      sub.substitute("{% if f and t if f else missing %}yes{% else %}no{% endif %}", strict: true)
    end
  end

  it "renders (a) == (b) where parens do not form one group" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if (a) == (b) %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "renders a == 999 or t or missing without evaluating missing" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if a == 999 or t or missing %}yes{% else %}no{% endif %}", strict: true).must_equal("yes")
  end

  it "renders not ((a == 999 and f and missing) or t) and zzz without evaluating zzz" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    sub.substitute("{% if not ((a == 999 and f and missing) or t) and zzz %}yes{% else %}no{% endif %}", strict: true)
      .must_equal("no")
  end

  it "raises for a test on an undefined name even when a later conjunct is a defined test" do
    sub = Krikri::VarSubstitutor.new(vars: precedence_vars)
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if missing is string and y is defined %}yes{% else %}no{% endif %}", strict: true)
    end
  end
end

describe "Krikri::VarSubstitutor strict short-circuit literal deciders (3449 leftover)" do
  def literal_decider_sub
    Krikri::VarSubstitutor.new(vars: {
      "t" => JSON::Any.new(true),
      "f" => JSON::Any.new(false),
    } of String => JSON::Any)
  end

  it "renders falsy literal and-conjuncts without evaluating missing" do
    sub = literal_decider_sub
    sub.substitute("{% if 0 and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
    sub.substitute("{% if '' and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
    sub.substitute("{% if [] and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
    sub.substitute("{% if {} and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
    sub.substitute("{% if none and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
    sub.substitute("{% if 0.0 and missing %}Y{% else %}N{% endif %}", strict: true).must_equal("N")
  end

  it "renders truthy literal or-conjuncts without evaluating missing" do
    sub = literal_decider_sub
    sub.substitute("{% if 1 or missing %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
    sub.substitute("{% if -1 or missing %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
    sub.substitute("{% if 'x' or missing %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
    sub.substitute("{% if [1] or missing %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
    sub.substitute("{% if true or missing %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
  end

  it "still raises for a reached missing name after a non-deciding literal" do
    sub = literal_decider_sub
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if 0 or missing %}Y{% else %}N{% endif %}", strict: true)
    end
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if true and missing %}Y{% else %}N{% endif %}", strict: true)
    end
    assert_raises_message(Krikri::UndefinedVariableError, /'missing' is undefined/) do
      sub.substitute("{% if [missing] or alsomissing %}Y{% else %}N{% endif %}", strict: true)
    end
  end

  it "renders nested literal deciders without evaluating missing" do
    sub = literal_decider_sub
    sub.substitute("{% if not (0 and missing) %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
    sub.substitute("{% if (1 or missing) and t %}Y{% else %}N{% endif %}", strict: true).must_equal("Y")
  end
end

describe "Krikri::VarSubstitutor.deprecation_site_names? template file (3449 rescue regression)" do
  serial!

  it "returns true for a name present in the current template file" do
    path = PluginSpecHelper.tmp_path("3449-deprecation-site.j2")
    File.write(path, "value is {{ ansible_hostname }}\n")
    Krikri::VarSubstitutor.push_current_template_file(path)
    begin
      Krikri::VarSubstitutor.deprecation_site_names?("ansible_hostname").must_equal(true)
    ensure
      Krikri::VarSubstitutor.pop_current_template_file
    end
  end

  it "returns false for a name absent from the current template file" do
    path = PluginSpecHelper.tmp_path("3449-deprecation-site.j2")
    File.write(path, "value is {{ ansible_hostname }}\n")
    Krikri::VarSubstitutor.push_current_template_file(path)
    begin
      Krikri::VarSubstitutor.deprecation_site_names?("ansible_os_family").must_equal(false)
    ensure
      Krikri::VarSubstitutor.pop_current_template_file
    end
  end

  it "reads the template file once per render" do
    path = PluginSpecHelper.tmp_path("3449-deprecation-site.j2")
    File.write(path, "value is {{ ansible_hostname }}\n")
    Krikri::VarSubstitutor.push_current_template_file(path)
    begin
      Krikri::VarSubstitutor.deprecation_site_names?("ansible_hostname").must_equal(true)
      File.write(path, "value is {{ ansible_os_family }}\n")
      Krikri::VarSubstitutor.deprecation_site_names?("ansible_hostname").must_equal(true)
      Krikri::VarSubstitutor.deprecation_site_names?("ansible_os_family").must_equal(false)
    ensure
      Krikri::VarSubstitutor.pop_current_template_file
    end
  end
end
