require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/krikri_jinja_filters"

private def vars(hash : Hash(String, JSON::Any::Type)) : Hash(String, JSON::Any)
  result = Hash(String, JSON::Any).new
  hash.each { |k, v| result[k] = JSON::Any.new(v) }
  result
end

# Mirrors dgibbs64.netdata's vars/main.yml shape: quoted-argument
# selectattr chains feeding an `is version(...)` compare-to, combined
# with `or` (round 812053).
private def distro_vars(distribution : String, version : String, arch : String) : Hash(String, JSON::Any)
  v = Hash(String, JSON::Any).new
  v["supported_distros"] = JSON.parse(<<-JSON
    [
      {"name": "Debian", "min_version": "12",
       "supported_architectures": "['x86_64', 'i686', 'aarch64', 'armv7l']"},
      {"name": "Ubuntu", "min_version": "20.04",
       "supported_architectures": "['x86_64', 'i686', 'aarch64', 'armv7l']"}
    ]
    JSON
  )
  v["ansible_facts"] = JSON.parse(<<-JSON
    {"distribution": "#{distribution}", "distribution_version": "#{version}",
     "architecture": "#{arch}"}
    JSON
  )
  v
end

private EMPTY_VARS = Hash(String, JSON::Any).new

# One inventory host carrying a gathered `default_ipv4` fact, for the
# `hostvars`-mediated read paths (nl2go.zookeeper's extract-filter shape,
# issue #2273).
private def extract_vars : Hash(String, JSON::Any)
  v = Hash(String, JSON::Any).new
  v["ansible_facts"] = JSON.parse(%({"default_ipv4": {"address": "10.0.0.5"}}))
  v["hostvars"] = JSON.parse(<<-JSON
    {"h1": {"ansible_facts": {"default_ipv4": {"address": "10.0.0.5"}},
            "ansible_default_ipv4": {"address": "10.0.0.5"},
            "inventory_hostname": "h1"}}
    JSON
  )
  v
end

# ansibleguy.linux_bootstrap's own defaults shape (issue #422): a role
# default that computes a dict from another default, carrying a nested
# leaf whose name the caller is expected to pass on the command line.
private def lazy_bootstrap_vars : Hash(String, JSON::Any)
  v = Hash(String, JSON::Any).new
  v["defaults_bo"] = JSON.parse(%({"install_tools": true, "ssh": {"configure": true, "port": "{{ ansible_port }}"}}))
  v["BOOTSTRAP"] = JSON::Any.new("{{ defaults_bo | combine({}, recursive=true) }}")
  v
end

