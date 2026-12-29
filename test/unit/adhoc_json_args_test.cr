require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/task_executor/result_display"

describe "Krikri::PlaybookParser.parse_adhoc_args (adhoc_json_args_test.cr)" do
  it "wires native JSON values through the playbook module-param wire" do
    params, literals, repr_args = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg": true}))
    params["msg"].must_equal("\u{E000}native:true")
    literals.try(&.["msg"]?).try(&.value).try(&.as_bool?).must_equal(true)
    repr_args["msg"].as_bool?.must_equal(true)

    params, _, _ = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg": null}))
    params["msg"].must_equal(Krikri::NONE_SENTINEL)

    params, _, _ = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.set_fact", %({"x": "5"}))
    params["x"].must_equal("\u{E000}native:\"5\"")
  end

  it "applies ansible's literal brace detection and non-empty object rule" do
    # Leading whitespace is not the JSON path: parse_kv raw params.
    params, _, repr_args = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %( {"msg":"hi"}))
    params["_raw_params"].must_equal(%({"msg":"hi"}))
    repr_args["_raw_params"].as_s.must_equal(%({"msg":"hi"}))

    # `{}` is falsy in adhoc.py -> parse_kv raw params too.
    params, _, repr_args = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", "{}")
    params["_raw_params"].must_equal("{}")
    repr_args["_raw_params"].as_s.must_equal("{}")

    # Trailing text fails endswith('}').
    params, _, repr_args = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg": "hi"} x))
    params["_raw_params"].must_equal(%({"msg": "hi"} x))
    repr_args["_raw_params"].as_s.must_equal(%({"msg": "hi"} x))

    # Trailing space on a raw-param value is preserved in the task dict repr.
    params, _, repr_args = Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg":"hi"} ))
    params["_raw_params"].must_equal(%({"msg":"hi"}))
    repr_args["_raw_params"].as_s.must_equal(%({"msg":"hi"} ))
  end

  it "raises a Python-worded JSON error for invalid brace-delimited args" do
    ex = assert_raises(Krikri::PlaybookParser::AdhocJsonParseError) do
      Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", "{bad}")
    end
    ex.message.must_equal("Expecting property name enclosed in double quotes: line 1 column 2 (char 1)")

    ex = assert_raises(Krikri::PlaybookParser::AdhocJsonParseError) do
      Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg": }))
    end
    ex.message.must_equal("Expecting value: line 1 column 9 (char 8)")

    ex = assert_raises(Krikri::PlaybookParser::AdhocJsonParseError) do
      Krikri::PlaybookParser.parse_adhoc_args("ansible.builtin.debug", %({"msg":"hi"}{}))
    end
    ex.message.must_equal("Extra data: line 1 column 13 (char 12)")
  end

  it "emits adhoc CLI Origin blocks for task params" do
    task = Krikri::Task.new(name: "adhoc", module_name: "ansible.builtin.debug")
    task.adhoc_module_spelling = "debug"
    task.adhoc_task_repr = "{'action': 'debug', 'args': {'msg': True}, 'timeout': 0, 'async_val': 0, 'poll': 15}"
    task.adhoc_args = {"msg" => JSON.parse("true")}
    task.source_file = nil

    Krikri::ResultDisplay.error_origin_context(task).must_equal(
      "Origin: <adhoc 'debug' task>\n\n{'action': 'debug', 'args': {'msg': True}, 'timeout': 0, 'async_val': 0, 'poll': 15}"
    )
    Krikri::ResultDisplay.task_param_value_origin(task, "msg").must_equal("Origin: <CLI option '-a'>\n\nTrue")
    Krikri::ResultDisplay.mapping_key_origin(task, "bad-name").must_equal("Origin: <unknown>\n\nbad-name")
  end
end
