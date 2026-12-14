require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"

# `ansible.legacy.<leaf>` is ansible's pre-collections plugin lookup: real's
# loader strips the prefix and searches the legacy paths (playbook/role
# `library/` dirs, then ansible-core's own plugin package) before the
# `ansible.builtin.<leaf>` redirect chain. krikri only carried a handful of
# hand-written MODULE_ALIASES keys for that namespace, so any other builtin
# written as `ansible.legacy.<leaf>:` resolved to nothing, was skipped as
# "uses unimplemented plugin" and exited 4 (issue #2791:
# `ansible.legacy.debug:` against a network-free playbook).
describe "ansible.legacy namespace resolution" do
  {% for leaf in %w[debug copy template file ping setup command shell] %}
    it "resolves ansible.legacy.{{ leaf.id }} onto the builtin {{ leaf.id }}" do
      Krikri::PlaybookParser.resolve_module_name("ansible.legacy.{{ leaf.id }}")
        .must_equal("ansible.builtin.{{ leaf.id }}")
    end
  {% end %}

  # The namespace is not a collection search: real only ever reaches a
  # third-party module through the builtin runtime redirect its last-ditch
  # `ansible.builtin.<leaf>` lookup follows (openssl_privatekey was core
  # before 2.10), never by scanning installed collections the way a bare
  # name is resolved.
  it "follows a builtin runtime redirect for a legacy spelling" do
    Krikri::PlaybookParser.resolve_module_name("ansible.legacy.openssl_privatekey")
      .must_equal("community.crypto.openssl_privatekey")
  end

  it "does not scan third-party collections for a legacy leaf" do
    Krikri::PlaybookParser.resolve_module_name("ansible.legacy.docker_compose_v2").must_be_nil
  end

  it "leaves an unknown legacy leaf unresolved" do
    Krikri::PlaybookParser.resolve_module_name("ansible.legacy.no_such_module_2791").must_be_nil
  end

  it "dispatches a task written ansible.legacy.debug: to the debug action" do
    playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
      - name: play
        hosts: all
        tasks:
          - name: legacy debug
            ansible.legacy.debug:
              msg: legacy-debug
      YAML
    task = playbook.plays[0].tasks[0]
    task.unavailable_module.must_be_nil
    task.module_name.must_equal("ansible.builtin.debug")
    Krikri::PlaybookParser.validate(playbook).must_be_empty
  end
end