describe Krikri::ConditionalEvaluator do
  serial! # mutates process-global state (ENV / engine settings)

  describe "slice operand in a + chain" do
    it "resolves var[:3] as a string operand of + (idealista.nginx_role luaJIT check)" do
      v = vars({"ver" => "2.1-20200102", "out" => "LuaJIT 2.1.0"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%("LuaJIT " + ver[:3] not in out), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%("LuaJIT " + ver[:3] == "LuaJIT 2.1"), v).must_equal(true)
    end
  end

  describe "equality" do
    it "evaluates == true when values match" do
      v = vars({"foo" => "bar"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(foo == "bar"), v).must_equal(true)
    end

    it "evaluates == false when values differ" do
      v = vars({"foo" => "baz"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(foo == "bar"), v).must_equal(false)
    end

    it "evaluates !=" do
      v = vars({"foo" => "baz"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(foo != "bar"), v).must_equal(true)
    end

    it "answers false for a string variable compared to an integer literal (Python str != int)" do
      # Real Ansible/Jinja2 semantics, live-verified against
      # ansible-playbook (issue #116): Python answers `'9' == 9` False,
      # so `when: dmv == 9` with dmv: "9" must skip the task -
      # arikkert.nrpe's `ansible_facts['distribution_major_version'] ==
      # 9` check. The old numeric-string fallback here answered true
      # and ran tasks Ansible skips.
      v = vars({"dmv" => "9"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("dmv == 9", v).must_equal(false)
    end

    it "answers true for an integer variable compared to the same integer literal" do
      v = vars({"dmv" => 9_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("dmv == 9", v).must_equal(true)
    end

    it "mirrors != across a string and an integer" do
      v = vars({"dmv" => "9"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("dmv != 9", v).must_equal(true)
      v["dmv"] = JSON::Any.new(9_i64)
      Krikri::ConditionalEvaluator.evaluate("dmv != 9", v).must_equal(false)
    end

    it "keeps a trimmed numeric stdout a string so str-vs-str still compares equal" do
      # dev-sec os_hardening's own `(expiry_warndays.stdout | trim) ==
      # '7'`: the trim result is a str in real Jinja, and the old
      # numeric-string fallback existed only to paper over krikri's own
      # render-then-parse round trip re-typing it as Int64. With the
      # typing recovered at that source, the comparison is str-vs-str
      # and stays true without the fallback.
      v = vars({"result" => JSON.parse(%({"stdout": "  7\\n"})).raw} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("result.stdout | trim == '7'", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("result.stdout | trim == 7", v).must_equal(false)
    end

    it "treats a bool operand as Python's int subclass (True == 1)" do
      v = vars({"flag" => true} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("flag == 1", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("flag == 2", v).must_equal(false)
    end
  end

  describe "numeric comparisons" do
    it "evaluates < as less-than" do
      v = vars({"count" => 3_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("count < 5", v).must_equal(true)
    end

    it "evaluates > as greater-than" do
      v = vars({"count" => 3_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("count > 5", v).must_equal(false)
    end

    it "evaluates <= as less-than-or-equal" do
      v = vars({"count" => 5_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("count <= 5", v).must_equal(true)
    end

    it "evaluates >= as greater-than-or-equal" do
      v = vars({"count" => 5_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("count >= 6", v).must_equal(false)
    end

    it "orders two numeric strings lexicographically like Python str-vs-str" do
      # Real ansible fails fogartyp.ora-host's version gate
      # `ansible_distribution_version >= '6.4'` on ubuntu 24.04: Jinja
      # compares two strings by text ('2' < '6'), never numerically
      # (issue #1136) - the old parse-as-number cascade answered True
      # and kept running tasks ansible's assert stops.
      v = vars({"ansible_distribution_version" => "24.04"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(
        "ansible_distribution_version >= '6.4'", v
      ).must_equal(false)
      v["ansible_distribution_version"] = JSON::Any.new("7")
      Krikri::ConditionalEvaluator.evaluate(
        "ansible_distribution_version >= '6.4'", v
      ).must_equal(true)
    end
  end

  describe "arithmetic operators in a bare when:/assert: value" do
    it "evaluates */÷ in a comparison operand, not just inside {{ }} interpolation" do
      # Real bug found benchmarking geerlingguy.swap's own check-size.yml
      # doing its own `stat.size / 1024 / 1024` comparison as a bare
      # when:/assert:-style value: #evaluate_value's own guard for "does
      # this need the full ExpressionEvaluator" checked for `|`, leading
      # `(`, ` - `, and `~`, but not `*`/`/` - even after
      # ExpressionEvaluator itself gained arithmetic support (for `{{ }}`
      # interpolation), a bare `when: n / 2 == 5` still fell through to
      # this module's own much simpler dispatch, which has no arithmetic
      # concept at all, and always evaluated false.
      v = vars({"n" => 10_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("n / 2 == 5", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("n / 2 == 6", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("n * 2 == 20", v).must_equal(true)
    end

    it "evaluates % (modulo) in a comparison operand (issue #967)" do
      # eirikns.apt's first task is an assert whose `that:` list ends in
      # `apt_periodic_update_package_lists % 1 == 0` (and the same modulo
      # gate on three more role defaults). ansible-playbook evaluates it ok;
      # this evaluator's operand guard knew `*`/`/` but not `%`, so the left
      # operand never reached ExpressionEvaluator and the plain lookup
      # failed the whole role with "'apt_periodic_update_package_lists % 1'
      # is undefined" while ansible proceeded through 5 more tasks.
      v = vars({"n" => 4_i64, "days" => 1_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("n % 2 == 0", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("n % 2 == 1", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("days % 1 == 0", v).must_equal(true)
      # Python's floored modulo (`-7 % 3` is 2), not a remainder.
      Krikri::ConditionalEvaluator.evaluate("-7 % 3 == 2", v).must_equal(true)
    end

    it "leaves a quoted `%` alone (it is a string literal, not an operator)" do
      # The `%` routing must not fire from inside quotes: hardening and
      # version-gated roles commonly compare percent-bearing strings
      # (`match('.*%')`, `'50%'`), which ansible-playbook treats as text.
      v = vars({"pct" => "50%"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("pct == '50%'", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("pct is match('.*%')", v).must_equal(true)
    end
  end

  describe "defined-but-null variable vs the bare None literal through default()" do
    # ontic.git (round 601424): its defaults/main.yml defines git_config/
    # git_users as bare YAML nulls (defined, but None - NOT undefined)
    # and every task in tasks/configure.yml is gated on `git_config |
    # default(None) != None`. Ansible's single-argument default()
    # substitutes only for a genuinely UNDEFINED variable, never a
    # defined-but-null one, so the comparison is None vs None and every
    # gated task skips. The generic path rendered the chain to empty
    # text (a null renders as "" outside a container), reparsed that as
    # JSON::Any::String(""), and compared it against the real nil the
    # `None` literal resolves to - exactly backwards.
    it "evaluates `| default(None) != None` false / `== None` true for a defined-null variable" do
      v = vars({"git_config" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("git_config | default(None) != None", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("git_config | default(None) == None", v).must_equal(true)
    end

    it "handles the None literal on either side and the d() shorthand" do
      v = vars({"git_users" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("None != git_users | default(None)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("git_users | d(None) == None", v).must_equal(true)
    end

    it "evaluates `| default(None) != None` true for a defined non-null variable" do
      v = vars({"git_config" => "present"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("git_config | default(None) != None", v).must_equal(true)
    end

    # default() DOES substitute for a genuinely undefined variable - the
    # chain resolves to None either way, so the comparison still answers
    # false (verified against ansible-playbook: `nope |
    # default(None) != None` skips there, no undefined-variable error).
    it "evaluates the same comparison false for a genuinely undefined variable too" do
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) != None", EMPTY_VARS).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) == None", EMPTY_VARS).must_equal(true)
    end

    it "does not substitute default() past a substituted None in a chain" do
      v = EMPTY_VARS
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) | default('fallback') != None", v).must_equal(false)
    end

    # dev-sec.os-hardening (round 901512): `when: sysctl_overwrite |
    # default()` with the role's bare-key `sysctl_overwrite:` null
    # default. Under ansible-core 2.19's strict conditional type check,
    # the defined None passed through default() reaches the check as
    # NoneType - live-verified against ansible-playbook - while
    # this codebase's string-based filter-chain delegation previously
    # stringified that same None to "" (a bare null renders empty text,
    # which #format_value must keep doing for output rendering) and the
    # strict check rejected it as type 'str' instead. A genuinely
    # missing variable still substitutes to the empty string and fails
    # as type 'str', exactly like Ansible.
    it "fails the strict check as NoneType, not str, for a defined-null variable through a bare default()" do
      v = vars({"sysctl_overwrite" => nil} of String => JSON::Any::Type)
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /NoneType/) do
        Krikri::ConditionalEvaluator.evaluate("sysctl_overwrite | default()", v, strict: true)
      end
    end

    it "still fails the strict check as str for a genuinely missing variable through a bare default()" do
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("no_such_var | default()", EMPTY_VARS, strict: true)
      end
    end

    it "is falsy under non-strict when: semantics for the same defined-null chain" do
      v = vars({"sysctl_overwrite" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("sysctl_overwrite | default()", v).must_equal(false)
    end

    it "keeps the boolean-form default(x, true) substituting on a defined null (str, not NoneType)" do
      v = vars({"sysctl_overwrite" => nil} of String => JSON::Any::Type)
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("sysctl_overwrite | default('x', true)", v, strict: true)
      end
    end
  end

  describe "boolean operators" do
    it "evaluates 'and' requiring all parts true" do
      v = vars({"a" => true, "b" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("a and b", v).must_equal(false)
    end

    it "evaluates 'or' requiring any part true" do
      v = vars({"a" => true, "b" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("a or b", v).must_equal(true)
    end

    it "fully unwraps a double-wrapped parenthesized 'and'-joined clause" do
      # condition_to_string wraps each when:-list item in its own
      # "(#{clause})" before AND-joining the list. When the item is
      # ITSELF already parenthesized in the source YAML (a common shape
      # for a multi-line `- ( (a) or (b) )` when:-list item), the joined
      # AND-operand arrives double-wrapped: "((a) or (b))". A single
      # unwrap_outer_parens call only strips one layer, leaving a
      # residual "(a) or (b)" whose `or` sits at paren depth 1, not the
      # depth-0 the top-level or/and splitter looks for - so the whole
      # residual fell through to the truthy-string fallback (any
      # non-empty string reads true) instead of being evaluated as a
      # boolean expression. Found via bodsch.dnsmasq's own "ensure
      # dnsmasq.service.d is present" block: a 4-item when: list whose
      # last item is exactly this shape, with the referenced lists all
      # empty - ansible-core 2.19.4 skips the block, crystal ran it.
      v = Hash(String, JSON::Any).new
      v["d"] = JSON.parse(%q({"unit": {"after": [], "wants": [], "requires": []}}))
      cond = "(d.unit | count > 0) and ((d.unit.after is defined and d.unit.after | count > 0) or " \
             "(d.unit.wants is defined and d.unit.wants | count > 0) or " \
             "(d.unit.requires is defined and d.unit.requires | count > 0))"
      Krikri::ConditionalEvaluator.evaluate(cond, v, strict: true, raise_undefined: true).must_equal(false)
    end

    it "evaluates leading 'not'" do
      v = vars({"a" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("not a", v).must_equal(true)
    end

    it "short-circuits 'not a or b' as (not a) or b, not not(a or b)" do
      # Real bug found benchmarking geerlingguy.helm: "Download helm."
      # gates on `when: not helm_check.stat.exists or "{{ helm_version
      # }}" not in helm_existing_version.stdout`. With the binary not
      # yet installed, `not helm_check.stat.exists` alone is already
      # true, and Ansible's `or` short-circuits there without ever
      # evaluating the second clause (whose own `.stdout` is undefined
      # after a failed_when:false command spawn failure - erroring if
      # actually evaluated). `evaluate` used to check a leading "not "
      # prefix BEFORE splitting on " or "/" and " at all, so it negated
      # the ENTIRE remaining "a or b" as one unit (`not (a or b)`)
      # instead of correctly binding only to the immediate next term -
      # discarding short-circuiting and returning the wrong (and, for
      # the real playbook, erroring-clause-dependent) result.
      v = vars({"a" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not a or "x" in undefined_var.stdout), v).must_equal(true)
    end

    it "parses the zero-space 'not(...)' spelling as negation of the parens" do
      # Real bug found benchmarking redhat_sap.sap_hana_deployment, whose
      # own `when:` uses the compressed zero-space spelling:
      # `not(( sap_hana_deployment_zip_file_name is none ) or
      # (sap_hana_deployment_zip_file_name | trim == ''))` with the var
      # null. ansible-playbook (2.19.x, verified live) skips the
      # task: `is none` is True, the `or` short-circuits True, `not` ->
      # False. Here only the SPACED `not (` spelling was recognized -
      # the `(` of `not(` is glued to the keyword, so no leading-`not`
      # match ever fired, the ` or ` inside the wrapper sat at paren
      # depth 1 (no opener seen before it) so the or-split found
      # nothing, and the whole raw string fell through to the `==`
      # comparison handler, which split it into left operand
      # "not(( ... is none ) or (... | trim" and right operand "''))" -
      # failing the whole task with "''))' is undefined" instead of
      # skipping it. `not(` must negate exactly like `not (`: in real
      # Python/Jinja `not` is a keyword, never a callable, so `not(X)`
      # can only ever be `not (X)`.
      v = vars({"sap_hana_deployment_zip_file_name" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(
        %(not(( sap_hana_deployment_zip_file_name is none ) or (sap_hana_deployment_zip_file_name | trim == ''))),
        v
      ).must_equal(false)
    end

    it "keeps the not(...) parens balanced for the recursion (no not( glued-strip)" do
      # The first cut of the not( fix consumed the `(` together with the
      # keyword, recursing on "x | trim == '')" - a closing paren with
      # no opener - which re-created the exact same class of garbage
      # right-operand ("''')' is undefined") on the simpler real-role
      # shape `not(x | trim == '')`. Only the `not` itself may be
      # stripped; the parens belong to the recursion, which unwraps
      # them via the same outer-paren unwrap the spaced spelling uses.
      v = vars({"x" => "  "} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not(x | trim == '')), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(not(x | trim == '')), vars({"x" => "a"} of String => JSON::Any::Type)).must_equal(true)
    end

    it "evaluates simple no-space not(x is none) like real Python's not (x is none)" do
      # Same zero-space spelling, single paren pair, no boolean inside -
      # ansible-playbook (verified live) skips on a null var. This
      # shape used to slip through to the `is none` type-test shortcut
      # with a garbage var_name ("not(x") and only accidentally
      # evaluated false; it must evaluate false through the real
      # negation path instead.
      v = vars({"x" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not(x is none)), v).must_equal(false)
    end
  end

  describe "bare-variable truthiness" do
    it "treats an empty list/dict as falsy, matching real Python's bool([])/bool({})" do
      # Real bug found in an audit pass following the Crinja Value#
      # truthy? fix (same bug class - empty-container truthiness - in a
      # completely separate, hand-rolled evaluator this codebase also
      # maintains): #evaluate_value's own return union (String | Int64 |
      # Bool | Nil | Array(String)) has no Hash case at all (an empty
      # Hash's own #to_s, "{}", is a non-empty STRING - always truthy)
      # and every Array collapsed to Array(String) with no truthiness
      # case in #evaluate_truthiness's own `case` either (silently
      # falling through to an unconditional `else -> true`). `when:
      # my_list` with `my_list: []` (or `my_dict: {}`) always ran the
      # task.
      v = Hash(String, JSON::Any).new
      v["my_list"] = JSON.parse("[]")
      v["my_dict"] = JSON.parse("{}")
      Krikri::ConditionalEvaluator.evaluate("my_list", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("my_dict", v).must_equal(false)
    end

    it "treats a non-empty list/dict as truthy" do
      v = Hash(String, JSON::Any).new
      v["my_list"] = JSON.parse(%(["a"]))
      v["my_dict"] = JSON.parse(%({"k": "v"}))
      Krikri::ConditionalEvaluator.evaluate("my_list", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("my_dict", v).must_equal(true)
    end

    it "treats an empty list reached via a dotted path as falsy too" do
      v = Hash(String, JSON::Any).new
      v["nested"] = JSON.parse(%({"empty_list": []}))
      Krikri::ConditionalEvaluator.evaluate("nested.empty_list", v).must_equal(false)
    end
  end

  describe "dotted-then-bracket chained access into ansible_facts" do
    it "resolves ansible_facts.memory_mb['swap']['total'] > 0" do
      # Found via geerlingguy.swap's own "Disable swap (if configured)."
      # task: `when: ansible_facts.memory_mb['swap']['total'] > 0` -
      # dotted attribute access into the ansible_facts dict followed by
      # bracket-style nested-key access. Ansible (Jinja2) treats a
      # dict's keys as attributes too, so this resolves; the original
      # failure was a missing `memory_mb` fact (see facts_gatherer_spec),
      # this pins the evaluator side of the same chain so neither half
      # can regress independently.
      v = Hash(String, JSON::Any).new
      v["ansible_facts"] = JSON.parse(%({"memory_mb": {"real": {"total": 15951, "used": 10722, "free": 5229}, "nocache": {"free": 13922}, "swap": {"total": 1024, "free": 1024, "used": 0}}}))
      Krikri::ConditionalEvaluator.evaluate("ansible_facts.memory_mb['swap']['total'] > 0", v).must_equal(true)

      v["ansible_facts"] = JSON.parse(%({"memory_mb": {"real": {"total": 15951}, "nocache": {}, "swap": {"total": 0, "free": 0, "used": 0}}}))
      Krikri::ConditionalEvaluator.evaluate("ansible_facts.memory_mb['swap']['total'] > 0", v).must_equal(false)
    end
  end

  describe "membership ('in')" do
    it "checks substring membership" do
      Krikri::ConditionalEvaluator.evaluate(%("ba" in "bar"), EMPTY_VARS).must_equal(true)
    end

    it "checks 'not in' membership (os_hardening's su-binary gate)" do
      v = Hash(String, JSON::Any).new
      v["os_security_users_allow"] = JSON::Any.new(Array(JSON::Any).new)
      Krikri::ConditionalEvaluator.evaluate(%('change_user' not in os_security_users_allow), v).must_equal(true)
    end

    it "'not in' is false when the list does contain the item" do
      v = Hash(String, JSON::Any).new
      v["os_security_users_allow"] = JSON::Any.new([JSON::Any.new("change_user")])
      Krikri::ConditionalEvaluator.evaluate(%('change_user' not in os_security_users_allow), v).must_equal(false)
    end

    it "keeps a doubled-backslash literal from swallowing the 'not in' operator" do
      # deekayen.meshchat's own defaults-sanity assert (round 5460365):
      # `that:` item `'\\' not in item.value` (a two-backslash Jinja
      # string literal). The quote scanner's naive `text[i-1] != '\\'
      # escape check saw a backslash directly before the CLOSING quote
      # and never left the string, so no depth-0 " not in " was ever
      # found, the whole condition fell through to a bare variable
      # lookup and the task failed with "''\\' not in item.value' is
      # undefined". Real ansible-playbook 2.19.11 passes the assert.
      # The backslash before the close is itself the escaped character
      # (`\\` decodes to one literal backslash), so the quote does
      # close the literal.
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"value": "MeshChat", "key": "pi_zone"}))
      Krikri::ConditionalEvaluator.evaluate("'\\\\' not in item.value", v).must_equal(true)
    end

    it "matches a doubled-backslash literal against a value containing the run" do
      # Same literal, containment-positive: the two-backslash sequence
      # in the value is matched (both engines keep the literal verbatim,
      # verified against ansible-playbook 2.19.11 - `{{ '\\' | length }}`
      # renders 2 there too).
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"value": "a\\\\b"}))
      Krikri::ConditionalEvaluator.evaluate("'\\\\' in item.value", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("'\\\\' not in item.value", v).must_equal(false)
    end

    it "splits 'and' around a doubled-backslash literal operand" do
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"value": "MeshChat", "key": "pi_zone"}))
      Krikri::ConditionalEvaluator.evaluate("'\\\\' not in item.value and item.key == 'pi_zone'", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("'\\\\' not in item.value and item.key == 'nope'", v).must_equal(false)
    end

    it "handles a quoted literal that itself contains the word 'in' as its own word" do
      # Real bug found benchmarking a real geerlingguy.glusterfs 3-node
      # cluster: a hand-written peer-probe task's own idempotency check
      # is `changed_when: "'already in peer list' not in probe2.stdout"`
      # (gluster peer probe prints exactly that phrase for an already-
      # probed peer). evaluate_in's own naive `condition.split(" in ",
      # 2)` isn't quote-aware, so it split at the FIRST " in " it found
      # - the one INSIDE the quoted literal ("already[ in ]peer list") -
      # instead of the real `in` operator further along, producing a
      # nonsensical item/container pair and evaluating changed_when as
      # true on every single run regardless of the actual stdout,
      # breaking idempotency outright for a real multi-node cluster
      # playbook.
      v = Hash(String, JSON::Any).new
      v["probe2"] = JSON.parse(%({"stdout": "already in peer list"}))
      Krikri::ConditionalEvaluator.evaluate(%('already in peer list' not in probe2.stdout), v).must_equal(false)
    end

    it "checks real KEY membership against the `vars` magic dict, not a substring of its serialized dump" do
      # Real bug found via inmotionhosting.monit's own "Remove
      # nonexistent services" task: `item.var_name not in vars` (Ansible's `vars` magic variable, a dict of every variable
      # currently in scope). #evaluate_value's own return union has no
      # Hash case, so a Hash-valued container (like `vars` itself)
      # previously fell through to #json_any_to_value's `else ->
      # value.to_s` branch and got stringified into one big compact-JSON
      # dump, then #evaluate_in's generic `container.includes?(item)`
      # did a raw SUBSTRING search over that text instead of a real key
      # lookup - spuriously true whenever the substring happened to
      # appear ANYWHERE inside another variable's own value. Here
      # `monitored_services` (itself one of the vars) holds the literal
      # string "apache_daemon" nested inside it, even though
      # "apache_daemon" is not itself a variable name - so `'apache_
      # daemon' in vars` substring-matched and came back true, inverting
      # `not in vars` to false.
      v = Hash(String, JSON::Any).new
      v["monitored_services"] = JSON.parse(%([{"var_name": "apache_daemon", "daemon_name": "httpd"}]))
      v["vars"] = JSON::Any.new(v.dup)
      Krikri::ConditionalEvaluator.evaluate(%('apache_daemon' in vars), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%('apache_daemon' not in vars), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('monitored_services' in vars), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('monitored_services' not in vars), v).must_equal(false)
    end

    it "checks membership in a literal numeric list against a real int item" do
      # Real bug found benchmarking openstack.ansible-hardening's own
      # kdump-service check: `failed_when: result.rc not in [0, 3, 4]`.
      # Every array value this evaluator produces (literal or variable)
      # stringifies its elements, but the compared item (a registered
      # command's `.rc`) keeps its real Int64 type - comparing an Int64
      # against String array elements unstringified always came back
      # false, so `rc not in [...]` always evaluated true regardless of
      # the real rc, hard-failing a task Ansible treats as success.
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"rc": 4}))
      Krikri::ConditionalEvaluator.evaluate("result.rc in [0, 3, 4]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("result.rc not in [0, 3, 4]", v).must_equal(false)

      v["result"] = JSON.parse(%({"rc": 7}))
      Krikri::ConditionalEvaluator.evaluate("result.rc in [0, 3, 4]", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("result.rc not in [0, 3, 4]", v).must_equal(true)
    end

    it "matches a float item against an int-valued list element by numeric value" do
      # Real divergence found benchmarking oatakan.windows_powershell_upgrade
      # (pre_flight.yml: `when: powershell_target_version|float not in
      # powershell_target_versions_supported`). Python's `5.0 in [5]` is
      # True (== compares by value); the stringified list held "5", not
      # "5.0", so the bare `when:` path ran the task that Ansible skips.
      # The `{{ }}` path already got this right.
      v = Hash(String, JSON::Any).new
      v["target"] = JSON.parse(%(5))
      Krikri::ConditionalEvaluator.evaluate("target|float in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("target|float not in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(false)

      v["target"] = JSON.parse(%(6))
      Krikri::ConditionalEvaluator.evaluate("target|float not in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(true)
    end

    it "keeps Python's str/number boundary in list membership" do
      # Real bug found benchmarking bodsch.php (round 29883596): its own
      # prepare.yml sanity assert is `php_version | int not in
      # ["7", "8"]` - with the role's default `php_version: "8"` that is
      # `8 not in ["7", "8"]`, which Python answers False (int 8 != str
      # "8"), so the assert PASSES in Ansible. Every element this
      # evaluator stringifies became "8", so the all-strings compare
      # matched the int item by its stringified text and the assert
      # fatally failed, halting the whole role. The typed container
      # path must keep Python's own == semantics: a str element only
      # ever equals a str item, numbers compare across int/float by
      # value, and bool is Python's int subclass.
      v = Hash(String, JSON::Any).new
      v["php_version"] = JSON::Any.new("8")
      Krikri::ConditionalEvaluator.evaluate(%(php_version | int not in ["7", "8"]), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(php_version | int in ["7", "8"]), v).must_equal(false)

      # The mirror shape: a str item never matches a numeric element
      # either (`"80" in [80, 443]` is False in real Jinja2/Python),
      # in a list literal AND in a real variable's typed elements.
      v["str_num"] = JSON::Any.new("80")
      v["ports"] = JSON.parse(%([80, 443]))
      Krikri::ConditionalEvaluator.evaluate(%(str_num not in ports), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(str_num in ports), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(str_num not in [80, 443]), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(str_num in [80, 443]), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(80 in ports), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(80.0 in ports), v).must_equal(true)

      # A str item still matches a str element by text, list or variable.
      v["str_ports"] = JSON.parse(%(["80", "443"]))
      Krikri::ConditionalEvaluator.evaluate(%(str_num in str_ports), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(str_num in ["80", "443"]), v).must_equal(true)

      # Python's bool/int equality survives the typed compare.
      v["one"] = JSON.parse(%(1))
      Krikri::ConditionalEvaluator.evaluate(%(one in [true]), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(one in [false]), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(true in [1]), v).must_equal(true)
    end

    it "resolves a boolean-operator subscript key to its truthy operand's value" do
      # Ansible evaluates `or` inside a subscript as a normal boolean
      # expression whose result is the first truthy operand's own VALUE
      # (`... [ansible_distribution_release or
      # ansible_distribution_major_version] ...` picks the "noble" key
      # in martin-micimo.haproxy's prepare.yml) - the evaluator used to
      # split the whole condition on that ` or `, losing the operand and
      # reporting the lookup as undefined.
      v = Hash(String, JSON::Any).new
      v["vs"] = JSON.parse(%({"Ubuntu": {"noble": {"3-2": {"method": "repo"}}}}))
      v["ansible_distribution"] = JSON.parse(%("Ubuntu"))
      v["ansible_distribution_release"] = JSON.parse(%("noble"))
      v["ansible_distribution_major_version"] = JSON.parse(%("24"))
      condition = "vs[ansible_distribution][ansible_distribution_release or ansible_distribution_major_version][slug] is defined"

      v["slug"] = JSON.parse(%("3-2"))
      Krikri::ConditionalEvaluator.evaluate(condition, v).must_equal(true)

      v["slug"] = JSON.parse(%("9-9"))
      Krikri::ConditionalEvaluator.evaluate(condition, v).must_equal(false)

      # An empty release string is falsy, so the `or` falls through to
      # the major version key.
      v["vs"] = JSON.parse(%({"Ubuntu": {"24": {"3-2": {"method": "repo"}}}}))
      v["ansible_distribution_release"] = JSON.parse(%(""))
      v["slug"] = JSON.parse(%("3-2"))
      Krikri::ConditionalEvaluator.evaluate(condition, v).must_equal(true)
    end

    it "checks membership against a METHOD CALL (not just a bare variable or filter)" do
      # Real bug found benchmarking robertdebock.squid (round 48,
      # krikri-playbook 0.9.389): its own assert.yml has
      # `squid_cache_dir.split(" ")[0] in [ "ufs", "aufs", ... ]` - a
      # Python-style `.split(...)` METHOD call (not a `| split` Jinja
      # filter) followed by indexing. #evaluate_value's
      # ExpressionEvaluator-routing guard only checked for `|`, a
      # leading `(`, ` - `, `~`, `*`, `/` - none of which this
      # expression contains - so it fell through to the naive
      # dotted/indexed-access splitter instead, which has no concept of
      # a parenthesized method call at all and just failed to resolve
      # it (always undefined). `{{ squid_cache_dir.split(" ")[0] }}`
      # alone already rendered correctly (goes through the full
      # ExpressionEvaluator via the {{ }} path) - only the bare,
      # unwrapped `assert: that:`/`when:` condition form was broken.
      v = Hash(String, JSON::Any).new
      v["squid_cache_dir"] = JSON::Any.new("aufs /var/spool/squid 16000 16 256 max-size=8589934592")

      Krikri::ConditionalEvaluator.evaluate(
        %(squid_cache_dir.split(" ")[0] in [ "ufs", "aufs", "diskd", "rock", "null" ]), v
      ).must_equal(true)

      v["squid_cache_dir"] = JSON::Any.new("bogus /var/spool/squid")
      Krikri::ConditionalEvaluator.evaluate(
        %(squid_cache_dir.split(" ")[0] in [ "ufs", "aufs", "diskd", "rock", "null" ]), v
      ).must_equal(false)
    end

    it "hard-errors an UNDEFINED left operand against a plain-string container with Ansible's TypeError message shape" do
      # Open gap closed, from asg1612.gluster round71000 (requeue):
      # `when: "node_1 in hostvars[inventory_hostname]['ansible_nodename']"`
      # with `node_1` never defined by the playbook. Jinja2's `x in
      # y` calls `y.__contains__(x)`; a plain Python str.__contains__
      # requires its argument to itself be a `str`, and Jinja2 defers
      # the undefined raise to force time, so the Undefined marker
      # itself reaches __contains__ and Python raises "'in <string>'
      # requires string as left operand, not UndefinedMarker" -
      # Ansible FAILS the task rather than treating the whole
      # conditional as falsy, and that TypeError is an expression-render
      # failure (RenderExpressionError), so every clause boundary words it
      # "Error rendering expression:" (issue #3229).
      v = Hash(String, JSON::Any).new
      v["inventory_hostname"] = JSON.parse(%("node1"))
      v["hostvars"] = JSON.parse(%({"node1": {"ansible_nodename": "node1"}}))
      assert_raises_message(
        Krikri::RenderExpressionError,
        /'in <string>' requires string as left operand, not UndefinedMarker/
      ) do
        Krikri::ConditionalEvaluator.evaluate(
          %(node_1 in hostvars[inventory_hostname]['ansible_nodename']), v,
          strict: true, raise_undefined: true
        )
      end
    end

    it "classifies every conditional failure class through the one shared wording table" do
      # Each clause boundary (when:, until:, changed_when:/failed_when:,
      # assert: that:, groups:) used to decide these prefixes on its own,
      # which is how the string-container in TypeError landed in only one.
      ex_message = "'in <string>' requires string as left operand, not UndefinedMarker"
      Krikri::ConditionalEvaluator.conditional_failure_detail(
        Krikri::RenderExpressionError.new(ex_message), "node_1 in text"
      ).must_equal("Error rendering expression: #{ex_message}")
      Krikri::ConditionalEvaluator.conditional_failure_detail(
        Krikri::RenderExpressionError.new(ex_message), "{{ node_1 in text }}", render_phase: true
      ).must_equal("Error rendering template: #{ex_message}")
      Krikri::ConditionalEvaluator.conditional_failure_detail(
        Krikri::ConditionalEvaluator::UndefinedVariableError.new("'node_1' is undefined"), "node_1 in text"
      ).must_equal("Error while evaluating conditional: 'node_1' is undefined")
    end

    it "keeps an undefined left operand against a LIST/ARRAY container returning false (no raise)" do
      # Deliberately not over-tightened: real Python list.__contains__
      # compares by equality and returns False for an Undefined marker
      # without raising, and the list path is the much more common
      # shape - it must keep working exactly as before.
      v = Hash(String, JSON::Any).new
      v["os_security_users_allow"] = JSON.parse(%(["change_user"]))
      Krikri::ConditionalEvaluator.evaluate(%(node_1 in os_security_users_allow), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(node_1 not in os_security_users_allow), v).must_equal(true)
    end

    it "keeps the undefined-left-operand string case lenient (unchanged pre-fix behavior) when raise_undefined is off" do
      # changed_when:/failed_when: and other non-strict callers keep
      # their long-standing lenient undefined-operand handling: the
      # undefined LHS resolves to nil, and `nil.to_s` ("" - a substring
      # of everything) makes the membership check come back true,
      # exactly as before this fix.
      v = Hash(String, JSON::Any).new
      v["inventory_hostname"] = JSON.parse(%("node1"))
      v["hostvars"] = JSON.parse(%({"node1": {"ansible_nodename": "node1"}}))
      Krikri::ConditionalEvaluator.evaluate(
        %(node_1 in hostvars[inventory_hostname]['ansible_nodename']), v
      ).must_equal(true)
    end

    it "keeps a DEFINED left operand working against a string container" do
      v = Hash(String, JSON::Any).new
      v["nodename"] = JSON.parse(%("node1.example.com"))
      Krikri::ConditionalEvaluator.evaluate(%("node1" in nodename), v,
        strict: true, raise_undefined: true).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%("node2" in nodename), v,
        strict: true, raise_undefined: true).must_equal(false)
    end
  end

  describe "out-of-line parentheses from list-when ANDing" do
    it "unwraps a fully parenthesized clause (each clause of a list-when)" do
      v = Hash(String, JSON::Any).new
      v["ansible_facts"] = JSON::Any.new({"os_family" => JSON::Any.new("Debian")})
      combined = %((ansible_facts.os_family != 'Suse') and (ansible_facts.os_family != 'Archlinux'))
      Krikri::ConditionalEvaluator.evaluate(combined, v).must_equal(true)
    end

    it "does not unwrap a paren that is not a full wrap (trailing content)" do
      v = vars({"a" => "x"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%((a == "x") and true), v).must_equal(true)
    end
  end

  describe "definedness" do
    it "evaluates 'is defined' true for present variables" do
      v = vars({"foo" => "bar"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("foo is defined", v).must_equal(true)
    end

    it "evaluates 'is not defined' true for missing variables" do
      Krikri::ConditionalEvaluator.evaluate("foo is not defined", EMPTY_VARS).must_equal(true)
    end

    it "evaluates 'is undefined' true for missing and false for present variables" do
      Krikri::ConditionalEvaluator.evaluate("foo is undefined", EMPTY_VARS).must_equal(true)
      v = vars({"foo" => "bar"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("foo is undefined", v).must_equal(false)
    end

    # Issue #3223: mondoolabs.mondoo gates a task on
    # `(ensure_managed_client is not undefined and ensure_managed_client == true)
    # and not ansible_check_mode`. The inverted verdict made the first clause
    # true for an undefined name, reaching `== true` and failing the task
    # instead of short-circuiting; ansible answers `is not undefined` false.
    it "evaluates 'is not undefined' as definedness and short-circuits an undefined later clause" do
      Krikri::ConditionalEvaluator.evaluate("foo is not undefined", EMPTY_VARS).must_equal(false)
      v = vars({"foo" => "bar"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("foo is not undefined", v).must_equal(true)
      condition = "(ensure_managed_client is not undefined and ensure_managed_client == true) and not ansible_check_mode"
      check_vars = vars({"ansible_check_mode" => true} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(condition, check_vars, raise_undefined: true).must_equal(false)
      normal_vars = vars({"ansible_check_mode" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(condition, normal_vars, raise_undefined: true).must_equal(false)
    end

    # hwwilliams.duplicati's own `when: duplicati_release_url_list | list
    # | first is defined` (issue #730): the test applies to the filter
    # chain's RESULT, not to a variable literally named with pipes - the
    # whole chain text was previously looked up as a bare key, never
    # matched, and the task silently skipped where Ansible ran it.
    it "answers 'is defined' on a resolving filter chain (true)" do
      v = Hash(String, JSON::Any).new
      v["urls"] = JSON.parse(%(["https://a/x.rpm", "https://b/y.rpm"]))
      Krikri::ConditionalEvaluator.evaluate("urls | list | first is defined", v).must_equal(true)
    end

    it "answers 'is defined' false for an undefined chain head, without raising" do
      Krikri::ConditionalEvaluator.evaluate("no_such_var | list | first is defined", EMPTY_VARS,
        raise_undefined: true).must_equal(false)
    end

    it "answers 'is defined' false for first of an empty list" do
      v = Hash(String, JSON::Any).new
      v["urls"] = JSON.parse(%([]))
      Krikri::ConditionalEvaluator.evaluate("urls | list | first is defined", v).must_equal(false)
    end

    it "negates filter-chain definedness ('is not defined')" do
      v = Hash(String, JSON::Any).new
      v["urls"] = JSON.parse(%(["https://a/x.rpm"]))
      Krikri::ConditionalEvaluator.evaluate("urls | list | first is not defined", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("no_such_var | list | first is not defined", EMPTY_VARS).must_equal(true)
    end
  end

  describe "registered task result tests (is failed/succeeded/success/changed/skipped)" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `when: not vault_installation is failed` (gating "Get installed
    # Vault version" on the previous task's own success) - entirely
    # unimplemented before, fell through to #evaluate_truthiness (no
    # notion of `is` tests at all), always evaluating the whole "X is
    # failed" text as an undefined variable lookup - always falsy,
    # so `not ... is failed` was always true regardless of the real
    # result, running the version-check command even on a completely
    # fresh host where the previous task had genuinely failed.
    it "reads 'failed' off a registered result" do
      v = Hash(String, JSON::Any).new
      v["check"] = JSON.parse(%({"failed": true, "changed": false}))
      Krikri::ConditionalEvaluator.evaluate("check is failed", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("not check is failed", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("check is not failed", v).must_equal(false)
    end

    it "'succeeded'/'success' are the inverse of 'failed', not a separate stored field" do
      v = Hash(String, JSON::Any).new
      v["check"] = JSON.parse(%({"failed": false, "changed": true}))
      Krikri::ConditionalEvaluator.evaluate("check is succeeded", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("check is success", v).must_equal(true)

      v["check"] = JSON.parse(%({"failed": true}))
      Krikri::ConditionalEvaluator.evaluate("check is succeeded", v).must_equal(false)
    end

    it "reads 'changed'/'skipped' off a registered result" do
      v = Hash(String, JSON::Any).new
      v["check"] = JSON.parse(%({"failed": false, "changed": true}))
      Krikri::ConditionalEvaluator.evaluate("check is changed", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("check is not skipped", v).must_equal(true)
    end

    it "reads the field off a SUBSCRIPTED registered result (looped register's .results[i])" do
      # Stouts.openvpn's "Pack clients" (issue #386) gates on
      # `openvpn_clients_changed.results[index] is changed` - Ansible
      # evaluates a registered-result test on any expression, not just a
      # bare registration name. The old result_field only ever did a flat
      # vars[var_name] lookup, so an expression key always missed and the
      # when: silently answered false: krikri skipped the task (printing
      # two "skipping" lines) where Ansible ran it ("changed"), diverging
      # the per-task result and the PLAY RECAP ok/changed/skipped counters.
      v = Hash(String, JSON::Any).new
      v["reg"] = JSON.parse(%({"results": [{"failed": false, "changed": true}, {"failed": false, "changed": false}]}))
      Krikri::ConditionalEvaluator.evaluate("reg.results[0] is changed", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("reg.results[1] is changed", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("reg.results[0] is not changed", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("reg.results[1] is not changed", v).must_equal(true)
    end

    it "resolves a variable index inside a subscripted registered result" do
      # The role's own spelling is `results[index]` with loop_control's
      # index_var, not a literal integer - the index has to resolve through
      # the same lookup any other computed subscript already does.
      v = Hash(String, JSON::Any).new
      v["reg"] = JSON.parse(%({"results": [{"failed": false, "changed": true}]}))
      v["index"] = JSON::Any.new(0_i64)
      Krikri::ConditionalEvaluator.evaluate("reg.results[index] is changed", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("reg.results[index] is not changed", v).must_equal(false)
    end

    it "reads the field off a FILTER-CHAIN operand (is not changed after default)" do
      # samdoran.caddy's "reload caddy" handler is gated on
      # `service_start | default({}) is not changed` (issue #2209), with
      # `service_start` registered from a task that reported changed under
      # --check. The old result_field treated the whole chain as a variable
      # NAME, found nothing, answered false, and the handler ran where real
      # ansible skips it - diverging the per-task result and the recap
      # counters. Ansible applies the test to the chain's VALUE, so a
      # changed result is still "changed" through default(), which only
      # substitutes for an undefined head.
      v = Hash(String, JSON::Any).new
      v["service_start"] = JSON.parse(%({"failed": false, "changed": true}))
      Krikri::ConditionalEvaluator.evaluate("service_start | default({}) is changed", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("service_start | default({}) is not changed", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("(service_start | default({})) is not changed", v).must_equal(false)

      v["service_start"] = JSON.parse(%({"failed": false, "changed": false}))
      Krikri::ConditionalEvaluator.evaluate("service_start | default({}) is not changed", v).must_equal(true)

      # default({})'s whole purpose: the registering task never ran, so the
      # test sees an empty mapping - not changed, Ansible runs the handler.
      Krikri::ConditionalEvaluator.evaluate("never_ran | default({}) is not changed", EMPTY_VARS).must_equal(true)
    end
  end

  describe "truthiness" do
    it "treats a bare true variable as truthy" do
      v = vars({"flag" => true} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("flag", v).must_equal(true)
    end

    it "treats a bare false variable as falsy" do
      v = vars({"flag" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("flag", v).must_equal(false)
    end

    it "treats an undefined bare variable as falsy" do
      Krikri::ConditionalEvaluator.evaluate("missing", EMPTY_VARS).must_equal(false)
    end

    it "treats a non-empty string as truthy" do
      v = vars({"name" => "x"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("name", v).must_equal(true)
    end

    it "treats an empty string as falsy" do
      v = vars({"name" => ""} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("name", v).must_equal(false)
    end
  end

  # Python's `bool()` of an empty container is False, and both engines keep
  # real Jinja2's types, so a container result has to reach the truthiness
  # decision AS a container. #evaluate_value's own return union carries a
  # list only as Array(String) and a Hash not at all (an empty one becomes
  # the text "{}"), which used to make every empty-container RESULT read
  # truthy - so ikke_t.podman_container_systemd's `when: not
  # (container_image_list | selectattr("image", "defined"))` over a list of
  # image-name strings skipped the task real runs (issue #2409), and the
  # conversion that task does never happened.
  describe "empty container results (Python bool() of an empty list/dict)" do
    it "answers true for `not (list-of-strings | selectattr(...))` (issue #2409)" do
      v = vars({"container_image_list" => JSON.parse(%(["grafana/grafana:latest"])).raw} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(
        "not (container_image_list | selectattr(\"image\", \"defined\"))", v).must_equal(true)
    end

    it "keeps `not (list-of-dicts | selectattr(...))` false when the selection is non-empty" do
      v = vars({"container_image_list" => JSON.parse(%([{"image": "grafana/grafana:latest"}])).raw} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(
        "not (container_image_list | selectattr(\"image\", \"defined\"))", v).must_equal(false)
    end

    it "answers true for an empty list literal under not" do
      Krikri::ConditionalEvaluator.evaluate("not ([])", EMPTY_VARS).must_equal(true)
    end

    it "answers true for an empty dict literal under not" do
      Krikri::ConditionalEvaluator.evaluate("not ({})", EMPTY_VARS).must_equal(true)
    end

    it "answers true for an empty dict from default() under not" do
      Krikri::ConditionalEvaluator.evaluate("not (missing | default({}))", EMPTY_VARS).must_equal(true)
    end

    it "keeps a string-producing filter's \"[]\" text truthy" do
      Krikri::ConditionalEvaluator.evaluate("not ([] | to_json)", EMPTY_VARS).must_equal(false)
    end

    it "tells an empty-dict result apart from a template rendering the text \"{}\"" do
      v = vars({"empty_dict" => JSON.parse("{}").raw} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("not (empty_dict | to_json)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("not (\"{}\")", EMPTY_VARS).must_equal(false)
    end
  end

  describe "dotted variable access" do
    # Regression tests for a real, previously-shipped gap: this bare
    # (non-{{ }}) evaluator only ever did a plain vars.has_key?(expr)
    # lookup, so a when:/until:/changed_when:/failed_when: referencing a
    # dotted result field (the ordinary, unwrapped way Ansible
    # expects when: to be written) silently evaluated to undefined
    # instead of the real value.
    it "resolves a single-level dotted field for equality" do
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"rc": 0}))
      Krikri::ConditionalEvaluator.evaluate("result.rc == 0", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("result.rc != 0", v).must_equal(false)
    end

    it "resolves a two-level (nested) dotted field for truthiness" do
      v = Hash(String, JSON::Any).new
      v["stat_result"] = JSON.parse(%({"stat": {"exists": true}}))
      Krikri::ConditionalEvaluator.evaluate("stat_result.stat.exists", v).must_equal(true)
    end

    it "treats a dotted field resolving to false as falsy" do
      v = Hash(String, JSON::Any).new
      v["stat_result"] = JSON.parse(%({"stat": {"exists": false}}))
      Krikri::ConditionalEvaluator.evaluate("stat_result.stat.exists", v).must_equal(false)
    end

    it "treats a missing dotted field as undefined (falsy), not an error" do
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"rc": 0}))
      Krikri::ConditionalEvaluator.evaluate("result.nonexistent", v).must_equal(false)
    end

    it "does not treat a float literal's decimal point as a dotted variable path" do
      # A float literal like "1.5" also contains a "." - without the
      # to_f64? guard, evaluate_value would split it into ["1", "5"] and,
      # if a variable literally named "1" happened to exist, resolve it as
      # a dotted lookup ("look up variable 1, then its nested field 5")
      # instead of treating "1.5" as the numeric literal it is.
      v = Hash(String, JSON::Any).new
      v["1"] = JSON.parse(%({"5": "unexpected"}))
      Krikri::ConditionalEvaluator.evaluate(%(1.5 == "unexpected"), v).must_equal(false)
    end

    it "still evaluates a plain (non-dotted) variable normally" do
      v = vars({"foo" => "bar"} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(foo == "bar"), v).must_equal(true)
    end
  end

  describe "bracket-indexed variable access with a nested bracket-indexed key" do
    # Real bug found via xanmanning.k3s's own pre_checks.yml:
    # `k3s_service_handler[ansible_facts['service_mgr']] == 'service'`
    # (k3s_service_handler a plain {systemd: systemd, openrc: service}
    # role var). VariableLookup#walk's bracket-suffix handling found the
    # closing `]` via a plain, non-depth-aware `String#index`, so for a
    # key that is itself indexed (`dict[other['key']]`) it stopped at the
    # INNER close bracket and extracted the malformed `other['key'` as
    # the key text - the whole expression then raised "... is undefined"
    # where Ansible resolves it and evaluates the comparison
    # normally. See variable_lookup_spec.cr for the VariableLookup-level
    # regression test; this pins the same shape through the bare when:
    # evaluator that the role actually hits.
    it "resolves dict[other['key']] in a when: comparison" do
      v = Hash(String, JSON::Any).new
      v["k3s_service_handler"] = JSON.parse(%({"systemd": "systemd", "openrc": "service"}))
      v["ansible_facts"] = JSON.parse(%({"service_mgr": "systemd"}))
      Krikri::ConditionalEvaluator.evaluate(
        "k3s_service_handler[ansible_facts['service_mgr']] == 'service'", v
      ).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(
        "k3s_service_handler[ansible_facts['service_mgr']] == 'systemd'", v
      ).must_equal(true)
    end
  end

  describe "filter chains" do
    # Real, previously-shipped bug: this module had no concept of `|` at
    # all, so any condition combining a filter with a comparison (or used
    # bare) evaluated the filter-chain text itself as an undefined
    # variable name - `mylist | length > 0` always evaluated false,
    # regardless of the actual list (see git log's 0.9.58 commit).

    it "evaluates a filter chain combined with a comparison (the originally-reported case)" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b"), JSON::Any.new("c")])
      Krikri::ConditionalEvaluator.evaluate("mylist | length > 0", v).must_equal(true)
    end

    it "evaluates false when the filtered value doesn't satisfy the comparison" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([] of JSON::Any)
      Krikri::ConditionalEvaluator.evaluate("mylist | length > 0", v).must_equal(false)
    end

    it "evaluates a bare filter chain for truthiness (no comparison at all)" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b")])
      Krikri::ConditionalEvaluator.evaluate("mylist | length", v).must_equal(true)

      v["mylist"] = JSON::Any.new([] of JSON::Any)
      Krikri::ConditionalEvaluator.evaluate("mylist | length", v).must_equal(false)
    end

    it "evaluates a filter chain on a dotted (nested) operand" do
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"stdout": "  hello  "}))
      Krikri::ConditionalEvaluator.evaluate(%(result.stdout | trim == "hello"), v).must_equal(true)
    end

    it "evaluates a chained (multi-filter) pipeline as a comparison operand" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([JSON::Any.new("b"), JSON::Any.new("a")])
      Krikri::ConditionalEvaluator.evaluate(%(mylist | sort | join(',') == "a,b"), v).must_equal(true)
    end

    it "combines a filter-chain comparison with and/or without regressing existing operators" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b"), JSON::Any.new("c")])
      Krikri::ConditionalEvaluator.evaluate("mylist | length > 0 and mylist | length == 3", v).must_equal(true)
    end

    it "re-templates a bare variable whose own raw value is still unrendered Jinja before checking truthiness" do
      # Real bug found benchmarking ansible-community.ansible-vault:
      # `vault_enterprise: "{{ lookup('env', 'VAULT_ENTERPRISE') |
      # default(false, true) }}"` used as a bare ternary condition
      # (`'+ent' if vault_enterprise`) elsewhere in the role's own
      # defaults/main.yml. Previously the raw, unrendered template text
      # was treated as a truthy non-empty string regardless of what it
      # actually rendered to.
      v = Hash(String, JSON::Any).new
      v["vault_enterprise"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST') | default(false, true) }}))
      Krikri::ConditionalEvaluator.evaluate("vault_enterprise", v).must_equal(false)

      ENV["CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST"] = "true"
      Krikri::ConditionalEvaluator.evaluate("vault_enterprise", v).must_equal(true)
      ENV.delete("CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST")
    end

    it "answers `is defined` False for a var whose poisoned env lookup left it undefined" do
      # philnewm.houdini (issue #853): the role's credentials probe is
      # `sidefx_client_id is defined` against a defaults/main.yml value
      # of `{{ lookup('env', 'SIDEFX_CLIENT_ID', default=undef()) }}` -
      # ansible-core 2.19 makes the lookup's `default=undef()` option a
      # genuine undefined marker, so the assert FAILS the play when the
      # env vars are absent. The var's key exists in the scope either
      # way, so only the unresolvable-template probe (the strict render
      # of the var's own value) can tell the two apart; previously the
      # env lookup's ignored `default=` kwarg rendered "" and the guard
      # answered True, letting the role sail past the check ansible
      # dies on.
      v = Hash(String, JSON::Any).new
      v["sidefx_client_id"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2', default=undef()) }}))
      Krikri::ConditionalEvaluator.evaluate("sidefx_client_id is defined", v).must_equal(false)

      ENV["CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2"] = "set"
      Krikri::ConditionalEvaluator.evaluate("sidefx_client_id is defined", v).must_equal(true)
      ENV.delete("CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2")
    end

    it "re-templates a bare variable used as a `+`-operand inside an `in` check" do
      # Real bug found benchmarking cloudalchemy.prometheus's own
      # `go_arch: "{{ go_arch_map[ansible_architecture] | default(
      # ansible_architecture) }}"` (role vars/main.yml, not defaults/)
      # used as `('linux-' + go_arch + '.tar.gz') in item` - the fifth
      # (and so far last) independent plain-lookup fallback needing this
      # exact fix. `{{ go_arch }}` alone rendered correctly elsewhere (a
      # different, already-fixed code path), but resolve_plus_operand's
      # own plain-lookup fallback for a bare `+`-operand returned the
      # raw, unrendered template text, so the `in` check against every
      # real checksum-file line always came back false.
      v = Hash(String, JSON::Any).new
      v["go_arch"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST_2') | default('amd64', true) }}))
      v["item"] = JSON::Any.new("prometheus-2.27.0.linux-amd64.tar.gz")
      Krikri::ConditionalEvaluator.evaluate(%(('linux-' + go_arch + '.tar.gz') in item), v).must_equal(true)
    end

    it "concatenates a quoted literal + bare variable (no parens) inside an `in` check" do
      # Real bug found benchmarking wunzeco.consul-template (round
      # 811188): `when: "'v' + consul_template_version in
      # version.stderr.split(' ')"` - no parens around the concat, so
      # #evaluate_value's operator guard never routed it to
      # ExpressionEvaluator (unlike the parenthesized prometheus shape
      # above) and it fell through to the bare variable lookup, which
      # hard-failed the task ("Error while evaluating conditional:
      # ''v' + consul_template_version' is undefined") where
      # Ansible concatenates and evaluates the membership test cleanly.
      # The `{{ }}`-wrapped shape (`{{ 'v' + x }}`) always worked -
      # ExpressionEvaluator's own `+` handling - which is how the bug
      # stayed invisible until a bare `when:` hit the exact shape.
      v = Hash(String, JSON::Any).new
      v["consul_template_version"] = JSON::Any.new("0.19.4")
      v["version"] = JSON.parse(%({"stderr": "consul-template v0.19.4 installed"}))

      Krikri::ConditionalEvaluator.evaluate(
        %('v' + consul_template_version in version.stderr.split(' ')), v,
        strict: true, raise_undefined: true
      ).must_equal(true)

      v["version"] = JSON.parse(%({"stderr": "consul-template 1.2.3 installed"}))
      Krikri::ConditionalEvaluator.evaluate(
        %('v' + consul_template_version in version.stderr.split(' ')), v,
        strict: true, raise_undefined: true
      ).must_equal(false)
    end

    it "concatenates a bare variable + quoted literal (variable-first, no parens)" do
      v = Hash(String, JSON::Any).new
      v["consul_template_version"] = JSON::Any.new("0.19.4")
      v["version"] = JSON.parse(%({"stderr": "0.19.4v installed"}))

      Krikri::ConditionalEvaluator.evaluate(
        %(consul_template_version + 'v' in version.stderr.split(' ')), v,
        strict: true, raise_undefined: true
      ).must_equal(true)
    end

    it "raises on an undefined bare operand of a paren-less `+` concat" do
      # Ansible fatally fails `when: "'v' + no_such_var in ..."`
      # with "'no_such_var' is undefined" (live-verified) - the lenient
      # ExpressionEvaluator delegation must not silently bake the
      # undefined in as "" and skip.
      v = Hash(String, JSON::Any).new
      v["x"] = JSON.parse(%("0.19.4"))
      v["version"] = JSON.parse(%({"stderr": "a b"}))
      assert_raises_message(
        Krikri::ConditionalEvaluator::UndefinedVariableError,
        /'no_such_var' is undefined/
      ) do
        Krikri::ConditionalEvaluator.evaluate(
          %('v' + no_such_var in version.stderr.split(' ')), v,
          strict: true, raise_undefined: true
        )
      end
    end

    it "concatenates a quoted literal + bare variable in a plain `{{ }}` span" do
      # The {{ }}-wrapped shape never shared the bare-when: bug - this
      # pins it so a future guard change can't silently regress either
      # path without the other noticing.
      v = Hash(String, JSON::Any).new
      v["x"] = JSON::Any.new("0.19.4")
      rendered = Krikri::VarSubstitutor.new(vars: v).substitute("{{ 'v' + x }}")
      rendered.must_equal("v0.19.4")
    end

    it "evaluates 'is mapping' / 'is sequence' (plus negations), Jinja2 type tests" do
      # Real bug found benchmarking cloudalchemy.grafana's own defaults-
      # sanity assert: `grafana_security is mapping`. Entirely
      # unimplemented before - fell through to #evaluate_truthiness,
      # which has no notion of `is` tests at all and treated the whole
      # "X is mapping" text as an undefined variable lookup, always
      # false - failing the assert regardless of the variable's real
      # type.
      v = Hash(String, JSON::Any).new
      v["a_dict"] = JSON.parse(%({"http_port": 3000}))
      v["a_list"] = JSON.parse(%([1, 2, 3]))
      v["a_string"] = JSON::Any.new("hello")

      Krikri::ConditionalEvaluator.evaluate("a_dict is mapping", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_list is mapping", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_list is sequence", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_dict is not sequence", v).must_equal(true)
      # A bare String deliberately does NOT match `is sequence` - every
      # real playbook using this pattern means "is this a list", and
      # matching String too (technically valid Python/Jinja2 semantics,
      # since strings are iterable) would make `is not sequence` wrongly
      # reject ordinary string variables.
      Krikri::ConditionalEvaluator.evaluate("a_string is not sequence", v).must_equal(true)
    end

    it "treats an empty-call type test like 'is sequence()' as the bare test (issue #724)" do
      # eagleusb.consul_acl asserts `consul_client_token is sequence()`
      # on an empty list: Jinja2 accepts the empty call, so it is true.
      v = Hash(String, JSON::Any).new
      v["empty_list"] = JSON.parse(%([]))
      v["a_dict"] = JSON.parse(%({"k": 1}))

      Krikri::ConditionalEvaluator.evaluate("empty_list is sequence()", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_dict is sequence()", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_dict is not sequence()", v).must_equal(true)
    end

    it "evaluates 'is boolean' / 'is number' / 'is string' / 'is integer' / 'is float' / 'is iterable', the rest of Jinja2's own type tests" do
      # Real bug found benchmarking robertdebock.bootstrap's own defaults-
      # sanity assert: `bootstrap_wait_for_host is defined and
      # bootstrap_wait_for_host is boolean`. Entirely unimplemented before,
      # same failure mode 'is mapping'/'is sequence' originally had -
      # fell through to #evaluate_truthiness, always false, failing the
      # assert on a real, correctly-typed default (`false`).
      v = Hash(String, JSON::Any).new
      v["a_bool"] = JSON::Any.new(false)
      v["an_int"] = JSON::Any.new(3_i64)
      v["a_float"] = JSON::Any.new(3.5)
      v["a_string"] = JSON::Any.new("hello")
      v["a_list"] = JSON.parse(%([1, 2, 3]))

      Krikri::ConditionalEvaluator.evaluate("a_bool is boolean", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("an_int is boolean", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("an_int is number", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_float is number", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("an_int is integer", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_float is integer", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_float is float", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_string is string", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("an_int is string", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_list is iterable", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_string is iterable", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("an_int is not iterable", v).must_equal(true)
    end

    it "evaluates a type test against a FILTER CHAIN, not just a bare variable" do
      # Real bug found benchmarking robertdebock.java (round 45,
      # krikri-playbook 0.9.388): its own assert.yml has `java_version |
      # int is number` and `java_version | int in [6, 7, ...]` -
      # #matches_type_test?'s var_name-lookup treated the WHOLE
      # "java_version | int" string (filter pipe included) as a literal
      # variable name, doing a bare `vars["java_version | int"]?` hash
      # lookup that obviously never matches any real key - always
      # undefined, always failing the type test regardless of what
      # java_version | int actually evaluates to. Confirmed on a real
      # host: a `{{ java_version | int is number }}` debug interpolation
      # of the exact same text correctly printed "True" (goes through
      # the full expression evaluator), while the identical text inside
      # an assert:'s `that:` list still failed (goes through
      # ConditionalEvaluator directly instead).
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new("19")

      Krikri::ConditionalEvaluator.evaluate("java_version | int is number", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("java_version | int in [6, 7, 8, 9, 10, 11, 12, 13, 17, 19, 20, 21]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("java_version | int in [6, 7, 8]", v).must_equal(false)
    end

    it "evaluates 'is none', Jinja2's None/null test" do
      # Real bug found benchmarking robertdebock.mysql's own defaults-
      # sanity assert: `mysql_bind_address is defined and
      # mysql_bind_address is string and mysql_bind_address is not none`
      # (round 18). Entirely unimplemented before - fell through to
      # #evaluate_truthiness, always false, so `is not none` failed the
      # assert even for a real, correctly-set string default.
      v = Hash(String, JSON::Any).new
      v["a_string"] = JSON::Any.new("127.0.0.1")
      v["a_null"] = JSON::Any.new(nil)

      Krikri::ConditionalEvaluator.evaluate("a_string is none", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_string is not none", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_null is none", v).must_equal(true)
    end

    it "stringifies a null variable as 'None' in 'is match(...)' like Ansible's regex test" do
      # chameleon.docker_service: `service_name:` (null) in defaults, then
      # `when: service_name is not match("[A-Za-z0-9\.\-_]+")` is skipped in
      # Ansible because "None" matches.
      v = Hash(String, JSON::Any).new
      v["service_name"] = JSON::Any.new(nil)
      Krikri::ConditionalEvaluator.evaluate(%(service_name is not match("[A-Za-z0-9\\.\\-_]+")), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(service_name is match("None")), v).must_equal(true)
    end

    it "evaluates 'is match(...)' / 'is search(...)' (plus negations), Jinja2 regex tests" do
      # Real bug found benchmarking geerlingguy.node_exporter's own
      # `when: node_exporter_version is match("latest") or
      # node_exporter_version is not defined` (deciding whether to
      # resolve "latest" to a real GitHub release tag). Entirely
      # unimplemented before - fell through to #evaluate_truthiness,
      # always false - so node_exporter_version stayed the literal
      # string "latest", building a download URL for a release that
      # doesn't exist and failing the download outright.
      v = Hash(String, JSON::Any).new
      v["version"] = JSON::Any.new("latest")
      v["path"] = JSON::Any.new("v1.8.2-rc1")

      # match() anchors at the START only (Python's re.match, not a
      # full-string anchor) - "latest" itself, and any string merely
      # *starting* with "latest", both match.
      Krikri::ConditionalEvaluator.evaluate(%(version is match("latest")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(version is not match("late")), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(version is match("^lat")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(version is match("stable")), v).must_equal(false)

      # search() matches anywhere in the string (Python's re.search).
      Krikri::ConditionalEvaluator.evaluate(%(path is search("\\d+\\.\\d+\\.\\d+")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(path is not search("nomatch")), v).must_equal(true)

      # Real bug found benchmarking bcook254.adguardhome's own
      # `when: __result is failed or __result.stdout is not
      # search(adguardhome_version)` - the pattern argument is a BARE
      # VARIABLE reference, not a quoted literal. The old code ran it
      # through `unquote_literal` alone, which only strips quotes and
      # passes an unquoted word through unchanged as literal text - so
      # the regex became the four literal characters "target_version"
      # instead of the variable's actual value, could never match, and
      # `is not search(...)` was permanently true - reinstalling on
      # every single warm/idempotent rerun.
      v["stdout"] = JSON::Any.new("AdGuardHome, version v0.107.63")
      v["target_version"] = JSON::Any.new("v0.107.63")
      Krikri::ConditionalEvaluator.evaluate(%(stdout is search(target_version)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(stdout is not search(target_version)), v).must_equal(false)
    end

    it "stringifies a list left operand as Python's single-quoted str(list) for is search/match" do
      # Real bug found via a `when: - reg.stdout_lines is not search(item)`
      # loop with a single-char item: Ansible hands the regex test Python's
      # str(list) - `['a', 'b']`, the QUOTE characters included - so
      # `search("'")` finds the quotes; Crystal's Array#to_s produced
      # JSON-ish `["a", "b"]` and the same search missed, skipping work
      # Ansible ran.
      v = Hash(String, JSON::Any).new
      v["lst"] = JSON.parse(%(["hello"]))
      Krikri::ConditionalEvaluator.evaluate(%(lst is search("'")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(lst is not search("'")), v).must_equal(false)
    end

    it "binds the regex tests' pattern kwarg and ignorecase/multiline flags" do
      # RedHatOfficial.rhel9_cis_server_l1's own
      # `socket_file_exists.stdout_lines is search("nftables.socket",
      # multiline=True)`: the whole argument list used to be read as ONE
      # pattern expression, which resolves to "" - and an empty regex
      # matches every string, so the task ran (and failed with "Could not
      # find the requested service nftables.socket") where Ansible skips it.
      v = Hash(String, JSON::Any).new
      v["lines"] = JSON.parse("[]")
      v["blob"] = JSON::Any.new("first\nNFtables.SOCKET\nlast")
      v["multi"] = JSON::Any.new(true)

      Krikri::ConditionalEvaluator.evaluate(%(lines is search("nftables.socket", multiline=True)), v).must_equal(false)

      # ignorecase binds 2nd positionally or by name.
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("nftables.socket", True)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("nftables.socket", ignorecase=True)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("nftables.socket")), v).must_equal(false)

      # multiline moves ^/$ to line boundaries only - Python's re.M still
      # keeps `.` from crossing a newline.
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("^NFtables\\.SOCKET$", multiline=True)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("first.last", multiline=True)), v).must_equal(false)
      # A flag may come from a variable, and `pattern` works as a kwarg
      # without a positional.
      Krikri::ConditionalEvaluator.evaluate(%(blob is search("^NFtables\\.SOCKET$", multiline=multi)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(blob is search(pattern="^NFtables\\.SOCKET$", multiline=True)), v).must_equal(true)

      # Python's re.match anchors at the START of the subject even under
      # re.M, so a match on a mid-string line is not a match.
      Krikri::ConditionalEvaluator.evaluate(%(blob is match("NFtables", True, True)), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(blob is match("first", True, True)), v).must_equal(true)
    end

    it "raises Ansible's test-plugin failure wording for a pattern that fails to compile" do
      # `is search("[")` - an unescaped loop item as the pattern - is a
      # task-failing re.error in Ansible, worded in Python's re module's
      # own terms, not a silent non-match; before this surfaced PCRE2's
      # raw "missing terminating ] for character class" wording instead.
      v = Hash(String, JSON::Any).new
      v["x"] = JSON::Any.new("abc")
      assert_raises_message(
        Krikri::TestPluginError,
        "The test plugin 'ansible.builtin.search' failed: unterminated character set at position 0"
      ) do
        Krikri::ConditionalEvaluator.evaluate(%(x is search("[")), v)
      end
    end

    it "evaluates 'is subset(...)' / 'is superset(...)' / 'is contains(...)' (plus negations)" do
      v = Hash(String, JSON::Any).new
      v["small"] = JSON.parse(%(["a", "b"]))
      v["big"] = JSON.parse(%(["a", "b", "c"]))
      v["items"] = JSON.parse(%(["x", "y", "z"]))

      Krikri::ConditionalEvaluator.evaluate("small is subset(big)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("big is subset(small)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("big is superset(small)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("small is not superset(big)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(items is contains("y")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(items is not contains("q")), v).must_equal(true)
    end

    it "evaluates 'is exists' / 'is file' / 'is directory' / 'is link' / 'is link_exists' against the CONTROLLER's filesystem" do
      file_path = PluginSpecHelper.tmp_path("conditional_path_test.txt")
      dir_path = PluginSpecHelper.tmp_path("conditional_path_test_dir")
      link_path = PluginSpecHelper.tmp_path("conditional_path_test_link")
      File.write(file_path, "content")
      Dir.mkdir_p(dir_path)
      File.delete(link_path) if File.exists?(link_path) || File.symlink?(link_path)
      File.symlink(file_path, link_path)

      v = Hash(String, JSON::Any).new
      v["f"] = JSON::Any.new(file_path)
      v["d"] = JSON::Any.new(dir_path)
      v["l"] = JSON::Any.new(link_path)
      v["missing"] = JSON::Any.new("/no/such/path/at/all")

      Krikri::ConditionalEvaluator.evaluate("f is exists", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("f is file", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("f is not directory", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("d is directory", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("l is link", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("missing is not exists", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("l is link_exists", v).must_equal(true)

      File.delete(link_path)
      File.delete(file_path)
      Dir.delete(dir_path)
    end

    it "evaluates 'is same_file(...)'" do
      path1 = PluginSpecHelper.tmp_path("same_file_a.txt")
      path2 = PluginSpecHelper.tmp_path("same_file_b.txt")
      File.write(path1, "same")
      File.write(path2, "different")

      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new(path1)
      v["b"] = JSON::Any.new(path1)
      v["c"] = JSON::Any.new(path2)

      Krikri::ConditionalEvaluator.evaluate("a is same_file(b)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a is not same_file(c)", v).must_equal(true)

      File.delete(path1)
      File.delete(path2)
    end

    it "evaluates 'is mount' against the CONTROLLER's real mount table" do
      v = Hash(String, JSON::Any).new
      v["root"] = JSON::Any.new("/")
      v["notmount"] = JSON::Any.new("/no/such/mountpoint/at/all")

      Krikri::ConditionalEvaluator.evaluate("root is mount", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("notmount is not mount", v).must_equal(true)
    end

    it "evaluates 'is vault_encrypted' / 'is vaulted_file'" do
      path = PluginSpecHelper.tmp_path("conditional_vault_test.txt")
      encrypted = Krikri::Vault.encrypt("secret", "password123")
      File.write(path, encrypted)

      v = Hash(String, JSON::Any).new
      v["ciphertext"] = JSON::Any.new(encrypted)
      v["plain"] = JSON::Any.new("not encrypted")
      v["path"] = JSON::Any.new(path)

      Krikri::ConditionalEvaluator.evaluate("ciphertext is vault_encrypted", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("plain is not vault_encrypted", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("path is vaulted_file", v).must_equal(true)

      File.delete(path)
    end

    it "evaluates 'is urn'" do
      v = Hash(String, JSON::Any).new
      v["good"] = JSON::Any.new("urn:isbn:0451450523")
      v["bad"] = JSON::Any.new("not-a-urn")

      Krikri::ConditionalEvaluator.evaluate("good is urn", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("bad is not urn", v).must_equal(true)
    end

    it "evaluates 'is started' / 'is finished' / 'is timedout' / 'is reachable' / 'is unreachable' on a registered result dict (int 0/1, not bool)" do
      v = Hash(String, JSON::Any).new
      v["job"] = JSON.parse(%({"started": 1, "finished": 0}))
      v["conn"] = JSON.parse(%({"unreachable": true}))
      v["conn_ok"] = JSON.parse(%({"unreachable": false}))

      Krikri::ConditionalEvaluator.evaluate("job is started", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("job is not finished", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("conn is unreachable", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("conn is not reachable", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("conn_ok is reachable", v).must_equal(true)
    end

    it "evaluates Jinja2 'is [not] <test>' expressions with krikri-jinja" do
      # Real bug found benchmarking robertdebock.nomad's own assert:
      # `nomad_server_bootstrap_expect is not divisibleby 2` (verifying
      # an odd bootstrap_expect count). `divisibleby` (like most of
      # Jinja2's other built-in tests - even, odd, equalto, sameas,
      # escaped, callable...) had no special case anywhere in this
      # module, so the whole condition string fell straight through to
      # #evaluate_truthiness, which has no notion of `is` tests at all -
      # looked up as if "n is not divisibleby 2" were itself a literal
      # variable NAME, always undefined -> nil -> false, regardless of
      # the real divisibility (both an even and an odd operand evaluated
      # identically to false, not just "usually wrong").
      v = Hash(String, JSON::Any).new
      v["odd_n"] = JSON::Any.new(1_i64)
      v["even_n"] = JSON::Any.new(2_i64)

      Krikri::ConditionalEvaluator.evaluate("odd_n is not divisibleby 2", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("even_n is not divisibleby 2", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("even_n is divisibleby 2", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("odd_n is divisibleby 2", v).must_equal(false)
    end

    it "falls back to Crinja for a bare function-call condition (lookup(...), query(...), etc)" do
      # Real bug found benchmarking devsec.hardening.os_hardening's own
      # `when: not lookup('varnames', '^' + item.key + '$')` (looped
      # once per OS-family variable the role loads, deciding whether to
      # skip a set_fact: for a name the user already defined).
      # #evaluate_value has no notion of function-call syntax at all, so
      # a bare `lookup(...)` condition (not wrapped in an `is <test>`,
      # the only other Crinja-delegation trigger this module has) fell
      # through to #evaluate_truthiness, which resolved the condition
      # TEXT as an undefined variable NAME - the lookup call itself was
      # never actually invoked, so both `lookup(...)` and
      # `not lookup(...)` evaluated to the same result regardless of
      # what the lookup actually returned (proof the call wasn't
      # running, not just returning the wrong answer). Left every
      # OS-family package/config variable the role loads (e.g.
      # `auditd_package`) undefined for the rest of the role, failing
      # its very first real task ("Unable to locate package undefined").
      v = Hash(String, JSON::Any).new
      v["my_defined_var"] = JSON::Any.new("hello")

      Krikri::ConditionalEvaluator.evaluate("not lookup('varnames', '^totally_undefined_var$')", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("not lookup('varnames', '^my_defined_var$')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("lookup('varnames', '^totally_undefined_var$')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("lookup('varnames', '^my_defined_var$')", v).must_equal(true)
    end

    it "resolves 'is (not) defined' against a dotted variable path" do
      # Real bug found benchmarking cloudalchemy.grafana's own "Fail
      # when grafana admin user isn't set" task: `grafana_security.
      # admin_user is not defined`. `vars.has_key?(var_name)` (the
      # previous implementation) always returns false for a dotted
      # path, since no literal key containing a "." exists in `vars` -
      # this always evaluated true regardless of whether admin_user was
      # actually set, unconditionally failing the role's own preflight
      # check on every run.
      v = Hash(String, JSON::Any).new
      v["grafana_security"] = JSON.parse(%({"admin_user": "admin"}))

      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_user is defined", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_user is not defined", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_password is not defined", v).must_equal(true)
    end

    it "audit pass: re-templates before checking 'is mapping'/'is sequence'" do
      # Proactive audit (2026-08-11), not found via a real-host round:
      # after finding 5 independent copies of the recursive-re-
      # templating bug across rounds 2-3, grepped every remaining
      # VariableLookup#resolve call site in the engine for the same
      # missing guard. matches_type_test? (is mapping/sequence) was one
      # of them - a variable whose own raw value is itself unrendered
      # Jinja (a role default computed from another default) resolved
      # to a String here, always failing the test regardless of what it
      # actually renders to.
      v = Hash(String, JSON::Any).new
      v["templated_dict"] = JSON::Any.new("{{ real_dict }}")
      v["real_dict"] = JSON.parse(%({"a": 1}))
      Krikri::ConditionalEvaluator.evaluate("templated_dict is mapping", v).must_equal(true)
    end

    it "audit pass: re-templates a dotted lookup's own unrendered value" do
      # Same audit as above - #evaluate_value's dotted-access branch and
      # #resolve_json (used by the `in` operator's left-hand side and
      # filter-chain heads on a dotted path) both lacked the re-render
      # guard the BARE-identifier "Variable lookup" case right below
      # them already had.
      v = Hash(String, JSON::Any).new
      v["outer"] = JSON.parse(%({"inner": "{{ real_val }}"}))
      v["real_val"] = JSON::Any.new("resolved")
      Krikri::ConditionalEvaluator.evaluate("outer.inner == 'resolved'", v).must_equal(true)
    end

    it "treats the \"undefined\" sentinel string as falsy in a bare filter-chain condition" do
      # Real bug found benchmarking robertdebock.mount: `when:
      # mount_requests | regex_search("swap")` (the "Run swapon" handler's
      # own guard) - regex_search's own documented "no match" return is
      # the literal string "undefined" (this codebase's general
      # unresolved-lookup sentinel, not Python's None, but meant to behave
      # the same way in a boolean context). #evaluate_truthiness's String
      # case only special-cased "false"/"False" as falsy - a non-empty,
      # not-literally-"false" string is truthy by the general rule, so a
      # regex_search with no match still fired the handler unconditionally
      # regardless of whether the searched value actually matched.
      v = Hash(String, JSON::Any).new
      v["mount_requests"] = JSON.parse(%([{"path": "/mnt/tmp", "src": "/tmp", "opts": "bind", "fstype": "none"}]))
      Krikri::ConditionalEvaluator.evaluate(%(mount_requests | regex_search("swap")), v).must_equal(false)

      v["mount_requests"] = JSON.parse(%([{"path": "swap", "fstype": "swap"}]))
      Krikri::ConditionalEvaluator.evaluate(%(mount_requests | regex_search("swap")), v).must_equal(true)
    end

    it "compares a dotted-access value piped through | int at Int64 (byte-count) scale correctly" do
      # Real bug found benchmarking robertdebock.diskspace: `item.size_
      # available | int >= kilobytes_available | int` (the role's own
      # disk-space assertion). Two independent Int32-narrowing bugs
      # chained together to always evaluate false regardless of real
      # available space:
      #  1. VariableLookup#format_value's Int64/Int32 case used
      #     `JSON::Any#as_i` (always narrows to Int32), raising
      #     OverflowError for any real byte-scale Int64 - caught
      #     somewhere upstream and surfacing as a wrong (not crashed)
      #     result.
      #  2. The vendored Crinja fork's own `int` filter used `String#
      #     to_i?`/`Int#to_i` (also Int32-narrowing) - a real Int64-scale
      #     numeric STRING (`ansible_facts['mounts'][n].size_available`,
      #     which this codebase's own facts plugin stores as a string)
      #     silently returned the filter's own `default` (0) instead of
      #     the real number, no exception at all.
      # `46429401088` (≈46GB in bytes - a completely normal `size_
      # available` value on any real host) is comfortably past
      # Int32::MAX (~2.1 billion) and triggers both.
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"size_available": "46429401088"}))
      v["kilobytes_available"] = JSON::Any.new("65536")
      Krikri::ConditionalEvaluator.evaluate(
        "item.size_available | int >= kilobytes_available | int", v
      ).must_equal(true)
    end
  end

  describe "strict: true (changed_when:/failed_when: semantics)" do
    # Real bug found benchmarking robertdebock.cve_2024_3094:
    # `failed_when: xz_version.stdout | ansible.builtin.regex_search("5\.6\.(0|1)")`
    # on an unaffected xz version (no regex match, regex_search returns
    # None). Ansible's changed_when:/failed_when: (unlike when:,
    # which freely truthy-converts) require the templated result to
    # already be a real boolean - a None specifically raises "Conditional
    # result (...) was derived from value of type 'NoneType'.
    # Conditionals must have a boolean result." and fails the task,
    # rather than being silently truthy-converted to false. Verified live
    # against ansible-playbook (Rocky 9.6): py failed rc=2, crystal
    # (pre-fix) silently passed rc=0.
    it "raises on a bare filter expression that resolves to None" do
      v = Hash(String, JSON::Any).new
      v["xz_version"] = JSON.parse(%({"stdout": "xz (XZ Utils) 5.2.5"}))
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate(
          %(xz_version.stdout | regex_search("5\\.6\\.(0|1)")), v, strict: true
        )
      end
    end

    it "does not raise for the same expression under when: semantics (strict: false)" do
      v = Hash(String, JSON::Any).new
      v["xz_version"] = JSON.parse(%({"stdout": "xz (XZ Utils) 5.2.5"}))
      Krikri::ConditionalEvaluator.evaluate(
        %(xz_version.stdout | regex_search("5\\.6\\.(0|1)")), v
      ).must_equal(false)
    end

    # Real bug found benchmarking andrewrothstein.docker_engine (0.9.612
    # regression, fixed in 0.9.613): a list-form `when:` clause whose
    # items are plain `x | bool` filter chains. Each item is evaluated as
    # its own bare condition with strict: true - #evaluate_value's filter-
    # chain branch renders it via ExpressionEvaluator (Python-repr text,
    # "True"/"False") and then tried JSON.parse on that text, which isn't
    # valid JSON, so it fell back to wrapping the literal string "True" -
    # the strict check two callers up then raised "Conditional result
    # (True) was derived from value of type 'str'" even though the
    # operand really was boolean. Verified live: ansible-core 2.19.12
    # runs the handler; crystal (pre-fix) hard-failed it.
    it "does not raise for a bare `x | bool` filter chain that resolves to a real boolean" do
      v = Hash(String, JSON::Any).new
      v["docker_engine_manage_service"] = JSON::Any.new("yes")
      Krikri::ConditionalEvaluator.evaluate(
        "docker_engine_manage_service | bool", v, strict: true
      ).must_equal(true)
    end

    # Real bug found benchmarking jdauphant.dns's own "Ensure dns
    # servers are configured in dhclient.conf" task: `when:
    # dns_forced_in_dhclientconf and item.value != ""`, where
    # dns_forced_in_dhclientconf DEFAULTS to a whole-value template
    # (`"{{ansible_os_family == 'Debian' or ansible_os_family ==
    # 'Redhat'}}"`). Ansible's Jinja2-native templating preserves
    # the boolean TYPE all the way through variable storage for a
    # whole-value template like this; this codebase's string-based
    # substitution renders the SAME semantic value as the literal text
    # "True" instead - previously indistinguishable from a genuinely
    # non-boolean string (which Ansible DOES correctly reject
    # under ansible-core 2.19's strict conditional-boolean requirement)
    # and always raised, even for the plain bare-variable idiom (`when:
    # dns_forced_in_dhclientconf` alone), not just combined via `and`.
    # The whole-value template shape above is recovered structurally
    # (templated branch); a STORED plain str "True"/"False" is a genuine
    # str in ansible (block-tag set_fact output, issue #469) and fails.
    it "raises for a bare variable whose stored value is the plain string \"True\"/\"False\"" do
      v = Hash(String, JSON::Any).new
      v["dns_forced_in_dhclientconf"] = JSON::Any.new("True")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(
          "dns_forced_in_dhclientconf", v, strict: true
        )
      end

      v["dns_forced_in_dhclientconf"] = JSON::Any.new("False")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(
          "dns_forced_in_dhclientconf", v, strict: true
        )
      end
    end

    it "does not raise for that same boolean-string variable combined via 'and'" do
      v = Hash(String, JSON::Any).new
      v["dns_forced_in_dhclientconf"] = JSON::Any.new("True")
      Krikri::ConditionalEvaluator.evaluate(
        %(dns_forced_in_dhclientconf and (1 == 1)), v, strict: true
      ).must_equal(true)
    end

    # Issue #1349 (idealista.php_role): real Python/Jinja truthiness of a
    # stored plain "False" string is TRUE (only "" is falsy), so `not`
    # negates it to False and an and/or walk must not stop on it. The
    # "False" here is a block-tag set_fact template's rendered text,
    # which real ansible-core keeps a str - unlike a whole-value
    # `{{ expr }}`, whose native bool type survives storage.
    it "treats a stored plain \"False\" string as truthy under 'not'" do
      v = Hash(String, JSON::Any).new
      v["php_is_installed"] = JSON::Any.new("False")
      Krikri::ConditionalEvaluator.evaluate("not php_is_installed", v, strict: true).must_equal(false)
    end

    it "does not stop an 'or' chain on a false-looking 'not' operand" do
      v = Hash(String, JSON::Any).new
      v["php_reinstall"] = JSON::Any.new(false)
      v["php_is_installed"] = JSON::Any.new("False")
      v["php_new_version"] = JSON::Any.new("True")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(
          "php_reinstall or not php_is_installed or php_new_version", v, strict: true
        )
      end
    end

    it "treats a stored plain \"False\" string as truthy as an 'and' operand" do
      v = Hash(String, JSON::Any).new
      v["php_is_installed"] = JSON::Any.new("False")
      Krikri::ConditionalEvaluator.evaluate(
        "php_is_installed and (1 == 1)", v, strict: true
      ).must_equal(true)
    end

    it "does not raise for a plain non-boolean string operand mid-'and'-chain, only the overall result matters" do
      # Real bug found benchmarking ANXS.postgresql's own `when:
      # postgresql_apt_key_url and postgresql_apt_key_id and
      # postgresql_install_repository` - the first two operands are
      # plain non-boolean strings (a URL and a key ID), perfectly valid
      # `and` operands in real Python/Jinja2 (which use each operand's
      # own truthiness for short-circuiting, never requiring it to
      # already be a bool). The 'and'/'or' branches previously passed
      # the incoming `strict` flag down into EACH operand's own
      # recursive #evaluate call, so evaluating a plain truthy string
      # operand on its own raised "Conditional result (True) was
      # derived from value of type 'str'" - even though the chain's own
      # `parts.all?`/`parts.any?` combinator always yields a genuine
      # Bool for the strict check that actually matters, on the WHOLE
      # when: clause.
      v = Hash(String, JSON::Any).new
      v["postgresql_apt_key_url"] = JSON::Any.new("https://example.com/key.asc")
      v["postgresql_apt_key_id"] = JSON::Any.new("ACCC4CF8")
      v["postgresql_install_repository"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.evaluate(
        "postgresql_apt_key_url and postgresql_apt_key_id and postgresql_install_repository", v, strict: true
      ).must_equal(true)
    end

    it "still raises for a genuinely non-boolean string, unaffected by the True/False carve-out" do
      v = Hash(String, JSON::Any).new
      v["some_string"] = JSON::Any.new("hello")
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("some_string", v, strict: true)
      end
    end

    # Issue #73 (vaibhavpage.ansible_proxify): the "True"/"False"
    # carve-out above exists for the string-ROUND-TRIPPED artifact of a
    # whole-value boolean template, but it also accepted whole-value
    # templates whose EXPRESSION genuinely yields a string - ansible-core
    # 2.19's native typing keeps that string type through variable
    # storage and fails the task ("derived from value of type 'str'"),
    # where this engine coerced the rendered text back to a bool and ran
    # (or skipped) instead. Jinja's `and`/`or` return an OPERAND, never a
    # bool, so `p and 'x'` on a truthy `p` is the string 'x'.
    it "raises for a whole-value template whose expression yields a string ({{ 'True' }})" do
      v = Hash(String, JSON::Any).new
      v["c"] = JSON::Any.new("{{ 'True' }}")
      ex = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("c", v, strict: true, raise_undefined: true)
      end
      ex.message.must_match(/type 'str'/)
    end

    it "raises for a whole-value template ending in a string `and`/`or` operand" do
      v = Hash(String, JSON::Any).new
      v["p"] = JSON::Any.new("http://x")
      v["q"] = JSON::Any.new("")
      v["a"] = JSON::Any.new("{{ p and 'x' }}")
      v["d"] = JSON::Any.new("{{ p or q }}")
      ex = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("a", v, strict: true, raise_undefined: true)
      end
      ex.message.must_match(/type 'str'/)
      ex = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("d", v, strict: true, raise_undefined: true)
      end
      ex.message.must_match(/type 'str'/)
    end

    it "raises for a whole-value `| to_json` template (vaibhavpage.ansible_proxify's proxify_it)" do
      v = Hash(String, JSON::Any).new
      v["proxify_it"] = JSON::Any.new("{{ (proxy_env is defined and proxy_env.http_proxy is defined) | to_json }}")
      ex = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("proxify_it", v, strict: true, raise_undefined: true)
      end
      ex.message.must_match(/type 'str'/)
    end

    it "still passes a whole-value template whose expression yields a REAL bool" do
      v = Hash(String, JSON::Any).new
      v["p"] = JSON::Any.new("http://x")
      v["b"] = JSON::Any.new("{{ p != '' }}")
      v["flag"] = JSON::Any.new(true)
      v["wrapped"] = JSON::Any.new("{{ flag }}")
      Krikri::ConditionalEvaluator.evaluate("b", v, strict: true, raise_undefined: true).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("wrapped", v, strict: true, raise_undefined: true).must_equal(true)
    end

    it "raises when an 'or' chain of all-falsy non-boolean operands returns the LAST one, matching real Python semantics" do
      # Real bug found via stackhpc.systemd_networkd's own `when:
      # systemd_networkd_network or systemd_networkd_link or
      # systemd_networkd_netdev` (three empty-dict defaults, all
      # falsy). Real Python's `or` never coerces to bool - with every
      # operand falsy it returns the LAST operand's own raw value
      # unchanged (here, a dict), and ansible-core 2.19's strict
      # conditional check correctly rejects that as non-boolean. The
      # previous fix for the ANXS.postgresql case (see above) made
      # every 'or'/'and' operand evaluate non-strict UNCONDITIONALLY,
      # which fixed that regression but went too far the other way -
      # it also silently swallowed this genuinely-non-boolean case,
      # always just coercing the whole chain to `false` instead.
      v = Hash(String, JSON::Any).new
      v["a"] = JSON.parse("{}")
      v["b"] = JSON.parse("{}")
      v["c"] = JSON.parse("{}")
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("a or b or c", v, strict: true)
      end
    end

    it "an 'or' chain short-circuiting on a non-boolean operand still raises - ansible-core rejects ANY non-bool type" do
      # The deciding operand for `or` is the first TRUTHY one (`b`, a
      # non-empty dict) - real Python's `or` never even evaluates `c`
      # once it finds one. But ansible-core 2.19's strict conditional
      # check rejects a non-boolean conditional RESULT regardless of
      # its truthiness (a truthy dict is just as invalid as a falsy
      # one) - only `c` is skipped by the short-circuit, not the type
      # check on `b` itself.
      v = Hash(String, JSON::Any).new
      v["a"] = JSON.parse("{}")
      v["b"] = JSON.parse(%({"x": 1}))
      v["c"] = JSON.parse("{}")
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("a or b or c", v, strict: true)
      end
    end

    it "an 'or' chain short-circuits on a TRUTHY boolean operand with no raise, ignoring a later non-boolean" do
      # Same short-circuit, but the deciding operand this time (`b`) IS
      # a real bool - no raise, and `c`'s own dict type never matters
      # since real Python's `or` never reaches it.
      v = Hash(String, JSON::Any).new
      v["a"] = JSON.parse("{}")
      v["b"] = JSON::Any.new(true)
      v["c"] = JSON.parse("{}")
      Krikri::ConditionalEvaluator.evaluate("a or b or c", v, strict: true).must_equal(true)
    end

    it "does not raise for a list-form when: made entirely of `| bool` filter chains" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new("yes")
      v["b"] = JSON::Any.new("1")
      Krikri::ConditionalEvaluator.evaluate(
        "(a | bool) and (b | bool)", v, strict: true
      ).must_equal(true)
    end

    # This used to assert that a MATCH does not raise, on the assumption
    # that a matching regex_search is "boolean-shaped". It is not: the
    # result is the matched STRING, and ansible-core 2.19 rejects any
    # non-boolean conditional result - verified live for both
    # `changed_when:` and `when:` with exactly this filter
    # ("Conditional result (True) was derived from value of type 'str'").
    it "raises for a matching filter too - the result is a string, not a bool" do
      v = Hash(String, JSON::Any).new
      v["xz_version"] = JSON.parse(%({"stdout": "xz (XZ Utils) 5.6.1"}))
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(xz_version.stdout | regex_search("5\\.6\\.(0|1)")), v, strict: true
        )
      end
    end

    it "does not raise for `not` over a None-yielding filter (Python `not` always yields a real bool)" do
      v = Hash(String, JSON::Any).new
      v["xz_version"] = JSON.parse(%({"stdout": "xz (XZ Utils) 5.2.5"}))
      Krikri::ConditionalEvaluator.evaluate(
        %(not xz_version.stdout | regex_search("5\\.6\\.(0|1)")), v, strict: true
      ).must_equal(true)
    end

    # Round 5300002 (kaos2oak.java): `when: lookup('env', 'JAVA_VERSION')
    # is defined and lookup('env', 'JAVA_VERSION')` with the env var
    # unset. Real 2.19.11 aborts the play - Python's `and` leaves the
    # deciding operand's own "" value as the whole condition's result,
    # and the strict boolean type check rejects the str - while this
    # engine rendered the call's truthiness as a bool and silently
    # skipped. Verified live against 2.19.11 on this machine.
    #
    # Round 5310002 re-check: the failing value's lineage is a
    # `lookup('env', X)` result, whose origin real tracks as
    # "<environment variable 'X'>" and names in the error message; the
    # engine's deciding-operand walk reuses the same non-strict evaluation
    # short-circuiting already performs, so it finds that origin without
    # touching the boolean verdict.
    it "raises for an `X is defined and lookup(...)` chain whose deciding operand is a raw string" do
      ENV.delete("CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /Conditional result \(False\) was derived from value of type 'str' at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          "lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST') is defined and lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST')",
          Hash(String, JSON::Any).new, strict: true
        )
      end
    end

    it "raises for a bare lookup call whose resolved value is a string without an origin clause" do
      v = Hash(String, JSON::Any).new
      v["kaos_java_version"] = JSON::Any.new("hello")
      # `lookup('vars', ...)` values carry real's positional source origin
      # (`<playbook>:line:col`, live-verified round 5310002 among the
      # non-env probes) which this engine never tracks, so the wording
      # stays origin-less rather than naming a wrong lineage.
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str'\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(lookup('vars', 'kaos_java_version')), v, strict: true
        )
      end
    end

    it "does not raise for a bare lookup call resolving to a real boolean" do
      v = Hash(String, JSON::Any).new
      v["kaos_install_java"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.evaluate(
        "kaos_install_java is defined and lookup('vars', 'kaos_install_java')", v, strict: true
      ).must_equal(true)
    end

    it "keeps bare-call truthiness for lenient callers (no raise without strict)" do
      v = Hash(String, JSON::Any).new
      v["kaos_java_version"] = JSON::Any.new("hello")
      Krikri::ConditionalEvaluator.evaluate(
        %(lookup('vars', 'kaos_java_version')), v
      ).must_equal(true)
      v["kaos_java_version"] = JSON::Any.new("")
      Krikri::ConditionalEvaluator.evaluate(
        %(lookup('vars', 'kaos_java_version')), v
      ).must_equal(false)
    end

    # Round 5310002 live-verified matrix: the three shapes whose deciding
    # value real attributes to `lookup('env', X)` all name
    # "<environment variable 'X'>" (single-quoted arg name inside the
    # tagged origin, even when the condition wrote the arg double-quoted):
    #   bare call / `or`-chain deciding operand / ternary branch.
    # The non-env probes (`vars`, `file`, `pipe`) all carry a positional
    # <playbook>:line:col origin instead, never named here. This repo
    # greps clean for the pinned name, so `lookup('env', ...)`
    # deterministically returns "".
    it "names the tracked env origin for the bare env lookup itself" do
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str' at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST')),
          Hash(String, JSON::Any).new, strict: true
        )
      end
    end

    it "keeps the env origin for a double-quoted arg spelling" do
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(lookup("env", "CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST")),
          Hash(String, JSON::Any).new, strict: true
        )
      end
    end

    it "follows real's short-circuit `or` to the env lookup operand's origin" do
      v = Hash(String, JSON::Any).new
      v["kaos_java_version"] = JSON::Any.new("")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str' at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(kaos_java_version or lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST')),
          v, strict: true
        )
      end
    end

    it "stays origin-less when the env arg is not a string literal" do
      v = Hash(String, JSON::Any).new
      v["kaos_env_name"] = JSON::Any.new("CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str'\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(lookup('env', kaos_env_name)), v, strict: true
        )
      end
    end
  end

  # Round 170 (2026-08-23): found via buluma.auditd's assert.yml. A bare
  # ternary (`X if COND else Y`) previously fell all the way through to
  # comparison-operator/truthiness handling since nothing recognized the
  # `if`/`else` syntax - a `<`/`==`/etc. inside the `X` branch got
  # misparsed as a top-level comparison spanning the WHOLE ternary
  # string, and even the branch-free `true if true else false` was wrong
  # (read as a bare-variable-name truthiness lookup on the literal text).
  describe "ternary (conditional) expressions" do
    it "evaluates the trivial true/false literal case" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate("true if true else false", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("false if true else true", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("true if false else false", v).must_equal(false)
    end

    it "preserves structured variables when rendering ternary branches" do
      v = Hash(String, JSON::Any).new
      v["items"] = JSON.parse("[1, 2, 3]")
      v["enabled"] = JSON::Any.new(true)
      v["config"] = JSON.parse(%({"enabled": true}))

      Krikri::ConditionalEvaluator.evaluate("items if enabled else []", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("config if config.enabled else {}", v).must_equal(true)
    end

    it "does not misparse a comparison inside the true-branch as a top-level comparison" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate("1 < 2 if true else true", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("1 > 2 if true else true", v).must_equal(false)
    end

    it "matches buluma.auditd's real assert.yml expression" do
      v = Hash(String, JSON::Any).new
      v["auditd_admin_space_left"] = JSON::Any.new(50_i64)
      v["auditd_space_left"] = JSON::Any.new("75")
      Krikri::ConditionalEvaluator.evaluate(
        %((auditd_admin_space_left | int < auditd_space_left | int) if (auditd_space_left | string is not match(".*%")) else true), v
      ).must_equal(true)
    end

    it "respects Jinja precedence when the branches contain and/or" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate("true and false if true else true and true", v).must_equal(false)
    end

    it "leaves a ternary nested inside parens for the recursive outer-paren unwrap" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate("true and (false if true else true)", v).must_equal(false)
    end

    # Same strict-boolean rule as every other final verdict, verified
    # live against 2.19.11: `when: lookup('env', 'JAVA_VERSION') if true
    # else false` (empty env result) fails the task with the exact str
    # wording - the ternary's raw branch VALUE is the condition's result,
    # not a rendered bool.
    it "raises under strict for a ternary whose deciding branch value is a string without an origin clause" do
      v = Hash(String, JSON::Any).new
      v["kaos_java_version"] = JSON::Any.new("hello")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str'\. Conditionals/) do
        Krikri::ConditionalEvaluator.evaluate(
          "lookup('vars', 'kaos_java_version') if true else false", v, strict: true
        )
      end
    end

    # Round 5310002, live-verified: the ternary branch real picks is the
    # condition's own value, so a `lookup('env', 'X')` branch keeps the
    # same tagged env lineage origin the bare shape already names.
    it "names the tracked env origin when the chosen ternary branch is the env lookup" do
      env = Hash(String, JSON::Any).new
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str' at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"/) do
        Krikri::ConditionalEvaluator.evaluate(
          "lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST') if true else false", env, strict: true
        )
      end
    end

    it "names the tracked env origin when the chosen ternary branch is the else-arm env lookup" do
      env = Hash(String, JSON::Any).new
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /derived from value of type 'str' at "<environment variable 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST'>"/) do
        Krikri::ConditionalEvaluator.evaluate(
          "false if false else lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_STR_CALL_TEST')", env, strict: true
        )
      end
    end

    it "passes a ternary whose deciding branch value is a real boolean unchanged" do
      v = Hash(String, JSON::Any).new
      v["kaos_install_java"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.evaluate(
        "lookup('vars', 'kaos_install_java') if true else false", v, strict: true
      ).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(
        "lookup('vars', 'kaos_install_java') if false else false", v, strict: true
      ).must_equal(false)
    end
  end

  describe "raise_undefined: true (task-level when: strict-undefined semantics)" do
    # Round 172 (buluma.git_tag, Rocky 9.6): `when: git_remote != '' and
    # git_remote != None` with git_remote genuinely undefined (no
    # default, never set anywhere). Ansible raises ("'git_remote'
    # is undefined") and fails the task; the pre-fix lenient evaluator
    # resolved both comparisons anyway (nil != '' -> true, nil != None
    # -> false) and evaluated the whole `and` as false, silently
    # skipping instead of failing.
    it "raises for a genuinely undefined bare variable reached through a comparison" do
      v = Hash(String, JSON::Any).new
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate(
          "git_remote != '' and git_remote != None", v, raise_undefined: true
        )
      end
    end

    it "does not raise for the same condition under when:'s normal lenient default (raise_undefined: false)" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate(
        "git_remote != '' and git_remote != None", v
      ).must_equal(false)
    end

    it "does not raise once the variable is actually defined" do
      v = Hash(String, JSON::Any).new
      v["git_remote"] = JSON::Any.new("origin")
      Krikri::ConditionalEvaluator.evaluate(
        "git_remote != '' and git_remote != None", v, raise_undefined: true
      ).must_equal(true)
    end

    it "does not raise for the Python/Jinja None literal itself, only for a real undefined variable" do
      v = Hash(String, JSON::Any).new
      v["myvar"] = JSON::Any.new(nil)
      Krikri::ConditionalEvaluator.evaluate("myvar == None", v, raise_undefined: true).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("myvar == none", v, raise_undefined: true).must_equal(true)
    end

    it "raises for a genuinely undefined variable reached through bare truthiness" do
      v = Hash(String, JSON::Any).new
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("totally_undefined_var", v, raise_undefined: true)
      end
    end

    it "raises for a genuinely undefined dotted path whose root is also undefined" do
      v = Hash(String, JSON::Any).new
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("some_result.stdout == 'x'", v, raise_undefined: true)
      end
    end

    it "reports a missing dict attribute the way Ansible does, not as a plain undefined" do
      # cloudalchemy.pushgateway's own `changed_when` references `.diff`
      # on a module result dict that has none. ansible-core 2.19
      # raises "object of type 'dict' has no attribute 'diff'" (verified
      # live) - naming the dict, not the whole path, is what tells the
      # role author the variable itself resolved fine.
      v = Hash(String, JSON::Any).new
      v["res"] = JSON::Any.new({"rc" => JSON::Any.new(0_i64)})
      ex = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("res.diff", v, strict: true, raise_undefined: true)
      end
      ex.message.must_equal("object of type 'dict' has no attribute 'diff'")
    end

    it "still says \"is undefined\" when the dotted path's root is itself missing" do
      v = Hash(String, JSON::Any).new
      v["other"] = JSON::Any.new({"rc" => JSON::Any.new(0_i64)})
      ex = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("res.diff", v, strict: true, raise_undefined: true)
      end
      # Real ansible-core 2.19.11 names the chain's ROOT variable
      # ("'nope' is undefined" for a bare `nope.x` condition, live-verified
      # strict-undefined matrix) - never the whole dotted expression.
      ex.message.must_equal("'res' is undefined")
    end

    it "does NOT raise when the undefined operand goes through a filter/default() - still lenient by design" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate(
        "git_remote | default('') != ''", v, raise_undefined: true
      ).must_equal(false)
    end

    it "short-circuits 'or' so an undefined second operand never raises when the first is already true" do
      v = Hash(String, JSON::Any).new
      v["already_true"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.evaluate(
        "already_true or totally_undefined_var", v, raise_undefined: true
      ).must_equal(true)
    end

    it "short-circuits 'and' so an undefined second operand never raises when the first is already false" do
      v = Hash(String, JSON::Any).new
      v["already_false"] = JSON::Any.new(false)
      Krikri::ConditionalEvaluator.evaluate(
        "already_false and totally_undefined_var", v, raise_undefined: true
      ).must_equal(false)
    end

    it "still evaluates 'is defined' on the undefined variable itself without raising" do
      v = Hash(String, JSON::Any).new
      Krikri::ConditionalEvaluator.evaluate(
        "totally_undefined_var is not defined", v, raise_undefined: true
      ).must_equal(true)
    end
  end

  describe "bare float literal in a comparison" do
    # Real bug found benchmarking buluma.p10k (0.9.615): `when:
    # zsh_version.stdout | float < 5.1`. #evaluate_value had a case for
    # bare INT literals ("3") but none for a bare float literal ("5.1") -
    # it fell through to the plain variable-lookup branch, found no var
    # literally named "5.1", and raised "'5.1' is undefined" under
    # raise_undefined (task-level when: strictness) even though
    # Ansible evaluates the comparison fine.
    it "does not raise 'is undefined' for a bare float literal operand" do
      v = Hash(String, JSON::Any).new
      v["zsh_version"] = JSON.parse(%({"stdout": "4.9"}))
      Krikri::ConditionalEvaluator.evaluate(
        "zsh_version.stdout | float < 5.1", v, raise_undefined: true
      ).must_equal(true)
    end

    it "compares floats numerically, not lexicographically, on both sides of '<'" do
      v = Hash(String, JSON::Any).new
      v["zsh_version"] = JSON.parse(%({"stdout": "10.2"}))
      # Lexicographic "10.2" <=> "5.1" would wrongly say 10.2 < 5.1 (the
      # '1' < '5' first-character comparison) - #compare_values needs a
      # real numeric float fallback once the int64 attempt fails for both
      # sides, not just for the literal-recognition fix above.
      Krikri::ConditionalEvaluator.evaluate(
        "zsh_version.stdout | float < 5.1", v, raise_undefined: true
      ).must_equal(false)
    end
  end

  describe "`| length` on a native number in a when: (srsp.oracle-java)" do
    # Real bug found benchmarking wcm_io_devops.aem_cms (via its nested
    # dep srsp.oracle-java) against ansible-core 2.19.4: the role's
    # `when: java_version > 8 and java_subversion | length == 0`, where
    # set_fact preserved `java_latest_subversion[13]` (a YAML float,
    # 0.1) as a native float. Ansible FAILS the task there ("object
    # of type '_AnsibleTaggedFloat' has no len()"), ending the play with
    # ok=8/skipped=7/failed=1; krikri's hand-rolled FilterEngine took
    # the decimal string repr's length (3), so the condition evaluated
    # False and the play kept going for ~40 more tasks before dying on
    # a phantom downstream error (ok=15/skipped=41/failed=1). The
    # string-branch of the float filter (the zsh_version specs above)
    # is unaffected.
    it "fails the condition on a float operand, like real Python's len()" do
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new(13_i64)
      v["java_subversion"] = JSON::Any.new(0.1)
      assert_raises_message(Exception, "no len()") do
        Krikri::ConditionalEvaluator.evaluate(
          "java_version > 8 and java_subversion | length == 0", v
        )
      end
    end

    it "still answers a string operand's length normally" do
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new(13_i64)
      v["java_subversion"] = JSON::Any.new("0.1")
      Krikri::ConditionalEvaluator.evaluate(
        "java_version > 8 and java_subversion | length > 0", v
      ).must_equal(true)
    end

    # Ansible's yaml loader tags every scalar a yaml document carries, so the
    # number the role read from defaults/main.yml reports its tagged subclass
    # (live-verified vs 2.21.6; #2093 compared the whole transcript byte for
    # byte, and the untagged 'float' krikri printed was the only difference).
    it "names a yaml-sourced float by its tagged subclass" do
      v = Hash(String, JSON::Any).new
      v["java_subversion"] = JSON::Any.new(0.1)
      assert_raises_message(Exception, "object of type '_AnsibleTaggedFloat' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("java_subversion | length == 0", v)
      end
    end

    it "names a yaml-sourced int by its tagged subclass" do
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new(13_i64)
      assert_raises_message(Exception, "object of type '_AnsibleTaggedInt' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("java_version | length == 0", v)
      end
    end

    it "keeps a literal number untagged, as Jinja builds a plain Python int/float" do
      v = Hash(String, JSON::Any).new
      assert_raises_message(Exception, "object of type 'float' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("2.5 | length == 0", v)
      end
    end
  end

  describe "round 189 regressions" do
    it "evaluates a YAML folded-scalar condition with embedded newlines from more-indented continuation lines" do
      # mrlesmithjr.network-tweaks: `(a is defined and\n  a) and (item.set is\n  #   defined and\n    item.set)` - real newlines in the condition string silently
      # evaluated FALSE for every loop item before the whitespace
      # normalizer; Ansible (real Python parser) runs them.
      v = vars({"a" => true} of String => JSON::Any::Type)
      condition = "(a is defined and\n              a) and\n              (b is defined and\n                b)"
      v2 = vars({"a" => true, "b" => true} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(condition, v2).must_equal(true)
      v3 = vars({"a" => true, "b" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(condition, v3).must_equal(false)
      # untouched single-space conditions still work
      Krikri::ConditionalEvaluator.evaluate("a is defined and a", v).must_equal(true)
    end

    it "treats a regex_search no-match as None for `is not none` (filter chain over a registered result)" do
      # buluma.cve_2024_3094: `(xz_version.stdout | regex_search("5\\.6\\.(0|1)")) is not none`
      # must be FALSE when the regex does not match - the old "undefined"
      # sentinel string made it TRUE and failed a succeeding task.
      v = vars({"a" => true} of String => JSON::Any::Type)
      v["xz_version"] = JSON::Any.new({"stdout" => JSON::Any.new("xz (XZ Utils) 5.2.5\nliblzma 5.2.5")})
      Krikri::ConditionalEvaluator.evaluate(
        %(xz_version.stdout | ansible.builtin.regex_search("5\\.6\\.(0|1)") is not none), v
      ).must_equal(false)
      # and TRUE when it does match
      v_hit = vars({"a" => true} of String => JSON::Any::Type)
      v_hit["xz_version"] = JSON::Any.new({"stdout" => JSON::Any.new("xz (XZ Utils) 5.6.0")})
      Krikri::ConditionalEvaluator.evaluate(
        %(xz_version.stdout | ansible.builtin.regex_search("5\\.6\\.(0|1)") is not none), v_hit
      ).must_equal(true)
    end

    it "re-renders a MULTI-span templated variable (two separate {{ }} spans, not one whole-string span) before comparing" do
      # Found via ome.ice (nvidia.enroot dependency)'s own real-host
      # confirm round: `enroot_version_string: "{{ enroot_version }}-{{
      # enroot_release }}"` (two spans with a literal "-" between them,
      # not one whole-string "{{ ... }}" span). rerender_if_templated's
      # own single-span fast path checked only "starts with {{ and ends
      # with }}" - true here too, since the WHOLE string still starts
      # with "{{" and ends with "}}" even with a second span inside -
      # then naively sliced off just the first/last 2 characters
      # (`raw[2..-3]`), leaving the literal "-{{"/"}}-" text in the
      # "expression" handed to ExpressionEvaluator - unparseable, so
      # `!= enroot_version_string` always read the right side as
      # something other than "3.2.0-1", regardless of the real values.
      v = vars({
        "enroot_version" => "3.2.0",
        "enroot_release" => "1",
      } of String => JSON::Any::Type)
      v["enroot_version_string"] = JSON::Any.new("{{ enroot_version }}-{{ enroot_release }}")
      v["actual_version"] = JSON::Any.new("3.2.0-1")

      Krikri::ConditionalEvaluator.evaluate("actual_version != enroot_version_string", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("actual_version == enroot_version_string", v).must_equal(true)
    end

    it "'is boolean' on a re-rendered variable recovers a real Python bool, not the string \"False\"" do
      # Found via sscheib.openwrt_bootstrap's own vars/main.yml:
      # `_bts_install_full_python: "{{ bts_install_full_python |
      # default(_def_bts_install_full_python) }}"` (a real Python bool
      # default, `_def_bts_install_full_python: false`). Every
      # `rerender_if_templated`-shaped helper across this codebase
      # (re-rendering a variable whose own raw value is itself
      # unrendered Jinja) previously did `(JSON.parse(rendered) rescue
      # nil) || JSON::Any.new(rendered)` - for a real Python bool this
      # ALWAYS falls to the rescue branch (JSON.parse("False") raises,
      # JSON requires lowercase "false"), wrapping the STRING "False"
      # instead of recovering the real boolean - so `_bts_install_full_
      # python is boolean` always failed regardless of the real
      # (correct) underlying value. Krikri.parse_json_or_python_literal
      # (variable_substitutor.cr) now recognizes Python's own True/
      # False/None spellings too.
      v = {
        "_def_bts_install_full_python" => JSON::Any.new(false),
      } of String => JSON::Any
      v["_bts_install_full_python"] = JSON::Any.new("{{ bts_install_full_python | default(_def_bts_install_full_python) }}")

      Krikri::ConditionalEvaluator.evaluate("_bts_install_full_python is boolean", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("_bts_install_full_python is not boolean", v).must_equal(false)
    end
  end

  it "resolves bare `omit` to VariableSubstitutor's OMIT_SENTINEL instead of raising 'undefined'" do
    # Real bug found via oasis_roles.rhsm's own `when: rhsm_username !=
    # omit or rhsm_activationkey != omit` (the standard "was this
    # optional param actually given" idiom, both vars themselves
    # defaulting to `"{{ omit }}"`) - Ansible always has `omit`
    # defined as a magic bareword; this evaluator had no case for it at
    # all, raising "'omit' is undefined" and failing the whole task
    # instead of just evaluating the comparison.
    v = {} of String => JSON::Any
    Krikri::ConditionalEvaluator.evaluate("omit == omit", v).must_equal(true)

    v["rhsm_username"] = JSON::Any.new(Krikri::OMIT_SENTINEL)
    Krikri::ConditionalEvaluator.evaluate("rhsm_username != omit", v).must_equal(false)

    v["rhsm_username"] = JSON::Any.new("realvalue")
    Krikri::ConditionalEvaluator.evaluate("rhsm_username != omit", v).must_equal(true)
  end

  # Round 72000 (crazikPL.logging): `when: (("'rsyslog_elks' in
  # group_names") or rsyslog_use_remote)` - the inner operand is a
  # legacy-style double-quoted STRING LITERAL (the old-docs anti-pattern)
  # whose own content merely happens to read like an `in` test. Real
  # Python's `or` short-circuits to that non-empty (truthy) string
  # unchanged - never evaluating `rsyslog_use_remote` at all - and
  # ansible-core 2.19's strict conditional check then rejects the whole
  # `when:` ("Conditional result (True) was derived from value of type
  # 'str'"). This engine instead re-evaluated the literal's own TEXT as a
  # live boolean expression (real group membership), landing on a
  # different, silently-wrong answer depending on group membership and on
  # whether the second operand was even defined.
  describe "quoted string literal operand in or/and short-circuit (legacy double-quoted when:)" do
    private def crazik_condition
      %((("'rsyslog_elks' in group_names") or rsyslog_use_remote))
    end

    it "raises with Ansible's 'str' message when 'rsyslog_elks' is NOT in group_names" do
      v = Hash(String, JSON::Any).new
      v["group_names"] = JSON.parse(%(["web", "db"]))
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /Conditional result \(True\) was derived from value of type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(crazik_condition, v, strict: true)
      end
    end

    it "raises identically when 'rsyslog_elks' IS in group_names - Ansible never gets to group membership" do
      v = Hash(String, JSON::Any).new
      v["group_names"] = JSON.parse(%(["rsyslog_elks", "web"]))
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /Conditional result \(True\) was derived from value of type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(crazik_condition, v, strict: true)
      end
    end

    it "raises the same 'str' error even when the second operand is undefined - the short-circuit never reaches it" do
      v = Hash(String, JSON::Any).new
      v["group_names"] = JSON.parse(%(["web"]))
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(crazik_condition, v, strict: true, raise_undefined: true)
      end
    end

    it "relaxes to the literal's Python truthiness under ANSIBLE_ALLOW_BROKEN_CONDITIONALS" do
      ENV["ANSIBLE_ALLOW_BROKEN_CONDITIONALS"] = "true"
      Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
      v = Hash(String, JSON::Any).new
      v["group_names"] = JSON.parse(%(["web"]))
      begin
        Krikri::ConditionalEvaluator.evaluate(crazik_condition, v, strict: true).must_equal(true)
      ensure
        ENV.delete("ANSIBLE_ALLOW_BROKEN_CONDITIONALS")
        Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
      end
    end

    it "treats an 'and' with a falsy first operand normally (literal never decides)" do
      v = Hash(String, JSON::Any).new
      v["flag"] = JSON::Any.new(false)
      Krikri::ConditionalEvaluator.evaluate(
        %(flag and ("'rsyslog_elks' in group_names")), v, strict: true
      ).must_equal(false)
    end

    it "raises when the deciding 'and' operand is itself a quoted string literal" do
      v = Hash(String, JSON::Any).new
      v["flag"] = JSON::Any.new(true)
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(
          %(flag and ("'rsyslog_elks' in group_names")), v, strict: true
        )
      end
    end

    it "still evaluates a NORMAL when: condition correctly - no regression to common conditionals" do
      v = Hash(String, JSON::Any).new
      v["group_names"] = JSON.parse(%(["rsyslog_elks", "web"]))
      v["rsyslog_use_remote"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.evaluate(
        "rsyslog_elks in group_names or rsyslog_use_remote", v, strict: true
      ).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(
        "'rsyslog_elks' in group_names", v, strict: true
      ).must_equal(true)
      v["rsyslog_use_remote"] = JSON::Any.new(false)
      Krikri::ConditionalEvaluator.evaluate(
        "'other' in group_names or rsyslog_use_remote", v, strict: true
      ).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(
        "(x == 1) and (y == 2)", v, strict: true
      ).must_equal(false)
    end
  end

  # 0.9.1267: the type tests' operand resolver (`is string` and friends)
  # had no parenthesized-expression path at all - `(("'x' in mylist" or
  # false) is string` looked up a variable literally named
  # "(...or false)", found none, and answered false, where
  # ansible-core 2.19.11 short-circuits the parenthesized or to the
  # truthy string literal itself and `is string` sees that STRING
  # (live-verified). Found while building synthetic_batch_bench.yml's
  # Jinja edge-case section.
  describe "parenthesized or-operand under a type test (0.9.1267)" do
    it "sees the short-circuited string literal as a string" do
      v = Hash(String, JSON::Any).new
      v["bench_users"] = JSON.parse(%(["webhead", "dbatch"]))
      Krikri::ConditionalEvaluator.evaluate(
        %((("'absentword' in bench_users" or false) is string)), v, strict: true
      ).must_equal(true)
    end

    it "sees the falsy-or side as a boolean, not a string" do
      v = Hash(String, JSON::Any).new
      v["bench_users"] = JSON.parse(%(["webhead", "dbatch"]))
      Krikri::ConditionalEvaluator.evaluate(
        %((("'absentword' in bench_users" or false) is boolean)), v, strict: true
      ).must_equal(false)
    end
  end

  # Issue #2899: a clause that is ENTIRELY one quoted string literal is a
  # Jinja constant, so the expression's own value is that str - and
  # ansible-core 2.19+ type-checks the FINAL value of every conditional,
  # literal or not (live-verified vs 2.21.6: `when: "'a'"` aborts the play
  # with "Conditional result (True) was derived from value of type 'str'",
  # and `when: "''"` with the (False) spelling). The literal fast path
  # used to answer its truthiness before the strict gate ever ran.
  describe "whole-clause quoted string literal under strict (issue #2899)" do
    it "raises for a non-empty literal instead of running the task" do
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /Conditional result \(True\) was derived from value of type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(%q('a'), EMPTY_VARS, strict: true)
      end
    end

    it "raises the (False) spelling for an empty literal instead of skipping" do
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError,
        /Conditional result \(False\) was derived from value of type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate(%q(''), EMPTY_VARS, strict: true)
      end
    end

    it "still answers the literal's truthiness for a non-strict caller" do
      Krikri::ConditionalEvaluator.evaluate(%q('a'), EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%q(''), EMPTY_VARS).must_equal(false)
    end

    it "leaves a `not` over the literal alone - the sub-expression is not the clause's result" do
      Krikri::ConditionalEvaluator.evaluate(%q(not 'a'), EMPTY_VARS, strict: true).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%q(not ''), EMPTY_VARS, strict: true).must_equal(true)
    end

    it "leaves a literal inside a comparison alone - the result is a real bool" do
      Krikri::ConditionalEvaluator.evaluate(%q('a' == 'a'), EMPTY_VARS, strict: true).must_equal(true)
    end

    it "relaxes to the literal's truthiness under ANSIBLE_ALLOW_BROKEN_CONDITIONALS" do
      ENV["ANSIBLE_ALLOW_BROKEN_CONDITIONALS"] = "true"
      Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
      begin
        Krikri::ConditionalEvaluator.evaluate(%q('a'), EMPTY_VARS, strict: true).must_equal(true)
        Krikri::ConditionalEvaluator.evaluate(%q(''), EMPTY_VARS, strict: true).must_equal(false)
      ensure
        ENV.delete("ANSIBLE_ALLOW_BROKEN_CONDITIONALS")
        Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
      end
    end
  end

  # Round 82024 regression cover (inmotionhosting.php_fpm): a var whose
  # OWN VALUE is still unrendered Jinja bottoming out at a name set
  # nowhere (`site_errorlog: "/home/{{ system_user }}/logs/x.log"` with
  # no system_user anywhere). Ansible's recursive re-templating
  # renders that value strictly during a `when:` conditional, failing
  # with the INNERMOST missing name; krikri's lenient re-render baked
  # the "undefined" sentinel into the string and the conditional
  # silently answered falsy.
  describe "nested-undefined variable value under raise_undefined (round 82024)" do
    it "raises with the innermost name when a filter chain renders the value" do
      v = Hash(String, JSON::Any).new
      v["site_errorlog"] = JSON::Any.new("/home/{{ system_user }}/logs/site.error.log")
      assert_raises_message(Krikri::ConditionalEvaluator::UndefinedVariableError, /'system_user' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate(
          "site_errorlog | length > 0", v, raise_undefined: true
        )
      end
    end

    it "raises with the innermost name on a bare truthiness check" do
      v = Hash(String, JSON::Any).new
      v["site_errorlog"] = JSON::Any.new("/home/{{ system_user }}/logs/site.error.log")
      assert_raises_message(Krikri::ConditionalEvaluator::UndefinedVariableError, /'system_user' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate("site_errorlog", v, raise_undefined: true)
      end
    end

    it "still tolerates the nested undefined under a tolerant first filter" do
      v = Hash(String, JSON::Any).new
      v["site_errorlog"] = JSON::Any.new("/home/{{ system_user }}/logs/site.error.log")
      Krikri::ConditionalEvaluator.evaluate(
        "site_errorlog | default('x') | length > 0", v, raise_undefined: true
      ).must_equal(true)
    end

    it "stays lenient when no strict task-condition caller asks" do
      v = Hash(String, JSON::Any).new
      v["site_errorlog"] = JSON::Any.new("/home/{{ system_user }}/logs/site.error.log")
      Krikri::ConditionalEvaluator.evaluate(
        "site_errorlog | length > 0", v
      ).must_equal(false)
    end
  end

  # ansibleguy.linux_bootstrap (issue #422) gates its tasks on keys of a
  # role default that is itself a template computing a dict
  # (`BOOTSTRAP: "{{ defaults_bo | combine(...) }}"`, whose nested
  # `ssh.port: "{{ ansible_port }}"` leaf names a variable the caller is
  # expected to pass with -e). Live-verified against ansible-core 2.19.11:
  # a `when:` reads ONE key of that lazy container, so an UNTOUCHED
  # sibling's undefined reference never surfaces - while the condition
  # that DOES read the sibling, and the one that serializes the whole
  # container, both fail with the innermost missing name.
  describe "untouched undefined sibling leaf under a when: (issue #422)" do
    it "evaluates a key access without failing on the untouched sibling" do
      Krikri::ConditionalEvaluator.evaluate(
        "BOOTSTRAP.install_tools", lazy_bootstrap_vars, strict: true, raise_undefined: true
      ).must_equal(true)
    end

    it "evaluates a nested key access without failing on the untouched sibling" do
      Krikri::ConditionalEvaluator.evaluate(
        "BOOTSTRAP.ssh.configure", lazy_bootstrap_vars, strict: true, raise_undefined: true
      ).must_equal(true)
    end

    it "raises with the innermost name when the condition reads the leaf" do
      # The raise arrives from the strict-undefined probe's evaluation of the
      # condition (the leaf is an undefined value at its access point).
      assert_raises_message(Krikri::ConditionalEvaluator::UndefinedVariableError, /'ansible_port' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate(
          "BOOTSTRAP.ssh.port | int > 0", lazy_bootstrap_vars, strict: true, raise_undefined: true
        )
      end
    end

    it "raises when the condition serializes the whole container" do
      assert_raises_message(Krikri::UndefinedVariableError, /'ansible_port' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate(
          "BOOTSTRAP | to_json | length > 0", lazy_bootstrap_vars, strict: true, raise_undefined: true
        )
      end
    end
  end

  # The `is version(...)` handler used to capture its two call arguments
  # with a naive non-greedy `(.+?),(.+?)` regex, which cut at the FIRST
  # comma anywhere - including one inside a quoted string or a nested
  # filter call's argument list. dgibbs64.netdata (round 812053) gates a
  # set_fact on a compare-to that is itself a whole selectattr chain with
  # quoted arguments, and the truncated compare-to
  # (`... | selectattr("name"`) hard-failed as "No filter named
  # 'selectattr(\"name\"'." where ansible-playbook evaluates the
  # condition fine (verified live against ansible-core: supported
  # distro/version/arch -> skip, old version -> run).
  describe "is version() with commas inside its own arguments (round 812053)" do
    it "parses double-quoted selectattr args inside a version test" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(<<-COND, v
          supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | list | length == 0 or
          ansible_facts['distribution_version'] is version(supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | map(attribute="min_version") | first, "<")
        COND
      ).must_equal(false)
    end

    it "parses single-quoted selectattr args inside a version test" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(<<-COND, v
          supported_distros | selectattr('name', 'equalto', ansible_facts['distribution']) | list | length == 0 or
          ansible_facts['distribution_version'] is version(supported_distros | selectattr('name', 'equalto', ansible_facts['distribution']) | map(attribute='min_version') | first, "<")
        COND
      ).must_equal(false)
    end

    it "evaluates the full real-role boolean shape true for an old version" do
      v = distro_vars("Ubuntu", "18.04", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(<<-COND, v
          supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | list | length == 0 or
          ansible_facts['distribution_version'] is version(supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | map(attribute="min_version") | first, "<") or
          ansible_facts['architecture'] not in (supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | map(attribute="supported_architectures", default=[]) | first)
        COND
      ).must_equal(true)
    end

    it "evaluates the full real-role boolean shape false for a supported host" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(<<-COND, v
          supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | list | length == 0 or
          ansible_facts['distribution_version'] is version(supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | map(attribute="min_version") | first, "<") or
          ansible_facts['architecture'] not in (supported_distros | selectattr("name", "equalto", ansible_facts['distribution']) | map(attribute="supported_architectures", default=[]) | first)
        COND
      ).must_equal(false)
    end

    it "still evaluates a plain literal-argument version test" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(
        "ansible_facts['distribution_version'] is version('11', '>')", v
      ).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(
        "ansible_facts['distribution_version'] is version('12', '<')", v
      ).must_equal(false)
    end
  end

  # nl2go.zookeeper's `zookeeper_members` default reads a gathered fact
  # through the extract FILTER (`groups['all'] | map('extract', hostvars,
  # 'ansible_default_ipv4')`), not through a `hostvars[...]` subscript, so
  # the fact name is a filter argument the subscript walk never reached -
  # while real ansible reads the tagged value there and warns (issue
  # #2273, live-verified against 2.21.6: the block is Origin'd at the
  # default's own line, when the value first renders).
  describe "hostvars reads through the extract filter (issue #2273)" do
    it "names the fact map('extract', hostvars, <key>) reads" do
      Krikri::ConditionalEvaluator.hostvars_fact_reads(
        %(groups['all'] | map('extract', hostvars, 'ansible_default_ipv4') | map(attribute='address') | list),
        extract_vars
      ).must_equal(["ansible_default_ipv4"])
    end

    it "names only the first, tagged key of a list-spelled path" do
      Krikri::ConditionalEvaluator.hostvars_fact_reads(
        %(groups['all'] | map('extract', hostvars, ['ansible_default_ipv4', 'address']) | list),
        extract_vars
      ).must_equal(["ansible_default_ipv4"])
    end

    it "names the fact a direct `x | extract(hostvars, <key>)` reads" do
      Krikri::ConditionalEvaluator.hostvars_fact_reads(
        %(inventory_hostname | extract(hostvars, 'ansible_default_ipv4')),
        extract_vars
      ).must_equal(["ansible_default_ipv4"])
    end

    it "stays silent for a key that injects no tagged fact, and for the bare host entry" do
      Krikri::ConditionalEvaluator.hostvars_fact_reads(
        %(groups['all'] | map('extract', hostvars, 'inventory_hostname') | list),
        extract_vars
      ).must_be_empty
      Krikri::ConditionalEvaluator.hostvars_fact_reads(
        %(groups['all'] | map('extract', hostvars) | list),
        extract_vars
      ).must_be_empty
    end
  end

  describe "literal operands of is-tests (issue #2928)" do
    it "evaluates a quoted string literal across the type and defined tests" do
      Krikri::ConditionalEvaluator.evaluate("'a' is string", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("'a' is not string", EMPTY_VARS).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("'a' is defined", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("'a' is iterable", EMPTY_VARS).must_equal(true)
    end

    it "evaluates numeric, none and boolean literals across type and defined tests" do
      Krikri::ConditionalEvaluator.evaluate("1 is defined", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("1 is number", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("1.5 is float", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("none is none", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("true is boolean", EMPTY_VARS).must_equal(true)
    end

    it "takes a list or dict literal only when one bracket pair encloses it" do
      Krikri::ConditionalEvaluator.evaluate("[1, 2] is sequence", EMPTY_VARS).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{'a': ']'} is mapping", EMPTY_VARS).must_equal(true)
      # The test binds to `[2]` alone, so real fails the concatenation (#2963).
      assert_raises(Krikri::RenderExpressionError) do
        Krikri::ConditionalEvaluator.evaluate("[1] + [2] is sequence", EMPTY_VARS)
      end
    end

    it "keeps variable-reference operands answered from the variables" do
      vars = {"x" => JSON::Any.new("a")}
      Krikri::ConditionalEvaluator.evaluate("x is string", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("x is defined", vars).must_equal(true)
    end
  end

  describe "block-tag templates with zero output nodes (issue #2991)" do
    it "raises as NoneType when a block-only template's false branch renders nothing" do
      v = {"pkg" => JSON::Any.new("{% if pkg_mgr == 'apt' %}{{ 'python3-apt' }}{% else %}{% endif %}")}
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'NoneType'/) do
        Krikri::ConditionalEvaluator.evaluate("pkg", v, strict: true)
      end
    end

    it "raises as NoneType for a statement-only template without any {{ }} span" do
      v = {"flag" => JSON::Any.new("{% if false %}yes{% endif %}")}
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'NoneType'/) do
        Krikri::ConditionalEvaluator.evaluate("flag", v, strict: true)
      end
    end

    it "still raises as str when the block template renders non-empty text" do
      v = {"flag" => JSON::Any.new("{% if true %}yes{% endif %}")}
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("flag", v, strict: true)
      end
    end
  end

  describe "top-level boolean chain splitting (issue #2998)" do
    it "keeps an operator nested in parentheses inside its operand" do
      Krikri::ConditionalEvaluator.split_boolean_chain("(a or b) and c").must_equal({false, ["(a or b)", "c"]})
    end

    it "returns nil for a chain that mixes both operators at top level" do
      Krikri::ConditionalEvaluator.split_boolean_chain("a and b or c").must_be_nil
    end

    it "ignores operators inside quotes" do
      Krikri::ConditionalEvaluator.split_boolean_chain("['a', 'b and c']").must_be_nil
    end

    it "reports the operator for a plain top-level chain" do
      Krikri::ConditionalEvaluator.split_boolean_chain("a or b or c").must_equal({true, ["a", "b", "c"]})
    end
  end

  describe "embedded template constant reachability (issue #2972)" do
    it "skips a quoted template constant behind a satisfied or operand" do
      v = vars({"rc" => 3_i64} of String => JSON::Any::Type)
      condition = %(rc > 0 or "<str>{{ solr_version }}</str>" not in content)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(false)
    end

    it "reaches the constant when the or operand falls through" do
      v = vars({"rc" => 0_i64, "content" => "x"} of String => JSON::Any::Type)
      condition = %(rc > 0 or "<str name=\\"lucene\\">{{ solr_version }}</str>" not in content)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(true)
    end

    it "skips a constant behind a false and operand and reaches it behind a true one" do
      v = vars({"ready" => false, "content" => "x"} of String => JSON::Any::Type)
      condition = %(ready and "{{ other }}" not in content)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(false)
      v["ready"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(true)
    end

    it "follows only the selected ternary arm" do
      v = vars({"flag" => false} of String => JSON::Any::Type)
      condition = %("{{ other }}" == "aa" if flag else false)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(false)
      v["flag"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(true)
    end

    it "does not let a leading not swallow a following or chain" do
      v = vars({"exists" => false, "checksum" => "abc"} of String => JSON::Any::Type)
      condition = "(not exists or (checksum != \"{{ ovf_zip_md5 }}\"))"
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(false)
      v["exists"] = JSON::Any.new(true)
      Krikri::ConditionalEvaluator.reaches_embedded_template_constant?(condition, v).must_equal(true)
    end
  end
end
