require "../minitest_helper"

# Real ansible-core 2.21.6 resolves every filter NAME while compiling a
# template - a filter inside a branch that never runs is still looked up -
# and Jinja2Loader answers a collection-qualified name by importing that
# collection's whole plugins/filter package with pkgutil.iter_modules
# (loader.py's get_with_context). The captured releases still import the
# deprecated ansible.module_utils paths, so real prints their deprecation
# lines even though krikri implements the filter natively and never touches
# the python files (issue #2063: arillso.hosts' etc/hosts.j2 names
# ansible.netcommon.ipaddr inside the never-taken
# `{% if hosts_inventory_to_hosts %}` branches).
#
# The lines and their order come from the captured release's own import
# order: netcommon 8.1.0's first `_text` importer is
# plugin_utils/parse_cli.py (to_native), while ansible.utils 6.0.0 reaches
# filter/fact_diff.py (to_text) before filter/index_of.py (to_native).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private COMPAT_LINE = "[DEPRECATION WARNING]: The `ansible.module_utils.common._collections_compat` module is deprecated. This feature will be removed from ansible-core version 2.24. Use `collections.abc` from the Python standard library instead."

private TO_NATIVE_LINE = "[DEPRECATION WARNING]: Importing 'to_native' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead."

private TO_TEXT_LINE = "[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead."

# Render a template whose only filter name is `filter_call` inside a branch
# that never runs, and return the playbook's combined output.
private def run_dead_branch_template(name : String, filter_call : String) : String
  src = File.tempname("filter-import-#{name}", ".j2")
  dest = File.tempname("filter-import-#{name}-dest")
  playbook = File.tempname("filter-import-#{name}", ".yml")
  File.write(src, <<-J2)
    {% if false %}
    {{ '10.0.0.1' | #{filter_call} }}
    {% endif %}
    static-marker
    J2

  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - template:
            src: #{src}
            dest: #{dest}
    YAML

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  status.success?.must_equal(true, output.to_s)
  output.to_s
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(src) if src && File.exists?(src)
  File.delete(dest) if dest && File.exists?(dest)
end

private def assert_emitted_in_order(text : String, first : String, second : String, third : String) : Nil
  first_index = text.index!(first)
  second_index = text.index!(second)
  third_index = text.index!(third)
  (first_index < second_index).must_equal(true, text)
  (second_index < third_index).must_equal(true, text)
end

# Run a playbook whose single task gates on `when_condition` and return the
# combined output, a failing run included: a `when:` naming a filter nothing
# implements kills the task, and that transcript is exactly what this site has
# to match.
private def run_when_condition_playbook(name : String, when_condition : String) : String
  playbook = File.tempname("filter-import-when-#{name}", ".yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        host_prefix: '10.0.0.0/24'
      tasks:
        - set_fact:
            marker: "{{ item }}"
          when: #{when_condition}
          with_items:
            - 10.0.0.1
    YAML

  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  output.to_s
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "collection filter plugin import deprecations" do
  it "prints netcommon's filter-directory imports for a filter name in a dead branch" do
    text = run_dead_branch_template("netcommon", "ansible.netcommon.ipaddr('private')")

    text.scan(COMPAT_LINE).size.must_equal(1, text)
    text.scan(TO_NATIVE_LINE).size.must_equal(1, text)
    text.scan(TO_TEXT_LINE).size.must_equal(1, text)
    assert_emitted_in_order(text, COMPAT_LINE, TO_NATIVE_LINE, TO_TEXT_LINE)
  end

  it "prints ansible.utils' own directory order for its FQCN" do
    text = run_dead_branch_template("utils", "ansible.utils.ipaddr('private')")

    assert_emitted_in_order(text, COMPAT_LINE, TO_TEXT_LINE, TO_NATIVE_LINE)
  end

  it "prints nothing for a template with only builtin filter names" do
    text = run_dead_branch_template("builtin", "default('x')")

    text.wont_include(COMPAT_LINE)
    text.wont_include("Importing 'to_native' from 'ansible.module_utils._text' is deprecated.")
  end

  it "prints the redirect target's imports for a bare name (issue #2070)" do
    # ansible-core's builtin runtime redirects the bare `ipaddr` name to
    # ansible.netcommon before it touches a plugin file, so real imports
    # that collection's whole plugins/filter package and prints the same
    # three module_utils lines the explicit FQCN spelling does. krikri
    # models the pinned release's package without inspecting any
    # playbook-adjacent tree, so a bare name with no redirect entry imports
    # nothing (issue #2070: bertvv.bind's etc_named.conf.j2, whose pinned
    # netcommon 8.1.0 ships the package but no ipaddr plugin).
    text = run_dead_branch_template("bare-ipaddr", "ipaddr('private')")

    text.scan(COMPAT_LINE).size.must_equal(1, text)
    text.scan(TO_NATIVE_LINE).size.must_equal(1, text)
    text.scan(TO_TEXT_LINE).size.must_equal(1, text)
    assert_emitted_in_order(text, COMPAT_LINE, TO_NATIVE_LINE, TO_TEXT_LINE)
  end

  it "prints the collection's imports for a filter name in a when: clause (issue #2371)" do
    # A `when:` expression compiles through the same Jinja environment as a
    # template, so ansible's loader imports netcommon's whole plugins/filter
    # package to resolve the name - even when the name is one 8.1.0 no longer
    # ships, which is what jtprogru.hosts' `when: host_prefix |
    # ansible.netcommon.network_in_usable(item)` hit: both engines fail the
    # task with "No filter named ...", and real still prints the three lines.
    text = run_when_condition_playbook("netcommon", "host_prefix | ansible.netcommon.network_in_usable( item )")

    text.must_include("No filter named 'ansible.netcommon.network_in_usable'.")
    text.scan(COMPAT_LINE).size.must_equal(1, text)
    text.scan(TO_NATIVE_LINE).size.must_equal(1, text)
    text.scan(TO_TEXT_LINE).size.must_equal(1, text)
    assert_emitted_in_order(text, COMPAT_LINE, TO_NATIVE_LINE, TO_TEXT_LINE)
  end

  it "prints nothing for a when: clause with only builtin filter names" do
    text = run_when_condition_playbook("builtin", "host_prefix | default('10.0.0.0/24') | length > 0")

    text.wont_include(COMPAT_LINE)
    text.wont_include("Importing 'to_native' from 'ansible.module_utils._text' is deprecated.")
  end
end
