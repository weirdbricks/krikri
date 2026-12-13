require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"

# A module that moved out of ansible-core is still reachable through its
# old `ansible.builtin.`/`ansible.legacy.` spelling: ansible-core's own
# ansible_builtin_runtime.yml redirects it onto the collection that ships
# it now, and real's loader chases that hop and RUNS the target module.
# krikri used to reimplement each hop as a hand-copied MODULE_ALIASES pair,
# so a module nobody had written a pair for was dropped as "uses
# unimplemented plugin" (issue #2341, darkwizard242.serverspec's
# `ansible.builtin.gem:`: real ran the install and failed it with exit 2,
# krikri skipped the task and exited 4). resolve_module_name now chases the
# baked redirect table once for the whole spelling class, so every hop
# below rides the same lookup - the snap/zypper/make pairs it replaced are
# gone from MODULE_ALIASES and covered here instead.
describe "builtin-runtime module redirects" do
  {% for spelling, resolved in {
                                 "ansible.builtin.gem"    => "community.general.gem",
                                 "ansible.legacy.gem"     => "community.general.gem",
                                 "ansible.builtin.snap"   => "community.general.snap",
                                 "ansible.legacy.snap"    => "community.general.snap",
                                 "ansible.builtin.zypper" => "community.general.zypper",
                                 "ansible.builtin.make"   => "community.general.make",
                               } %}
    it "resolves {{ spelling.id }} onto {{ resolved.id }}" do
      Krikri::PlaybookParser.resolve_module_name({{ spelling }}).must_equal({{ resolved }})
    end
  {% end %}

  it "still resolves a redirect whose target krikri does not implement to nil" do
    Krikri::PlaybookParser.resolve_module_name("ansible.builtin.digital_ocean").must_be_nil
  end

  it "leaves a builtin module written under its own FQCN alone" do
    Krikri::PlaybookParser.resolve_module_name("ansible.builtin.copy").must_equal("ansible.builtin.copy")
  end

  it "keeps resolving the bare `gem:` spelling through the collection search" do
    Krikri::PlaybookParser.resolve_module_name("gem").must_equal("community.general.gem")
  end

  # The parse-time call site, which is what darkwizard242.terraforming's
  # install_el.yml hits (issue #2342): a task written under the legacy
  # spelling must be DISPATCHED to the gem plugin, not left as an
  # unavailable module. That `unavailable_module` verdict is what the
  # executor's `skipping:` line and end-of-run accounting read and what
  # validate()'s "uses unimplemented plugin" warning keys off, so before the
  # shared redirect hop the task was dropped and counted skipped (failed=0
  # skipped=3, exit 4) while real ansible ran the gem module and failed it
  # (failed=1 skipped=2, exit 2).
  {% for spelling in ["ansible.builtin.gem", "ansible.legacy.gem"] %}
    it "dispatches a task written {{ spelling.id }}: to the gem plugin" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: play
          hosts: all
          tasks:
            - name: EL Family | Installing terraforming
              {{ spelling.id }}:
                name: terraforming
        YAML
      task = playbook.plays[0].tasks[0]
      task.unavailable_module.must_be_nil
      Krikri::PluginManager.simple_plugin_name(task.module_name).must_equal("gem")
      Krikri::PlaybookParser.validate(playbook).must_be_empty
    end
  {% end %}
end
