require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"
require "../../src/krikri/ansible_config_definitions_data"

# Ansible's interpreter discovery (interpreter_discovery.py) is a
# `command -v` probe over the INTERPRETER_PYTHON_FALLBACK list through
# the connection's shell, first absolute path wins, /usr/bin/python3
# when nothing does - so a Ubuntu 22.04 target discovers the VERSIONED
# /usr/bin/python3.10, which real then executes even for tasks that run
# on the controller under `connection: local` (issue #374). The parser
# half is pinned here; the executor's missing-interpreter failure for
# the local dispatch is covered by
# test/integration/local_connection_missing_interpreter_test.cr.
describe "Krikri::FactsGatherer interpreter discovery (facts_interpreter_discovery_test.cr)" do
  describe ".parse_discovery_output" do
    it "takes the first absolute path the bootstrap printed" do
      raw = "FOUND\n/usr/bin/python3.13\n/usr/bin/python3\nENDFOUND"
      Krikri::FactsGatherer.parse_discovery_output(raw).must_equal({"/usr/bin/python3.13", true})
    end

    it "ignores bare (non-absolute) command -v output like real's startswith('/') filter" do
      raw = "FOUND\npython3.13\npython3\nENDFOUND"
      Krikri::FactsGatherer.parse_discovery_output(raw).must_equal({"/usr/bin/python3", false})
    end

    it "falls back to /usr/bin/python3 with the found flag when nothing matched" do
      raw = "FOUND\n\nENDFOUND"
      Krikri::FactsGatherer.parse_discovery_output(raw).must_equal({"/usr/bin/python3", false})
    end

    it "falls back to /usr/bin/python3 with the found flag on unparseable output (real's caught-ValueError path)" do
      Krikri::FactsGatherer.parse_discovery_output("sh: command: not found\n").must_equal({"/usr/bin/python3", true})
    end
  end

  describe ".discover_python_interpreter" do
    it "resolves an absolute interpreter path through the local /bin/sh" do
      interpreter, found = Krikri::FactsGatherer.discover_python_interpreter
      interpreter.must_match(/\A\//)
      # found is false only when this machine has no python at all in the
      # fallback list's paths - krikri's own filter/lookup runners need a
      # controller python3, so treat that as an environment failure.
      found.must_equal(true)
    end

    it "probes a configured fallback list and warns with its enumeration" do
      fallback = ["/krikri/no/python3.14", "/krikri/no/python3"]
      interpreter, found = Krikri::FactsGatherer.discover_python_interpreter(fallback)
      interpreter.must_equal("/usr/bin/python3")
      found.must_equal(false)
      msgs, displays = Krikri::FactsGatherer.discovery_warning_messages("h", interpreter, found, false, fallback)
      msgs.must_equal(["No python interpreters found for host 'h' (tried ['/krikri/no/python3.14', '/krikri/no/python3'])."])
      displays.must_equal(msgs)
    end
  end

  describe ".interpreter_fallback_from_vars" do
    it "takes a JSON array of strings as-is" do
      vars = JSON.parse(%({"ansible_interpreter_python_fallback": ["/a/py3.14", "/b/python3"]})).as_h
      Krikri::FactsGatherer.interpreter_fallback_from_vars(vars).must_equal(["/a/py3.14", "/b/python3"])
    end

    it "comma-splits a string var, stripping whitespace (config's list type)" do
      vars = JSON.parse(%({"ansible_interpreter_python_fallback": " /a/py3.14, /b/python3 "})).as_h
      Krikri::FactsGatherer.interpreter_fallback_from_vars(vars).must_equal(["/a/py3.14", "/b/python3"])
    end

    it "leaves the baked list in place for other shapes" do
      Krikri::FactsGatherer.interpreter_fallback_from_vars(nil).must_be_nil
      Krikri::FactsGatherer.interpreter_fallback_from_vars(Hash(String, JSON::Any).new).must_be_nil
      Krikri::FactsGatherer.interpreter_fallback_from_vars(JSON.parse(%({"ansible_interpreter_python_fallback": 42})).as_h).must_be_nil
      Krikri::FactsGatherer.interpreter_fallback_from_vars(JSON.parse(%({"ansible_interpreter_python_fallback": ["/a", 2]})).as_h).must_be_nil
    end
  end

  describe "discovered_interpreter_python stamp" do
    it "is not stamped when a configured ansible_python_interpreter exists (real never runs discovery then)" do
      config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{"_first_gather":"true","ansible_python_interpreter":"/usr/bin/python3"},"vars":{}}))
      result = JSON.parse(Krikri::FactsGatherer.run(config))
      result["ansible_facts"].as_h.keys.wont_include("discovered_interpreter_python")
    end

    it "is stamped on the first gather when discovery ran (W1 shape kept)" do
      config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{"_first_gather":"true"},"vars":{}}))
      result = JSON.parse(Krikri::FactsGatherer.run(config))
      stamp = result["ansible_facts"]["discovered_interpreter_python"].as_s
      stamp.must_match(/\A\//)
      # The discovery warning rides the controller-side marker, never the
      # facts themselves.
      result["ansible_facts"].as_h.keys.wont_include("_ansible_discovery_warning")
      warnings = result["_ansible_discovery_warning"].as_a
      warnings.size.must_equal(1)
      warnings[0].as_s.must_equal("Host 'localhost' is using the discovered Python interpreter at '#{stamp}', but future installation of another Python interpreter could cause a different interpreter to be discovered. See https://docs.ansible.com/ansible-core/2.21/reference_appendices/interpreter_discovery.html for more information.")
    end

    it "names the inventory host, not the delegate_to connection host, in the discovery warning" do
      config = JSON.parse(%({"host":{"name":"target2","user":"root","port":22},"params":{"_first_gather":"true"},"vars":{"inventory_hostname":"target"}}))
      result = JSON.parse(Krikri::FactsGatherer.run(config))
      stamp = result["ansible_facts"]["discovered_interpreter_python"].as_s
      # Real's discover_interpreter reads task_vars['inventory_hostname']
      # (interpreter_discovery.py), which keeps naming the PLAY's host under
      # delegate_to - the connection goes to the delegate, the warning never
      # does (live-verified vs 2.21.6, issue #1501).
      result["_ansible_discovery_warning"].as_a[0].as_s.must_equal("Host 'target' is using the discovered Python interpreter at '#{stamp}', but future installation of another Python interpreter could cause a different interpreter to be discovered. See https://docs.ansible.com/ansible-core/2.21/reference_appendices/interpreter_discovery.html for more information.")
    end

    it "points the discovery help link at the emulated ansible-core major.minor, not a stale one" do
      config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{"_first_gather":"true"},"vars":{}}))
      result = JSON.parse(Krikri::FactsGatherer.run(config))
      warning = result["_ansible_discovery_warning"].as_a[0].as_s
      # Real's get_versioned_doclink derives the path segment from the
      # running ansible-core version (2.21 for 2.21.6), so a hardcoded
      # older release leaves the warning text one line different from
      # ansible-playbook's on the same host (issue #933).
      target = Krikri::ANSIBLE_TARGET_VERSION.split('.')[0, 2].join('.')
      warning.must_match %r{/ansible-core/#{Regex.escape(target)}/reference_appendices/interpreter_discovery\.html}
    end

    it "carries no discovery warning on a later gather (discovery is cached in real)" do
      config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{},"vars":{}}))
      result = JSON.parse(Krikri::FactsGatherer.run(config))
      result.as_h.keys.wont_include("_ansible_discovery_warning")
    end
  end

  # The fallback list exists in two krikri places: the discovery constant
  # every consumer shares (plugin_helpers/interpreter_fallback.cr) and the
  # baked `config` lookup default for INTERPRETER_PYTHON_FALLBACK
  # (ansible_config_definitions_data.cr). Real reads both from the same
  # base.yml default, so they must agree (issue #3416, after #3410).
  describe "INTERPRETER_PYTHON_FALLBACK copies" do
    it "matches the baked config definition's default" do
      baked = Krikri::AnsibleConfigDefinitions::TABLE["INTERPRETER_PYTHON_FALLBACK"]["default"].as_a.map(&.as_s)
      baked.must_equal(Krikri::INTERPRETER_FALLBACK)
    end
  end
end
