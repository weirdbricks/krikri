require "../minitest_helper"
require "../../src/krikri/playbook_parser"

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
end
