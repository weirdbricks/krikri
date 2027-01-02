require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# Regression table for the strict-undefined matrix (live-verified cell by
# cell against ansible-core 2.19.11 on this host): a missing attribute/key
# read on a NATIVE dict/list/scalar value raises ansible's
# "object of type 'T' has no attribute 'A'" the moment the value is
# CONSUMED - comparison operand, interpolation, filter input/argument,
# boolean coercion, ternary condition, any `is <test>` other than
# defined/undefined - in every strict templating context (module-arg
# finalization, set_fact, when:/changed_when:, loop sources, .j2
# templates), while the tolerated idioms keep working: `is defined`/
# `is undefined`, `| default(...)`, `.get(...)`, `default(omit)` flowing
# into a task arg, and a short-circuited and/or arm.
private MATRIX_VARS = JSON.parse(<<-JSON
  {
    "lst": [1, 2],
    "d": {"a": 1},
    "nested": {"a": {"b": 1}},
    "s": "str",
    "n": 5
  }
  JSON
).as_h

private def matrix_vars_hash : Hash(String, JSON::Any)
  h = Hash(String, JSON::Any).new
  MATRIX_VARS.each { |k, v| h[k] = v }
  h
end

describe "strict missing-attribute matrix (ansible-core 2.19 semantics)" do
  it "raises the attribute error when a {{ }} task arg consumes the miss, and tolerates the guarded idioms" do
    vars = matrix_vars_hash
    dict_miss = "object of type 'dict' has no attribute 'missing'"
    raising = {
      "lst.x"                                        => "object of type 'list' has no attribute 'x'",
      "d.missing"                                    => dict_miss,
      "d['missing']"                                 => dict_miss,
      "nested.a.missing"                             => dict_miss,
      "nested.missing.b"                             => dict_miss,
      "s.x"                                          => "object of type 'str' has no attribute 'x'",
      "n.x"                                          => "object of type 'int' has no attribute 'x'",
      "nope.x"                                       => "'nope' is undefined",
      "(d.missing | default({})).y"                  => "object of type 'dict' has no attribute 'y'",
      "d.missing == 'x'"                             => dict_miss,
      "d.missing != 'x'"                             => dict_miss,
      "d.missing | length"                           => dict_miss,
      "d.missing | string"                           => dict_miss,
      "d.missing in [1]"                             => dict_miss,
      "not d.missing"                                => dict_miss,
      "d.missing and true"                           => dict_miss,
      "d.missing or true"                            => dict_miss,
      "d.missing is none"                            => dict_miss,
      "d.missing | bool"                             => dict_miss,
      "d.missing | int"                              => dict_miss,
      "'latest' if d.missing == 'x' else 'present'"  => dict_miss,
      "'latest' if lst.x == 'latest' else 'present'" => "object of type 'list' has no attribute 'x'",
      "['x'] | join(d.missing)"                      => dict_miss,
    }
    raising.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError) do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    tolerated = {
      "d.missing is defined"           => "False",
      "d.missing is undefined"         => "True",
      "d.missing | default('z')"       => "z",
      "d.missing | default('z', true)" => "z",
      "d.get('missing')"               => "",
      "d.missing | default(omit)"      => Krikri::OMIT_SENTINEL,
    }
    tolerated.each do |expr, value|
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true).must_equal(
        value, "expected {{ #{expr} }} to tolerate the miss and render #{value.inspect}")
    end

    # Short-circuit guards keep working: the is-defined arm answers False
    # and the right arm is never evaluated (live-verified vs 2.19.11).
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ d.missing is defined and d.missing == 'x' }}", strict: true).must_equal("False")
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ false and d.missing == 'x' }}", strict: true).must_equal("False")
  end

  # Issue #2340 (chrisvanmeer.certmonitor, live-verified vs 2.21.6):
  # extract's getitem miss is the undefined MARKER ansible carries through
  # the chain, so a span whose consumer only ASKS about the value answers
  # instead of failing, while a consuming filter still reports the getitem
  # wording the marker carries (#1966's `| join`).
  it "tolerates an extract getitem miss only for undefined-tolerant consumers" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"myhost": {}, "otherhost": {"expiring_certs": [{"path": "/a"}]}}))
    vars["group_hosts"] = JSON.parse(%(["myhost", "otherhost"]))
    chain = "group_hosts | map('extract', hostvars, 'expiring_certs')"

    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ #{chain} | select('defined') | flatten | map(attribute='path') | first }}", strict: true
    ).must_equal("/a")

    vars["group_hosts"] = JSON.parse(%(["myhost"]))
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ #{chain} | select('defined') | flatten | list }}", strict: true
    ).must_equal("[]")

    miss = "object of type 'HostVarsVars' has no attribute 'expiring_certs'"
    error = assert_raises(Exception) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ #{chain} | join(',') }}", strict: true)
    end
    error.message.must_equal(miss)

    # A tolerant test whose result still CARRIES the undefined cannot
    # rescue the span: the referee's own strict failure puts the raise
    # back, with the same wording.
    error = assert_raises(Exception) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ #{chain} | reject('defined') | list }}", strict: true)
    end
    error.message.must_equal(miss)
  end

  # Issue #495 (live-verified vs real ansible-playbook 2.19): a variable
  # whose own stored value is a template bottoming out at a name set
  # nowhere (`user: "{{ app.value.django.user }}"`) is DEFINED - only its
  # value fails - so an attribute/subscript read off it must behave the
  # way ansible's lazy use-site render does: a tolerant consumer
  # (`| default(...)`, incl. default(omit)) answers with its default,
  # while a consuming read still fails with the INNERMOST missing name.
  it "tolerates an attribute read off a failing templated root only for tolerant consumers" do
    vars = Hash(String, JSON::Any).new
    vars["user"] = JSON::Any.new("{{ app.value.django.user }}")

    tolerated = {
      "user.gid | default('dflt')"    => "dflt",
      "user['gid'] | default('dflt')" => "dflt",
      "user.gid | default(omit)"      => Krikri::OMIT_SENTINEL,
    }
    tolerated.each do |expr, value|
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true).must_equal(
        value, "expected {{ #{expr} }} to tolerate the failing root and render #{value.inspect}")
    end

    raising = {
      "user.gid"                 => "'app' is undefined",
      "user.group.split(',')[0]" => "'app' is undefined",
    }
    raising.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError) do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end
  end

  # Live-verified vs 2.19.11: Ansible wraps each hostvars entry in its
  # HostVarsVars type, so a miss on the entry itself reports that wrapper -
  # while a dict nested inside the entry is still an ordinary 'dict'.
  it "labels a hostvars per-host entry miss 'HostVarsVars' and a nested dict under it 'dict'" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"myhost": {"plain": {"a": 1}}}))
    vars["inventory_hostname"] = JSON::Any.new("myhost")

    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ hostvars[inventory_hostname].missing }}", strict: true)
    end
    error.message.must_equal("object of type 'HostVarsVars' has no attribute 'missing'")

    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ hostvars[inventory_hostname].plain.missing }}", strict: true)
    end
    error.message.must_equal("object of type 'dict' has no attribute 'missing'")
  end

  # Issue #2218 (scicore.slurm, live-verified vs 2.21.6): a host the
  # inventory does not carry is not a dict miss at all - HostVars.raw_get
  # hands back `_undef("hostvars['<name>']")`, whose own text is what the
  # failure reports, whatever the chain reads past that subscript and
  # whether the host key is literal or a variable.
  it "words a missing hostvars host as hostvars['<name>']" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"myhost": {"ansible_os_family": "Debian"}}))
    vars["inventory_hostname"] = JSON::Any.new("myhost")
    vars["target_host"] = JSON::Any.new("slurm-master.cluster.com")

    [
      "{{ hostvars['slurm-master.cluster.com'] }}",
      "{{ hostvars['slurm-master.cluster.com']['ansible_default_ipv4']['address'] }}",
      "{{ hostvars[target_host]['ansible_default_ipv4']['address'] }}",
      "{{ hostvars[target_host].ansible_os_family }}",
    ].each do |template|
      error = assert_raises(Krikri::UndefinedVariableError) do
        Krikri::VarSubstitutor.new(vars: vars).substitute(template, strict: true)
      end
      error.message.must_equal(
        "hostvars['slurm-master.cluster.com']",
        "expected #{template} to blame the missing hostvars host")
    end

    # An entry that DOES exist keeps the HostVarsVars wording, so the
    # missing-host rule cannot swallow a real per-host attribute miss.
    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ hostvars[inventory_hostname]['nope'] }}", strict: true)
    end
    error.message.must_equal("object of type 'HostVarsVars' has no attribute 'nope'")
  end

  # The same HostVarsVars wording must surface from a `when:` condition,
  # not just a {{ }} substitution: v0112358.redis_cluster round 29884671
  # gated a set_fact loop on `hostvars[master_item].redis_role == "master"`
  # for a host with no redis_role, and real Ansible blames the HostVarsVars
  # wrapper (live-verified vs 2.19.11), where krikri's condition evaluator
  # reported a plain 'dict'.
  it "labels a hostvars entry miss in a when: condition 'HostVarsVars'" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"myhost": {}}))
    vars["master_item"] = JSON::Any.new("myhost")

    error = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.evaluate(
        "hostvars[master_item].redis_role == \"master\"", vars, raise_undefined: true)
    end
    error.message.must_equal("object of type 'HostVarsVars' has no attribute 'redis_role'")
  end

  # Issue #1595 (jedimt.customize_vms, live-verified vs 2.21.6): a QUOTED
  # bracket key must keep the same label in a compound `when:` - real
  # Ansible names the HostVarsVars wrapper there too.
  it "keeps the HostVarsVars label for quoted hostvars bracket keys in a when: condition" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"localhost": {}}))

    error = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.evaluate(
        "not hostvars['localhost']['skip_vm_check']", vars, raise_undefined: true)
    end
    error.message.must_equal("object of type 'HostVarsVars' has no attribute 'skip_vm_check'")
  end

  # Issue 353 (pinkeen.intnet, live-verified vs 2.19.11): a bracket
  # subscript KEY is its own sub-expression - the chain inside the key
  # evaluates first and ITS miss is what gets reported (the HostVarsVars
  # wrapper's), not the outer chain's root and not the trailing attribute
  # steps after the key. The bare `h` var keeps the outer `hostvars[h]`
  # base defined the way the role's own host key is; with it undefined,
  # ansible instead blames that bare key ("'h' is undefined", verified
  # against the same core).
  it "blames a miss inside a bracket-subscript key as the HostVarsVars attribute error of the key's own chain" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"h": {}}))
    vars["inventory_hostname"] = JSON::Any.new("h")
    vars["h"] = JSON::Any.new("h")

    [
      "{{ hostvars[inventory_hostname]['x' ~ hostvars[inventory_hostname].nope] }}",
      "{{ hostvars[h]['x' ~ hostvars[h].nope].y.z }}",
    ].each do |template|
      error = assert_raises(Krikri::UndefinedVariableError) do
        Krikri::VarSubstitutor.new(vars: vars).substitute(template, strict: true)
      end
      error.message.must_equal(
        "object of type 'HostVarsVars' has no attribute 'nope'",
        "expected #{template} to blame the subscript key's inner miss")
    end
  end

  # Issue #3719: a DYNAMIC hostvars key is its own sub-expression, and an
  # error raised while evaluating it must fail the task like real ansible
  # (live-verified vs 2.21.6: "The test plugin 'ansible.builtin.search'
  # failed: unterminated character set at position 0") - not be swallowed
  # into a nil key that degrades the whole read to an undefined-tolerant
  # current-scope fallback rendering "undefined".
  it "propagates a test-plugin error raised by a dynamic hostvars key expression" do
    vars = matrix_vars_hash
    vars["hostvars"] = JSON.parse(%({"myhost": {}}))
    vars["inventory_hostname"] = JSON::Any.new("myhost")

    error = assert_raises(Krikri::TestPluginError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ hostvars['abc' is search('[')].who }}", strict: true)
    end
    error.message.must_equal(
      "The test plugin 'ansible.builtin.search' failed: unterminated character set at position 0")
  end

  it "raises/tolerates the same shapes in when:/changed_when: conditions" do
    vars = matrix_vars_hash
    dict_miss = "object of type 'dict' has no attribute 'missing'"
    raising = {
      "lst.x"                                        => "object of type 'list' has no attribute 'x'",
      "d.missing"                                    => dict_miss,
      "d['missing']"                                 => dict_miss,
      "nested.a.missing"                             => dict_miss,
      "nested.missing.b"                             => dict_miss,
      "s.x"                                          => "object of type 'str' has no attribute 'x'",
      "n.x"                                          => "object of type 'int' has no attribute 'x'",
      "nope.x"                                       => "'nope' is undefined",
      "(d.missing | default({})).y"                  => "object of type 'dict' has no attribute 'y'",
      "d.missing == 'x'"                             => dict_miss,
      "d.missing != 'x'"                             => dict_miss,
      "d.missing | length"                           => dict_miss,
      "d.missing | string"                           => dict_miss,
      "d.missing in [1]"                             => dict_miss,
      "not d.missing"                                => dict_miss,
      "d.missing and true"                           => dict_miss,
      "d.missing or true"                            => dict_miss,
      "d.missing is none"                            => dict_miss,
      "d.missing | bool"                             => dict_miss,
      "d.missing | int"                              => dict_miss,
      "'latest' if d.missing == 'x' else 'present'"  => dict_miss,
      "'latest' if lst.x == 'latest' else 'present'" => "object of type 'list' has no attribute 'x'",
    }
    raising.each do |expr, message|
      error = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate(expr, vars, raise_undefined: true)
      end
      error.message.must_equal(message)
    end

    Krikri::ConditionalEvaluator.evaluate("d.missing is defined", vars, raise_undefined: true).must_equal(false)
    Krikri::ConditionalEvaluator.evaluate("d.missing is undefined", vars, raise_undefined: true).must_equal(true)
    # Short-circuit: the guarded second arm is never reached.
    Krikri::ConditionalEvaluator.evaluate("d.missing is defined and d.missing == 'x'", vars, raise_undefined: true).must_equal(false)

    # Non-boolean conditional results keep their own (pre-existing) error
    # class; the Omit result gets ansible's Omit-scalar message.
    [
      "d.missing | default('z')",
      "d.missing | default('z', true)",
    ].each do |expr|
      error = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
        Krikri::ConditionalEvaluator.evaluate(expr, vars, strict: true, raise_undefined: true)
      end
      error.message.must_include("Conditionals must have a boolean result.")
    end
    error = assert_raises(Krikri::ConditionalEvaluator::ConditionalBooleanError) do
      Krikri::ConditionalEvaluator.evaluate("d.missing | default(omit)", vars, strict: true, raise_undefined: true)
    end
    error.message.must_equal("A template was resolved to an Omit scalar.")
  end

  it "raises/tolerates the same shapes in a real .j2 template render" do
    vars = matrix_vars_hash
    dict_miss = "object of type 'dict' has no attribute 'missing'"
    raising = {
      "lst.x"                                        => "object of type 'list' has no attribute 'x'",
      "d.missing"                                    => dict_miss,
      "d['missing']"                                 => dict_miss,
      "nested.a.missing"                             => dict_miss,
      "nested.missing.b"                             => dict_miss,
      "s.x"                                          => "object of type 'str' has no attribute 'x'",
      "n.x"                                          => "object of type 'int' has no attribute 'x'",
      "nope.x"                                       => "'nope' is undefined",
      "(d.missing | default({})).y"                  => "object of type 'dict' has no attribute 'y'",
      "d.missing == 'x'"                             => dict_miss,
      "d.missing != 'x'"                             => dict_miss,
      "d.missing | length"                           => dict_miss,
      "d.missing | string"                           => dict_miss,
      "d.missing in [1]"                             => dict_miss,
      "not d.missing"                                => dict_miss,
      "d.missing and true"                           => dict_miss,
      "d.missing or true"                            => dict_miss,
      "d.missing is none"                            => dict_miss,
      "d.missing | bool"                             => dict_miss,
      "d.missing | int"                              => dict_miss,
      "'latest' if d.missing == 'x' else 'present'"  => dict_miss,
      "'latest' if lst.x == 'latest' else 'present'" => "object of type 'list' has no attribute 'x'",
    }
    raising.each do |expr, message|
      Krikri::VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(
        "OUT={{ #{expr} }}", vars).must_equal(
        message, "expected the template render of {{ #{expr} }} to raise #{message.inspect}")
    end

    {
      "d.missing is defined"           => "OUT=False",
      "d.missing is undefined"         => "OUT=True",
      "d.missing | default('z')"       => "OUT=z",
      "d.missing | default('z', true)" => "OUT=z",
      "d.get('missing')"               => "OUT=",
      # default(omit) is excluded here: the raw engine render emits the
      # OMIT sentinel text and the template action's own omit handling
      # strips it at the task-arg boundary (matrix cell: real renders
      # the empty string there).
    }.each do |expr, expected|
      Krikri::VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(
        "{{ #{expr} }}", vars).must_equal(
        nil, "expected the template render of {{ #{expr} }} to tolerate the miss")
      # The tolerated rows render their real value through the strict
      # engine too - checked via the lenient renderer's identical output.
      Krikri::VariableSubstitutor::JinjaRenderer.new(vars).render("OUT={{ #{expr} }}").must_equal(expected)
    end
  end

  it "keeps a templated vars: value lazy: strict use raises at the use site, lenient/unused stays silent" do
    vars = matrix_vars_hash
    vars["v"] = JSON::Any.new("{{ d.missing }}")
    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ v }}", strict: true)
    end
    error.message.must_equal("object of type 'dict' has no attribute 'missing'")
    # Lenient use renders the historical "undefined" sentinel text.
    Krikri::VarSubstitutor.new(vars: vars).substitute("{{ v }}").must_equal("undefined")
  end

  it "keeps a ternary filter argument lazy: only the SELECTED undefined branch raises" do
    # Round 2100084 (adfinis-sygroup.motd): the role's etc/motd.j2 renders
    # `{{ motd_cowsay | ternary(motd_cowsay_message.stdout, motd_message) }}`
    # where the cowsay command is SKIPPED (motd_cowsay: false), so the
    # registered result is the skip dict without `stdout`. Real Jinja2/Ansible
    # passes the undefined ARGUMENT into the filter unconsumed and only the
    # selected branch matters - verified against ansible-core 2.19.11:
    # the false-branch case renders "hello", the selected-undefined case
    # fails with the attribute error, and an undefined CONDITION (real's
    # bool() inside the filter) fails with the condition's own miss.
    vars = matrix_vars_hash
    vars["reg"] = JSON.parse(%({"changed": false, "skipped": true}))
    stdout_miss = "object of type 'dict' has no attribute 'stdout'"
    dict_miss = "object of type 'dict' has no attribute 'missing'"

    # Tolerated (live-verified: renders "hello").
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ false | ternary(reg.stdout, 'hello') }}", strict: true).must_equal("hello")

    # Selected undefined branch raises at finalization (live-verified).
    {
      "true | ternary(reg.stdout, 'hi')"   => stdout_miss,
      "false | ternary('a', reg.stdout)"   => stdout_miss,
      "d.missing | ternary('a', 'b')"      => dict_miss,
      "d.missing | ternary('a', 'b', 'c')" => dict_miss,
    }.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError) do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    # Same laziness in a real .j2 template render (the motd.j2 shape,
    # live-verified vs 2.19.11: real's template module renders the file
    # successfully on motd_cowsay false).
    Krikri::VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(
      "{{ false | ternary(reg.stdout, 'hello') }}", vars).must_equal(
      nil, "expected the template render of the motd.j2 ternary to tolerate the miss")
    Krikri::VariableSubstitutor::JinjaRenderer.new(vars).render(
      "{{ false | ternary(reg.stdout, 'hello') }}").must_equal("hello")
    Krikri::VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(
      "{{ true | ternary(reg.stdout, 'hi') }}", vars).must_equal(stdout_miss)
  end

  it "words a string-key bracket subscript on a plain string scalar the way ansible does (issue #874)" do
    vars = Hash(String, JSON::Any).new
    vars["_elastic_elastic_user"] = JSON::Any.new("elastic")

    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "URL password: {{ _elastic_elastic_user['pass'] }}", strict: true)
    end
    error.message.must_equal("object of type 'str' has no attribute 'pass'")

    vars["s"] = JSON::Any.new("C")
    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ s[none] }}", strict: true)
    end
    error.message.must_equal("ansible.module_utils._internal._datatag._AnsibleTaggedStr object has no element None")

    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ s[''] }}", strict: true)
    end
    error.message.must_equal("'ansible.module_utils._internal._datatag._AnsibleTaggedStr object' has no attribute ''")
  end

  # Issue #2330 (b1-systems.suseconnect, live-verified vs ansible-core
  # 2.21.6): the same scalar subscript miss must still fail when it is
  # nested INSIDE a larger expression - a dict literal's key, a filter
  # argument, a comparison operand. Nothing walked those for a miss (the
  # chain walker only takes a whole plain chain, and the engine's scalar
  # branch hands back a hintless undefined the strict probe never raises
  # on), so the miss silently rendered as a dict key instead of failing
  # arg finalization.
  it "raises a scalar subscript miss nested inside an expression (issue #2330)" do
    vars = matrix_vars_hash

    raising = {
      "{s['missing']: 1}"              => "object of type 'str' has no attribute 'missing'",
      "d | combine({s['missing']: 1})" => "object of type 'str' has no attribute 'missing'",
      "s['missing'] == 'x'"            => "object of type 'str' has no attribute 'missing'",
      "{n['missing']: 1}"              => "object of type 'int' has no attribute 'missing'",
    }
    raising.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError, "expected {{ #{expr} }} to fail") do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    # The tolerated idioms keep tolerating the miss: a `| default(...)`
    # answering it, and the operators that may skip the read entirely.
    tolerated = {
      "s['missing'] | default('z')"   => "z",
      "s['missing'] is defined"       => "False",
      "false and s['missing'] == 'x'" => "False",
    }
    tolerated.each do |expr, value|
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true).must_equal(
        value, "expected {{ #{expr} }} to tolerate the nested miss and render #{value.inspect}")
    end
  end

  # Issue #2380 (sig-ansible.tomcat, live-verified vs 2.21.6): the
  # item-ATTRIBUTE filters resolve an absent path to the same strict
  # MARKER a direct `item.attr` read gets, so a consumer that needs the
  # value names the missing attribute - selectattr with a test, selectattr/
  # rejectattr on bare truthiness, map(attribute=) reached through a `list`
  # - while the presence tests and map's `default=` still tolerate it.
  # Without the marker the empty selection made the following `first`
  # report "No first item, sequence was empty." where real names the miss
  # (the role's fetch loop is skipped in check mode, so the registered
  # results carry no `status` at all). Dotted paths blame the segment that
  # is actually absent, and non-dict items blame their own type.
  it "raises the item-attribute miss from selectattr/rejectattr/map, and tolerates the guarded forms" do
    vars = JSON.parse(<<-JSON
      {
        "dicts": [{"changed": true}, {"changed": false}],
        "nested": [{"stat": {"size": 1}}, {"stat": {"size": 2}}],
        "nums": [1, 2],
        "nulls": [null],
        "strs": ["ab", "cd"]
      }
      JSON
    ).as_h

    raising = {
      "dicts | selectattr('missing', 'eq', 1) | first" => "object of type 'dict' has no attribute 'missing'",
      "dicts | selectattr('missing') | list"           => "object of type 'dict' has no attribute 'missing'",
      "dicts | rejectattr('missing') | length"         => "object of type 'dict' has no attribute 'missing'",
      "dicts | map(attribute='missing') | list"        => "object of type 'dict' has no attribute 'missing'",
      "nested | selectattr('stat.exists', 'eq', true)" => "object of type 'dict' has no attribute 'exists'",
      "nested | selectattr('gone.x') | first"          => "object of type 'dict' has no attribute 'gone'",
      "nested | map(attribute='stat.exists') | list"   => "object of type 'dict' has no attribute 'exists'",
      "nums | selectattr('x') | first"                 => "object of type 'int' has no attribute 'x'",
      "nulls | selectattr('x') | first"                => "object of type 'NoneType' has no attribute 'x'",
      "strs | selectattr('x') | first"                 => "object of type 'str' has no attribute 'x'",
    }
    raising.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError, "expected {{ #{expr} }} to fail") do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    tolerated = {
      "dicts | selectattr('missing', 'defined') | list"                                => "[]",
      "dicts | rejectattr('missing', 'defined') | length"                              => "2",
      "dicts | map(attribute='missing', default='d') | join(',')"                      => "d,d",
      "nested | selectattr('stat.size', 'eq', 2) | map(attribute='stat.size') | first" => "2",
      "dicts | selectattr('changed') | length"                                         => "1",
    }
    tolerated.each do |expr, value|
      Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true).must_equal(
        value, "expected {{ #{expr} }} to tolerate the miss and render #{value.inspect}")
    end
  end

  # Issue #2941 (provizanta.bind, live-verified vs 2.21.6): ansible renders
  # through jinja's sandbox, whose getattr asks `getattr(obj, name)` first
  # and refuses an existing name only afterwards. A dunder read on a
  # variable's value therefore fails with the sandbox wording, naming the
  # class ansible's templating gave the value ('_AnsibleTaggedStr' for a YAML
  # scalar, the lazy container for a collection) - not with jinja's
  # missing-attribute wording. A string subscript misses into the same
  # getattr fallback, so it takes the refusal too, while a name the type
  # really lacks (`__dict__` on a str, `__len__` on an int) keeps the miss
  # wording.
  it "reports a sandbox-refused dunder read as unsafe, and only that read" do
    vars = matrix_vars_hash

    refused = {
      "s.__class__"                             => "access to attribute '__class__' of '_AnsibleTaggedStr' object is unsafe.",
      "s['__class__']"                          => "access to attribute '__class__' of '_AnsibleTaggedStr' object is unsafe.",
      "n.__class__"                             => "access to attribute '__class__' of '_AnsibleTaggedInt' object is unsafe.",
      "lst.__len__"                             => "access to attribute '__len__' of '_AnsibleLazyTemplateList' object is unsafe.",
      "d.__class__"                             => "access to attribute '__class__' of '_AnsibleLazyTemplateDict' object is unsafe.",
      "d['__len__']"                            => "access to attribute '__len__' of '_AnsibleLazyTemplateDict' object is unsafe.",
      "nested.a.__class__"                      => "access to attribute '__class__' of '_AnsibleLazyTemplateDict' object is unsafe.",
      "d | attr('__class__')"                   => "access to attribute '__class__' of '_AnsibleLazyTemplateDict' object is unsafe.",
      "[d] | map(attribute='__class__') | list" => "access to attribute '__class__' of '_AnsibleLazyTemplateDict' object is unsafe.",
    }
    refused.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError, "expected {{ #{expr} }} to fail") do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    misses = {
      "s._private"    => "object of type 'str' has no attribute '_private'",
      "s.__dict__"    => "object of type 'str' has no attribute '__dict__'",
      "n.__len__"     => "object of type 'int' has no attribute '__len__'",
      "d['__dict__']" => "object of type 'dict' has no attribute '__dict__'",
      "s.x"           => "object of type 'str' has no attribute 'x'",
    }
    misses.each do |expr, message|
      error = assert_raises(Krikri::UndefinedVariableError, "expected {{ #{expr} }} to fail") do
        Krikri::VarSubstitutor.new(vars: vars).substitute("{{ #{expr} }}", strict: true)
      end
      error.message.must_equal(message)
    end

    # The refusal is a lazy undefined in real too, so the guarded idioms keep
    # answering.
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ s.__class__ | default('dflt') }}", strict: true).must_equal("dflt")
    Krikri::VarSubstitutor.new(vars: vars).substitute(
      "{{ s.__class__ is defined }}", strict: true).must_equal("False")
  end

  # Issue #3162: the plain-chain operand walk stops before call parens, so
  # `getent_on_group.values()` matched as `getent_on_group.values` and was
  # reported as a missing dict key, overriding the engine's real failure on
  # the bool that `.values() | first` returned.
  it "does not report a called method chain as a missing dict key" do
    vars = matrix_vars_hash
    vars["getent_on_group"] = JSON.parse(
      %({"changed": false, "ansible_facts": {"getent_group": {"root": ["root"]}}}))
    error = assert_raises(Krikri::UndefinedVariableError) do
      Krikri::VarSubstitutor.new(vars: vars).substitute(
        "{{ ((getent_on_group.values() | first).values() | first).keys() | first }}", strict: true)
    end
    error.message.must_equal("object of type 'bool' has no attribute 'values'")
  end

  # The operand walk is shared by the when: probe; a called method chain
  # inside a condition must keep the engine's own failure there too.
  it "does not report a called method chain as a missing dict key in a when: condition" do
    vars = matrix_vars_hash
    vars["getent_on_group"] = JSON.parse(
      %({"changed": false, "ansible_facts": {"getent_group": {"root": ["root"]}}}))
    error = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.evaluate(
        "((getent_on_group.values() | first).values() | first).keys() | first",
        vars, raise_undefined: true)
    end
    error.message.must_equal("object of type 'bool' has no attribute 'values'")
  end
end
