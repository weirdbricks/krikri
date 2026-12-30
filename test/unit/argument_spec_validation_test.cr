require "../minitest_helper"
require "../../src/krikri/argument_spec_validation"

# Krikri::ArgumentSpecValidation is a port of ansible-core 2.21.6's
# ArgumentSpecValidator.validate - the validator the validate_argument_spec
# action plugin runs over combine_vars(args_from_task_vars,
# provided_arguments). Its contract is the ORDERED error_messages list the
# action reports as argument_errors (and prints one per line), so these
# tests pin the exact messages and the order ansible-core appends them in
# (issue #2574).
private def argspec(json : String) : Hash(String, JSON::Any)
  JSON.parse(json).as_h
end

private def argspec_params(json : String) : Hash(String, JSON::Any)
  JSON.parse(json).as_h
end

private def validation_errors(spec_json : String, params_json : String) : Array(String)
  Krikri::ArgumentSpecValidation.validate(argspec(spec_json), argspec_params(params_json))
end

describe "ArgumentSpecValidation" do
  it "reports required before type conversion and choices, all in validator order" do
    errors = validation_errors(
      %({"req_a": {"type": "str", "required": true}, "req_b": {"type": "int"}, "state": {"type": "str", "choices": ["present", "absent"]}}),
      %({"req_b": "notanint", "state": "nope"}))

    errors.must_equal([
      "missing required arguments: req_a",
      %(argument 'req_b' is of type str and we were unable to convert to int: "'notanint'" cannot be converted to an int),
      "value of state must be one of: present, absent, got: nope",
    ])
  end

  it "walks a dict sub-spec with its own required, type and choices checks" do
    errors = validation_errors(
      %({"parent": {"type": "dict", "options": {"sub_req": {"type": "str", "required": true}, "sub_num": {"type": "int"}, "sub_state": {"type": "str", "choices": ["up", "down"]}}}}),
      %({"parent": {"sub_num": "xx", "sub_state": "sideways"}}))

    errors.must_equal([
      "missing required arguments: sub_req found in parent",
      %(argument 'sub_num' is of type str found in 'parent'. and we were unable to convert to int: "'xx'" cannot be converted to an int),
      "value of sub_state must be one of: up, down, got: sideways found in parent",
    ])
  end

  it "walks a list of dicts sub-spec and reports unsupported nested keys last" do
    errors = validation_errors(
      %({"items": {"type": "list", "elements": "dict", "options": {"num": {"type": "int"}}}}),
      %({"items": [{"num": "xx", "bogus": 1}]}))

    errors.must_equal([
      %(argument 'num' is of type str found in 'items'. and we were unable to convert to int: "'xx'" cannot be converted to an int),
      "items.bogus. Supported parameters include: num.",
    ])
  end

  it "sorts the supported parameters and appends declared aliases" do
    errors = validation_errors(
      %({"zebra": {"type": "str"}, "alpha": {"type": "str", "aliases": ["bet"]}, "mid": {"type": "str"}}),
      %({"bet": "hello", "nope": 1}))

    errors.must_equal(["nope. Supported parameters include: alpha, mid, zebra (bet)."])
  end

  it "rejects a required option with a non-null default before anything else" do
    errors = validation_errors(
      %({"a": {"type": "str", "required": true, "default": "x"}}),
      "{}")

    errors.must_equal(["internal error: required and default are mutually exclusive for a"])
  end

  it "rejects aliases that are not a list" do
    errors = validation_errors(
      %({"a": {"type": "str", "aliases": "notalist"}}),
      "{}")

    errors.must_equal(["internal error: aliases must be a list or tuple"])
  end

  it "applies a non-null default but never a null one" do
    errors = validation_errors(
      %({"with_default": {"type": "str", "default": "hello"}, "null_default": {"type": "int", "default": null, "required": true}}),
      "{}")

    errors.must_equal(["missing required arguments: null_default"])
  end

  it "reports a list option's elements with the option name" do
    errors = validation_errors(
      %({"nums": {"type": "list", "elements": "int"}}),
      %({"nums": [1, "two"]}))

    errors.must_equal([
      %(Elements value for option 'nums' is of type str and we were unable to convert to int: "'two'" cannot be converted to an int),
    ])
  end

  it "reports the list one-or-more choices form" do
    errors = validation_errors(
      %({"kinds": {"type": "list", "choices": ["a", "b"]}}),
      %({"kinds": ["a", "c", "d"]}))

    errors.must_equal(["value of kinds must be one or more of: a, b. Got no match for: c, d"])
  end

  it "rejects a mapping for a list option with the tagged class reason" do
    errors = validation_errors(
      %({"items": {"type": "list"}}),
      %({"items": {"a": 1}}))

    errors.must_equal([
      "argument 'items' is of type dict and we were unable to convert to list: " \
      "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedDict'> cannot be converted to a list",
    ])
  end

  it "rejects a list for a bool option with the tagged class reason" do
    errors = validation_errors(
      %({"flag": {"type": "bool"}}),
      %({"flag": [1]}))

    errors.must_equal([
      "argument 'flag' is of type list and we were unable to convert to bool: " \
      "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'> cannot be converted to a bool",
    ])
  end

  it "carries the invalid-boolean enumeration in a deterministic order" do
    errors = validation_errors(
      %({"flag": {"type": "bool"}}),
      %({"flag": "maybe"}))

    errors.must_equal([
      "argument 'flag' is of type str and we were unable to convert to bool: The value 'maybe' is not a valid boolean. " \
      "Valid booleans include: #{Krikri::ArgumentSpecValidation::BOOLEANS_REPR.join(", ")}",
    ])
  end

  it "converts values before the choices check" do
    # "3" becomes int 3 (got: 3, unquoted) and a bool satisfies int choices.
    validation_errors(%({"n": {"type": "int", "choices": [1, 2]}}), %({"n": "3"})).must_equal([
      "value of n must be one of: 1, 2, got: 3",
    ])
    validation_errors(%({"n": {"type": "int", "choices": [1, 2]}}), %({"n": true})).must_be_empty
  end

  it "un-booleanizes the string 'False'/'True' only when one choice can match" do
    # PyYAML-era fallback: a string value that is exactly 'False' is
    # replaced by the single matching boolean spelling in the choices.
    validation_errors(
      %({"a": {"type": "str", "choices": ["no", "yes"]}}),
      %({"a": "False"})).must_be_empty
    validation_errors(
      %({"a": {"type": "str", "choices": ["0", "1"]}}),
      %({"a": "True"})).must_be_empty
    # Two matching spellings make the conversion ambiguous, so the raw
    # value is compared and reported.
    validation_errors(
      %({"a": {"type": "str", "choices": ["no", "off"]}}),
      %({"a": "False"})).must_equal(["value of a must be one of: no, off, got: False"])
  end

  it "converts the string forms Python's Decimal/int() accepts" do
    # "1_000", "3.0" and "1e3" are integral; "3.5" is not.
    validation_errors(
      %({"n": {"type": "int", "choices": [1000]}}),
      %({"n": "1_000"})).must_be_empty
    validation_errors(
      %({"n": {"type": "int", "choices": [3]}}),
      %({"n": "3.0"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "1e3"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "3.5"})).must_equal([
      %(argument 'n' is of type str and we were unable to convert to int: "'3.5'" cannot be converted to an int),
    ])
  end

  it "accepts Unicode decimal digits and whitespace for int options" do
    validation_errors(%({"n": {"type": "int", "choices": [12]}}), %({"n": "١٢"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "\u00a0١٢\u00a0"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "１２"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "\\u001c12\\u001c"})).must_be_empty
    validation_errors(%({"n": {"type": "int"}}), %({"n": "²"})).wont_be_empty
  end

  it "runs the sub-spec mutually_exclusive/required_* groups" do
    validation_errors(
      %({"d": {"type": "dict", "options": {"a": {"type": "str"}, "b": {"type": "str"}}, "mutually_exclusive": [["a", "b"]]}}),
      %({"d": {"a": "1", "b": "2"}})).must_equal(["parameters are mutually exclusive: a|b found in d"])
    validation_errors(
      %({"d": {"type": "dict", "options": {"a": {"type": "str"}, "b": {"type": "str"}}, "required_together": [["a", "b"]]}}),
      %({"d": {"a": "1"}})).must_equal(["parameters are required together: a, b found in d"])
    validation_errors(
      %({"d": {"type": "dict", "options": {"a": {"type": "str"}, "b": {"type": "str"}}, "required_one_of": [["a", "b"]]}}),
      %({"d": {}})).must_equal(["one of the following is required: a, b found in d"])
    validation_errors(
      %({"d": {"type": "dict", "options": {"state": {"type": "str"}, "path": {"type": "str"}}, "required_if": [["state", "present", ["path"]]]}}),
      %({"d": {"state": "present"}})).must_equal(["state is present but all of the following are missing: path found in d"])
    validation_errors(
      %({"d": {"type": "dict", "options": {"a": {"type": "str"}, "b": {"type": "str"}}, "required_by": {"a": ["b"]}}}),
      %({"d": {"a": "1"}})).must_equal(["missing parameter(s) required by 'a': b found in d"])
  end

  it "reports a dict sub-spec value that cannot be parsed as a dict" do
    errors = validation_errors(
      %({"parent": {"type": "dict", "options": {"sub_opt": {"type": "str"}}}}),
      %({"parent": "just a string"}))

    # NoLogError from the no-log walk first, then the type failure, then
    # the sub-spec's own "must be a dict" error.
    errors.must_equal([
      "dictionary requested, could not parse JSON or key=value",
      "argument 'parent' is of type str and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value",
      "value of 'parent' must be of type dict or list of dicts",
    ])
  end

  it "reports nested deeper than one level with a joined context" do
    errors = validation_errors(
      %({"outer": {"type": "dict", "options": {"inner": {"type": "dict", "options": {"deep": {"type": "str", "required": true}}}}}}),
      %({"outer": {"inner": {"other": 1}}}))

    errors.must_equal([
      "missing required arguments: deep found in outer -> inner",
      "outer.inner.other. Supported parameters include: deep.",
    ])
  end

  it "leaves the caller's parameters untouched" do
    parameters = argspec_params(%({"n": "42"}))
    Krikri::ArgumentSpecValidation.validate(argspec(%({"n": {"type": "int"}})), parameters)
    parameters["n"].as_s.must_equal("42")
  end
end
