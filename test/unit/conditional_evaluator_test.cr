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
# with `or`.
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

# The distro/version/arch gate dgibbs64.netdata builds from
# supported_distros, with the quote style and trailing arch clause its
# callers vary.
private def distro_version_condition(quote : Char = '"', with_arch : Bool = false) : String
  q = quote.to_s
  cond = "supported_distros | selectattr(#{q}name#{q}, #{q}equalto#{q}, ansible_facts['distribution']) | list | length == 0 or\n" \
         "ansible_facts['distribution_version'] is version(supported_distros | selectattr(#{q}name#{q}, #{q}equalto#{q}, ansible_facts['distribution']) | map(attribute=#{q}min_version#{q}) | first, \"<\")"
  if with_arch
    cond += " or\n" \
            "ansible_facts['architecture'] not in (supported_distros | selectattr(#{q}name#{q}, #{q}equalto#{q}, ansible_facts['distribution']) | map(attribute=#{q}supported_architectures#{q}, default=[]) | first)"
  end
  cond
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
      # Python answers `'9' == 9` False (issue #116), so
      # `when: dmv == 9` with dmv: "9" skips the task.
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
      # `trim` yields a str in real Jinja: str-vs-str compares equal
      # and str-vs-int does not (dev-sec os_hardening's
      # `(expiry_warndays.stdout | trim) == '7'`).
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
      # Jinja compares two strings by text, never numerically
      # (issue #1136): Ubuntu's "24.04" is < "6.4".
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
      # A bare when:/assert: operand with `*`/`/` routes through the
      # full ExpressionEvaluator, like `|`, `(`, ` - `, and `~`
      # (geerlingguy.swap's stat.size arithmetic).
      v = vars({"n" => 10_i64} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate("n / 2 == 5", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("n / 2 == 6", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("n * 2 == 20", v).must_equal(true)
    end

    it "evaluates % (modulo) in a comparison operand (issue #967)" do
      # `%` routes to ExpressionEvaluator too, with Python's floored
      # modulo (issue #967).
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
    # ontic.git defines git_config/git_users as bare YAML nulls (defined,
    # not undefined) and gates on `git_config | default(None) != None`:
    # default() does not substitute for a defined null, so None == None
    # and every gated task skips.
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

    # default() does substitute for a genuinely undefined variable: the
    # chain resolves to None and the comparison stays false.
    it "evaluates the same comparison false for a genuinely undefined variable too" do
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) != None", EMPTY_VARS).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) == None", EMPTY_VARS).must_equal(true)
    end

    it "does not substitute default() past a substituted None in a chain" do
      v = EMPTY_VARS
      Krikri::ConditionalEvaluator.evaluate("nope_var | default(None) | default('fallback') != None", v).must_equal(false)
    end

    # `when: sysctl_overwrite | default()` with a bare-key null default
    # reaches the strict check as NoneType; a genuinely missing variable
    # still fails as type 'str' (dev-sec.os-hardening).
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
      # condition_to_string wraps each when:-list item in its own parens,
      # so a pre-parenthesized item arrives double-wrapped. Every outer
      # wrapper must be unwrapped before the top-level or/and split can
      # see the item's own operator.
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
      # `not` binds tighter than `or`/`and`, matching Python:
      # `not a or b` is `(not a) or b` (geerlingguy.helm's helm download
      # gate).
      v = vars({"a" => false} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not a or "x" in undefined_var.stdout), v).must_equal(true)
    end

    it "parses the zero-space 'not(...)' spelling as negation of the parens" do
      # Python's `not` is a keyword, never a callable, so zero-space
      # `not(X)` negates exactly like `not (X)` (redhat_sap's
      # sap_hana_deployment gate).
      v = vars({"sap_hana_deployment_zip_file_name" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(
        %(not(( sap_hana_deployment_zip_file_name is none ) or (sap_hana_deployment_zip_file_name | trim == ''))),
        v
      ).must_equal(false)
    end

    it "keeps the not(...) parens balanced for the recursion (no not( glued-strip)" do
      # Strip only the `not`; the parens belong to the recursive call,
      # which unwraps them like the spaced spelling.
      v = vars({"x" => "  "} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not(x | trim == '')), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(not(x | trim == '')), vars({"x" => "a"} of String => JSON::Any::Type)).must_equal(true)
    end

    it "evaluates simple no-space not(x is none) like real Python's not (x is none)" do
      # Zero-space `not(...)` with no boolean inside still goes through
      # the real negation path, not the `is none` shortcut.
      v = vars({"x" => nil} of String => JSON::Any::Type)
      Krikri::ConditionalEvaluator.evaluate(%(not(x is none)), v).must_equal(false)
    end
  end

  describe "bare-variable truthiness" do
    it "treats an empty list/dict as falsy, matching real Python's bool([])/bool({})" do
      # Python's bool([]) and bool({}) are False, so a bare `when:` on
      # an empty list/dict is falsy.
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
      # Dotted attribute access into ansible_facts followed by bracket
      # nested-key access (geerlingguy.swap's swap-total check).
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
      # `'\\'` is a two-backslash Jinja literal: the backslash before
      # the closing quote is itself escaped, so the quote closes the
      # string (deekayen.meshchat's defaults-sanity assert).
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"value": "MeshChat", "key": "pi_zone"}))
      Krikri::ConditionalEvaluator.evaluate("'\\\\' not in item.value", v).must_equal(true)
    end

    it "matches a doubled-backslash literal against a value containing the run" do
      # Both engines keep `'\\'` verbatim (length 2), so it matches a
      # value containing the two-backslash run.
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
      # `in` splitting is quote-aware: the word inside the quoted
      # literal `'already in peer list'` is not the operator
      # (geerlingguy.glusterfs's peer-probe idempotency check).
      v = Hash(String, JSON::Any).new
      v["probe2"] = JSON.parse(%({"stdout": "already in peer list"}))
      Krikri::ConditionalEvaluator.evaluate(%('already in peer list' not in probe2.stdout), v).must_equal(false)
    end

    it "checks real KEY membership against the `vars` magic dict, not a substring of its serialized dump" do
      # `x in vars` is a real key lookup, not a substring search over a
      # serialized dump (inmotionhosting.monit's monitored-services
      # task).
      v = Hash(String, JSON::Any).new
      v["monitored_services"] = JSON.parse(%([{"var_name": "apache_daemon", "daemon_name": "httpd"}]))
      v["vars"] = JSON::Any.new(v.dup)
      Krikri::ConditionalEvaluator.evaluate(%('apache_daemon' in vars), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%('apache_daemon' not in vars), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('monitored_services' in vars), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('monitored_services' not in vars), v).must_equal(false)
    end

    it "checks membership in a literal numeric list against a real int item" do
      # Numeric membership compares by value, so an Int64 rc matches a
      # literal numeric list (openstack.ansible-hardening's kdump check).
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"rc": 4}))
      Krikri::ConditionalEvaluator.evaluate("result.rc in [0, 3, 4]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("result.rc not in [0, 3, 4]", v).must_equal(false)

      v["result"] = JSON.parse(%({"rc": 7}))
      Krikri::ConditionalEvaluator.evaluate("result.rc in [0, 3, 4]", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("result.rc not in [0, 3, 4]", v).must_equal(true)
    end

    it "matches a float item against an int-valued list element by numeric value" do
      # Python's `5.0 in [5]` is True: int/float compare by numeric
      # value (oatakan.windows_powershell_upgrade's version gate).
      v = Hash(String, JSON::Any).new
      v["target"] = JSON.parse(%(5))
      Krikri::ConditionalEvaluator.evaluate("target|float in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("target|float not in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(false)

      v["target"] = JSON.parse(%(6))
      Krikri::ConditionalEvaluator.evaluate("target|float not in [3, 3.0, 4, 4.0, 5, 5.1]", v).must_equal(true)
    end

    it "keeps Python's str/number boundary in list membership" do
      # Typed list membership keeps Python's `==`: str equals only str,
      # numbers compare across int/float by value, and bool is an int
      # subclass (bodsch.php's php_version assert).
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
      # `or` inside a subscript yields the first truthy operand's value
      # (martin-micimo.haproxy's release-key lookup).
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
      # Membership against a Python-style method call plus indexing,
      # not just a bare variable or filter (robertdebock.squid's
      # squid_cache_dir assert).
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
      # Python's str.__contains__ rejects an undefined left operand with
      # a TypeError, so strict evaluation fails with the
      # RenderExpressionError wording (issue #3229).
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
      # Every clause boundary uses the one shared wording table.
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

    it "keeps the undefined-left-operand string case lenient when raise_undefined is off" do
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

    # Issue #3223: `is not undefined` is false for an undefined name and
    # short-circuits the rest of the `and` chain.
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

    # `is defined` applies to the filter chain's result, not a variable
    # named with pipes (issue #730).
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
    # Registered result tests read fields off the stored result dict
    # (`not vault_installation is failed` in
    # ansible-community.ansible-vault).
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
      # A registered-result test applies to any expression, including a
      # looped register's subscripted `.results[i]` (issue #386).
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
      # A result test applies to the filter chain's value; default()
      # only substitutes for an undefined head (issue #2209).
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

  # Python's bool() of an empty container is False: a container result
  # must reach the truthiness decision as a container (issue #2409).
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
    # Dotted result-field access in a bare (non-{{ }}) condition.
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
    # A nested bracket-indexed key (`dict[other['key']]`) resolves in a
    # bare when: comparison (xanmanning.k3s's service-manager check);
    # variable_lookup_spec.cr pins the VariableLookup level.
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
    # Filter chains work as comparison operands and as bare truthiness.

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
      # A bare variable whose raw value is unrendered Jinja is rendered
      # before truthiness (ansible-community.ansible-vault).
      v = Hash(String, JSON::Any).new
      v["vault_enterprise"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST') | default(false, true) }}))
      Krikri::ConditionalEvaluator.evaluate("vault_enterprise", v).must_equal(false)

      begin
        ENV["CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST"] = "true"
        Krikri::ConditionalEvaluator.evaluate("vault_enterprise", v).must_equal(true)
      ensure
        ENV.delete("CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST")
      end
    end

    it "answers `is defined` False for a var whose poisoned env lookup left it undefined" do
      # `lookup('env', ..., default=undef())` is a genuine undefined
      # when the env var is absent, so `is defined` is false (issue #853).
      v = Hash(String, JSON::Any).new
      v["sidefx_client_id"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2', default=undef()) }}))
      Krikri::ConditionalEvaluator.evaluate("sidefx_client_id is defined", v).must_equal(false)

      begin
        ENV["CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2"] = "set"
        Krikri::ConditionalEvaluator.evaluate("sidefx_client_id is defined", v).must_equal(true)
      ensure
        ENV.delete("CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT_2")
      end
    end

    it "re-templates a bare variable used as a `+`-operand inside an `in` check" do
      # A bare variable whose raw value is unrendered Jinja renders as a
      # `+`-operand inside an `in` check (cloudalchemy.prometheus's
      # go_arch).
      v = Hash(String, JSON::Any).new
      v["go_arch"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_COND_ENV_TEST_2') | default('amd64', true) }}))
      v["item"] = JSON::Any.new("prometheus-2.27.0.linux-amd64.tar.gz")
      Krikri::ConditionalEvaluator.evaluate(%(('linux-' + go_arch + '.tar.gz') in item), v).must_equal(true)
    end

    it "concatenates a quoted literal + bare variable (no parens) inside an `in` check" do
      # A paren-less quoted literal + bare variable inside an `in` check
      # concatenates before membership (wunzeco.consul-template).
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
      # Jinja type tests `is mapping` / `is sequence`
      # (cloudalchemy.grafana's defaults-sanity assert).
      v = Hash(String, JSON::Any).new
      v["a_dict"] = JSON.parse(%({"http_port": 3000}))
      v["a_list"] = JSON.parse(%([1, 2, 3]))
      v["a_string"] = JSON::Any.new("hello")

      Krikri::ConditionalEvaluator.evaluate("a_dict is mapping", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_list is mapping", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("a_list is sequence", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_dict is not sequence", v).must_equal(true)
      # Jinja2's `sequence` test accepts strings (Python Sequence includes
      # str); the template path already answers `'abc' is sequence` true,
      # and 2.21.6's conditionals agree.
      Krikri::ConditionalEvaluator.evaluate("a_string is sequence", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("a_string is not sequence", v).must_equal(false)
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
      # The rest of Jinja2's type tests (robertdebock.bootstrap's
      # `bootstrap_wait_for_host is boolean` default assert).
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
      # Type tests and membership apply to a filter chain's value, not
      # to the chain text as a variable name (robertdebock.java's
      # `java_version | int is number`).
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new("19")

      Krikri::ConditionalEvaluator.evaluate("java_version | int is number", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("java_version | int in [6, 7, 8, 9, 10, 11, 12, 13, 17, 19, 20, 21]", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("java_version | int in [6, 7, 8]", v).must_equal(false)
    end

    it "evaluates 'is none', Jinja2's None/null test" do
      # Jinja2's None test `is none` / `is not none`
      # (robertdebock.mysql's defaults-sanity assert).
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
      # Jinja2 regex tests `is match(...)` / `is search(...)`
      # (geerlingguy.node_exporter's latest-version check).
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

      # A regex test's pattern may be a bare variable reference, not only
      # a quoted literal (bcook254.adguardhome's version probe).
      v["stdout"] = JSON::Any.new("AdGuardHome, version v0.107.63")
      v["target_version"] = JSON::Any.new("v0.107.63")
      Krikri::ConditionalEvaluator.evaluate(%(stdout is search(target_version)), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(stdout is not search(target_version)), v).must_equal(false)
    end

    it "stringifies a list left operand as Python's single-quoted str(list) for is search/match" do
      # Regex tests stringify a list as Python's `['a', 'b']`, quotes
      # included.
      v = Hash(String, JSON::Any).new
      v["lst"] = JSON.parse(%(["hello"]))
      Krikri::ConditionalEvaluator.evaluate(%(lst is search("'")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(lst is not search("'")), v).must_equal(false)
    end

    it "binds the regex tests' pattern kwarg and ignorecase/multiline flags" do
      # Regex tests bind `pattern` and the `ignorecase`/`multiline` flags
      # (RedHatOfficial.rhel9_cis_server_l1's multiline search).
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
      # An uncompilable regex fails with Ansible's test-plugin wording
      # (Python re terms), not silently or as PCRE2's raw message.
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

    it "iterates string characters and mapping keys for subset/superset (issue #3828)" do
      # Same fix as the engine registrations: a string operand iterates its
      # characters, a mapping operand its keys (ansible-core's
      # `set(a) <= set(b)` / `set(a) >= set(b)`). Variable operands so the
      # hand-rolled resolver is exercised the way a bare when: reaches it.
      v = Hash(String, JSON::Any).new
      v["str_abc"] = JSON::Any.new("abc")
      v["str_ab"] = JSON::Any.new("ab")
      v["dict_a"] = JSON.parse(%({"a": 1}))
      v["list_b"] = JSON.parse(%(["b"]))
      v["dict_ab"] = JSON.parse(%({"a": 1, "b": 2}))
      v["list_abc"] = JSON.parse(%(["a", "b", "c"]))

      Krikri::ConditionalEvaluator.evaluate("str_abc is subset(str_ab)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("str_ab is superset(str_abc)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("dict_a is subset(list_b)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("list_b is superset(dict_a)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("str_ab is subset(str_abc)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("dict_ab is subset(list_abc)", v).must_equal(true)
      # The issubset/issuperset spellings normalize to the same behavior.
      Krikri::ConditionalEvaluator.evaluate("str_abc is issubset(str_ab)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("str_ab is issuperset(str_abc)", v).must_equal(false)
    end

    it "raises the test plugin failure for non-iterable subset/superset operands (issue #3829)" do
      # Same fix as the engine registrations: Python's set() TypeError for
      # a non-iterable operand is the test plugin's failure (real wraps it
      # as "The test plugin '<name>' failed: ..."), under the test name the
      # condition wrote. Variable operands so the hand-rolled resolver is
      # exercised the way a bare when: reaches it.
      v = Hash(String, JSON::Any).new
      v["num"] = JSON::Any.new(5_i64)
      v["flag"] = JSON::Any.new(true)
      v["nothing"] = JSON.parse("null")
      v["frac"] = JSON::Any.new(1.5)
      v["big"] = JSON::Any.new(Krikri.bigint_sentinel("123456789012345678901234567890"))
      v["list_1"] = JSON.parse(%(["1"]))
      v["str_1"] = JSON.parse(%("1"))

      [
        {"num is subset(list_1)", "subset", "'_AnsibleTaggedInt' object is not iterable"},
        {"list_1 is subset(num)", "subset", "'_AnsibleTaggedInt' object is not iterable"},
        {"num is superset(list_1)", "superset", "'_AnsibleTaggedInt' object is not iterable"},
        {"list_1 is superset(num)", "superset", "'_AnsibleTaggedInt' object is not iterable"},
        {"flag is subset(list_1)", "subset", "'bool' object is not iterable"},
        {"nothing is subset(list_1)", "subset", "'NoneType' object is not iterable"},
        {"frac is subset(list_1)", "subset", "'_AnsibleTaggedFloat' object is not iterable"},
        {"big is subset(list_1)", "subset", "'_AnsibleTaggedInt' object is not iterable"},
        # The written spelling names the plugin even for the aliases.
        {"num is issubset(list_1)", "issubset", "'_AnsibleTaggedInt' object is not iterable"},
        {"num is issuperset(list_1)", "issuperset", "'_AnsibleTaggedInt' object is not iterable"},
      ].each do |condition, test_name, detail|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
      end
      # The str operand is iterable (its characters), so it keeps a verdict.
      Krikri::ConditionalEvaluator.evaluate("str_1 is subset(list_1)", v).must_equal(true)
    end

    it "resolves literal operands of the subset/superset/contains family as values (issue #3862)" do
      # A bare when: reaches the hand-rolled resolver with LITERAL operands:
      # `5 is subset([1])` must fail Python's own set() TypeError under the
      # test name the condition wrote, not answer from the empty-collection
      # coercion a variable-name reading of the text produces. The literal
      # keywords and container literals resolve to real values too, so the
      # False verdicts are real's, not the vacuous True a nil operand's
      # coercion gave.
      v = Hash(String, JSON::Any).new

      [
        {"5 is subset([1])", "subset", "'int' object is not iterable"},
        {"5 is superset([1])", "superset", "'int' object is not iterable"},
        # The written spelling names the plugin even for the aliases.
        {"5 is issubset([1])", "issubset", "'int' object is not iterable"},
        {"1.5 is subset([1])", "subset", "'float' object is not iterable"},
        {"true is subset([1])", "subset", "'bool' object is not iterable"},
        {"none is subset([1])", "subset", "'NoneType' object is not iterable"},
        {"123456789012345678901234567890 is subset([1])", "subset", "'int' object is not iterable"},
      ].each do |condition, test_name, detail|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
      end

      Krikri::ConditionalEvaluator.evaluate("[1] is subset([2])", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("[1, 2] is subset([2, 1])", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{'a': 1} is superset({'a': 2})", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{'a': 1} is superset([1])", v).must_equal(false)
    end

    it "fails an undefined bare-name operand of the subset family with the undefined wording (issue #3862)" do
      # Real evaluates a test's operand before the test runs, so an
      # undefined bare name fails the condition with its own wording instead
      # of the empty-collection verdict the nil lookup's coercion produced.
      # The tested value (left) is blamed first, as real's set(a) <= set(b)
      # evaluates a before b.
      v = Hash(String, JSON::Any).new
      v["list_1"] = JSON.parse(%([1]))

      [
        "no_such_var is subset(list_1)",
        "no_such_var is superset(list_1)",
        "no_such_var is issubset(list_1)",
        "no_such_var is contains('x')",
        "[1] is subset(no_such_var)",
        "no_such_var is contains(nothere)",
      ].each do |condition|
        ex = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal("'no_such_var' is undefined")
      end
      # A defined variable keeps its verdict; the null-valued variable is
      # defined, so it reaches the test's own NoneType failure (#3829).
      Krikri::ConditionalEvaluator.evaluate("list_1 is subset(list_1)", v).must_equal(true)
    end

    it "raises unhashable type for subset/superset container elements (issue #3831)" do
      v = Hash(String, JSON::Any).new
      v["list_elem"] = JSON.parse(%([[1]]))
      v["dict_elem"] = JSON.parse(%([{"a": 1}]))
      v["list_1"] = JSON.parse(%([1]))
      v["empty"] = JSON.parse(%([]))

      [
        {"list_elem is subset(list_elem)", "subset", "unhashable type: '_AnsibleLazyTemplateList'"},
        {"list_1 is subset(list_elem)", "subset", "unhashable type: '_AnsibleLazyTemplateList'"},
        {"dict_elem is subset(empty)", "subset", "unhashable type: '_AnsibleLazyTemplateDict'"},
        {"list_elem is superset(empty)", "superset", "unhashable type: '_AnsibleLazyTemplateList'"},
        {"list_elem is issubset(list_elem)", "issubset", "unhashable type: '_AnsibleLazyTemplateList'"},
        {"empty is issuperset(dict_elem)", "issuperset", "unhashable type: '_AnsibleLazyTemplateDict'"},
      ].each do |condition, test_name, detail|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
      end
    end

    it "raises the contains test plugin failure for non-string needles against a string value (issue #3861)" do
      # Same fix as the engine registration (#3826): Python's `'x' in
      # <string>` requires a string as its left operand, so every other
      # needle type fails the task with the builtin's TypeError wording
      # instead of krikri answering from the stringified needle: literals
      # keep their plain type names, variables report their ansible datatag
      # class (issue #3863), live-verified vs ansible-core 2.21.6; string
      # needles keep the substring verdict.
      v = Hash(String, JSON::Any).new
      v["str_abc"] = JSON::Any.new("abc")
      v["num"] = JSON::Any.new(1_i64)
      v["flag"] = JSON::Any.new(true)
      v["frac"] = JSON::Any.new(1.5)
      v["nothing"] = JSON.parse("null")
      v["list_1"] = JSON.parse(%(["1"]))
      v["dict_a"] = JSON.parse(%({"a": 1}))
      v["big"] = JSON::Any.new(Krikri.bigint_sentinel("123456789012345678901234567890"))

      Krikri::ConditionalEvaluator.evaluate(%(str_abc is contains("a")), v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(str_abc is contains("x")), v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(str_abc is contains("")), v).must_equal(true)

      [
        {"str_abc is contains(1)", "int"},
        {"str_abc is contains(-1)", "int"},
        {"str_abc is contains(0x10)", "int"},
        {"str_abc is contains(123456789012345678901234567890)", "int"},
        {"str_abc is contains(true)", "bool"},
        {"str_abc is contains(True)", "bool"},
        {"str_abc is contains(none)", "NoneType"},
        {"str_abc is contains(None)", "NoneType"},
        {"str_abc is contains(1.5)", "float"},
        {"str_abc is contains(1e2)", "float"},
        {"str_abc is contains([1])", "_AnsibleLazyTemplateList"},
        {"str_abc is contains({'a': 1})", "_AnsibleLazyTemplateDict"},
        {"str_abc is contains(num)", "_AnsibleTaggedInt"},
        {"str_abc is contains(flag)", "bool"},
        {"str_abc is contains(frac)", "_AnsibleTaggedFloat"},
        {"str_abc is contains(nothing)", "NoneType"},
        {"str_abc is contains(list_1)", "_AnsibleLazyTemplateList"},
        {"str_abc is contains(dict_a)", "_AnsibleLazyTemplateDict"},
        {"str_abc is contains(big)", "_AnsibleTaggedInt"},
        # The negation does not shield the needle: the test runs first.
        {"str_abc is not contains(1)", "int"},
      ].each do |condition, type_name|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.contains' failed: " \
          "'in <string>' requires string as left operand, not #{type_name}")
      end
      # A bare-name operand no variable resolves fails with the undefined
      # wording (issue #3862), just like a literal needle keeps its plain name.
      ex = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("str_abc is contains(undef_var)", v)
      end
      ex.message.to_s.must_equal("'undef_var' is undefined")
    end

    it "raises the contains test plugin failure for non-iterable left operands (issue #3859)" do
      # Python's `item in seq` raises TypeError for a non-iterable haystack;
      # the test-plugin wrapper turns it into the task failure (live-verified
      # vs ansible-core 2.21.6). Literal scalars name the plain Python type,
      # while YAML-loaded variable scalars name their ansible datatag class.
      v = Hash(String, JSON::Any).new
      v["num"] = JSON::Any.new(5_i64)
      v["flag"] = JSON::Any.new(true)
      v["frac"] = JSON::Any.new(1.5)
      v["nothing"] = JSON.parse("null")
      v["big"] = JSON::Any.new(Krikri.bigint_sentinel("123456789012345678901234567890"))

      [
        {"5 is contains(1)", "int"},
        {"1.5 is contains(1)", "float"},
        {"true is contains(1)", "bool"},
        {"none is contains(1)", "NoneType"},
        {"123456789012345678901234567890 is contains(1)", "int"},
      ].each do |condition, type_name|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.contains' failed: " \
          "argument of type '#{type_name}' is not iterable")
      end

      [
        {"num is contains(1)", "_AnsibleTaggedInt"},
        {"flag is contains(1)", "bool"},
        {"frac is contains(1)", "_AnsibleTaggedFloat"},
        {"nothing is contains(1)", "NoneType"},
        {"big is contains(1)", "_AnsibleTaggedInt"},
        {"num is not contains(1)", "_AnsibleTaggedInt"},
      ].each do |condition, type_name|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate(condition, v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.contains' failed: " \
          "argument of type '#{type_name}' is not iterable")
      end
    end

    it "compares contains dict keys natively on the hand-rolled branch (issue #3859)" do
      # Python's `item in dict` matches keys by value/type, not string form
      # (the engine twin is #3825): marked host-dict keys and literal dict
      # keys both keep int/bool/float/None distinct from numeric strings.
      marked = {} of String => JSON::Any
      marked["\u0000i:1"] = JSON::Any.new("x")
      marked["\u0000n"] = JSON::Any.new("y")
      v = Hash(String, JSON::Any).new
      v["d"] = JSON::Any.new(marked)

      Krikri::ConditionalEvaluator.evaluate("d is contains(1)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("d is contains('1')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("d is contains(none)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("d is contains('None')", v).must_equal(false)

      Krikri::ConditionalEvaluator.evaluate("{1: 'x'} is contains(1)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{1: 'x'} is contains('1')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("{1: 'x'} is contains(1.0)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{true: 'x'} is contains(1)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{1: 'x'} is contains(true)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{'1': 'x'} is contains(1)", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("{'1': 'x'} is contains('1')", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{none: 'x'} is contains(none)", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("{'None': 'x'} is contains(none)", v).must_equal(false)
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

    it "treats a symlink to a mount point as not a mount point (issue #3677)" do
      link = PluginSpecHelper.tmp_path("conditional_mount_symlink")
      File.delete(link) if File.symlink?(link)
      File.symlink("/", link)
      begin
        v = Hash(String, JSON::Any).new
        v["link"] = JSON::Any.new(link)
        v["root"] = JSON::Any.new("/")
        Krikri::ConditionalEvaluator.evaluate("link is mount", v).must_equal(false)
        Krikri::ConditionalEvaluator.evaluate("link is is_mount", v).must_equal(false)
        Krikri::ConditionalEvaluator.evaluate("link is not mount", v).must_equal(true)
        Krikri::ConditionalEvaluator.evaluate("root is mount", v).must_equal(true)
      ensure
        File.delete(link) if File.symlink?(link)
      end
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

    it "wraps vaulted_file directory OSErrors as its plugin failure" do
      dir = PluginSpecHelper.tmp_path("conditional_vault_dir")
      begin
        Dir.mkdir_p(dir)
        v = Hash(String, JSON::Any).new
        v["path"] = JSON::Any.new(dir)

        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate("path is vaulted_file", v)
        end
        ex.message.to_s.must_equal(
          "The test plugin 'ansible.builtin.vaulted_file' failed: " \
          "Cannot test if the file '#{dir}' is a vault: [Errno 21] Is a directory: b'#{dir}'")
      ensure
        Dir.delete(dir) if Dir.exists?(dir)
      end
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

    # issue #3646: mirror plugins/test/core.py's MutableMapping requirement,
    # nested timedout period, and non-async warning/True for started/finished.
    it "matches ansible's async and connection result test semantics" do
      v = Hash(String, JSON::Any).new
      v["str"] = JSON::Any.new("x")
      v["job"] = JSON.parse(%({"x": 1}))
      v["timeout"] = JSON.parse(%({"timedout": {"period": 1}}))
      v["no_period"] = JSON.parse(%({"timedout": {"period": 0}}))
      v["bad_timeout"] = JSON.parse(%({"timedout": 1}))

      {"timedout" => "timedout", "started" => "started", "finished" => "finished",
       "unreachable" => "unreachable", "reachable" => "unreachable"}.each do |test_name, detail|
        ex = assert_raises(Krikri::TestPluginError) do
          Krikri::ConditionalEvaluator.evaluate("str is #{test_name}", v)
        end
        ex.message.to_s.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: " \
                                   "The '#{detail}' test expects a dictionary")
      end
      Krikri::ConditionalEvaluator.evaluate("timeout is timedout", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("no_period is timedout", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("{'timedout': {'period': 1}} is timedout", v).must_equal(true)
      ex = assert_raises(Krikri::TestPluginError) do
        Krikri::ConditionalEvaluator.evaluate("'x' is timedout", v)
      end
      ex.message.to_s.must_equal("The test plugin 'ansible.builtin.timedout' failed: The 'timedout' test expects a dictionary")
      ex = assert_raises(Krikri::TestPluginError) do
        Krikri::ConditionalEvaluator.evaluate("bad_timeout is timedout", v)
      end
      ex.message.to_s.must_equal("The test plugin 'ansible.builtin.timedout' failed: 'int' object has no attribute 'get'")
      Krikri::ResultDisplay.capture_stderr_warnings do
        Krikri::ConditionalEvaluator.evaluate("job is started", v).must_equal(true)
        Krikri::ConditionalEvaluator.evaluate("job is finished", v).must_equal(true)
      end
    end

    it "evaluates Jinja2 'is [not] <test>' expressions with krikri-jinja" do
      # Jinja2 built-in tests (`divisibleby` and friends) evaluate via
      # krikri-jinja (robertdebock.nomad's odd-count assert).
      v = Hash(String, JSON::Any).new
      v["odd_n"] = JSON::Any.new(1_i64)
      v["even_n"] = JSON::Any.new(2_i64)

      Krikri::ConditionalEvaluator.evaluate("odd_n is not divisibleby 2", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("even_n is not divisibleby 2", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("even_n is divisibleby 2", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("odd_n is divisibleby 2", v).must_equal(false)
    end

    it "falls back to the Jinja engine for a bare function-call condition (lookup(...), query(...), etc)" do
      # A bare function-call condition (lookup(...), query(...), etc.)
      # delegates to krikri-jinja (devsec.hardening.os_hardening's
      # varnames lookup).
      v = Hash(String, JSON::Any).new
      v["my_defined_var"] = JSON::Any.new("hello")

      Krikri::ConditionalEvaluator.evaluate("not lookup('varnames', '^totally_undefined_var$')", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("not lookup('varnames', '^my_defined_var$')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("lookup('varnames', '^totally_undefined_var$')", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("lookup('varnames', '^my_defined_var$')", v).must_equal(true)
    end

    it "resolves 'is (not) defined' against a dotted variable path" do
      # `is defined` resolves a dotted variable path
      # (cloudalchemy.grafana's admin_user preflight check).
      v = Hash(String, JSON::Any).new
      v["grafana_security"] = JSON.parse(%({"admin_user": "admin"}))

      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_user is defined", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_user is not defined", v).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("grafana_security.admin_password is not defined", v).must_equal(true)
    end

    it "audit pass: re-templates before checking 'is mapping'/'is sequence'" do
      # A variable whose own raw value is unrendered Jinja renders
      # before `is mapping`/`is sequence` evaluates it.
      v = Hash(String, JSON::Any).new
      v["templated_dict"] = JSON::Any.new("{{ real_dict }}")
      v["real_dict"] = JSON.parse(%({"a": 1}))
      Krikri::ConditionalEvaluator.evaluate("templated_dict is mapping", v).must_equal(true)
    end

    it "audit pass: re-templates a dotted lookup's own unrendered value" do
      # A dotted lookup's own unrendered value renders before compare.
      v = Hash(String, JSON::Any).new
      v["outer"] = JSON.parse(%({"inner": "{{ real_val }}"}))
      v["real_val"] = JSON::Any.new("resolved")
      Krikri::ConditionalEvaluator.evaluate("outer.inner == 'resolved'", v).must_equal(true)
    end

    it "treats the \"undefined\" sentinel string as falsy in a bare filter-chain condition" do
      # regex_search's no-match sentinel "undefined" is falsy in a bare
      # filter-chain condition (robertdebock.mount's swapon handler).
      v = Hash(String, JSON::Any).new
      v["mount_requests"] = JSON.parse(%([{"path": "/mnt/tmp", "src": "/tmp", "opts": "bind", "fstype": "none"}]))
      Krikri::ConditionalEvaluator.evaluate(%(mount_requests | regex_search("swap")), v).must_equal(false)

      v["mount_requests"] = JSON.parse(%([{"path": "swap", "fstype": "swap"}]))
      Krikri::ConditionalEvaluator.evaluate(%(mount_requests | regex_search("swap")), v).must_equal(true)
    end

    it "compares a dotted-access value piped through | int at Int64 (byte-count) scale correctly" do
      # Int64-scale byte counts compare correctly through `| int`
      # (robertdebock.diskspace: 46429401088 is past Int32::MAX).
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"size_available": "46429401088"}))
      v["kilobytes_available"] = JSON::Any.new("65536")
      Krikri::ConditionalEvaluator.evaluate(
        "item.size_available | int >= kilobytes_available | int", v
      ).must_equal(true)
    end
  end

  describe "strict: true (changed_when:/failed_when: semantics)" do
    # Under strict semantics (changed_when:/failed_when:) a
    # non-boolean result raises instead of truthy-converting; a
    # regex_search no-match is None (robertdebock.cve_2024_3094).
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

    # A `x | bool` filter chain that resolves to a real boolean passes
    # the strict check (andrewrothstein.docker_engine).
    it "does not raise for a bare `x | bool` filter chain that resolves to a real boolean" do
      v = Hash(String, JSON::Any).new
      v["docker_engine_manage_service"] = JSON::Any.new("yes")
      Krikri::ConditionalEvaluator.evaluate(
        "docker_engine_manage_service | bool", v, strict: true
      ).must_equal(true)
    end

    # A stored plain string "True"/"False" is a genuine str in Ansible
    # and fails strict, unlike a whole-value boolean template (issue #469).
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
      # `and`/`or` use each operand's truthiness; strict applies only to
      # the chain's final result (ANXS.postgresql's URL/key/repo gate).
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

    # Issue #73: a whole-value template whose expression yields a string
    # stays a str and fails strict; Jinja's `and`/`or` return an
    # operand, so `p and 'x'` is the string 'x'.
    it "raises for a whole-value template whose expression yields a string ({{ 'True' }})" do
      v = Hash(String, JSON::Any).new
      v["c"] = JSON::Any.new("{{ 'True' }}")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("c", v, strict: true, raise_undefined: true)
      end
    end

    it "raises for a whole-value template ending in a string `and`/`or` operand" do
      v = Hash(String, JSON::Any).new
      v["p"] = JSON::Any.new("http://x")
      v["q"] = JSON::Any.new("")
      v["a"] = JSON::Any.new("{{ p and 'x' }}")
      v["d"] = JSON::Any.new("{{ p or q }}")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("a", v, strict: true, raise_undefined: true)
      end
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("d", v, strict: true, raise_undefined: true)
      end
    end

    it "raises for a whole-value `| to_json` template (vaibhavpage.ansible_proxify's proxify_it)" do
      v = Hash(String, JSON::Any).new
      v["proxify_it"] = JSON::Any.new("{{ (proxy_env is defined and proxy_env.http_proxy is defined) | to_json }}")
      assert_raises_message(Krikri::ConditionalEvaluator::ConditionalBooleanError, /type 'str'/) do
        Krikri::ConditionalEvaluator.evaluate("proxify_it", v, strict: true, raise_undefined: true)
      end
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
      # Python's `or` returns the last operand unchanged when all are
      # falsy, so a non-boolean last operand fails strict
      # (stackhpc.systemd_networkd's empty-dict defaults).
      v = Hash(String, JSON::Any).new
      v["a"] = JSON.parse("{}")
      v["b"] = JSON.parse("{}")
      v["c"] = JSON.parse("{}")
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("a or b or c", v, strict: true)
      end
    end

    it "an 'or' chain short-circuiting on a non-boolean operand still raises - ansible-core rejects ANY non-bool type" do
      # The deciding operand is the first truthy one; strict rejects it
      # if it is non-boolean even though a later operand is skipped.
      v = Hash(String, JSON::Any).new
      v["a"] = JSON.parse("{}")
      v["b"] = JSON.parse(%({"x": 1}))
      v["c"] = JSON.parse("{}")
      assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate("a or b or c", v, strict: true)
      end
    end

    it "an 'or' chain short-circuits on a TRUTHY boolean operand with no raise, ignoring a later non-boolean" do
      # A truthy boolean deciding operand passes strict; the later
      # non-boolean operand is never reached.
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

    # A matching regex_search still yields the matched string, which
    # strict rejects as a non-boolean result.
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

    # A deciding `lookup('env', X)` operand carries the origin
    # "<environment variable 'X'>" in the strict error (kaos2oak.java).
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
      # `lookup('vars', ...)` values carry no tracked origin, so the
      # wording stays origin-less rather than naming a wrong lineage.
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

    # A deciding `lookup('env', X)` value names the origin
    # "<environment variable 'X'>" (single-quoted arg name inside the
    # tagged origin, even when the condition wrote the arg double-quoted).
    # The non-env probes (`vars`, `file`, `pipe`) carry no tracked name.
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

  # Bare ternary expressions `X if COND else Y` (buluma.auditd's
  # assert.yml).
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

    # The ternary's chosen branch is the condition's own value, so an
    # env lookup branch keeps the same tagged env origin.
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
    # A genuinely undefined variable reached through a comparison raises
    # under raise_undefined (buluma.git_tag).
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
    # A bare float literal is a numeric operand, not a variable name
    # (buluma.p10k's zsh version check).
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
      # Float comparison is numeric, not lexicographic: "10.2" > "5.1".
      Krikri::ConditionalEvaluator.evaluate(
        "zsh_version.stdout | float < 5.1", v, raise_undefined: true
      ).must_equal(false)
    end
  end

  describe "`| length` on a native number in a when: (srsp.oracle-java)" do
    # Python's len() has no answer for a number: `| length` on a
    # float/int/bool fails like Ansible's TypeError (srsp.oracle-java).
    it "fails the condition on a float operand, like real Python's len()" do
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new(13_i64)
      v["java_subversion"] = JSON::Any.new(0.1)
      assert_raises_message(Krikri::FilterPluginError, "no len()") do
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
      assert_raises_message(Krikri::FilterPluginError, "object of type '_AnsibleTaggedFloat' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("java_subversion | length == 0", v)
      end
    end

    it "names a yaml-sourced int by its tagged subclass" do
      v = Hash(String, JSON::Any).new
      v["java_version"] = JSON::Any.new(13_i64)
      assert_raises_message(Krikri::FilterPluginError, "object of type '_AnsibleTaggedInt' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("java_version | length == 0", v)
      end
    end

    it "keeps a literal number untagged, as Jinja builds a plain Python int/float" do
      v = Hash(String, JSON::Any).new
      assert_raises_message(Krikri::FilterPluginError, "object of type 'float' has no len()") do
        Krikri::ConditionalEvaluator.evaluate("2.5 | length == 0", v)
      end
    end
  end

  describe "folded-scalar whitespace and re-rendered template regressions" do
    it "evaluates a YAML folded-scalar condition with embedded newlines from more-indented continuation lines" do
      # Real newlines in a YAML folded condition are whitespace, not part
      # of the expression (mrlesmithjr.network-tweaks).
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
      # A regex_search no-match is None for `is not none`
      # (buluma.cve_2024_3094).
      v = Hash(String, JSON::Any).new
      v["xz_version"] = JSON::Any.new({"stdout" => JSON::Any.new("xz (XZ Utils) 5.2.5\nliblzma 5.2.5")})
      Krikri::ConditionalEvaluator.evaluate(
        %(xz_version.stdout | ansible.builtin.regex_search("5\\.6\\.(0|1)") is not none), v
      ).must_equal(false)
      # and TRUE when it does match
      v_hit = Hash(String, JSON::Any).new
      v_hit["xz_version"] = JSON::Any.new({"stdout" => JSON::Any.new("xz (XZ Utils) 5.6.0")})
      Krikri::ConditionalEvaluator.evaluate(
        %(xz_version.stdout | ansible.builtin.regex_search("5\\.6\\.(0|1)") is not none), v_hit
      ).must_equal(true)
    end

    it "re-renders a MULTI-span templated variable (two separate {{ }} spans, not one whole-string span) before comparing" do
      # Multiple `{{ }}` spans in one value are re-rendered as a template,
      # not sliced as a single-span expression (ome.ice's enroot
      # version string).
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
      # Re-rendering recovers a real Python bool (not the string "False")
      # for `is boolean` (sscheib.openwrt_bootstrap's vars/main.yml).
      v = {
        "_def_bts_install_full_python" => JSON::Any.new(false),
      } of String => JSON::Any
      v["_bts_install_full_python"] = JSON::Any.new("{{ bts_install_full_python | default(_def_bts_install_full_python) }}")

      Krikri::ConditionalEvaluator.evaluate("_bts_install_full_python is boolean", v).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("_bts_install_full_python is not boolean", v).must_equal(false)
    end
  end

  it "resolves bare `omit` to VariableSubstitutor's OMIT_SENTINEL instead of raising 'undefined'" do
    # Bare `omit` resolves to VariableSubstitutor's OMIT_SENTINEL
    # (oasis_roles.rhsm's optional-parameter idiom).
    v = {} of String => JSON::Any
    Krikri::ConditionalEvaluator.evaluate("omit == omit", v).must_equal(true)

    v["rhsm_username"] = JSON::Any.new(Krikri::OMIT_SENTINEL)
    Krikri::ConditionalEvaluator.evaluate("rhsm_username != omit", v).must_equal(false)

    v["rhsm_username"] = JSON::Any.new("realvalue")
    Krikri::ConditionalEvaluator.evaluate("rhsm_username != omit", v).must_equal(true)
  end

  # A quoted string literal is a Python `or`/`and` operand, not a
  # re-evaluated expression; strict rejects the literal's str result
  # (crazikPL.logging).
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

  # Type tests resolve a parenthesized or-expression operand to its
  # short-circuited operand value.
  describe "parenthesized or-operand under a type test" do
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

  # Issue #2899: a whole-clause quoted string literal is a str, so
  # strict rejects it with the (True)/(False) spelling.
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

  # A variable value whose nested template references a missing name
  # raises with that innermost name under raise_undefined, and stays
  # lenient otherwise (inmotionhosting.php_fpm).
  describe "nested-undefined variable value under raise_undefined" do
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

    # The first read used to register the leaf's raw text as final rendered
    # output for the whole process, so the second condition was true.
    it "still raises for the whole container after a read of the leaf has raised" do
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate(
          "BOOTSTRAP.ssh.port | int > 0", lazy_bootstrap_vars, strict: true, raise_undefined: true
        )
      end
      Krikri::UnsafeValues.verbatim?("{{ ansible_port }}").must_equal(false)
      assert_raises_message(Krikri::ConditionalEvaluator::UndefinedVariableError, /'ansible_port' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate(
          "BOOTSTRAP | to_json | length > 0", lazy_bootstrap_vars, strict: true, raise_undefined: true
        )
      end
    end

    it "raises when the condition serializes the whole container" do
      assert_raises_message(Krikri::ConditionalEvaluator::UndefinedVariableError, /'ansible_port' is undefined/) do
        Krikri::ConditionalEvaluator.evaluate(
          "BOOTSTRAP | to_json | length > 0", lazy_bootstrap_vars, strict: true, raise_undefined: true
        )
      end
    end
  end

  # `is version(...)` splits its two arguments at a top-level comma,
  # not one inside a quoted arg or nested filter call (dgibbs64.netdata).
  describe "is version() with commas inside its own arguments" do
    it "parses double-quoted selectattr args inside a version test" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(distro_version_condition, v).must_equal(false)
    end

    it "parses single-quoted selectattr args inside a version test" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(distro_version_condition('\''), v).must_equal(false)
    end

    it "evaluates the full real-role boolean shape true for an old version" do
      v = distro_vars("Ubuntu", "18.04", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(distro_version_condition(with_arch: true), v).must_equal(true)
    end

    it "evaluates the full real-role boolean shape false for a supported host" do
      v = distro_vars("Debian", "12", "x86_64")
      Krikri::ConditionalEvaluator.evaluate(distro_version_condition(with_arch: true), v).must_equal(false)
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
      v = {
        "pkg_mgr" => JSON::Any.new("dnf"),
        "pkg"     => JSON::Any.new("{% if pkg_mgr == 'apt' %}{{ 'python3-apt' }}{% else %}{% endif %}"),
      }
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

  describe "strict-undefined probe with role-local filter plugins (issue #3956)" do
    it "runs a role-local filter only once when the condition is evaluated" do
      role_dir = PluginSpecHelper.tmp_path("conditional-role-filter-guard")
      Dir.mkdir_p(File.join(role_dir, "filter_plugins"))
      File.write(File.join(role_dir, "filter_plugins", "counter.py"), <<-PY)
        import os


        def bump(value, path):
            p = os.path.join(path, "count.txt")
            n = 0
            if os.path.exists(p):
                with open(p) as f:
                    n = int(f.read().strip() or "0")
            with open(p, "w") as f:
                f.write(str(n + 1))
            return str(n + 1)


        class FilterModule(object):
            def filters(self):
                return {"bump": bump}
        PY
      v = Hash(String, JSON::Any).new
      v["role_path"] = JSON::Any.new(role_dir)
      v["playbook_dir"] = JSON::Any.new(role_dir)
      v["count_dir"] = JSON::Any.new(role_dir)
      Krikri::ConditionalEvaluator.evaluate("('' | bump(count_dir)) == '1'", v,
        strict: true, raise_undefined: true).must_equal(true)
      File.read(File.join(role_dir, "count.txt")).must_equal("1")
    end
  end

  describe "strict-undefined probe with mapped role-local filter plugins (issue #4007)" do
    it "runs a role-local filter named in map only once" do
      role_dir = PluginSpecHelper.tmp_path("conditional-role-map-filter-guard")
      Dir.mkdir_p(File.join(role_dir, "filter_plugins"))
      File.write(File.join(role_dir, "filter_plugins", "counter.py"), <<-PY)
        import os


        def bump(value, path):
            p = os.path.join(path, "count.txt")
            n = 0
            if os.path.exists(p):
                with open(p) as f:
                    n = int(f.read().strip() or "0")
            with open(p, "w") as f:
                f.write(str(n + 1))
            return str(n + 1)


        class FilterModule(object):
            def filters(self):
                return {"bump": bump}
        PY
      v = Hash(String, JSON::Any).new
      v["role_path"] = JSON::Any.new(role_dir)
      v["playbook_dir"] = JSON::Any.new(role_dir)
      v["count_dir"] = JSON::Any.new(role_dir)
      Krikri::ConditionalEvaluator.evaluate("(['a'] | map('bump', count_dir) | list) == ['1']", v,
        strict: true, raise_undefined: true).must_equal(true)
      File.read(File.join(role_dir, "count.txt")).must_equal("1")
    end
  end
end
