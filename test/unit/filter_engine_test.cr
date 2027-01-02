require "../minitest_helper"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/krikri_jinja_filters"

private def s(value : String) : JSON::Any
  JSON::Any.new(value)
end

describe Krikri::VariableSubstitutor::FilterEngine do
  private def engine
    Krikri::VariableSubstitutor::FilterEngine.new
  end

  private def engine_with(vars : Hash(String, JSON::Any))
    Krikri::VariableSubstitutor::FilterEngine.new(vars)
  end

  # Single-variable shorthand for the common one-var engine setup.
  private def engine_with(name : String, value : JSON::Any)
    engine_with({name => value})
  end

  private def engine_with
    engine_with(Hash(String, JSON::Any).new)
  end

  private def engine_named(**vars : JSON::Any)
    engine_with(vars.map { |name, value| {name.to_s, value} }.to_h)
  end

  private def null_value : JSON::Any
    JSON::Any.new(nil)
  end

  it "applies default when value is empty" do
    engine.apply(s(""), %(default('fallback'))).as_s.must_equal("fallback")
  end

  it "applies default when value is JSON null (undefined)" do
    engine.apply(null_value, %(default('fallback'))).as_s.must_equal("fallback")
  end

  it "leaves non-empty values untouched by default" do
    engine.apply(s("present"), %(default('fallback'))).as_s.must_equal("present")
  end

  it "parses an unquoted numeric default as a number, not a string" do
    engine.apply(null_value, "default(0)").as_i.must_equal(0)
  end

  # jinja2's escape()/markupsafe mapping (issue #2455).
  it "escapes HTML entities like jinja2's escape filter" do
    engine.apply(s(%(a<b"c'd&e)), "escape").as_s.must_equal("a&lt;b&#34;c&#39;d&amp;e")
    engine.apply(JSON::Any.new(5_i64), "e").as_s.must_equal("5")
    engine.apply(null_value, "escape").as_s.must_equal("None")
    engine.apply(JSON::Any.new([s("x>")]), "escape").as_s.must_equal("[&#39;x&gt;&#39;]")
  end

  it "default(a ~ b ~ c) evaluates a Jinja2 `~`-concatenation argument, not just `+`/`-`" do
    # A `~`-concatenated default() argument is evaluated as Jinja2's
    # string-concatenation operator, not left as unparsed text.
    scoped_engine = engine_named(users_home: JSON::Any.new("/home"), username: JSON::Any.new("alice"))

    scoped_engine.apply(null_value, %(default(users_home ~ '/' ~ username))).as_s.must_equal("/home/alice")
  end

  it "ternary('lit ' + templated_var, ...) fails like ansible when the templated var's own template errors" do
    # infrastructr.rancher_master: ansible evaluates filter args eagerly,
    # so the erroring `rancher_master_host` template fails the task rather
    # than yielding the unrendered text (issue #530).
    scoped_engine = engine_named(
      grp: JSON::Any.new("paas_master"),
      groups: JSON.parse(%({"all": ["h"]})),
      host: JSON::Any.new("{{ groups[grp][0] }}"),
    )

    assert_raises(Krikri::UndefinedVariableError) do
      scoped_engine.apply(JSON::Any.new(false), %(ternary('--acme-domain ' + host, omit)))
    end
  end

  it "default(fallback, true) also replaces a real, defined-but-falsy value" do
    # `default(500, true)` also replaces a defined-but-falsy value:
    # the 2-arg boolean form replaces any falsy value (0, false, empty
    # array/hash), not just nil/empty-string.
    engine.apply(JSON::Any.new(0_i64), "default(500, true)").as_i.must_equal(500)
    engine.apply(JSON::Any.new(false), "default('yes', true)").as_s.must_equal("yes")
  end

  it "default(fallback) without the boolean form leaves a falsy-but-defined value alone" do
    engine.apply(JSON::Any.new(0_i64), "default(500)").as_i.must_equal(0)
  end

  it "default(fallback, non-bool) fails with ansible's validate_arg_type text" do
    # jinja2's default(value, default_value, boolean) is ansible_default, and
    # its FIRST statement validates `boolean`'s PYTHON TYPE - so the argument
    # fails the task before the undefined check ever runs, and the record
    # ansible appends carries the offending value (issue #2487, live-verified
    # vs 2.21.6 on michaelsjp.ansible_role_bootstrap's hc-utils URL).
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(null_value, "default('', '0.0.3-1_all')")
    end
    ex.message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                          "The 'boolean' argument must be of type 'bool', not 'str'.")
    ex.cause_record.must_equal("The 'boolean' argument must be of type 'bool', not 'str'.\n" \
                               "Origin: <unknown>\n\n0.0.3-1_all")

    # A DEFINED value is no escape, and the alias reports its own spelling.
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(JSON::Any.new("0.0.3-1_all"), "d('', 1)")
    end
    ex.message.must_equal("The filter plugin 'ansible.builtin.d' failed: " \
                          "The 'boolean' argument must be of type 'bool', not 'int'.")
  end

  it "default(boolean=...) parses the keyword argument and keeps the cause record" do
    # The keyword form reaches the same hand-rolled check as the positional
    # one: stripping `boolean=` before resolving, validating Python's type
    # and recording the offending value for ansible's extra caused-by
    # record (issue #3605).
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(s(""), "default('D', boolean=1)")
    end
    ex.message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                          "The 'boolean' argument must be of type 'bool', not 'int'.")
    ex.cause_record.must_equal("The 'boolean' argument must be of type 'bool', not 'int'.\n" \
                               "Origin: <unknown>\n\n1")

    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(s(""), "default('D', boolean='x')")
    end
    ex.cause_record.must_equal("The 'boolean' argument must be of type 'bool', not 'str'.\n" \
                               "Origin: <unknown>\n\nx")

    # NoneType carries no context, so real prints no extra record.
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(s(""), "default('D', boolean=none)")
    end
    ex.message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                          "The 'boolean' argument must be of type 'bool', not 'NoneType'.")
    ex.cause_record.must_be_nil

    # Keyword arguments bind by name, in either order, quoted strings included.
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(s(""), "default(boolean='true', default_value='D')")
    end
    ex.cause_record.must_equal("The 'boolean' argument must be of type 'bool', not 'str'.\n" \
                               "Origin: <unknown>\n\ntrue")

    # Valid keyword forms keep ansible_default's falsy-coalescing behavior.
    engine.apply(s(""), "default('D', boolean=true)").as_s.must_equal("D")
    engine.apply(s(""), "default(default_value='D', boolean=true)").as_s.must_equal("D")
    engine.apply(s("kept"), "default('D', boolean=false)").as_s.must_equal("kept")

    # Python binding failures name ansible_default and stay on the wrapper line.
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(s(""), "default(value='D')")
    end
    ex.message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                          "ansible_default() got multiple values for argument 'value'")
    ex.cause_record.must_be_nil
  end

  it "treats the engine's own internal \"undefined\" sentinel text as undefined for default()" do
    # The engine's internal "undefined" sentinel text counts as
    # undefined for default(), so a missing dict key in a default()
    # chain is replaced instead of passing the literal string through.
    engine.apply(s("undefined"), %(default('fallback'))).as_s.must_equal("fallback")
  end

  it "uppercases with upper" do
    engine.apply(s("hello"), "upper").as_s.must_equal("HELLO")
  end

  it "lowercases with lower" do
    engine.apply(s("HELLO"), "lower").as_s.must_equal("hello")
  end

  it "capitalizes with capitalize" do
    engine.apply(s("hello world"), "capitalize").as_s.must_equal("Hello world")
  end

  it "title-cases with title" do
    engine.apply(s("hello world"), "title").as_s.must_equal("Hello World")
  end

  it "trims whitespace with trim" do
    engine.apply(s("  hello  "), "trim").as_s.must_equal("hello")
  end

  it "reports length of a string" do
    engine.apply(s("hello"), "length").as_i.must_equal(5)
  end

  it "reports length of an array" do
    engine.apply(JSON.parse(%([1, 2, 3])), "length").as_i.must_equal(3)
  end

  it "raises on length of null, matching real Python's len(None)" do
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'NoneType' has no len()") do
      engine.apply(JSON.parse("null"), "length")
    end
  end

  it "replaces substrings with replace" do
    engine.apply(s("hello world"), %(replace('world', 'there'))).as_s.must_equal("hello there")
  end

  it "strips a regex-matched prefix with regex_replace and a backreference" do
    # regex_replace strips a regex-matched prefix and honours the
    # `\1` backreference ("v1.12.1" -> "1.12.1").
    result = engine.apply(s("v1.12.1"), %(regex_replace('^v?([0-9.]+)$', '\\1')))
    result.as_s.must_equal("1.12.1")
  end

  it "evaluates a `~`-concatenated regex_replace pattern argument, not just a literal one" do
    # A `~`-concatenated regex_replace pattern argument evaluates to
    # the computed string, like any other filter argument.
    scoped_engine = engine_with("ansible_collection_name", JSON::Any.new("prometheus.prometheus"))

    result = scoped_engine.apply(s("prometheus.prometheus.node_exporter"), %(regex_replace(ansible_collection_name ~ '.', '')))
    result.as_s.must_equal("node_exporter")
  end

  it "regex_replace replaces every match, not just the first" do
    result = engine.apply(s("a1 b2 c3"), %(regex_replace('[a-z](\\d)', 'X\\1')))
    result.as_s.must_equal("X1 X2 X3")
  end

  it "regex_replace with no replacement argument removes every match" do
    result = engine.apply(s("hello123world"), %(regex_replace('\\d+')))
    result.as_s.must_equal("helloworld")
  end

  it "regex_replace stringifies a list input with Python's str(), not JSON" do
    # caddy_ansible's own `json_query('[].ref') | regex_replace('refs/tags/',
    # '')` hands the whole list to the filter, and its next task debug-prints
    # the result - Ansible's to_text(..., nonstring='simplerepr') makes that
    # the repr's single quotes and ", " separators (issue #2088).
    engine.apply(JSON.parse(%(["v0.10.0", "v1.0.0"])), %(regex_replace('refs/tags/', '')))
      .as_s.must_equal("['v0.10.0', 'v1.0.0']")
  end

  it "regex_replace stringifies a dict input as Python's repr and null as None" do
    engine.apply(JSON.parse(%({"a": 1})), %(regex_replace('1', 'X'))).as_s.must_equal("{'a': X}")
    engine.apply(null_value, %(regex_replace('o', '0'))).as_s.must_equal("N0ne")
  end

  it "regex_escape escapes Python's repr of a list input" do
    engine.apply(JSON.parse(%(["a.b", "c"])), "regex_escape").as_s.must_equal("\\['a\\.b',\\ 'c'\\]")
  end

  it "hashes with the default sha1 algorithm when no argument is given" do
    # The default sha1 digest matches Python's
    # `hashlib.sha1(b'mysecret').hexdigest()`.
    engine.apply(s("mysecret"), "hash").as_s.must_equal("e9fe51f94eadabf54dbf2fbbd57188b9abee436e")
  end

  it "hashes with an explicit algorithm argument" do
    engine.apply(s("mysecret"), %(hash('md5'))).as_s.must_equal("06c219e5bc8378f3a8a3f83b4b7e4649")
  end

  # No slow tier for these pins (issue #3491): the runner has serial!/
  # exclusive! (process-state isolation, not duration) and sharding by
  # measured weight, but no skip-by-duration tier, and inventing one in
  # the minitest fork for these is disproportionate. The 656000-round
  # default is libxcrypt/ansible's own default, so lowering rounds would
  # drop the parity pin; keep them in the normal tier.
  it "password_hash produces a real crypt(3) hash, not the plaintext passthrough" do
    # `'secret' | password_hash('sha512')` produces a salted crypt(3)
    # hash, never the plaintext.
    result = engine.apply(s("AlicePass123!"), %(password_hash('sha512'))).as_s
    expect(str_starts_with?(result, "$6$")).must_equal(true)
    result.wont_include("AlicePass123!")
    result.split('$').size.must_equal(5)
  end

  it "password_hash defaults to sha512 with no argument" do
    result = engine.apply(s("secret"), "password_hash").as_s
    expect(str_starts_with?(result, "$6$")).must_equal(true)
  end

  it "password_hash honors an explicit salt for reproducible output" do
    result = engine.apply(s("secret"), %(password_hash('sha512', 'fixedsalt'))).as_s
    # libxcrypt re-encodes the salt and always writes the rounds marker
    # (live-verified vs ansible-core 2.21.6).
    result.must_equal("$6$rounds=656000$aZ4SZFqQ$8JLe1RtOWmSYpLs5GxkmGZVLgiK5OWNAIOUdeUDbYXt.ixoeBcmHXr2RCCKd78pMAHbBELEnyDj4kqDIOyYWe0")
    engine.apply(s("secret"), %(password_hash('sha512', 'fixedsalt'))).as_s.must_equal(result)
  end

  it "password_hash supports sha256, md5 and bcrypt" do
    expect(str_starts_with?(engine.apply(s("secret"), %(password_hash('sha256'))).as_s, "$5$")).must_equal(true)
    expect(str_starts_with?(engine.apply(s("secret"), %(password_hash('md5'))).as_s, "$1$")).must_equal(true)
    expect(str_starts_with?(engine.apply(s("secret"), %(password_hash('bcrypt', 'abcdefghijklmnopqrstuv'))).as_s, "$2b$12$")).must_equal(true)
  end

  # Dispatch-path pins for the rounds=/salt_size parity fix (issue #676),
  # re-captured against ansible-core 2.21.6.
  it "password_hash drops the rounds marker at exactly 5000 and keeps it otherwise" do
    engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', rounds=5000))).as_s
      .must_equal("$6$hZrQ$BbQdhpRdjnqFDPw4p5v843JM4Oin5nWjLVS6VPOVDpRbNui5p79Eip4Qdnht7WtEkbTE6JEU1sabIxihLQw9u0")
    engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', rounds=10000))).as_s
      .must_equal("$6$rounds=10000$hZrQ$/caPJpw5Tj89xY2U1yA7CtVdIcI4dUAvUr1ObcI40ZlzgT7Z/eur5OUBN5jM6M9sYG70BY.VqurKBTUF7wECL.")
  end

  it "password_hash's fourth positional is rounds, third is salt_size" do
    # live-verified: 'get_encrypted_password() got multiple values for
    # argument 'rounds'' when both the 4th positional and rounds= are
    # given - so the 4th positional IS rounds (the issue had it
    # kwargs-only)
    engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', 8, 10000))).as_s
      .must_equal("$6$rounds=10000$hZrQ$/caPJpw5Tj89xY2U1yA7CtVdIcI4dUAvUr1ObcI40ZlzgT7Z/eur5OUBN5jM6M9sYG70BY.VqurKBTUF7wECL.")
    engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', 8, 5000))).as_s
      .must_equal("$6$hZrQ$BbQdhpRdjnqFDPw4p5v843JM4Oin5nWjLVS6VPOVDpRbNui5p79Eip4Qdnht7WtEkbTE6JEU1sabIxihLQw9u0")
    # salt_size positional with explicit salt leaves the salt untouched
    engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', 8))).as_s
      .must_equal(engine.apply(s("hello"), %(password_hash('sha512', 'mysalt'))).as_s)
  end

  it "password_hash surfaces libxcrypt's error texts through the engine" do
    # rounds below the floor are CLAMPED, not rejected (live-verified vs
    # 2.21.6) - so an out-of-range value produces a hash, not an error.
    expect(str_starts_with?(engine.apply(s("hello"), %(password_hash('sha512', 'mysalt', rounds=999))).as_s,
      "$6$rounds=1000$")).must_equal(true)
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.password_hash' failed: invalid salt size supplied (29), expected at most 16") do
      engine.apply(s("hello"), %(password_hash('sha512', 'longsaltvalue0123456789abcdef')))
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.password_hash' failed: Failed to generate salt for 'md5_crypt' algorithm: crypt_gensalt failed: unable to generate salt") do
      engine.apply(s("hello"), %(password_hash('md5', 'mysalt', rounds=5000)))
    end
    # hashtype is case-sensitive in real ansible ('SHA512' errors)
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.password_hash' failed: SHA512 is not in the list of supported passlib algorithms: md5, blowfish, sha256, sha512") do
      engine.apply(s("hello"), %(password_hash('SHA512', 'mysalt')))
    end
  end

  it "password_hash generated-salt length follows salt_size" do
    # default-rounds marker is 14 chars; sha512 hash body is 86
    engine.apply(s("hello"), %(password_hash('sha512', salt_size=8))).as_s.size.must_equal(112)
    engine.apply(s("hello"), "password_hash").as_s.size.must_equal(120)
  end

  it "to_json uses Python's own ', '/': ' separators, matching json.dumps" do
    result = engine.apply(JSON.parse(%(["a", "b"])), "to_json")
    result.as_s.must_equal(%(["a", "b"]))
  end

  it "splits into a real array, not just the first element" do
    result = engine.apply(s("a,b,c"), %(split(','))).as_a.map(&.as_s)
    result.must_equal(["a", "b", "c"])
  end

  it "split with no argument splits on whitespace runs, matching Python's str.split()" do
    # `split` with no delimiter splits on whitespace runs, matching
    # Python's str.split() (an empty-string delimiter is not used).
    result = engine.apply(s("/srv/nfs/share  *(ro,sync)"), "split").as_a.map(&.as_s)
    result.must_equal(["/srv/nfs/share", "*(ro,sync)"])
  end

  it "map('split') applies the filter-name form, not just map(attribute=...)" do
    # `map('split')` applies the filter-name positional form, not
    # just map(attribute='x').
    list = JSON::Any.new(["a,b,c", "d,e,f"].map { |str| JSON::Any.new(str) })
    result = engine.apply(list, %(map('split', ','))).as_a.map { |item| item.as_a.map(&.as_s) }
    result.must_equal([["a", "b", "c"], ["d", "e", "f"]])
  end

  it "map('split') then map('first') extracts the first whitespace-separated word from each item" do
    list = JSON::Any.new(["/srv/nfs/share  *(ro,sync)", "/srv/nfs/other  10.0.0.0/24(rw)"].map { |str| JSON::Any.new(str) })
    split_result = engine.apply(list, "map('split')")
    result = engine.apply(split_result, "map('first')").as_a.map(&.as_s)
    result.must_equal(["/srv/nfs/share", "/srv/nfs/other"])
  end

  it "raises for an unknown filter instead of passing the value through" do
    # Jinja2/Ansible: "No filter named 'mystery'." fails the task.
    # Passing the operand through unchanged silently corrupted every
    # downstream `when:`/`set_fact:` built on it.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'mystery'.") do
      engine.apply(s("hello"), "mystery")
    end
  end

  it "rejects the filters real ansible-core 2.21.6 does not have" do
    # Jinja2 has only `trim` for whitespace stripping, and the installed
    # community.general release ships no netmask_to_cidr; real fails every
    # spelling at template compile time (issue #2737).
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'strip'.") do
      engine.apply(s(" x "), "strip")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'netmask_to_cidr'.") do
      engine.apply(s("255.255.255.0"), "netmask_to_cidr")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'community.general.netmask_to_cidr'.") do
      engine.apply(s("255.255.255.0"), "community.general.netmask_to_cidr")
    end
  end

  it "raises for an unimplemented third-party collection filter" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'bodsch.core.type'.") do
      engine.apply(s("hello"), "bodsch.core.type")
    end
  end

  it "raises for an unknown collection-qualified filter WITH arguments, naming the filter alone" do
    # The name of a dotted unknown filter is reported alone, not as
    # the whole "name(args)" text.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'nephelaiio.plugins.sorted_get'.") do
      engine.apply(s("hello"), "nephelaiio.plugins.sorted_get(overrides)")
    end
  end

  it "sorts an array" do
    result = engine.apply(JSON.parse(%(["banana", "apple", "cherry"])), "sort").as_a.map(&.as_s)
    result.must_equal(["apple", "banana", "cherry"])
  end

  it "sorts numerically when every element parses as a number" do
    result = engine.apply(JSON.parse(%([10, 2, 33])), "sort").as_a.map(&.as_i)
    result.must_equal([2, 10, 33])
  end

  it "dedupes with unique" do
    result = engine.apply(JSON.parse(%(["a", "b", "a", "c", "b"])), "unique").as_a.map(&.as_s)
    result.must_equal(["a", "b", "c"])
  end

  it "reverses an array" do
    result = engine.apply(JSON.parse(%([1, 2, 3])), "reverse").as_a.map(&.as_i)
    result.must_equal([3, 2, 1])
  end

  it "joins an array into a string" do
    engine.apply(JSON.parse(%(["a", "b", "c"])), %(join(','))).as_s.must_equal("a,b,c")
  end

  it "joins a string per character and a dict over its keys" do
    # Jinja2's do_join iterates whatever it is handed: a str is a sequence
    # of characters and a dict iterates its keys (live-verified against
    # ansible-core 2.21.6). as_array reduced both to an empty array.
    engine.apply(s("abc"), %(join('-'))).as_s.must_equal("a-b-c")
    engine.apply(JSON.parse(%({"a": 1, "b": 2})), %(join('-'))).as_s.must_equal("a-b")
  end

  it "fails join on a deferred member without reading a dict's values" do
    # join stringifies every item (issue #3904); an array's deferred member
    # must fail, while a dict only iterates its keys (issue #3948).
    Krikri::VarSubstitutor.with_deferred_leaf_scope do
      Krikri::VarSubstitutor.record_deferred_leaf("{{ nope }}", "'nope' is undefined", "nope")
      engine.apply(JSON.parse(%({"a": "{{ nope }}"})), %(join(','))).as_s.must_equal("a")
      assert_raises_message(Krikri::UndefinedVariableError, "'nope' is undefined") do
        engine.apply(JSON.parse(%(["{{ nope }}"])), %(join(',')))
      end
    end
  end

  it "iterates a dict's keys for list and map without reading its values" do
    value = JSON.parse(%({"a": "{{ nope }}", "b": "plain"}))
    engine.apply(value, "list").as_a.map(&.as_s).must_equal(["a", "b"])
    engine.apply(value, %(map('string'))).as_a.map(&.as_s).must_equal(["a", "b"])
  end

  it "iterates a string per character for list and fails a scalar like python list()" do
    # Jinja's do_list is `list(value)`: a str yields its characters and a
    # non-iterable raises the Python TypeError (live-verified vs 2.21.6,
    # issue #3985). The old list branch returned strings and scalars as-is.
    engine.apply(s("ab"), "list").as_a.map(&.as_s).must_equal(["a", "b"])
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.list' failed: 'int' object is not iterable") do
      engine.apply(JSON::Any.new(5), "list")
    end
  end

  it "fails join on a non-iterable operand like ansible, instead of joining nothing" do
    # Python's TypeError for iter(None)/iter(int)/iter(bool)/iter(float)
    # surfaces as ansible's "The filter plugin ... failed" wrapper. The
    # None case is what a --check run of thechip911.hardening hits: a
    # skipped command: registers a result with no stderr, so
    # `ssh_version.stderr | regex_search(...) | join('.')` fails the task
    # (issue #1781). as_array's silent [] coercion made it pass.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.join' failed: 'NoneType' object is not iterable") do
      engine.apply(null_value, "join(',')")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.join' failed: 'int' object is not iterable") do
      engine.apply(JSON::Any.new(5), "join(',')")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.join' failed: 'bool' object is not iterable") do
      engine.apply(JSON::Any.new(true), "join(',')")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.join' failed: 'float' object is not iterable") do
      engine.apply(JSON::Any.new(1.5), "join(',')")
    end
  end

  it "extracts an attribute from each hash in an array via map(attribute=...)" do
    value = JSON.parse(%([{"path": "/a", "size": 1}, {"path": "/b", "size": 2}]))
    result = engine.apply(value, %(map(attribute='path'))).as_a.map(&.as_s)
    result.must_equal(["/a", "/b"])
  end

  it "extracts a dotted attribute path through nested hashes via map(attribute=...)" do
    value = JSON.parse(%([{"ansible_facts": {"q": {"y": 2}}}]))
    result = engine.apply(value, %(map(attribute='ansible_facts.q')))
    result.as_a.size.must_equal(1)
    result.as_a[0].as_h["y"].as_i.must_equal(2)
  end

  it "yields nil for a dotted attribute path with a missing intermediate key" do
    value = JSON.parse(%([{"ansible_facts": {"q": {"y": 2}}}, {"other": 1}]))
    result = engine.apply(value, %(map(attribute='ansible_facts.q'))).as_a
    result[0].as_h["y"].as_i.must_equal(2)
    result[1].raw.nil?.must_equal(true)
  end

  # Issue #3820: Jinja's prepare_map refuses any kwarg beyond
  # attribute=/default= - the hand-rolled engine's map branch used to
  # ignore them, so a `when:`-style evaluation silently extracted.
  it "refuses map's unknown keyword arguments" do
    value = JSON.parse(%([{"a": "x"}]))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.map' failed: Unexpected keyword argument 'bogus'") do
      engine.apply(value, %(map(attribute='a', bogus=1)))
    end
    # default= is accepted and the clean attribute form still extracts.
    engine.apply(value, %(map(attribute='a', default='d'))).as_a.map(&.as_s)
      .must_equal(["x"])
    # A falsy operand never reaches the check (Jinja's `if value:`).
    engine.apply(JSON::Any.new([] of JSON::Any), %(map(attribute='a', bogus=1)))
      .as_a.size.must_equal(0)
  end

  # Issue #3938: Jinja's prepare_map indexes args[0] before iterating, so
  # map() with no positional filter argument fails even for an iterable
  # operand and even when only keyword arguments are given.
  it "refuses map() with no filter argument" do
    list = JSON.parse("[1]")
    ["map()", "map", "map(default='x')", "map(bogus=1)"].each do |expr|
      assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
        "The filter plugin 'ansible.builtin.map' failed: map requires a filter argument") do
        engine.apply(list, expr)
      end
    end
    # Jinja gates prepare_map on `if value:`, so a falsy operand yields nothing.
    engine.apply(JSON::Any.new([] of JSON::Any), "map()").as_a.size.must_equal(0)
  end

  it "chains map(attribute=...) into sort into join - the exact shape find:'s output needs" do
    value = JSON.parse(%([{"path": "/z"}, {"path": "/a"}, {"path": "/m"}]))
    result = engine.apply_chain(value, %(map(attribute='path') | sort | join(',')))
    result.as_s.must_equal("/a,/m,/z")
  end

  it "does not split a | that appears inside a quoted filter argument" do
    chain = Krikri::VariableSubstitutor::FilterEngine.split_chain(%(replace('a|b', 'c') | upper))
    chain.must_equal([%(replace('a|b', 'c')), "upper"])
  end

  it "keeps a filter argument whose quoted text holds an escaped quote and a comma" do
    # The jinja-side bridge re-serializes every resolved argument with
    # JSON's own escaping, so a pattern that merely CONTAINS a double
    # quote comes back as `"...\"..."`. The argument splitter must honour
    # that in-literal escape; without it the closing quote it mistook for
    # the end of the literal let the following comma be swallowed into the
    # pattern, which then matched nothing (issue #2400,
    # jenstimmerman.vaultwarden's own `regex_replace('.*"([^"]+)".*',
    # '\1')` printed `vault_version: "v2026.10.1"` instead of
    # `v2026.10.1`). Live-verified against ansible-core 2.21.6.
    engine.apply(s(%(foo "bar" baz)), %(regex_replace("\\"", "Q")))
      .as_s.must_equal("foo QbarQ baz")
    engine.apply(s(%(vault_version: "v2026.10.1")), %(regex_replace(".*\\"([^\\"]+)\\".*", "\\1")))
      .as_s.must_equal("v2026.10.1")
  end

  it "does not split a | that follows an escaped quote inside a quoted literal" do
    chain = Krikri::VariableSubstitutor::FilterEngine.split_chain(%("a\\"|b" | regex_replace('"', '-')))
    chain.must_equal([%("a\\"|b"), %(regex_replace('"', '-'))])
  end

  # A `|` inside a list literal belongs to that element's own chain, never
  # to the outer one - claranet.mariadb's
  # `[users, patch | d([])] | lists_mergeby(...)` split on the inner pipe
  # and dispatched the mangled remainder `d([])]` as a filter name (issue
  # #455). Jinja's grammar gives the list literal precedence over the pipe.
  it "does not split a | that appears inside a list literal" do
    chain = Krikri::VariableSubstitutor::FilterEngine.split_chain(%([a, b | d([])] | community.general.lists_mergeby('name')))
    chain.must_equal([%([a, b | d([])]), %(community.general.lists_mergeby('name'))])
  end

  it "int filter truncates a native Float64 directly, matching Python's int()" do
    # A float operand goes through Python's int() directly (256.0 ->
    # 256), not through its decimal-string repr.
    engine.apply(JSON::Any.new(256.0), "int").as_i64.must_equal(256)
    engine.apply(JSON::Any.new(5.7), "int").as_i64.must_equal(5)
    engine.apply(JSON::Any.new(-5.7), "int").as_i64.must_equal(-5)
    engine.apply(s("42.5"), "int").as_i64.must_equal(42)
  end

  it "converts to int/float/string/bool" do
    engine.apply(s("42"), "int").as_i.must_equal(42)
    engine.apply(s("3.5"), "float").as_f.must_equal(3.5)
    engine.apply(JSON::Any.new(7_i64), "string").as_s.must_equal("7")
    engine.apply(s(""), "bool").as_bool.must_equal(false)
    engine.apply(s("yes"), "bool").as_bool.must_equal(true)
  end

  it "raises on a numeric or bool `length` operand, like Python's len()" do
    # `length` on a numeric or bool operand raises like Python's
    # len() ("object of type 'float' has no len()"); ansible-core
    # fails the task outright on the same operand.
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'float' has no len()") do
      engine.apply(JSON::Any.new(0.1), "length")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'int' has no len()") do
      engine.apply(JSON::Any.new(7_i64), "length")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'bool' has no len()") do
      engine.apply(JSON::Any.new(true), "length")
    end
    # count is an alias of length - same semantics.
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'float' has no len()") do
      engine.apply(JSON::Any.new(0.1), "count")
    end
  end

  it "bool filter only recognizes Ansible's own keyword set, not general truthiness" do
    # The `bool` filter only recognizes Ansible's own keyword set:
    # an unrecognized string such as 'gitlab_restart.rc != 0'
    # renders false, not general truthiness (verified directly
    # against ansible-playbook).
    engine.apply(s("gitlab_restart.rc != 0"), "bool").as_bool.must_equal(false)
    engine.apply(s("some random text"), "bool").as_bool.must_equal(false)
  end

  it "bool filter matches to_bool's int/float/fallback semantics (same helper as the jinja engine)" do
    # Dispatch-side parity: both `bool` implementations call the shared
    # KrikriJinjaFilters.ansible_bool, verified against real
    # ansible-playbook 2.19 (values that reach the fallback warn; the
    # warning itself is stderr-only and not asserted here).
    engine.apply(JSON::Any.new(1_i64), "bool").as_bool.must_equal(true)
    engine.apply(JSON::Any.new(0_i64), "bool").as_bool.must_equal(false)
    engine.apply(JSON::Any.new(2_i64), "bool").as_bool.must_equal(false)
    engine.apply(JSON::Any.new(1.0), "bool").as_bool.must_equal(true)
    engine.apply(JSON.parse("null"), "bool").as_bool.must_equal(false)
    engine.apply(JSON.parse("[]"), "bool").as_bool.must_equal(false)
    engine.apply(JSON.parse("{}"), "bool").as_bool.must_equal(false)
    engine.apply(JSON::Any.new(true), "bool").as_bool.must_equal(true)
  end

  it "returns first/last/min/max of an array" do
    value = JSON.parse(%([3, 1, 2]))
    engine.apply(value, "first").as_i.must_equal(3)
    engine.apply(value, "last").as_i.must_equal(2)
    engine.apply(value, "min").as_i.must_equal(1)
    engine.apply(value, "max").as_i.must_equal(3)
  end

  it "raises a clean error for first/last on a genuinely empty sequence, matching Jinja2's do_first/do_last" do
    # first/last on an empty sequence raise Jinja2's do_first/do_last
    # wording instead of silently returning nil.
    # FilterFailureError: the filter was found and ran, it failed -
    # the typed class routes the failure through Ansible's wording
    # channels (issue #548).
    empty = JSON.parse("[]")
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No first item, sequence was empty.") { engine.apply(empty, "first") }
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No last item, sequence was empty.") { engine.apply(empty, "last") }

    # An empty STRING (also a valid Jinja2 sequence) raises the same way.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No first item, sequence was empty.") { engine.apply(s(""), "first") }
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No last item, sequence was empty.") { engine.apply(s(""), "last") }
  end

  it "raises the empty-aggregate wording for min/max on an empty sequence, like do_min/do_max" do
    # Jinja2's _min_or_max returns environment.undefined("No aggregated
    # item, sequence was empty.") for an empty sequence; ansible-core's
    # strict finalization surfaces it as a hard task failure (live-verified
    # against 2.21.6), matching first/last one slot above.
    empty = JSON.parse("[]")
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No aggregated item, sequence was empty.") { engine.apply(empty, "min") }
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "No aggregated item, sequence was empty.") { engine.apply(empty, "max") }
    engine.apply(s("cba"), "min").as_s.must_equal("a")
    engine.apply(s("cba"), "max").as_s.must_equal("c")
  end

  it "int honors base= and default=, like Jinja2's do_int(value, default=0, base=10)" do
    engine.apply(s("ff"), "int(base=16)").as_i.must_equal(255)
    engine.apply(s("x"), "int(default=7)").as_i.must_equal(7)
    engine.apply(s("ff"), "int(16)").as_i.must_equal(16)
    engine.apply(s("12.7"), "int(base=16)").as_i.must_equal(12)
    engine.apply(null_value, "int(default=5)").as_i.must_equal(5)
    engine.apply(s("abc"), "int").as_i.must_equal(0)
  end

  it "default(x, true) keeps a defined non-empty string, like Python bool()" do
    engine.apply(s("false"), "default('x', true)").as_s.must_equal("false")
    engine.apply(s("0"), "default('x', true)").as_s.must_equal("0")
    engine.apply(JSON::Any.new(false), "default('x', true)").as_s.must_equal("x")
  end

  it "split('') raises Python's empty-separator ValueError, like str.split('')" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "empty separator") { engine.apply(s("abc"), %(split(''))) }
  end

  # Python's str.split(sep, maxsplit): an explicit separator is literal and
  # maxsplit keeps the remainder (issue #2724).
  it "split with an explicit space keeps literal empty fields" do
    engine.apply(s("a  b"), %(split(' '))).as_a.map(&.as_s).must_equal(["a", "", "b"])
    engine.apply(s(" x"), %(split(' '))).as_a.map(&.as_s).must_equal(["", "x"])
  end

  it "split honours maxsplit, positional or keyword" do
    engine.apply(s("a|b|c"), %(split('|', 1))).as_a.map(&.as_s).must_equal(["a", "b|c"])
    engine.apply(s("a|b|c"), %(split('|', maxsplit=1))).as_a.map(&.as_s).must_equal(["a", "b|c"])
    engine.apply(s("a|b|c"), %(split('|', 0))).as_a.map(&.as_s).must_equal(["a|b|c"])
  end

  it "split(none) is Python's no-argument whitespace split" do
    engine.apply(s("a b"), "split(none)").as_a.map(&.as_s).must_equal(["a", "b"])
  end

  # Issue #3648: Python's int() rejects an explicit None maxsplit.
  it "split raises TypeError for an explicit None maxsplit" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "'NoneType' object cannot be interpreted as an integer") { engine.apply(s("a|b"), "split('|', none)") }
  end

  it "raises Python's TypeError wording for first/last on a non-iterable, like join" do
    # Issue #2441: a --check run of andrewrothstein.miniconda failed real
    # ansible on `installed_conda_version.stdout | regex_search(...) |
    # first`. Check mode skips the `command:` that registers the variable,
    # but its result still carries `stdout: ""`, so `regex_search` matches
    # nothing and returns None; `first(None)` is Python's
    # `list(None)`, i.e. "'NoneType' object is not iterable", which
    # ansible wraps as a failed task-arg finalization. krikri's lenient
    # non-array branch returned nil and passed the task instead.
    #
    # Same shared coercion `join` uses (issue #1781), verified against
    # ansible-core 2.21.6 for None and int.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.first' failed: 'NoneType' object is not iterable") do
      engine.apply(null_value, "first")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.last' failed: 'NoneType' object is not reversible") do
      engine.apply(null_value, "last")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.first' failed: 'int' object is not iterable") do
      engine.apply(JSON::Any.new(5), "first")
    end

    # Python's list(dict) iterates KEYS, so a dict is a valid sequence.
    hash = JSON.parse(%({"a": 1, "b": 2}))
    engine.apply(hash, "first").as_s.must_equal("a")
    engine.apply(hash, "last").as_s.must_equal("b")
  end

  it "rejects a wide integer literal operand as an int, not a float" do
    bigint = JSON::Any.new(Krikri.bigint_sentinel("9999999999999999999999"))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.reverse' failed: argument must be iterable: 'int' object is not iterable") do
      engine.apply(bigint, "reverse")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.sort' failed: 'int' object is not iterable") do
      engine.apply(bigint, "sort")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.last' failed: 'int' object is not reversible") do
      engine.apply(bigint, "last")
    end
  end

  it "strips the last path component with dirname, and keeps only it with basename" do
    # dirname/basename split a path the way Python's os.path does.
    engine.apply(s("/var/log/mysql/mysql.err"), "dirname").as_s.must_equal("/var/log/mysql")
    engine.apply(s("/var/log/mysql/mysql.err"), "basename").as_s.must_equal("mysql.err")
  end

  it "matches Python's os.path.dirname edge cases, not Crystal's File.dirname" do
    # Crystal's File.dirname returns "." for a bare component and
    # strips a trailing slash as insignificant; Python's os.path.dirname
    # (what the Ansible filter wraps) returns "" there and keeps the
    # head before a trailing slash. The difference decides `x or omit`
    # guards (xanmanning.k3s issue #664): Python's "" is falsy so the
    # guard yields omit, Crystal's "." was truthy and produced a real
    # path. All values below are live-verified os.path.dirname results.
    engine.apply(s(""), "dirname").as_s.must_equal("")
    engine.apply(s("foo"), "dirname").as_s.must_equal("")
    engine.apply(s("/foo"), "dirname").as_s.must_equal("/")
    engine.apply(s("/"), "dirname").as_s.must_equal("/")
    engine.apply(s("//"), "dirname").as_s.must_equal("//")
    engine.apply(s("a/b/"), "dirname").as_s.must_equal("a/b")
    engine.apply(s("a/b"), "dirname").as_s.must_equal("a")
    engine.apply(s("//a"), "dirname").as_s.must_equal("//")
  end

  it "reads a win_* path with ntpath rules" do
    # ansible's win_basename/win_dirname/win_splitdrive call Python's
    # ntpath (issue #2769), so a Windows path must not be split the
    # posixpath way the bare basename/dirname filters use.
    engine.apply(s("C:\\x\\y.txt"), "win_basename").as_s.must_equal("y.txt")
    engine.apply(s("C:\\x\\y.txt"), "win_dirname").as_s.must_equal("C:\\x")
    engine.apply(s("C:\\x\\y.txt"), "win_splitdrive").as_a.map(&.as_s)
      .must_equal(["C:", "\\x\\y.txt"])
    engine.apply(s("C:/x/y"), "win_dirname").as_s.must_equal("C:/x")
    engine.apply(s("\\\\server\\share\\d\\f"), "win_splitdrive").as_a.map(&.as_s)
      .must_equal(["\\\\server\\share", "\\d\\f"])
  end

  it "stringifies a bool operand the way Python's str() does" do
    # The shared string-filter handler map (issue #2745): real ansible
    # feeds the operand through to_text/to_bytes, so a bool is "True",
    # while JSON's "true" hashes and base64-encodes differently.
    engine.apply(JSON::Any.new(true), "b64encode").as_s.must_equal("VHJ1ZQ==")
    engine.apply(JSON::Any.new(true), "md5").as_s.must_equal("f827cf462f62848df37c5e1e94a4da74")
    engine.apply(JSON::Any.new(false), "sha1").as_s.must_equal("97cdbdc7feff827efb082a6b6dd2727237cd49fd")
  end

  it "re-templates a selectattr()-compared attribute that's itself an unrendered template string" do
    # A selectattr()-compared attribute that is itself an unrendered
    # template string is re-templated before comparison (Ansible's
    # recursive value re-templating), so it can match a literal.
    engine_with_vars = engine_with("security_package_state", JSON::Any.new("present"))
    value = JSON.parse(%([{"packages": ["chrony"], "state": "{{ security_package_state }}", "enabled": true}]))

    result = engine_with_vars.apply(value, %(selectattr('state', 'equalto', 'present')))
    result.as_a.size.must_equal(1)
  end

  it "selectattr() accepts a dotted path into a nested dict, Jinja2's own behavior" do
    # selectattr() accepts a dotted path into a nested dict
    # ('stat.exists' on a stat: result), following Jinja2's
    # make_attrgetter rather than treating it as one literal key.
    engine = engine_with
    value = JSON.parse(%([
      {"path": "/a", "stat": {"exists": false}},
      {"path": "/b", "stat": {"exists": true}}
    ]))

    result = engine.apply(value, %(selectattr('stat.exists', '==', True)))
    result.as_a.size.must_equal(1)
    result.as_a[0]["path"].as_s.must_equal("/b")
  end

  it "rejectattr() is selectattr()'s inverse, same dotted-attribute path support" do
    # rejectattr() is selectattr()'s inverse, with the same
    # dotted-attribute path support: it keeps the entries whose
    # 'stat.exists' is false.
    engine = engine_with
    value = JSON.parse(%([
      {"path": "/a", "stat": {"exists": false}},
      {"path": "/b", "stat": {"exists": true}}
    ]))

    result = engine.apply(value, %(rejectattr('stat.exists')))
    result.as_a.size.must_equal(1)
    result.as_a[0]["path"].as_s.must_equal("/a")

    all_exist = JSON.parse(%([
      {"path": "/a", "stat": {"exists": true}},
      {"path": "/b", "stat": {"exists": true}}
    ]))
    engine.apply_chain(all_exist, %(rejectattr('stat.exists') | list)).as_a.must_be_empty
  end

  it "selectattr() resolves a dotted path through nested dicts" do
    # Issue #127: a dotted attr must follow the nested value, not be
    # treated as one literal top-level key - selectattr('a.b', 'equalto',
    # 0) kept nothing, so a following `first` raised "No first item,
    # sequence was empty." where Ansible selects the matching entries.
    engine = engine_with
    value = JSON.parse(%([{"a": {"b": 0}}, {"a": {"b": 1}}]))

    result = engine.apply(value, %(selectattr('a.b', 'equalto', 0)))
    result.as_a.size.must_equal(1)
    result.as_a[0]["a"]["b"].as_i.must_equal(0)
  end

  it "selectattr() treats an all-digit dotted segment as a list index" do
    # Jinja2's make_attrgetter converts an all-digit path segment to an
    # integer index: '1.rc' on [[1, {"rc": 0}]] reads the second list
    # element's "rc", not a dict key "1" (issue #127's zip shape).
    engine = engine_with
    value = JSON.parse(%([[1, {"rc": 0}], [1, {"rc": 1}]]))

    result = engine.apply(value, %(selectattr('1.rc', 'equalto', 0)))
    result.as_a.size.must_equal(1)
    result.as_a[0][1]["rc"].as_i.must_equal(0)
  end

  it "rejectattr() resolves a dotted path through nested dicts" do
    engine = engine_with
    value = JSON.parse(%([{"a": {"b": 0}}, {"a": {"b": 1}}]))

    result = engine.apply(value, %(rejectattr('a.b', 'equalto', 0)))
    result.as_a.size.must_equal(1)
    result.as_a[0]["a"]["b"].as_i.must_equal(1)
  end

  it "unescapes a real Python/Jinja2 string literal's own backslash escapes when used as a filter argument" do
    # Filter arguments are unescaped as Python/Jinja2 string literals:
    # a `\\d` in the literal arrives as the digit-class `\d`, not a
    # literal backslash-d.
    engine.apply(JSON.parse(%(["0.0.0.0:9100"])), %(reject('match', '.+:\\\\d+$'))).as_a.must_be_empty
  end

  it "select()/reject() test bare list elements directly" do
    # select()/reject() test bare list elements directly (unlike
    # selectattr()/rejectattr()), applying the named test per item.
    engine.apply(JSON.parse(%(["0.0.0.0:9100"])), %(reject('match', '.+:\\d+$'))).as_a.must_be_empty
    engine.apply(JSON.parse(%([":9100"])), %(reject('match', '.+:\\d+$'))).as_a.must_equal([JSON::Any.new(":9100")])
    engine.apply(JSON.parse(%(["0.0.0.0:9100"])), %(select('match', '.+:\\d+$'))).as_a.must_equal([JSON::Any.new("0.0.0.0:9100")])
  end

  it "select()/reject() default to Jinja2 truthiness when no test name is given" do
    engine.apply(JSON.parse(%([true, false, 1, 0, "", "x"])), "select").as_a.must_equal(
      [JSON::Any.new(true), JSON::Any.new(1_i64), JSON::Any.new("x")]
    )
  end

  it "select()/reject() support the 'equalto' test on bare items too" do
    engine.apply(JSON.parse(%([1, 2, 3])), %(reject('equalto', 2))).as_a.must_equal([JSON::Any.new(1_i64), JSON::Any.new(3_i64)])
  end

  it "sums a selected list's own attribute values (list concatenation, not just numeric addition)" do
    # `sum(attribute='packages', start=[])` concatenates: with a
    # list-valued start:, Jinja2's sum() concatenates rather than
    # numerically adds.
    engine_with_vars = engine_with
    value = JSON.parse(%([{"packages": ["foo", "bar"]}, {"packages": ["baz"]}]))

    result = engine_with_vars.apply(value, %(sum(attribute='packages', start=[])))
    result.as_a.map(&.as_s).must_equal(["foo", "bar", "baz"])
  end

  it "treats an explicit none sum attribute as omitted" do
    engine.apply(JSON.parse("[1,2,3]"), %(sum(attribute=none))).as_i.must_equal(6)
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.sum' failed: unsupported operand type(s) for +: 'int' and '_AnsibleLazyTemplateDict'") do
      engine.apply(JSON.parse(%([{"a":1}])), %(sum(attribute=none)))
    end
  end

  it "resolves a parenthesized ternary as a default() argument" do
    # A parenthesized ternary as a default() argument resolves:
    # the outer parens put the " if "/" else " one level deep.
    engine = engine_with("vault_install_hashi_repo", JSON::Any.new(false))

    result = engine.apply(JSON::Any.new(""), %(default(('/opt/vault/tls' if (vault_install_hashi_repo) else '/etc/vault/tls'), true)))
    result.as_s.must_equal("/etc/vault/tls")
  end

  it "resolves a bare boolean literal as default()'s own fallback argument" do
    # A bare boolean literal as default()'s fallback argument
    # resolves to the literal, not a variable lookup on "false".
    engine = engine_with
    engine.apply(JSON::Any.new(""), "default(false, true)").as_bool.must_equal(false)
    engine.apply(JSON::Any.new(""), "default(true, true)").as_bool.must_equal(true)
  end

  it "re-templates default()'s own fallback variable when its raw value is unrendered Jinja" do
    # A variable whose own raw value is unrendered Jinja is
    # re-rendered when used as default()'s fallback (and as
    # selectattr/sum's argument): the plain-lookup fallback has a
    # re-render guard.
    engine = engine_named(fallback_var: JSON::Any.new("{{ real_val }}"), real_val: JSON::Any.new("resolved"))
    engine.apply(null_value, "default(fallback_var)").as_s.must_equal("resolved")
  end

  it "regex_findall extracts every non-overlapping match, groups as a nested list" do
    engine = engine_with
    result = engine.apply(s("abc123  file1.tar.gz"), %(regex_findall('^([a-fA-F0-9]+)\\s+(.+)$'))).as_a
    result.size.must_equal(1)
    result[0].as_a.map(&.as_s).must_equal(["abc123", "file1.tar.gz"])
  end

  it "regex_findall with exactly ONE capture group returns a flat list of scalars, not one-element arrays" do
    # Exactly one capture group returns a flat list of scalars
    # (Python re.findall): MatchData#size counts group 0 too, so one
    # real group already has size == 2.
    engine = engine_with
    result = engine.apply(s("Ready for use: >JDK 26<"), %(regex_findall('Ready for use:.*>JDK ([\\d]+)<'))).as_a
    result.map(&.as_s).must_equal(["26"])
  end

  it "flatten collapses nested lists by default, skipping nulls" do
    v = JSON::Any.new([JSON.parse(%([1, [2, 3]])), null_value, JSON.parse("4")])
    engine = engine_with
    engine.apply(v, "flatten").as_a.map(&.as_i64).must_equal([1_i64, 2_i64, 3_i64, 4_i64])
  end

  it "flatten over a dict operand iterates to its keys, never its values" do
    # Verified vs ansible-playbook 2.19.11: core.py's `for element in
    # mylist` on a dict iterates to its KEYS, and a dict nested INSIDE
    # the input stays an ordinary item.
    v = JSON.parse(%({"extra_thing": ["A", "B"], "plain": "x", "nested_dict": {"deep": 1}}))
    engine = engine_with
    engine.apply(v, "flatten(levels=1)").as_a.map(&.as_s).must_equal(["extra_thing", "plain", "nested_dict"])
  end

  it "flatten keeps a dict nested inside the input as an ordinary item" do
    # Same verification vs 2.19.11 as the dict-operand test above: only
    # the operand itself iterates to keys; an element that is a dict is
    # not a Python Sequence, so it is appended untouched.
    v = JSON.parse(%([{"z": 1}, "b"]))
    engine = engine_with
    engine.apply(v, "flatten").as_a.must_equal(JSON.parse(%([{"z": 1}, "b"])).as_a)
  end

  it "map('regex_findall', pattern) preserves the pattern's quoting instead of mangling it into an empty match, real bug found live-verifying prometheus.prometheus.node_exporter" do
    # map()'s filter-name form preserves the pattern's quoting: a
    # string-literal argument is re-parsed as an expression without
    # stripping its quote characters.
    v = JSON::Any.new(["abc123  file1.tar.gz", "def456  file2.tar.gz"].map { |str| JSON::Any.new(str) })
    engine = engine_with
    result = engine.apply(v, %(map('regex_findall', '^([a-fA-F0-9]+)\\s+(.+)$'))).as_a
    result.map { |mat| mat.as_a[0].as_a.map(&.as_s) }.must_equal([["abc123", "file1.tar.gz"], ["def456", "file2.tar.gz"]])
  end

  it "dict(iterable_of_pairs) builds a dict from a positional iterable, not just kwargs" do
    # Ansible's Templar exposes actual Python's `dict` builtin
    # (not Jinja2's own `**kwargs`-only `dict` global) - the full
    # real-world shape (splitlines/regex_findall/flatten/reverse
    # chained into dict()) is covered end-to-end by
    # expression_evaluator_test.cr; this is the narrower dict()-only case.
    result = Krikri::VariableSubstitutor::ExpressionEvaluator.new({"pairs" => JSON.parse(%([["a", 1], ["b", 2]]))}).evaluate("dict(pairs)")
    (JSON.parse(result) rescue nil).must_equal(JSON.parse(%({"a": 1, "b": 2})))
  end

  it "dict2items converts a flat dict to a list of {key, value} dicts in insertion order, defaults to key_name='key' value_name='value'" do
    # Ansible's own filter, not standard Jinja2: converts a flat dict to
    # {key, value} dicts in insertion order, for `with_dict` loops.
    input = JSON.parse(%({"a": 1, "b": 2, "c": 3}))
    result = engine.apply(input, "dict2items").as_a
    result.size.must_equal(3)
    result.map(&.as_h).map { |hval| {hval["key"].as_s => hval["value"].as_i} }.must_equal([{"a" => 1_i64}, {"b" => 2_i64}, {"c" => 3_i64}])
  end

  it "dict2items honors custom key_name and value_name kwargs" do
    # Ansible accepts `dict2items(key_name='k', value_name='v')`
    # for callers that want the field names to be something other
    # than the defaults - the kwarg name itself is the caller's
    # choice, not hardcoded.
    input = JSON.parse(%({"x": "foo", "y": "bar"}))
    result = engine.apply(input, %(dict2items(key_name='name', value_name='data'))).as_a
    result.size.must_equal(2)
    result[0].as_h.keys.sort!.must_equal(["data", "name"])
    result[0].as_h["name"].as_s.must_equal("x")
    result[0].as_h["data"].as_s.must_equal("foo")
  end

  it "dict2items returns an empty list for an empty dict input" do
    engine.apply(JSON.parse(%({})), "dict2items").as_a.must_equal([] of JSON::Any)
  end

  it "dict2items raises on non-dict input, like Ansible" do
    # Live-verified against ansible-core 2.19: `none | dict2items` fails
    # with "dict2items requires a dictionary, got <class 'NoneType'>
    # instead." (and likewise for a scalar); `| default({})` is the
    # role-side guard.
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.dict2items' failed: dict2items requires a dictionary, got <class 'NoneType'> instead.") do
      engine.apply(null_value, "dict2items")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.dict2items' failed: dict2items requires a dictionary, got <class 'str'> instead.") do
      engine.apply(s("not a dict"), "dict2items")
    end
  end

  it "items2dict is the inverse of dict2items and produces the original dict for a clean round-trip" do
    # Same Ansible-extension status as dict2items.
    original = JSON.parse(%({"a": 1, "b": 2, "c": 3}))
    items = engine.apply(original, "dict2items").as_a
    roundtrip = engine.apply(JSON::Any.new(items), "items2dict").as_h
    roundtrip.must_equal(original.as_h)
  end

  it "items2dict honors custom key_name and value_name kwargs matching dict2items" do
    input = JSON.parse(%([{"name": "x", "data": "foo"}, {"name": "y", "data": "bar"}]))
    result = engine.apply(input, %(items2dict(key_name='name', value_name='data'))).as_h
    result["x"].as_s.must_equal("foo")
    result["y"].as_s.must_equal("bar")
  end

  it "items2dict on later-list-wins semantics for key collisions (matches combine()'s precedence)" do
    # If two list elements claim the same key_name, the later one
    # overwrites the earlier - Ansible's items2dict uses the same
    # later-wins precedence as combine().
    input = JSON.parse(%([{"key": "a", "value": 1}, {"key": "a", "value": 2}]))
    result = engine.apply(input, "items2dict").as_h
    result["a"].as_i.must_equal(2)
  end

  it "items2dict raises on list elements that are not dicts or miss a field, like Ansible" do
    # Live-verified against ansible-core 2.21.6: real builds the dict with
    # a generator, so a non-mapping element trips TypeError ("requires a
    # list of dictionaries") while a mapping that misses a field trips
    # KeyError ("requires each dictionary in the list to contain the keys
    # ...") - two different messages.
    input = JSON.parse(%([{"key": "a", "value": 1}, "not a dict"]))
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.items2dict' failed: items2dict requires a list of dictionaries, got [{'key': 'a', 'value': 1}, 'not a dict'] instead.") do
      engine.apply(input, "items2dict")
    end
    missing = JSON.parse(%([{"other": 1}]))
    assert_raises_message(KrikriJinja::TemplateError,
      "items2dict requires each dictionary in the list to contain the keys 'key' and 'value'") do
      engine.apply(missing, "items2dict")
    end
  end

  it "items2dict keeps a non-string key_name field's integer type (issue #2770)" do
    # The JSON model stringifies dict keys, so the engine marks the int key:
    # the host renders it bare in Python repr and quotes it in JSON, exactly
    # like real ansible (`{1: 'x'}` / `{"1": "x"}`).
    input = JSON.parse(%([{"key": 1, "value": "x"}]))
    result = engine.apply(input, "items2dict").as_h
    result.keys.must_equal(["\u0000i:1"])
    result["\u0000i:1"].as_s.must_equal("x")
    FilterCore.to_json(engine.apply(input, "items2dict")).must_equal(%({"1": "x"}))
  end

  it "items2dict raises on a null input" do
    # Ansible's items2dict raises on a null input: ansible-core
    # 2.19.11 fails `null | items2dict` ("items2dict requires a
    # list, got <class 'NoneType'> instead.") rather than returning
    # an empty dict.
    input = JSON.parse(%(null))
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.items2dict' failed: items2dict requires a list, got <class 'NoneType'> instead.") do
      engine.apply(input, "items2dict")
    end
  end

  it "ternary picks true_val for a truthy condition and false_val for a falsy one" do
    engine.apply(JSON::Any.new(true), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(JSON::Any.new(false), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON.parse(%(0)), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON.parse(%(1)), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(s(""), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON.parse(%([])), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON.parse(%([1])), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(JSON.parse(%({})), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON.parse(%(null)), "ternary('yes', 'no')").as_s.must_equal("no")
  end

  it "ternary treats the string conditions \"0\"/\"false\"/\"False\" as truthy, like Ansible's Python bool()" do
    engine.apply(s("0"), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(s("false"), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(s("False"), "ternary('yes', 'no')").as_s.must_equal("yes")
    engine.apply(s("no"), "ternary('yes', 'no')").as_s.must_equal("yes")
  end

  it "ternary resolves a bare `omit` argument to the omit sentinel, which drops the param downstream" do
    engine.apply(JSON::Any.new(false), "ternary('x', omit)").raw.must_equal(Krikri::OMIT_SENTINEL)
    engine.apply(JSON::Any.new(true), "ternary(omit, 'no')").raw.must_equal(Krikri::OMIT_SENTINEL)
    engine.apply(JSON::Any.new(false), "ternary('x', 'omit')").as_s.must_equal("omit")
  end

  it "ternary returns the third (none_val) argument for a null condition, like Ansible" do
    engine.apply(JSON.parse(%(null)), "ternary('yes', 'no', 'n/a')").as_s.must_equal("n/a")
    engine.apply(JSON.parse(%(null)), "ternary('yes', 'no')").as_s.must_equal("no")
    engine.apply(JSON::Any.new(true), "ternary('yes', 'no', 'n/a')").as_s.must_equal("yes")
    engine.apply(JSON::Any.new(false), "ternary('yes', 'no', 'n/a')").as_s.must_equal("no")
  end

  it "ternary raises on missing true_val/false_val arguments, like Ansible's Python signature" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.ternary' failed: ternary() missing 1 required positional argument: 'false_val'") do
      engine.apply(JSON::Any.new(false), "ternary('yes')")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.ternary' failed: ternary() missing 2 required positional arguments: 'true_val' and 'false_val'") do
      engine.apply(JSON::Any.new(true), "ternary()")
    end
  end

  it "ternary resolves variable-reference arguments against the engine's vars" do
    vars_engine = engine_with("picked", JSON.parse(%("the-var-value")))
    vars_engine.apply(JSON::Any.new(true), "ternary(picked, 'no')").as_s.must_equal("the-var-value")
  end

  it "b64encode/b64decode round-trip" do
    encoded = engine.apply(s("hello world"), "b64encode").as_s
    encoded.must_equal("aGVsbG8gd29ybGQ=")
    engine.apply(JSON::Any.new(encoded), "b64decode").as_s.must_equal("hello world")
  end

  it "b64decode raises on invalid input" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.b64decode' failed: Incorrect padding") do
      engine.apply(s("not valid base64!!"), "b64decode")
    end
  end

  it "from_json parses a JSON string into a real structure" do
    result = engine.apply(s(%({"a": 1, "b": [2, 3]})), "from_json")
    result.as_h["a"].as_i.must_equal(1)
    result.as_h["b"].as_a.map(&.as_i).must_equal([2, 3])
  end

  it "from_json rejects non-string input with json.loads' TypeError wording" do
    # The marked bigint is a YAML-sourced wide int, which real reports as
    # its datatag class; the other shapes use the shared operand type-name
    # spelling (live-verified vs 2.21.6).
    [
      {JSON::Any.new(Krikri.bigint_sentinel("999999999999999999999999")), "_AnsibleTaggedInt"},
      {JSON::Any.new(false), "bool"},
      {null_value, "NoneType"},
      {JSON::Any.new(7_i64), "int"},
      {JSON::Any.new(1.5), "_AnsibleTaggedFloat"},
      {JSON.parse("[1]"), "_AnsibleLazyTemplateList"},
      {JSON.parse("{\"a\": 1}"), "_AnsibleLazyTemplateDict"},
    ].each do |value, type_name|
      assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
        "The filter plugin 'ansible.builtin.from_json' failed: " \
        "the JSON object must be str, bytes or bytearray, not #{type_name}") do
        engine.apply(value, "from_json")
      end
    end
  end

  it "from_yaml/from_yaml_all return a marked bigint unchanged" do
    bigint = JSON::Any.new(Krikri.bigint_sentinel("999999999999999999999999"))
    engine.apply(bigint, "from_yaml").must_equal(bigint)
    engine.apply(bigint, "from_yaml_all").must_equal(bigint)
  end

  it "from_yaml parses a YAML string into a real structure" do
    result = engine.apply(s("a: 1\nb:\n  - 2\n  - 3\n"), "from_yaml")
    result.as_h["a"].as_i.must_equal(1)
    result.as_h["b"].as_a.map(&.as_i).must_equal([2, 3])
  end

  it "to_yaml dumps a structure as a YAML string" do
    result = engine.apply(JSON.parse(%({"b": 2, "a": 1})), "to_yaml").as_s
    result.must_include("a: 1")
    result.must_include("b: 2")
  end

  it "checksum computes a sha1 hex digest" do
    engine.apply(s("hello"), "checksum").as_s.must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
  end

  it "union combines two lists preserving order and dedup" do
    vars_engine = engine_with("other", JSON.parse(%([2, 3, 4])))
    result = vars_engine.apply(JSON.parse(%([1, 2, 3])), "union(other)")
    result.as_a.map(&.as_i).must_equal([1, 2, 3, 4])
  end

  it "path_join joins a list of path components, an absolute one resets" do
    engine.apply(JSON.parse(%(["a", "b", "c.txt"])), "path_join").as_s.must_equal("a/b/c.txt")
    engine.apply(JSON.parse(%(["a", "/b", "c.txt"])), "path_join").as_s.must_equal("/b/c.txt")
  end

  it "splitext splits a path into [root, ext]" do
    result = engine.apply(s("/etc/foo.conf"), "splitext").as_a
    result.map(&.as_s).must_equal(["/etc/foo", ".conf"])
  end

  it "urldecode percent-decodes a string" do
    engine.apply(s("hello%20world"), "urldecode").as_s.must_equal("hello world")
  end

  # urllib.parse.urlsplit through helpers.object_to_dict: the netloc keeps
  # the userinfo, port is an int or null, absent components are null and
  # the keys come in dir() order (issue #2727).
  it "urlsplit returns the full breakdown dict with no argument" do
    result = engine.apply(s("https://user:pass@example.com:8080/path?q=1#frag"), "urlsplit").as_h
    result.keys.must_equal(%w(fragment hostname netloc password path port query scheme username))
    result["scheme"].as_s.must_equal("https")
    result["netloc"].as_s.must_equal("user:pass@example.com:8080")
    result["hostname"].as_s.must_equal("example.com")
    result["port"].as_i64.must_equal(8080)
    result["username"].as_s.must_equal("user")
    result["password"].as_s.must_equal("pass")
    result["path"].as_s.must_equal("/path")
    result["query"].as_s.must_equal("q=1")
    result["fragment"].as_s.must_equal("frag")
  end

  it "urlsplit returns null for absent components and an int port only when present" do
    result = engine.apply(s("https://example.com/path"), "urlsplit").as_h
    result["port"].raw.must_be_nil
    result["username"].raw.must_be_nil
    result["password"].raw.must_be_nil
    result["hostname"].as_s.must_equal("example.com")
  end

  it "urlsplit returns a single component when given one" do
    engine.apply(s("https://example.com/path"), "urlsplit('hostname')").as_s.must_equal("example.com")
  end

  it "urlsplit rejects an unknown component with the plugin error" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError, "unknown URL component: nope") do
      engine.apply(s("https://x/y"), "urlsplit('nope')")
    end
  end

  it "zip combines lists element-wise, truncating to the shortest" do
    vars_engine = engine_with("other", JSON.parse(%(["x", "y"])))
    result = vars_engine.apply(JSON.parse(%([1, 2, 3])), "zip(other)").as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["1", "x"], ["2", "y"]])
  end

  it "zip_longest pads shorter lists with fillvalue" do
    vars_engine = engine_with("other", JSON.parse(%(["x"])))
    result = vars_engine.apply(JSON.parse(%([1, 2])), %(zip_longest(other, fillvalue="-"))).as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["1", "x"], ["2", "-"]])
  end

  it "zip is N-way (ansible-core 2.19: every positional is another list)" do
    result = engine.apply(JSON.parse(%([1])), "zip([2], [3], [4])").as_a
    result.map { |row| row.as_a.map(&.as_i) }.must_equal([[1, 2, 3, 4]])
  end

  it "zip_longest treats a positional third argument as a list, never the fill" do
    # Live-verified against ansible-core 2.19.11: only the
    # fillvalue= KWARG sets the pad; a positional '-' is a third list
    # and the padding stays null.
    result = engine.apply(JSON.parse(%([1, 2])), "zip_longest([3], '-')").as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["1", "3", "-"], ["2", "", ""]])
  end

  it "product computes the Cartesian product with another list" do
    vars_engine = engine_with("other", JSON.parse(%([1, 2])))
    result = vars_engine.apply(JSON.parse(%(["a", "b"])), "product(other)").as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["a", "1"], ["a", "2"], ["b", "1"], ["b", "2"]])
  end

  it "product applies repeat= to repeat the whole pool" do
    result = engine.apply(JSON.parse(%([1, 2])), "product(repeat=2)").as_a
    result.map { |row| row.as_a.map(&.as_i) }.must_equal([[1, 1], [1, 2], [2, 1], [2, 2]])
  end

  it "regex_escape escapes regex special characters" do
    engine.apply(s("1.2.3"), "regex_escape").as_s.must_equal("1\\.2\\.3")
  end

  it "to_nice_json pretty-prints with sorted keys by default" do
    # Real to_nice_json is json.dumps(indent=4, sort_keys=True) - 4-space.
    result = engine.apply(JSON.parse(%({"b": 1, "a": 2})), "to_nice_json").as_s
    result.must_equal(%({\n    "a": 2,\n    "b": 1\n}))
  end

  # issue #3881: the FilterEngine copies of to_json/to_nice_json share
  # to_json's profile/vault_to_text/preprocess_unsafe parameter handling.
  it "to_nice_json and to_json accept to_json's named parameters" do
    engine.apply(JSON.parse(%({"a": 1})), "to_nice_json(profile='tagless')").as_s
      .must_equal(%({\n    "a": 1\n}))
    engine.apply(JSON.parse(%({"a": 1})), "to_nice_json(vault_to_text=true)").as_s
      .must_equal(%({\n    "a": 1\n}))
    engine.apply(JSON.parse(%({"a": 1})), "to_json(profile='tagless')").as_s
      .must_equal(%({"a": 1}))
    engine.apply(JSON.parse(%({"a": 1})), "to_json('tagless')").as_s
      .must_equal(%({"a": 1}))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "Only one of `vault_to_text` or `profile` can be specified.") do
      engine.apply(JSON.parse(%({"a": 1})), "to_json(profile='tagless', vault_to_text=true)")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "Unknown profile name 'bogus'.") do
      engine.apply(JSON.parse(%({"a": 1})), "to_nice_json(profile='bogus')")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "json.dumps() got multiple values for keyword argument 'cls'") do
      engine.apply(JSON.parse(%({"a": 1})), "to_json(cls=none)")
    end
  end

  # issue #4015: real to_json(a, ...) binds the piped value to positional `a`,
  # so a keyword `a` duplicates that binding before json.dumps validates its
  # own kwargs.
  it "to_json rejects an a keyword as a positional collision" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "to_json() got multiple values for argument 'a'") do
      engine.apply(JSON.parse(%({"a": 1})), "to_json(a=1)")
    end
  end

  # issue #4018: real ansible imports a dotted profile as a module, so a module
  # without Encoder (os.path -> posixpath) fails with Python's AttributeError.
  it "reports Python's AttributeError for a dotted profile module without Encoder" do
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "module 'posixpath' has no attribute 'Encoder'") do
      engine.apply(JSON.parse(%({"a": 1})), "to_json(profile='os.path')")
    end
  end

  it "human_readable formats a byte count" do
    engine.apply(JSON::Any.new(1024_i64), "human_readable").as_s.must_equal("1.00 KB")
    engine.apply(JSON::Any.new(500_i64), "human_readable").as_s.must_equal("500.00 Bytes")
  end

  it "human_to_bytes parses a human-readable size back to bytes" do
    engine.apply(s("1KB"), "human_to_bytes").as_i64.must_equal(1024)
    engine.apply(s("2GB"), "human_to_bytes").as_i64.must_equal(2_i64 * 1024 * 1024 * 1024)
  end

  it "md5/sha1 compute standalone hex digests" do
    engine.apply(s("hello"), "md5").as_s.must_equal("5d41402abc4b2a76b9719d911017c592")
    engine.apply(s("hello"), "sha1").as_s.must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
  end

  # HOME is process-global and ENV_MUTEX only serializes serial-vs-serial,
  # while a non-serial test keeps reading HOME right through the window
  # (issue #1191). Expanding `~` from a substituted HOME needs the whole
  # process quiesced, which is what exclusive! provides.
  describe "expanduser from a substituted HOME" do
    exclusive!

    it "expanduser expands a leading ~" do
      original_home = ENV["HOME"]?
      ENV["HOME"] = "/home/testuser"
      begin
        engine.apply(s("~/foo"), "expanduser").as_s.must_equal("/home/testuser/foo")
        engine.apply(s("~"), "expanduser").as_s.must_equal("/home/testuser")
        engine.apply(s("/already/absolute"), "expanduser").as_s.must_equal("/already/absolute")
      ensure
        original_home ? (ENV["HOME"] = original_home) : ENV.delete("HOME")
      end
    end
  end

  # The expandvars test below mutates ENV, so it holds STATE_MUTEX
  # (serial!) for its window; it restores the variable in an ensure
  # so a failure cannot leak it to other tests. The expanduser
  # describe above stays exclusive! because it substitutes HOME,
  # which non-serial tests keep reading (issue #1191).
  describe "expandvars from a substituted environment" do
    serial!

    it "expandvars expands $VAR/${VAR} from the controller's environment" do
      ENV["CRYSTAL_ANSIBLE_SPEC_EXPANDVAR"] = "hello"
      begin
        engine.apply(s("value=$CRYSTAL_ANSIBLE_SPEC_EXPANDVAR"), "expandvars").as_s.must_equal("value=hello")
        engine.apply(s("value=${CRYSTAL_ANSIBLE_SPEC_EXPANDVAR}!"), "expandvars").as_s.must_equal("value=hello!")
      ensure
        ENV.delete("CRYSTAL_ANSIBLE_SPEC_EXPANDVAR")
      end
    end
  end

  it "normpath collapses . and .. without absolutizing" do
    engine.apply(s("a/./b/../c"), "normpath").as_s.must_equal("a/c")
    engine.apply(s("/a/b/../../c"), "normpath").as_s.must_equal("/c")
    engine.apply(s("../a/b"), "normpath").as_s.must_equal("../a/b")
  end

  it "relpath computes a path relative to start=" do
    engine.apply(s("/a/b/c"), "relpath('/a')").as_s.must_equal("b/c")
    engine.apply(s("/a/b/c"), "relpath(start='/a')").as_s.must_equal("b/c")
  end

  it "relpath absolutizes both sides against the cwd and rejects an empty path" do
    cwd_parts = Path[Dir.current].to_s.split('/').reject(&.empty?)
    engine.apply(s("a"), "relpath('/')").as_s.must_equal((cwd_parts + ["a"]).join("/"))
    absolute_path = (cwd_parts + ["a", "b"]).join("/")
    engine.apply(s("/#{absolute_path}"), "relpath('x')").as_s.must_equal("../a/b")
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.relpath' failed: no path specified") do
      engine.apply(s(""), "relpath('x')")
    end
  end

  it "commonpath finds the longest common directory prefix" do
    engine.apply(JSON.parse(%(["/a/b/c", "/a/b/d", "/a/be"])), "commonpath").as_s.must_equal("/a")
  end

  it "log computes natural log by default, arbitrary base otherwise" do
    engine.apply(JSON::Any.new(Math::E), "log").as_f.must_be_close_to(1.0, 0.0001)
    engine.apply(JSON::Any.new(8.0), "log(2)").as_f.must_be_close_to(3.0, 0.0001)
    engine.apply(JSON::Any.new(8.0), "log(base=2)").as_f.must_be_close_to(3.0, 0.0001)
  end

  it "pow raises value to a power" do
    engine.apply(JSON::Any.new(2.0), "pow(10)").as_f.must_be_close_to(1024.0, 0.0001)
  end

  it "log and pow propagate NaN like CPython" do
    nan = JSON::Any.new(Float64::NAN)
    nan_engine = engine_named(nan: nan)
    nan_engine.apply(nan, "log").as_f.nan?.must_equal(true)
    nan_engine.apply(nan, "log(10)").as_f.nan?.must_equal(true)
    nan_engine.apply(nan, "log(8)").as_f.nan?.must_equal(true)
    nan_engine.apply(JSON::Any.new(8.0), "log(nan)").as_f.nan?.must_equal(true)
    nan_engine.apply(JSON::Any.new(-2.0), "pow(nan)").as_f.nan?.must_equal(true)
  end

  it "pow rejects a missing exponent with CPython's binding wording" do
    # Ansible's pow is CPython's power(x, y): the exponent y is a required
    # positional argument, so a call with no exponent fails the binding with
    # "power() missing 1 required positional argument: 'y'" instead of
    # defaulting the exponent to 0 and rendering 1.0 (issue #3811).
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.pow' failed: " \
      "power() missing 1 required positional argument: 'y'") do
      engine.apply(JSON::Any.new(2.0), "pow")
    end
    engine.apply(JSON::Any.new(2.0), "pow(10)").as_f.must_be_close_to(1024.0, 0.0001)
  end

  it "to_uuid produces a deterministic UUID5 for the same input" do
    a = engine.apply(s("hello"), "to_uuid").as_s
    b = engine.apply(s("hello"), "to_uuid").as_s
    a.must_equal(b)
    a.must_match(/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  end

  it "symmetric_difference returns elements in exactly one of the two lists" do
    vars_engine = engine_with("other", JSON.parse(%([2, 3, 4])))
    result = vars_engine.apply(JSON.parse(%([1, 2, 3])), "symmetric_difference(other)").as_a.map(&.as_i).sort!
    result.must_equal([1, 4])
  end

  it "combinations generates every n-length combination" do
    result = engine.apply(JSON.parse(%([1, 2, 3])), "combinations(2)").as_a
    result.map { |itm| itm.as_a.map(&.as_i) }.must_equal([[1, 2], [1, 3], [2, 3]])
  end

  it "permutations generates every n-length ordered arrangement" do
    result = engine.apply(JSON.parse(%([1, 2])), "permutations").as_a
    result.map { |pth| pth.as_a.map(&.as_i) }.must_equal([[1, 2], [2, 1]])
  end

  it "combinations/permutations reject a non-int r with Python's own wording" do
    # itertools' r goes through operator.index(): only ints pass (bool is
    # the int subclass it is), combinations names each rejecting type,
    # permutations uses one wording for all of them but keeps None as its
    # full-length default (issue #3812, live-verified vs ansible-core
    # 2.21.6 on CPython 3.13).
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.combinations' failed: " \
      "'str' object cannot be interpreted as an integer") do
      engine.apply(JSON.parse(%([1, 2, 3])), "combinations('2')")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.permutations' failed: Expected int as r") do
      engine.apply(JSON.parse(%([1, 2, 3])), "permutations('2')")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.combinations' failed: " \
      "'float' object cannot be interpreted as an integer") do
      engine.apply(JSON.parse(%([1, 2, 3])), "combinations(2.5)")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.permutations' failed: Expected int as r") do
      engine.apply(JSON.parse(%([1, 2, 3])), "permutations(2.5)")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.combinations' failed: " \
      "'NoneType' object cannot be interpreted as an integer") do
      engine.apply(JSON.parse(%([1, 2, 3])), "combinations(None)")
    end

    # permutations keeps an explicit None as its full-length default, and
    # a bool r converts like the int subclass it is.
    result = engine.apply(JSON.parse(%([1, 2, 3])), "permutations(None)").as_a
    result.map { |pth| pth.as_a.map(&.as_i) }.must_equal(
      [[1, 2, 3], [1, 3, 2], [2, 1, 3], [2, 3, 1], [3, 1, 2], [3, 2, 1]])
    result = engine.apply(JSON.parse(%([1, 2, 3])), "combinations(true)").as_a
    result.map { |itm| itm.as_a.map(&.as_i) }.must_equal([[1], [2], [3]])
    result = engine.apply(JSON.parse(%([1, 2, 3])), "permutations(true)").as_a
    result.map { |pth| pth.as_a.map(&.as_i) }.must_equal([[1], [2], [3]])
  end

  it "rekey_on_member converts a list of dicts into a dict keyed by a field" do
    input = JSON.parse(%([{"name": "a", "v": 1}, {"name": "b", "v": 2}]))
    result = engine.apply(input, "rekey_on_member('name')").as_h
    result["a"].as_h["v"].as_i.must_equal(1)
    result["b"].as_h["v"].as_i.must_equal(2)
  end

  it "rekey_on_member keeps a non-string member's native key type" do
    # Real builds a Python dict, so an int member stays an int key (its
    # marked-key encoding here) and only a string lookup misses.
    input = JSON.parse(%([{"id": 5, "v": 1}]))
    result = engine.apply(input, "rekey_on_member('id')").as_h
    key = result.keys.first
    Krikri.key_marker_value(key).try(&.as_i).must_equal(5)
    result[key].as_h["v"].as_i.must_equal(1)
  end

  it "rekey_on_member accepts duplicates= as a kwarg" do
    input = JSON.parse(%([{"name": "a", "v": 1}, {"name": "a", "v": 2}]))
    result = engine.apply(input, "rekey_on_member('name', duplicates='overwrite')").as_h
    result["a"].as_h["v"].as_i.must_equal(2)
  end

  it "rekey_on_member reads the key= keyword" do
    input = JSON.parse(%([{"name": "a", "v": 1}]))
    result = engine.apply(input, "rekey_on_member(key='name')").as_h
    result["a"].as_h["v"].as_i.must_equal(1)
  end

  it "rekey_on_member refuses an unknown keyword like member=" do
    input = JSON.parse(%([{"name": "a", "v": 1}]))
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.rekey_on_member' failed: " \
      "rekey_on_member() got an unexpected keyword argument 'member'") do
      engine.apply(input, "rekey_on_member(member='name')")
    end
  end

  it "rekey_on_member raises Python's missing key argument error instead of searching for ''" do
    input = JSON.parse(%([{"id": 1}]))
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.rekey_on_member' failed: " \
      "rekey_on_member() missing 1 required positional argument: 'key'") do
      engine.apply(input, "rekey_on_member")
    end
  end

  it "extract indexes into a container using the piped value" do
    vars_engine = engine_with("container", JSON.parse(%(["zero", "one", "two"])))
    vars_engine.apply(JSON::Any.new(1_i64), "extract(container)").as_s.must_equal("one")
  end

  it "extract raises on a missing hash key, like Ansible" do
    # Found in dirless-infra: `groups['backend_nodes'] | map('extract',
    # hostvars, 'ansible_host')` with no host carrying `ansible_host`
    # must hard-fail (real: "object of type 'HostVarsVars' has no
    # attribute 'ansible_host'"), not silently return nil and let the
    # playbook run on with bad data. The wording matches
    # ansible-core 2.19.11's own two shapes, live-verified: a hostvars
    # container says HostVarsVars, any other dict says dict.
    vars_engine = engine_with("hostvars", JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}, "host-b": {"node_ip": "10.0.0.2"}})))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'HostVarsVars' has no attribute 'ansible_host'") do
      vars_engine.apply(JSON::Any.new("host-a"), "extract(hostvars, 'ansible_host')")
    end

    plain_engine = engine_with("mapping", JSON.parse(%({"x": {"a": 1}})))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'dict' has no attribute 'b'") do
      plain_engine.apply(JSON::Any.new("x"), "extract(mapping, 'b')")
    end
  end

  it "extract leaves a getitem miss unwrapped, unlike a filter that raises" do
    # ansible's extract answers a miss with the undefined marker, so the
    # error surfaces when the marker is later consumed (join, argument
    # finalization), outside the filter plugin's own wrapper - the task
    # names just the getitem miss (live-verified vs 2.21.6, issue #1966:
    # `map('extract', hostvars, ['percona_cluster', 'ip_address']) |
    # join(',')` fails without the usual plugin-failure prefix). A
    # filter that genuinely raises keeps that wrapper, so this pins that
    # #apply's generic rescue leaves extract's miss alone.
    vars_engine = engine_with("hostvars", JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}})))
    error = assert_raises(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError) do
      vars_engine.apply(JSON::Any.new("host-a"), "extract(hostvars, 'ansible_host')")
    end
    error.message.to_s.must_equal("object of type 'HostVarsVars' has no attribute 'ansible_host'")
  end

  it "extract reports an undefined variable in morekeys before a container miss" do
    # ansible-core 2.19.11: `extract(hostvars, ['apps', app.value.a])` with
    # `app` undefined fails "'app' is undefined", not the 'apps' miss.
    vars_engine = engine_with("hostvars", JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}})))
    assert_raises_message(Krikri::UndefinedVariableError, "'app' is undefined") do
      vars_engine.apply(JSON::Any.new("host-a"), "extract(hostvars, ['apps', app.value.a])")
    end
  end

  it "extract raises on an out-of-range list index, with Ansible's wording" do
    # ansible-core words a list miss with the uniform getitem message:
    # the uniform getitem message (live-verified: `{{ 5 | extract(clist) }}`
    # -> "object of type 'list' has no attribute 5", int keys unquoted),
    # not "extract: list index 5 out of range".
    vars_engine = engine_with("container", JSON.parse(%(["zero", "one"])))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'list' has no attribute 5") do
      vars_engine.apply(JSON::Any.new(5_i64), "extract(container)")
    end
  end

  it "extract indexes negatively like a Python subscript" do
    # Live-verified against ansible-core 2.19.11: `{{ -1 | extract(clist) }}`
    # -> the last element (Ansible's getitem is a plain Python subscript);
    # a negative index must not be rejected as out of range.
    vars_engine = engine_with("container", JSON.parse(%(["zero", "one"])))
    vars_engine.apply(JSON::Any.new(-1_i64), "extract(container)").as_s.must_equal("one")
  end

  it "extract words a plain dict's first-level miss like Ansible" do
    # Live-verified: `{{ 'zzz' | extract(mapping) }}` -> "object of type
    # 'dict' has no attribute 'zzz'".
    # "extract: key 'zzz' not found" is the wrong wording.
    vars_engine = engine_with("mapping", JSON.parse(%({"x": {"a": 1}})))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'dict' has no attribute 'zzz'") do
      vars_engine.apply(JSON::Any.new("zzz"), "extract(mapping)")
    end
  end

  it "extract words non-dict nodes with their Python type names" do
    # Live-verified shapes: string container -> 'str', defined-null
    # container -> 'NoneType'; non-dict nodes are not labeled 'dict'.
    # Int keys are unquoted (Ansible's getattr
    # message convention), string keys quoted.
    vars_engine = engine_named(scalar_str: JSON.parse(%("hello")), nullvar: JSON.parse(%(null)))
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'str' has no attribute 'x'") do
      vars_engine.apply(JSON::Any.new("x"), "extract(scalar_str)")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'NoneType' has no attribute 'x'") do
      vars_engine.apply(JSON::Any.new("x"), "extract(nullvar)")
    end
  end

  it "extract int-indexes strings and lists at every walk level" do
    # Live-verified against ansible-core 2.19.11: `{{ 0 | extract(clist,
    # [0]) }}` -> "z" (clist[0] then 'zero'[0]) - the morekeys walk is
    # the same getitem step at every level, not just dicts. Also covers
    # the int-key miss wording (unquoted).
    vars_engine = engine_named(clist: JSON.parse(%(["zero", "one"])), mapping: JSON.parse(%({"x": {"a": 1}})))
    vars_engine.apply(JSON::Any.new(0_i64), "extract(clist, [0])").as_s.must_equal("z")
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError,
      "object of type 'int' has no attribute 'b'") do
      vars_engine.apply(JSON::Any.new("x"), "extract(mapping, ['a', 'b'])")
    end
  end

  it "extract treats a null morekeys as absent, like Ansible's None" do
    # Live-verified: `{{ 'x' | extract(mapping, none) }}` -> mapping[x];
    # the null must not be treated as a key.
    vars_engine = engine_with("mapping", JSON.parse(%({"x": {"a": 1}})))
    vars_engine.apply(JSON::Any.new("x"), "extract(mapping, none)").as_h.must_equal(JSON.parse(%({"a": 1})).as_h)
  end

  it "from_yaml_all parses a multi-document YAML string" do
    result = engine.apply(s("a: 1\n---\nb: 2\n"), "from_yaml_all").as_a
    result[0].as_h["a"].as_i.must_equal(1)
    result[1].as_h["b"].as_i.must_equal(2)
  end

  it "from_yaml_all handles an empty string and a leading document marker" do
    # Both live-verified against ansible-core 2.19.11.
    engine.apply(s(""), "from_yaml_all").as_a.must_equal([] of JSON::Any)
    result = engine.apply(s("---\na: 1"), "from_yaml_all").as_a
    result.size.must_equal(1)
    result[0].as_h["a"].as_i.must_equal(1)
  end

  it "random with a seed is bit-exact with Ansible (PyRandom), unseeded stays nondeterministic" do
    # ansible-core 2.19.11 renders both of these to the same values
    # (65534|random(seed='host1') -> 31863; list form -> "b") - the
    # PyRandom port makes krikri agree byte-for-byte.
    engine.apply(JSON::Any.new(65534_i64), "random(seed='host1')").as_i.must_equal(31863)
    engine.apply(JSON.parse(%(["a", "b", "c"])), "random(seed='host1')").as_s.must_equal("b")
    picked = engine.apply(JSON::Any.new(100_i64), "random").as_i
    expect(picked >= 0).must_equal(true)
    expect(picked < 100).must_equal(true)
  end

  it "vault/unvault round-trip through Ansible-vault ciphertext" do
    encrypted = engine.apply(s("plaintext"), %(vault('secret123'))).as_s
    expect(str_starts_with?(encrypted, "$ANSIBLE_VAULT;")).must_equal(true)
    engine.apply(JSON::Any.new(encrypted), %(unvault('secret123'))).as_s.must_equal("plaintext")
  end

  it "regex_search with a backreference group_ref returns a LIST, not a bare string" do
    # Found via nginxinc.nginx's own Jinja2-version-check assert:
    # `(jinja2_version['stdout'] | regex_search('jinja version = (
    # [\\d.]+)', '\\1') | first) is version(...)`. Live-verified
    # against ansible-core 2.19.4: regex_search with one group_ref
    # returns `['3.1.6']`, never the bare string "3.1.6" - this
    # matters specifically because a bare string fed to `| first`
    # returns the STRING'S OWN FIRST CHARACTER ("3"), not the whole
    # captured group, silently truncating the extracted value.
    result = engine.apply(s("  jinja version = 3.1.6"), %(regex_search('jinja version = ([\\d.]+)', '\\1')))
    result.as_a.map(&.as_s).must_equal(["3.1.6"])
    engine.apply(result, "first").as_s.must_equal("3.1.6")
  end

  it "regex_search parses a group_ref like Ansible: only the first \\d+ run counts, so '\\1\\2' resolves group 1" do
    # Ansible parses each group_ref arg with `re.match(r'\(\d+)', arg)` --
    # anchored at the START -- so a single '\1\2' resolves group 1, NOT a
    # backref substitution of both groups: Ansible returns ["a"].
    result = engine.apply(s("ab"), %(regex_search('(a)(b)', '\\1\\2')))
    result.as_a.map(&.as_s).must_equal(["a"])
  end

  it "regex_search returns [null] for a group_ref to a group that did not participate" do
    # Ansible: match.group(2) is Python None for a non-participating group,
    # so the wrapped list is [None], not [""] or a bare null.
    result = engine.apply(s("a"), %(regex_search('(a)|(b)', '\\2')))
    result.as_a.size.must_equal(1)
    result.as_a[0].raw.must_be_nil
  end

  it "regex_search resolves \\g<name> named group references" do
    # Ansible supports named group refs (\g<name>).
    result = engine.apply(s("a"), %(regex_search('(?<foo>a)', '\\g<foo>')))
    result.as_a.map(&.as_s).must_equal(["a"])
  end

  it "regex_search returns one list element per group_ref argument, not just the first" do
    # Ansible's regex_search takes `*args` group refs and returns one
    # capture PER argument (ansible-core 2.21's own filter/core.py;
    # issue #1111, live-verified against 2.21.5). A group that did
    # not participate still yields nil in its own slot.
    result = engine.apply(s("7.84.6"), %(regex_search('(?:(?<epoch>[0-9]+):)?(?<major>[0-9]+)\\.(?<minor>[0-9]+)\\.(?<bugfix>[0-9]+)', '\\g<epoch>', '\\g<major>', '\\g<minor>', '\\g<bugfix>')))
    result.as_a.size.must_equal(4)
    result.as_a[0].raw.must_be_nil
    result.as_a[1..].map(&.as_s).must_equal(["7", "84", "6"])
    result = engine.apply(s("7.84.6"), %(regex_search('(?:(?<epoch>[0-9]+):)?(?<major>[0-9]+)\\.(?<minor>[0-9]+)\\.(?<bugfix>[0-9]+)', '\\2', '\\3')))
    result.as_a.map(&.as_s).must_equal(["7", "84"])
  end

  it "regex_search raises on a group_ref the pattern has no such group for" do
    # Ansible: match.group(5) raises IndexError, surfacing as "no
    # such group"; it must not silently return [""] or null.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.regex_search' failed: no such group") do
      engine.apply(s("aa12bb"), %(regex_search('(\\d+)', '\\5')))
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.regex_search' failed: no such group") do
      engine.apply(s("aa12bb"), %(regex_search('(\\d+)', '\\g<bar>')))
    end
  end

  it "regex_search raises 'Unknown argument' for a non-backreference group_ref" do
    # Ansible raises AnsibleFilterError('Unknown argument') for any
    # group_ref arg not of \1 / \g<name> form; it must not silently return
    # the literal text as a one-element list.
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.regex_search' failed: Unknown argument") do
      engine.apply(s("aa12bb"), %(regex_search('(\\d+)', 'xyz')))
    end
  end

  it "regex_search honors the ignorecase/multiline kwargs Ansible accepts" do
    # Ansible (2.19.11): regex_search takes ignorecase=/multiline=
    # kwargs, which are honoured rather than read as group refs.
    engine.apply(s("HELLO"), %(regex_search('hello', ignorecase=True))).as_s.must_equal("HELLO")
    result = engine.apply(s("x\nend: 42"), %(regex_search('^end: (\\d+)', '\\1', multiline=True)))
    result.as_a.map(&.as_s).must_equal(["42"])
  end

  it "regex_findall honors named multiline/ignorecase kwargs, not just positional" do
    # Ansible's regex_findall(value, regex, multiline, ignorecase)
    # accepts named kwargs: `regex_findall('[a-z][0-9]',
    # ignorecase=True)` matches case-insensitively.
    result = engine.apply(s("A1B2"), %(regex_findall('[a-z][0-9]', ignorecase=True)))
    result.as_a.map(&.as_s).must_equal(["A1", "B2"])
    result = engine.apply(s("A1\nb2"), %(regex_findall('^b(\\d)', multiline=True)))
    result.as_a.map(&.as_s).must_equal(["2"])
  end

  it "regex_* multiline=True maps to Python re.M only: ^/$ move, `.` must NOT cross newlines" do
    # Ansible's regex filters build flags = re.I | re.M; Python's
    # re.M only moves ^/$ to line boundaries, it is NOT re.DOTALL.
    # Crystal's Regex::Options::MULTILINE maps to PCRE MULTILINE|DOTALL
    # (Ruby semantics), so a `Version:\ .*:` pattern swallowed everything
    # through the next line's colon and captured "1.1.4" from an
    # unrelated later line instead of the version on the Version: line
    # itself (verified against ansible-core 2.21.6).
    text = "Version: 1:8.9p1-3ubuntu0.10\n compat:1.1.4 notes"
    result = engine.apply(s(text), %(regex_search('Version:\\ .*:([\\d\\.]{2,})', '\\1', multiline=True)))
    result.as_a.map(&.as_s).must_equal(["8.9"])

    # The exact bug shape: a dot-span that only matches if `.` crosses
    # the newline into the later " compat:" line must NOT match.
    engine.apply(s(text), %(regex_search('Version:\\ .*compat', multiline=True))).as_s?.must_be_nil
    # ...and re.M's anchors still work.
    result = engine.apply(s(text), %(regex_findall('^ compat:([\\d\\.]+)', multiline=True)))
    result.as_a.map(&.as_s).must_equal(["1.1.4"])
    engine.apply(s(text), %(regex_findall('^compat', multiline=True))).as_a.must_be_empty
  end

  it "formats positionally and against keyword arguments as a mapping" do
    # jinja2's own `format` (the name Ansible exposes it under):
    # positional and mapping forms both render (live-verified
    # against ansible-playbook 2.19.11).
    engine.apply(s("ngrok-%(version)s-linux-amd64.tar.gz"), %(format(version='2.6.0')))
      .as_s.must_equal("ngrok-2.6.0-linux-amd64.tar.gz")
    engine.apply(s("%s-%s"), %(format('a', 'b'))).as_s.must_equal("a-b")
    engine.apply(s("%05d|%-5s|%%"), %(format(7, 'x'))).as_s.must_equal("00007|x    |%")
    engine.apply(s("literal"), %(format(version='1.2.3'))).as_s.must_equal("literal")
  end

  it "reports a format mapping miss as ansible's filter-plugin failure" do
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.format' failed: 'missing'") do
      engine.apply(s("%(missing)s"), %(format(version='1.2.3')))
    end
    # ...and mixing the two operand forms is jinja2's own
    # FilterArgumentError, wrapped the same way.
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.format' failed: can't handle positional and keyword arguments at the same time") do
      engine.apply(s("%s"), %(format('x', y='z')))
    end
  end

  it "knows format by name, so a when: pre-pass accepts it" do
    Krikri::VariableSubstitutor::FilterEngine.known_filter_name?("format").must_equal(true)
  end

  it "regex_replace honors the ignorecase/multiline kwargs Ansible accepts" do
    # Ansible's regex_replace(value, pattern, replacement,
    # ignorecase, multiline) honours both flags.
    result = engine.apply(s("a1\nb2"), %(regex_replace('^b(\\d)', 'X\\1', multiline=True)))
    result.as_s.must_equal("a1\nX2")
    # re.M is NOT dotall: a dot-span across the newline must not match.
    result = engine.apply(s("1\nb2"), %(regex_replace('1.b', 'Z', multiline=True)))
    result.as_s.must_equal("1\nb2")
    engine.apply(s("HELLO"), %(regex_replace('hello', 'X', ignorecase=True))).as_s.must_equal("X")
  end

  it "applies community.general.version_sort with LooseVersion ordering and reverse" do
    result = engine.apply(JSON.parse(%(["v2.1.1", "v2.10.0", "v2.9.0", "v2.1.0"])),
      "community.general.version_sort")
    result.as_a.map(&.as_s).must_equal(["v2.1.0", "v2.1.1", "v2.9.0", "v2.10.0"])
    result = engine.apply(JSON.parse(%(["1.2", "1.10", "1.9"])), "version_sort(reverse=True)")
    result.as_a.map(&.as_s).must_equal(["1.10", "1.9", "1.2"])
  end
end
