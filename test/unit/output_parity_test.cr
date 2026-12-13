require "../minitest_helper"
require "../../src/krikri/output_banner"
require "../../src/krikri/task_executor/output_routing"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/run_options"
require "../../src/krikri/task_executor/result_display"

# Byte-level output-parity regression tests for the console shapes shared
# with ansible-playbook (ansible-core 2.19.11). The exact expected
# strings here were captured from ansible-playbook runs (non-tty,
# ANSIBLE_NOCOLOR=1) via scripts/output_parity.sh.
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

describe Krikri::OutputBanner do
  describe ".stars" do
    # Ansible's banner pads to a fixed display width of 79 columns when
    # stdout is not a tty: star count = 79 - len(msg), so "PLAY RECAP"
    # (10 chars) gets 69 stars and the full line is 80 columns.
    it "pads PLAY RECAP to the non-tty 79-column width" do
      Krikri::OutputBanner.stars("PLAY RECAP").must_equal("*" * 69)
    end

    it "pads a PLAY line to the same total width" do
      msg = "PLAY [Debug Test]"
      Krikri::OutputBanner.stars(msg).must_equal("*" * (79 - msg.size))
    end

    it "never emits fewer than three stars for a very long message" do
      Krikri::OutputBanner.stars("x" * 200).must_equal("***")
    end

    # Ansible pads by DISPLAY width, not codepoint count - its _textlen
    # counts each East Asian Wide/Fullwidth character as two columns
    # (live-verified vs 2.19.11: a TASK banner naming 日本 pads two stars
    # shorter than a codepoint count would give).
    it "counts East Asian wide characters as two columns" do
      msg = "TASK [Téλ-日本 ✓]"
      Krikri::OutputBanner.stars(msg).must_equal("*" * (79 - (msg.size + 2)))
    end
  end

  describe ".banner" do
    # Ansible's banner output is "\n<msg> <stars>\n": one leading blank
    # line, then the padded line. Banners are never colorized.
    it "prints a blank line then the padded banner line" do
      out = capture_output { Krikri::OutputBanner.banner("PLAY RECAP") }
      out.must_equal("\nPLAY RECAP #{"*" * 69}\n")
    end
  end
end

