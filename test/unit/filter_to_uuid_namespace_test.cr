require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# `to_uuid`'s optional namespace: Ansible's filter plugin takes a
# plain second parameter, positional or `namespace=` keyword; a UUID5
# over the caller's namespace (live-verified vs 2.19.11: the standard
# DNS namespace 6ba7b810-9dad-11d1-80b4-00c04fd430c8 over "config"
# yields cfba30b9-539e-5ea9-ae35-13d14fbbc589). The default stays
# Ansible's own 361E6D51-... namespace, not the DNS one.
describe "Krikri::VarSubstitutor::FilterCore.to_uuid namespace" do
  it "defaults to Ansible's own namespace" do
    VariableSubstitutor::FilterCore.to_uuid("config").must_equal("cd614808-c587-5d03-92aa-bb1d36ab1795")
  end

  it "accepts an explicit namespace (keyword or positional)" do
    dns = "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
    VariableSubstitutor::FilterCore.to_uuid("config", dns).must_equal("cfba30b9-539e-5ea9-ae35-13d14fbbc589")
  end

  it "accepts brace-wrapped and arbitrarily dashed namespaces like Python uuid.UUID" do
    expected = "66b2f013-1baa-5313-9c8c-e6f1182e0e90"
    VariableSubstitutor::FilterCore.to_uuid("x", "{361E6D51-FAEC-444A-9079-341386DA8E2E}").must_equal(expected)
    VariableSubstitutor::FilterCore.to_uuid("x", "36-1E6D51-FAEC-444A-9079-341386DA8E2E").must_equal(expected)
  end

  it "rejects a malformed namespace with Ansible's wording" do
    assert_raises_message(Exception,
      "Invalid value 'not-a-uuid' for 'namespace': badly formed hexadecimal UUID string") do
      VariableSubstitutor::FilterCore.to_uuid("x", "not-a-uuid")
    end
  end

  it "reports int() base-16 wording for a 32-char non-hex namespace" do
    assert_raises_message(Exception,
      "Invalid value 'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz' for 'namespace': " \
      "invalid literal for int() with base 16: 'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz'") do
      VariableSubstitutor::FilterCore.to_uuid("x", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
    end
  end

  # issue #3946: real passes the raw namespace object to uuid.UUID(); only
  # a malformed string reaches the ValueError, None raises TypeError, and
  # int/bool/float/lazy containers fail in hex.replace() naming their class.
  it "keeps non-string namespace types instead of stringifying them" do
    assert_raises_message(Exception,
      "one of the hex, bytes, bytes_le, fields, or int arguments must be given") do
      VariableSubstitutor::FilterCore.to_uuid("x", JSON::Any.new(nil))
    end
    int_ns = JSON::Any.new(5_i64)
    assert_raises_message(Exception,
      "Invalid value '5' for 'namespace': 'int' object has no attribute 'replace'") do
      VariableSubstitutor::FilterCore.to_uuid("x", int_ns)
    end
    assert_raises_message(Exception,
      "Invalid value '5' for 'namespace': '_AnsibleTaggedInt' object has no attribute 'replace'") do
      VariableSubstitutor::FilterCore.to_uuid("x", int_ns, true)
    end
    assert_raises_message(Exception,
      "Invalid value 'True' for 'namespace': 'bool' object has no attribute 'replace'") do
      VariableSubstitutor::FilterCore.to_uuid("x", JSON::Any.new(true))
    end
    assert_raises_message(Exception,
      "Invalid value '[1]' for 'namespace': '_AnsibleLazyTemplateList' object has no attribute 'replace'") do
      VariableSubstitutor::FilterCore.to_uuid("x", JSON.parse("[1]"))
    end
    assert_raises_message(Exception,
      "Invalid value '{'a': 1}' for 'namespace': '_AnsibleLazyTemplateDict' object has no attribute 'replace'") do
      VariableSubstitutor::FilterCore.to_uuid("x", JSON.parse("{\"a\": 1}"))
    end
  end
end
