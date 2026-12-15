require "../minitest_helper"
require "file_utils"

# A task argument written as a YAML CONTAINER (a mapping, or a list of
# dicts) is one template per VALUE in ansible-core: each mapping value is
# rendered on its own and keeps its native type, and a leaf that produces
# no output nodes at all becomes None. krikri used to run the container's
# whole JSON wire text through one flat substitution, which pasted a
# rendered leaf's own quotes or newlines into the JSON unescaped - the
# plugin then received an undecodable str and failed with "argument 'X' is
# of type str and we were unable to convert to dict" (issue #2882,
# ageres210784.ansible_gitlab's compose definition with a multi-line
# GITLAB_OMNIBUS_CONFIG leaf).
#
# The expected types here are live-captured from real ansible-core 2.21.6
# (the `got` line below is byte-identical on both engines), and the second
# case pins the provenance half: a user-authored JSON STRING argument is a
# str to ansible-core, so it is still flat-templated (and its rendered
# quotes still break check_type_dict) - leaf rendering must not "repair" it
# into the dict it merely looks like.
private CPLT_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private CPLT_BINARY       = File.join(CPLT_PROJECT_ROOT, "bin", "krikri-playbook")
private CPLT_INVENTORY    = File.join(CPLT_PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private CPLT_PROBE_MODULE = <<-PYTHON
  #!/usr/bin/python
  from ansible.module_utils.basic import AnsibleModule

  module = AnsibleModule(argument_spec={'labels': {'type': 'dict'}})
  got = {key: [type(value).__name__, value] for key, value in module.params['labels'].items()}
  module.exit_json(changed=False, got=got)
  PYTHON

private def cplt_play(tmp_name : String, tasks_yaml : String) : {String, String}
  root = PluginSpecHelper.tmp_path(tmp_name, Random::Secure.hex(4)).tap { |dir| Dir.mkdir_p(dir) }
  Dir.mkdir_p(File.join(root, "roles", "probe2882", "library"))
  Dir.mkdir_p(File.join(root, "roles", "probe2882", "tasks"))
  File.write(File.join(root, "roles", "probe2882", "library", "probe2882.py"), CPLT_PROBE_MODULE)
  File.write(File.join(root, "roles", "probe2882", "tasks", "main.yml"), tasks_yaml)
  playbook = File.join(root, "site.yml")
  File.write(playbook, <<-YAML)
    ---
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        quote_var: 'say "hi"'
        multi_var: "one\\ntwo"
      roles:
        - probe2882
    YAML
  {root, playbook}
end

describe "container task-arg leaf templating" do
  it "templates each mapping value on its own, keeping its native type" do
    skip("python3 not available") unless File.exists?("/usr/bin/python3")
    root, playbook = cplt_play("container-leaf-render", <<-YAML)
      - name: probe
        probe2882:
          labels:
            quote: "{{ quote_var }}"
            multiline: "{{ multi_var }}"
            number: "{{ 5 }}"
            empty_block: "{% if false %}x{% endif %}"
            plain: ok
      YAML
    output = IO::Memory.new
    Process.run(CPLT_BINARY, ["-v", "-i", CPLT_INVENTORY, playbook], output: output, error: output)
    # Live-captured from ansible-core 2.21.6: a quote-bearing leaf stays a
    # str with its quotes intact, a whole-span int leaf stays an int, and
    # the zero-output-node block tag becomes None.
    output.to_s.must_include(%("got": {"empty_block": ["NoneType", null], "multiline": ["str", "one\\ntwo"], "number": ["int", 5], "plain": ["str", "ok"], "quote": ["str", "say \\"hi\\""]}}))
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "leaves a user-authored JSON string argument flat-templated" do
    skip("python3 not available") unless File.exists?("/usr/bin/python3")
    root, playbook = cplt_play("container-leaf-json-string", <<-YAML)
      - name: probe
        probe2882:
          labels: '{"owner": "{{ quote_var }}", "plain": "ok"}'
        ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(CPLT_BINARY, ["-i", CPLT_INVENTORY, playbook], output: output, error: output)
    # Real templates the STRING as one template, so the rendered quotes
    # make it undecodable JSON and the argument spec rejects it - the same
    # message the pre-fix wire produced for every container.
    output.to_s.must_include(%("msg": "argument 'labels' is of type str and we were unable to convert to dict: unable to evaluate string as dictionary"))
  ensure
    FileUtils.rm_rf(root) if root
  end
end