describe Krikri::ResultDisplay do
  describe ".show_recap" do
    # Byte-for-byte against ansible-playbook's v2_playbook_on_stats
    # (non-tty): host padded to 26, then " : ", then the seven counters
    # each shaped `lead=%-4s` joined by single spaces - trailing padding
    # included on the last counter.
    it "pads the host column to 26 and every counter to 4" do
      host = Krikri::Host.new("localhost")
      stats = {"ok" => 4, "changed" => 1, "unreachable" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0, "ignored" => 0}
      out = capture_output { Krikri::ResultDisplay.show_recap([host], {"localhost" => stats}) }
      out.must_equal("localhost                  : ok=4    changed=1    unreachable=0    failed=0    skipped=0    rescued=0    ignored=0   \n")
    end

    it "keeps multi-digit counters left-justified in the same 4-slot field" do
      host = Krikri::Host.new("web1")
      stats = {"ok" => 44, "changed" => 6, "unreachable" => 0, "failed" => 0, "skipped" => 5, "rescued" => 0, "ignored" => 0}
      out = capture_output { Krikri::ResultDisplay.show_recap([host], {"web1" => stats}) }
      out.must_equal("web1                       : ok=44   changed=6    unreachable=0    failed=0    skipped=5    rescued=0    ignored=0   \n")
    end

    it "prints no recap line for a host with no results (real lists a host only once a counter is non-zero)" do
      host = Krikri::Host.new("db1")
      out = capture_output { Krikri::ResultDisplay.show_recap([host], {} of String => Hash(String, Int32)) }
      out.must_equal("")
    end

    it "still prints a line for a host whose only result is a skipped task" do
      host = Krikri::Host.new("db1")
      stats = {"ok" => 0, "changed" => 0, "unreachable" => 0, "failed" => 0, "skipped" => 1, "rescued" => 0, "ignored" => 0}
      out = capture_output { Krikri::ResultDisplay.show_recap([host], {"db1" => stats}) }
      out.must_equal("db1                        : ok=0    changed=0    unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   \n")
    end
  end

  describe ".display_result" do
    def host
      Krikri::Host.new("localhost")
    end

    # Ansible's default callback appends the pretty-sorted result dump after
    # " => " on the status line itself (not on a following line).
    it "dumps a debug msg result inline after '=> ' without a changed key" do
      result = JSON.parse(%({"changed": false, "msg": "Output was: Hello World", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, module_name: "ansible.builtin.debug") }
      out.must_equal("ok: [localhost] => {\n    \"msg\": \"Output was: Hello World\"\n}\n")
    end

    it "dumps a debug var result inline after '=> ' without a changed key" do
      result = JSON.parse(%({"changed": false, "test_result.stdout": "Hello World", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, module_name: "ansible.builtin.debug") }
      out.must_equal("ok: [localhost] => {\n    \"test_result.stdout\": \"Hello World\"\n}\n")
    end

    it "keeps the changed key for a non-debug verbose-always result (assert shape)" do
      result = JSON.parse(%({"changed": false, "msg": "All assertions passed", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, module_name: "ansible.builtin.assert") }
      out.must_equal("ok: [localhost] => {\n    \"changed\": false,\n    \"msg\": \"All assertions passed\"\n}\n")
    end

    # Ansible's strategy merges the loop item into every non-debug module's
    # per-item result before the callback dumps it; only debug's
    # _clean_results strips the loop keys (live-verified vs 2.19.11).
    it "merges ansible_loop_var and the default loop var into a looped assert dump" do
      result = JSON.parse(%({"changed": false, "msg": "ok a", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "a", module_name: "ansible.builtin.assert", loop_item: JSON::Any.new("a")) }
      out.must_equal("ok: [localhost] => (item=a) => {\n    \"ansible_loop_var\": \"item\",\n    \"changed\": false,\n    \"item\": \"a\",\n    \"msg\": \"ok a\"\n}\n")
    end

    it "merges ansible_loop_var and the item under a custom loop var name into a looped assert dump" do
      result = JSON.parse(%({"changed": false, "msg": "ok a", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "a", module_name: "ansible.builtin.assert", loop_item: JSON::Any.new("a"), loop_var_name: "v") }
      out.must_equal("ok: [localhost] => (item=a) => {\n    \"ansible_loop_var\": \"v\",\n    \"changed\": false,\n    \"msg\": \"ok a\",\n    \"v\": \"a\"\n}\n")
    end

    it "prints only the status line for a non-verbose successful result" do
      result = JSON.parse(%({"changed": false, "msg": "Command executed successfully"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, module_name: "ansible.builtin.command") }
      out.must_equal("ok: [localhost]\n")
    end

    # ansible-playbook labels every result line with the INVENTORY
    # hostname, never the ansible_host address - even for a
    # local-connection host (live-verified 2.19.11:
    # `hA ansible_host=127.0.0.1 ansible_connection=local` prints
    # `ok: [hA]`).
    it "labels a result with the inventory name, not the ansible_host address" do
      labeled = Krikri::Host.new("hA")
      labeled.vars["ansible_host"] = JSON::Any.new("127.0.0.1")
      labeled.vars["ansible_connection"] = JSON::Any.new("local")
      result = JSON.parse(%({"changed": false, "msg": "Command executed successfully"}))
      out = capture_output { Krikri::ResultDisplay.display_result(labeled, result, false, module_name: "ansible.builtin.command") }
      out.must_equal("ok: [hA]\n")
    end

    it "formats a looped verbose result as 'ok: [host] => (item=x) => {json}'" do
      result = JSON.parse(%({"changed": false, "msg": "loop item: a", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "a", module_name: "ansible.builtin.debug") }
      out.must_equal("ok: [localhost] => (item=a) => {\n    \"msg\": \"loop item: a\"\n}\n")
    end

    # Ansible's strategy merges the loop item under its loop var name into
    # the result before the callback runs, and _clean_results keeps
    # underscore-prefixed keys - so a loop var named like `__out` survives
    # the dump while a plain `item` (and ansible_loop_var) is cleaned away
    # (live-verified vs 2.19.11).
    it "keeps an underscore-prefixed loop_var in a looped debug msg dump" do
      result = JSON.parse(%({"changed": false, "msg": "Before:", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "Before:", module_name: "ansible.builtin.debug", loop_item: JSON::Any.new("Before:"), loop_var_name: "__out") }
      out.must_equal("ok: [localhost] => (item=Before:) => {\n    \"__out\": \"Before:\",\n    \"msg\": \"Before:\"\n}\n")
    end

    # An explicitly empty debug msg is NOT dropped by the action plugin
    # (real exit_json always emits the msg key, msg='' included), so its
    # dump still shows `{"__out": "", "msg": ""}` - not the bare `{}`
    # a lost msg would collapse to.
    it "keeps an empty msg and the underscore loop var in a looped debug dump" do
      result = JSON.parse(%({"changed": false, "msg": "", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "", module_name: "ansible.builtin.debug", loop_item: JSON::Any.new(""), loop_var_name: "__out") }
      out.must_equal("ok: [localhost] => (item=) => {\n    \"__out\": \"\",\n    \"msg\": \"\"\n}\n")
    end

    it "dumps an empty debug msg as the msg key instead of an empty dict" do
      result = JSON.parse(%({"changed": false, "msg": "", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, module_name: "ansible.builtin.debug") }
      out.must_equal("ok: [localhost] => {\n    \"msg\": \"\"\n}\n")
    end

    it "drops a plain default item from a looped debug msg dump" do
      result = JSON.parse(%({"changed": false, "msg": "Before:", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "Before:", module_name: "ansible.builtin.debug", loop_item: JSON::Any.new("Before:")) }
      out.must_equal("ok: [localhost] => (item=Before:) => {\n    \"msg\": \"Before:\"\n}\n")
    end

    it "keeps the single-line fatal dump for a failed non-loop result" do
      result = JSON.parse(%({"changed": true, "failed": true, "msg": "non-zero return code", "rc": 1}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false) }
      out.must_equal("fatal: [localhost]: FAILED! => {\"changed\": true, \"msg\": \"non-zero return code\", \"rc\": 1}\n")
    end

    # Ansible 2.19.11 (live-verified): a task-level when:/loop-source
    # failure's fatal line dumps ONLY the msg - no changed key - while
    # the registered var keeps changed=false+failed=true+msg (the
    # marker key is stripped at register with every other _ansible_*).
    it "dumps only the msg for a task-level when-failure fatal" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "Task failed: 'x' is undefined", "_ansible_task_error_msg_only": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false) }
      out.must_equal("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: 'x' is undefined\"}\n")
    end

    # Ansible 2.19.11 (live-verified): assert: tags its FAILURE result
    # _ansible_verbose_always (unless quiet:), so the fatal dump is
    # pretty-printed - 4-space indent, sorted keys.
    it "pretty-dumps a failed assert result tagged _ansible_verbose_always" do
      result = JSON.parse(%({"assertion": "1 == 2", "changed": false, "evaluated_to": false, "failed": true, "msg": "Assertion failed", "_ansible_verbose_always": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, ignore_errors: true, module_name: "ansible.builtin.assert") }
      out.must_equal("fatal: [localhost]: FAILED! => {\n    \"assertion\": \"1 == 2\",\n    \"changed\": false,\n    \"evaluated_to\": false,\n    \"msg\": \"Assertion failed\"\n}\n...ignoring\n")
    end

    # Ansible 2.19.11 (live-verified): the strategy merges the loop item
    # into every per-item result, so a failed item's dump carries
    # "ansible_loop_var" plus the item under the loop var's name.
    it "restores ansible_loop_var and the item in a failed loop item's dump" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "same boom"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "x", module_name: "ansible.builtin.fail", loop_item: JSON::Any.new("x")) }
      out.must_equal("failed: [localhost] (item=x) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"item\": \"x\", \"msg\": \"same boom\"}\n")
    end

    it "uses the custom loop_var name in a failed loop item's dump" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "same boom"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "x", module_name: "ansible.builtin.fail", loop_item: JSON::Any.new("x"), loop_var_name: "p") }
      out.must_equal("failed: [localhost] (item=x) => {\"ansible_loop_var\": \"p\", \"changed\": false, \"msg\": \"same boom\", \"p\": \"x\"}\n")
    end

    # loop_control.index_var adds its own pair to that same per-item
    # export (live-verified vs 2.21.6, issue #2515: the role
    # justereseau.cloudflare_acme's `Install acme.sh certificate(s)` failed
    # its only item under `index_var: domains_index`, and real dumped
    # "ansible_index_var": "domains_index" plus "domains_index": 0).
    it "restores loop_control.index_var's pair in a failed loop item's dump" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "same boom"}))
      item = JSON.parse(%({"domain": "acme.effenco.com"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: %({"domain": "acme.effenco.com"}), module_name: "ansible.builtin.command", loop_item: item, loop_index_var: "domains_index", loop_index: 0) }
      out.must_equal("failed: [localhost] (item={\"domain\": \"acme.effenco.com\"}) => {\"ansible_index_var\": \"domains_index\", \"ansible_loop_var\": \"item\", \"changed\": false, \"domains_index\": 0, \"item\": {\"domain\": \"acme.effenco.com\"}, \"msg\": \"same boom\"}\n")
    end

    # Real drops only None-valued fields, so a null item keeps the index
    # binding while losing the item key (2.21.6: `index_var: i` over a
    # `[~]` loop still dumps "i": 0 and ansible_index_var).
    it "keeps the index pair for a null loop item" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "same boom"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "None", module_name: "ansible.builtin.command", loop_item: JSON.parse("null"), loop_index_var: "i", loop_index: 0) }
      out.must_equal("failed: [localhost] (item=None) => {\"ansible_index_var\": \"i\", \"ansible_loop_var\": \"item\", \"changed\": false, \"i\": 0, \"msg\": \"same boom\"}\n")
    end

    # Ansible 2.19.11 (live-verified): a when:-failed loop item is a
    # task-level failure - msg only, no changed key, no loop-item keys.
    it "dumps only the msg for a when-failed loop item" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "Task failed: 'x' is undefined", "_ansible_task_error_msg_only": true}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, item_label: "1", module_name: "ansible.builtin.debug", loop_item: JSON::Any.new(1)) }
      out.must_equal("failed: [localhost] (item=1) => {\"msg\": \"Task failed: 'x' is undefined\"}\n")
    end

    # Ansible 2.19.11 (live-verified): a failed solo no_log task prints the
    # CENSORED fatal dump (no secret) plus "...ignoring"; the error
    # block real itself emits there is deliberately not replicated (it
    # leaks the raw message this control exists to hide).
    it "prints the censored fatal for a failed no_log task without leaking the msg" do
      result = JSON.parse(%({"changed": false, "failed": true, "msg": "SECRET_SENTINEL"}))
      out = capture_output { Krikri::ResultDisplay.display_result(host, result, false, no_log: true, ignore_errors: true) }
      out.must_equal("fatal: [localhost]: FAILED! => {\"censored\": \"the output has been hidden due to the fact that 'no_log: true' was specified for this result\", \"changed\": false}\n...ignoring\n")
    end
  end

  describe ".python_repr" do
    # The item label is Python's repr() of the item: control bytes (ESC
    # from terminal color codes, \t) come out as escape sequences, never
    # raw (live-verified vs 2.19.11).
    it "escapes control characters with the \\xNN and named escapes Python repr uses" do
      Krikri::ResultDisplay.python_repr(JSON::Any.new("a\tb")).must_equal("'a\\tb'")
      Krikri::ResultDisplay.python_repr(JSON::Any.new("\u001b[0;36m# general\u001b[0m")).must_equal("'\\x1b[0;36m# general\\x1b[0m'")
      Krikri::ResultDisplay.python_repr(JSON::Any.new("nl\r\n\x01\x0b\x7f")).must_equal("'nl\\r\\n\\x01\\x0b\\x7f'")
    end

    it "applies the same escaping to strings nested in lists and to dict keys" do
      Krikri::ResultDisplay.python_repr(JSON.parse(%(["a\\tb"]))).must_equal("['a\\tb']")
      Krikri::ResultDisplay.python_repr(JSON.parse(%({"k\\u0001": "v"}))).must_equal("{'k\\x01': 'v'}")
    end

    # Python's quote choice: double quotes only when the string holds '
    # and no " - the ' then needs no escape; with both it stays ' and the
    # ' is escaped. Backslashes double.
    it "matches Python's quote choice and backslash doubling" do
      Krikri::ResultDisplay.python_repr(JSON::Any.new("it's")).must_equal("\"it's\"")
      Krikri::ResultDisplay.python_repr(JSON::Any.new("both ' and \"")).must_equal("'both \\' and \"'")
      Krikri::ResultDisplay.python_repr(JSON::Any.new("back\\slash")).must_equal("'back\\\\slash'")
    end
  end
end
