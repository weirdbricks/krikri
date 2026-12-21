require "../minitest_helper"
require "file_utils"
require "socket"
require "../../src/krikri/python_filter_runner"
require "../../src/krikri/python_test_runner"

# Ansible loads a role's own `filter_plugins/*.py` (Python files
# exposing a FilterModule class whose filters() method returns a
# {filter_name: callable} dict) on the CONTROLLER the same way it loads
# role-private `library/*.py` modules - krikri had no equivalent for
# filters at all before this, so any task referencing one hard-failed
# with "No filter named 'X'." where Ansible resolved and ran it.
# Found via stackhpc.luks's own `luks_key` and MichaelRigart.interfaces's
# `bond_check`. See PythonFilterRunner for the mechanism (delegates to
# the controller's own python3; every failure degrades to the plain
# unknown-filter error, so roles WITHOUT custom filter plugins - the
# overwhelming majority - are unaffected).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

private def write_role_with_filter(root : String) : Nil
  Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
  Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
  Dir.mkdir_p(File.join(root, "roles", "myrole", "templates"))
  File.write(File.join(root, "roles", "myrole", "filter_plugins", "myfilters.py"), <<-PYTHON)
    class FilterModule(object):
        def filters(self):
            return {"double": self.double}

        def double(self, x):
            return x * 2
    PYTHON
  File.write(File.join(root, "roles", "myrole", "templates", "out.conf.j2"), <<-J2)
    value={{ 10 | double }}
    J2
end

private def run_playbook(root : String, playbook_body : String,
                         extra_args : Array(String) = [] of String) : {Process::Status, String}
  File.write(File.join(root, "pb.yml"), playbook_body)
  output = IO::Memory.new
  argv = ["-i", INVENTORY] + extra_args + ["pb.yml"]
  status = Process.run(BINARY, argv, output: output, error: output, chdir: root)
  {status, output.to_s}
end

describe "role-local filter_plugins/*.py custom filters" do
  it "resolves a custom filter in the hand-rolled {{ }} evaluator (FilterEngine)" do
    root = File.tempname("filter-plugins-hand-rolled")
    write_role_with_filter(root)
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use custom filter
        ansible.builtin.debug:
          msg: "{{ 21 | double }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("42", output)
    output.wont_include("No filter named", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "resolves a custom filter in a real .j2 template (vendored-Crinja path, separate environment from the {{ }} path)" do
    root = File.tempname("filter-plugins-crinja")
    write_role_with_filter(root)
    dest = File.join(root, "out.conf")
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render template using custom filter
        ansible.builtin.template:
          src: out.conf.j2
          dest: #{dest}
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("No filter named", output)
    # The <<- heredoc written to out.conf.j2 has no final newline, and
    # Ansible writes only the trailing newlines the template source had.
    File.read(dest).must_equal("value=20")
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "resolves a custom filter used inside a when: condition (ConditionalEvaluator's compile-time filter-name pre-pass)" do
    root = File.tempname("filter-plugins-when")
    write_role_with_filter(root)
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: gated on custom filter
        ansible.builtin.debug:
          msg: "when path worked"
        when: "(5 | double) == 10"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("when path worked", output)
    output.wont_include("No filter named", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "surfaces the filter's own failure instead of a misleading 'No filter named' error (round 83177)" do
    root = File.tempname("filter-plugins-internal-failure")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "myfilters.py"), <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"xrt_latest": self.xrt_latest}

          def xrt_latest(self, x):
              raise ValueError("No XRT version found for this OS")
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use a filter that raises internally
        ansible.builtin.debug:
          msg: "{{ 'aws' | xrt_latest }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("The filter plugin 'xrt_latest' failed", output)
    output.must_include("No XRT version found for this OS", output)
    output.wont_include("No filter named", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "words a raising filter's failure through a role default consumed by set_fact without the syntax-error prefix (issue #392)" do
    root = File.tempname("filter-plugins-set-fact-failure")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "myfilters.py"), <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"xrt_latest": self.xrt_latest}

          def xrt_latest(self, x):
              raise ValueError("No XRT version found for this OS")
      PYTHON
    File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), <<-YAML)
      xrt_package: "{{ 'aws' | xrt_latest }}"
      YAML
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: consume the failing role default
        ansible.builtin.set_fact:
          xrt_package_path: "/tmp/{{ xrt_package }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("Error while resolving value for 'xrt_package_path': The filter plugin 'xrt_latest' failed: No XRT version found for this OS", output)
    output.wont_include("Syntax error in template", output)
    output.wont_include("ValueError", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "reports a role-local filter's failure in a set_fact task arg without the syntax-error prefix or class name" do
    # Real ansible-core 2.19 fails a task arg that uses a raising
    # role-local filter directly with just "Error while resolving value
    # for 'x': The filter plugin 'xrt_latest' failed: <filter's own
    # message>" - no "Syntax error in template:" wrapper (that wording
    # is only for a filter name ansible cannot resolve at all) and no
    # Python exception class name (accelize.xilinx_xrt, issue #393).
    root = File.tempname("filter-plugins-task-arg-failure")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "myfilters.py"), <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"xrt_latest": self.xrt_latest}

          def xrt_latest(self, x):
              raise ValueError("No XRT version found for this OS")
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: set_fact arg uses a filter that raises
        ansible.builtin.set_fact:
          x: "{{ 'aws' | xrt_latest }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("Error while resolving value for 'x': The filter plugin 'xrt_latest' failed: No XRT version found for this OS", output)
    output.wont_include("Syntax error in template", output)
    output.wont_include("ValueError:", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "resolves a custom filter behind a leading parenthesized sub-expression with attribute access (round: diodonfrost.vagrant)" do
    # Real role shape: `{{ (vagrant_index.content | from_json).versions |
    # list | sort_versions | last }}` with the role's own
    # filter_plugins/sort_versions.py. The leading-paren construct is
    # evaluated by ExpressionEvaluator's Crinja-first delegation
    # (render_via_jinja_value -> JinjaRenderer#evaluate_value!), which
    # raises Crinja's unknown-feature error for the custom filter mid-
    # evaluation - so the case needs the register-and-retry gate on the
    # raw-value entry point, not just #render's rescue. All three
    # spellings are asserted together: the builtin-only chain, the
    # custom filter without the paren (both already worked), and the
    # custom filter behind the paren (the divergence - krikri rendered
    # the literal string "undefined" into a download URL while
    # ansible-playbook resolved the latest version).
    root = File.tempname("filter-plugins-paren-attr")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "sort_versions.py"), <<-'PYTHON')
      import re
      def _version_key(version_string):
          return [int(x) for x in re.findall(r'\d+', version_string)]
      def filter_sort_versions(value):
          return sorted(value, key=_version_key)
      class FilterModule(object):
          def filters(self):
              return {'sort_versions': filter_sort_versions}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: builtin sort behind leading paren (must keep working)
        ansible.builtin.set_fact:
          a1: "{{ (vagrant_index.content | from_json).versions | list | sort | last }}"
        vars:
          vagrant_index:
            content: '{"versions": {"2.4.1": {}, "2.4.3": {}, "2.3.0": {}}}'
      - name: custom filter without leading paren (must keep working)
        ansible.builtin.set_fact:
          a2: "{{ ['2.4.1', '2.4.3', '2.3.0'] | sort_versions | last }}"
      - name: custom filter behind leading paren (the bug)
        ansible.builtin.set_fact:
          a3: "{{ (vagrant_index.content | from_json).versions | list | sort_versions | last }}"
        vars:
          vagrant_index:
            content: '{"versions": {"2.4.1": {}, "2.4.3": {}, "2.3.0": {}}}'
      - name: surface all three results
        ansible.builtin.debug:
          msg: "{{ a1 }} / {{ a2 }} / {{ a3 }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("2.4.3 / 2.4.3 / 2.4.3", output)
    output.wont_include("undefined", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "hands the filter Ansible 2.19-tagged operand types so type(var).__name__ reports the tags (issue #435, bodsch.rspamd)" do
    # bodsch.rspamd's typeFilter.py is `return type(var).__name__`,
    # used in macros as `value | type == "str"` with an else branch
    # dividing strings - on ansible-core 2.19+ var values reaching a
    # Python filter are tagged subclasses (_AnsibleTaggedStr,
    # _AnsibleTaggedInt, _AnsibleTaggedFloat, _AnsibleLazyTemplateList,
    # _AnsibleLazyTemplateDict), so the role's string branch matched
    # only untagged (computed) values and the divide failed with
    # "unsupported operand type(s) for /: 'str' and 'int'" (exit 2).
    # krikri handed plain JSON-marshaled types and the role "succeeded"
    # where ansible fails. bool cannot be tagged in ansible and None
    # stays NoneType, so both keep their plain names.
    root = File.tempname("filter-plugins-tagged-types")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "typeFilter.py"), <<-PYTHON)
      def typeFilter(var):
          return type(var).__name__

      class FilterModule(object):
          def filters(self):
              return {"type": typeFilter}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: report the tagged type names
        ansible.builtin.debug:
          msg: >-
            {{ s | type }} / {{ i | type }} / {{ f | type }} /
            {{ b | type }} / {{ l | type }} / {{ d | type }}
        vars:
          s: hello
          i: 7
          f: 2.5
          b: true
          l: [1, 2]
          d: {"a": 1}
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("_AnsibleTaggedStr / _AnsibleTaggedInt / _AnsibleTaggedFloat / bool / _AnsibleLazyTemplateList / _AnsibleLazyTemplateDict", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "still hard-fails a genuinely unknown filter behind a leading paren instead of degrading to 'undefined'" do
    # The other half of the paren-path gate: with no filter_plugins
    # source defining the name, the expression must fail the task with
    # Ansible's wording - not silently collapse to the
    # "undefined" sentinel the fallback path used to produce.
    root = File.tempname("filter-plugins-paren-unknown")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: unknown filter behind leading paren
        ansible.builtin.set_fact:
          a: "{{ (vagrant_index.content | from_json).versions | list | totally_bogus_filter_xyz | last }}"
        vars:
          vagrant_index:
            content: '{"versions": {"2.4.1": {}, "2.4.3": {}, "2.3.0": {}}}'
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("No filter named 'totally_bogus_filter_xyz'", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "still raises the plain unknown-filter error when no filter_plugins source defines the name" do
    root = File.tempname("filter-plugins-none")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: unknown filter, no filter_plugins/ at all
        ansible.builtin.debug:
          msg: "{{ 21 | totally_bogus_filter_xyz }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("No filter named 'totally_bogus_filter_xyz'", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "loads every sibling filter from one plugin file on the first template render (issue #3093)" do
    root = File.tempname("filter-plugins-siblings")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "templates"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "object_type.py"), <<-PYTHON)
      def islist(a):
          return isinstance(a, (list, tuple))

      def isnone(a):
          return a is None

      class FilterModule(object):
          def filters(self):
              return {"islist": islist, "isnone": isnone}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "templates", "out.conf.j2"), <<-J2)
      {% macro show(value) -%}{% if value | islist %}list:{{ value | join(',') }}{% elif value | isnone %}none{% else %}other:{{ value }}{% endif %}{%- endmacro %}{{ show(['a', 'b']) }}|{{ show(none_value) }}|{{ show('x') }}
      J2
    dest = File.join(root, "out.conf")
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render template using two filters from one plugin file
        ansible.builtin.template:
          src: out.conf.j2
          dest: #{dest}
        vars:
          none_value: ~
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("No filter named", output)
    output.wont_include("unknown filter", output)
    File.read(dest).strip.must_equal("list:a,b|none|other:x")
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "passes a context stub as the first argument to a @pass_context-decorated filter (round 952562, stackhpc.luks)" do
    # Jinja2's @pass_context makes Jinja auto-inject a Context as
    # the FIRST positional argument, ahead of the piped value - so
    # `{{ item | luks_key }}` calls `luks_key(context, item)`. krikri
    # used to call the function with just the piped value, putting the
    # value in the `context` slot and failing with "missing 1 required
    # positional argument: 'device'" (stackhpc.luks's whole
    # filter_plugins/general.py is decorated this way). The filter here
    # mirrors that role's shape: one filter ignoring the context, one
    # reading a play variable through it (its `_get_hostvar` pattern:
    # `context.get(...)`), plus a direct Python-to-Python call passing
    # the context on (its `luks_keypath` calling `luks_key(context, ..)`).
    root = File.tempname("filter-plugins-pass-context")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "general.py"), <<-PYTHON)
      from jinja2 import pass_context

      @pass_context
      def luks_key(context, device):
          return device["device"].replace('/', '-')[1:]

      @pass_context
      def luks_keypath(context, device):
          directory = context.get("luks_keys_path")
          return "%s/%s" % (directory, luks_key(context, device))

      class FilterModule(object):
          def filters(self):
              return {"luks_key": luks_key, "luks_keypath": luks_keypath}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use pass_context filters
        ansible.builtin.set_fact:
          key: "{{ {'device': '/dev/sdb1'} | luks_key }}"
          path: "{{ {'device': '/dev/sdb1'} | luks_keypath }}"
        vars:
          luks_keys_path: /etc/luks/keys
      - name: surface results
        ansible.builtin.debug:
          msg: "{{ key }} / {{ path }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("dev-sdb1 / /etc/luks/keys/dev-sdb1", output)
    output.wont_include("No filter named", output)
    output.wont_include("missing 1 required positional argument", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "passes the context stub to a plain (non-context) filter's sibling unchanged (no cross-contamination)" do
    # Plain filters must keep receiving ONLY the piped value - the
    # context injection is per-function, keyed on the decoration, never
    # a global behavior change.
    root = File.tempname("filter-plugins-pass-context-plain")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "myfilters.py"), <<-PYTHON)
      def double(x):
          return x * 2

      class FilterModule(object):
          def filters(self):
              return {"double": double}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: plain filter next to pass_context support
        ansible.builtin.debug:
          msg: "{{ 21 | double }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("42", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "passes a real environment to a @pass_environment filter, so jinja2's own unique runs (issue #2483)" do
    # Jinja2 injects a plugin's declared pass-argument ahead of the piped
    # value. cchurch.admin-users exposes jinja2's own do_unique as
    # `admin_users_unique`, and that function is a @pass_environment filter
    # wrapped by jinja2's async_variant, whose wrapper reads
    # `args[0].is_async` BEFORE forwarding anything: called with the value
    # in the environment slot, the role's task failed with
    # "'_AnsibleLazyTemplateList' object has no attribute 'is_async'" where
    # real ansible skips its empty loop. The filter here IS that function,
    # so the wrapper's own decoration is what is exercised; the non-empty
    # loop also proves the generator do_unique returns is materialized
    # instead of arriving as a repr.
    root = File.tempname("filter-plugins-pass-environment")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "unique.py"), <<-PYTHON)
      from jinja2.filters import do_unique

      class FilterModule(object):
          def filters(self):
              return {"myunique": do_unique}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: loop over an empty list
        ansible.builtin.debug:
          msg: "{{ item.username }}"
        with_items: "{{ nobody | myunique(attribute='username') | list }}"
      - name: loop over duplicate usernames
        ansible.builtin.debug:
          msg: "{{ item.username }}"
        with_items: "{{ people | myunique(attribute='username') | list }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          nobody: []
          people:
            - username: joe
            - username: joe
            - username: amy
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("skipping: [localhost]", output)
    output.must_include("ok: [localhost] => (item={'username': 'joe'})", output)
    output.must_include("ok: [localhost] => (item={'username': 'amy'})", output)
    output.wont_include("is_async", output)
    output.wont_include("generator object", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "passes the environment to a @pass_environment TEST plugin and words a raising filter as ansible does (issue #2483)" do
    # The test wrapper shares PythonPluginWrapper's pass-argument rules
    # with the filter one, so a @pass_environment test gets the same
    # environment rather than the piped value - the bug's second call
    # site, and the one no earlier fix reached. A plugin that raises must
    # then report ansible's wording on the .j2 path too ("The filter
    # plugin '<name>' failed: <cause>", bare name, no Python class
    # prefix), which used to carry krikri's internal "custom filter
    # '<name>' failed:" because only one caller re-worded it.
    root = File.tempname("filter-plugins-pass-environment-test")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "test_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "templates"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "boom.py"), <<-PYTHON)
      from jinja2 import pass_environment

      @pass_environment
      def boom(environment, value):
          raise ValueError("kaboom %s" % type(environment).__name__)

      class FilterModule(object):
          def filters(self):
              return {"boom": boom}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "test_plugins", "envtest.py"), <<-PYTHON)
      from jinja2 import pass_environment

      @pass_environment
      def env_off(environment, value):
          return not environment.is_async

      class TestModule(object):
          def tests(self):
              return {"env_off": env_off}
      PYTHON
    File.write(File.join(root, "roles", "myrole", "templates", "boom.j2"), <<-J2)
      value={{ 1 | boom }}
      J2
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: gate on the env test plugin
        ansible.builtin.debug:
          msg: "env test ok"
        when: "'x' is env_off"
      - name: render a template through the raising filter
        ansible.builtin.template:
          src: boom.j2
          dest: #{root}/boom.out
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("env test ok", output)
    output.must_include("The filter plugin 'boom' failed: kaboom AnsibleEnvironment", output)
    output.wont_include("custom filter", output)
    output.wont_include("ValueError", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "hands an omit argument to a filter as Ansible's _OmitType, so its legacy placeholder check crashes the same way (issue #2282)" do
    # Ansible 2.19+ stopped spelling `omit` as the
    # `__omit_place_holder__<hash>` string and hands Jinja plugins an
    # opaque singleton instead, so accelize.linux_kernel's own deb_kernel
    # (which still tests `variant.startswith("__omit_place_holder__")`)
    # dies with an AttributeError under real 2.21.6. Its Crystal-side
    # sentinel reached the plugin as a plain string instead, and the
    # filter took a completely different path.
    root = File.tempname("filter-plugins-omit-arg")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    File.write(File.join(root, "filter_plugins", "kernel.py"), <<-PYTHON)
      def deb_kernel(packages, kernel_version, current_version, variant=None):
          if current_version.startswith(kernel_version) and not variant:
              return current_version
          if variant is None or variant.startswith("__omit_place_holder__"):
              variant = ""
          return current_version + "-" + variant

      class FilterModule(object):
          @staticmethod
          def filters():
              return {"deb_kernel": deb_kernel}
      PYTHON

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          kernel_version: ''
          ansible_kernel: 6.8.0-147-generic
        tasks:
          - name: Set target kernel version
            set_fact: _kernel="{{ 'stdout' |
                               deb_kernel(kernel_version, ansible_kernel,
                               kernel_variant | default(omit)) }}"
      YAML

    status.success?.must_equal(false, output)
    output.must_include(
      "The filter plugin 'deb_kernel' failed: '_OmitType' object has no attribute 'startswith'",
      output
    )
    output.wont_include("__crystal_ansible_omit__", output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end

describe "role-local filter_plugins file that fails to import" do
  serial! # replaces PythonFilterRunner's process-wide warning sink

  it "warns once with Ansible's wording and still serves the good file's filters" do
    root = PluginSpecHelper.tmp_path("filter-broken-import")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    broken = File.join(root, "filter_plugins", "to_toml.py")
    good = File.join(root, "filter_plugins", "good.py")
    # issue #307's real shape (notmycloud.podman_systemd): its
    # filter_plugins/to_toml.py does `import toml`, which the
    # controller rarely has - ansible prints one "Skipping plugin"
    # warning on stderr and keeps the rest of the directory loaded,
    # while krikri swallowed the import failure silently.
    File.write(broken, <<-PYTHON)
      import toml


      class FilterModule(object):
          def filters(self):
              return {"to_toml": self.to_toml}

          def to_toml(self, value):
              return toml.dumps(value)
      PYTHON
    File.write(good, <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"double": lambda x: x * 2}
      PYTHON

    captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = captured
      names = Krikri::PythonFilterRunner.filter_names([broken, good])
    ensure
      Krikri::PythonFilterRunner.warning_sink = previous
    end

    names.includes?("double").must_equal(true)
    names.includes?("to_toml").must_equal(false)
    lines = captured.to_s.lines
    lines.size.must_equal(1, captured.to_s)
    # str(ModuleNotFoundError) is the bare "No module named 'toml'" -
    # the tail ansible prints, with no exception-class prefix. toml is
    # absent on every controller this suite runs on: ansible-core
    # dropped it as a dependency long ago and nothing else here
    # installs it, so the expected text is stable.
    lines.first.must_equal(
      "[WARNING]: Skipping plugin (#{File.expand_path(broken)}), cannot load: No module named 'toml'"
    )
  end

  it "prints nothing while a role's broken filter_plugins is only registered and never rendered" do
    # Following ansible-playbook's observed behaviour (issue #307's fix
    # verification): a play whose strings never carry Jinja markers
    # prints no "Skipping plugin" warning at all even after its role was
    # fully loaded, so registering the realistic broken import into the
    # loaded-role registry must print nothing - the old eager scan at
    # Role.load printed the line before PLAY even started, which real
    # Ansible does not. The substitute below is the cleanup needed now
    # that the trigger consults the registry at ANY later marker-bearing
    # render: without it the test would spam the file's warning into the
    # suite's later tests' captured sinks.
    root = PluginSpecHelper.tmp_path("filter-register-silent")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    broken = File.join(root, "filter_plugins", "to_toml.py")
    File.write(broken, <<-PYTHON)
      import toml


      class FilterModule(object):
          def filters(self):
              return {"to_toml": self.to_toml}

          def to_toml(self, value):
              return toml.dumps(value)
      PYTHON

    captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = captured
      Krikri::PythonFilterRunner.register_role_plugin_roots(root)
    ensure
      Krikri::PythonFilterRunner.warning_sink = previous
      Krikri::PythonFilterRunner.unregister_role_plugin_roots_under(root)
    end

    captured.to_s.must_equal("")
  end

  it "fires its warning exactly once at the first filter-using templating and adds nothing later" do
    # Ansible's exact placement (verified against ansible-playbook
    # 2.19.11 for issue #307): the warning lands INLINE at the first
    # templating whose template USES a filter - where the Templar builds
    # its filter set by importing every loadable-role + playbook-adjacent
    # filter_plugins/ file - and never again after. The gate below is the
    # very call the render entries make (the bridge's
    # JinjaRenderer#render!/#evaluate_value! and the hand-rolled
    # FilterEngine dispatch).
    root = PluginSpecHelper.tmp_path("filter-first-render-warning")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    broken = File.join(root, "filter_plugins", "to_toml.py")
    File.write(broken, <<-PYTHON)
      import toml


      class FilterModule(object):
          def filters(self):
              return {"to_toml": self.to_toml}

          def to_toml(self, value):
              return toml.dumps(value)
      PYTHON

    first_captured = IO::Memory.new
    later_captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = first_captured
      Krikri::PythonFilterRunner.register_role_plugin_roots(root)
      Krikri::PythonFilterRunner.scan_for_filter_expression("1 | int", nil)
      Krikri::PythonFilterRunner.warning_sink = later_captured
      Krikri::PythonFilterRunner.scan_for_filter_expression("1 | int", nil)
      # the lazy unknown-filter query a task could still make (defines_
      # filter?/filter_names) must not repeat the warning either
      Krikri::PythonFilterRunner.filter_names([broken])
    ensure
      Krikri::PythonFilterRunner.warning_sink = previous
      Krikri::PythonFilterRunner.unregister_role_plugin_roots_under(root)
    end

    first_lines = first_captured.to_s.lines
    first_lines.size.must_equal(1, first_captured.to_s)
    first_lines.first.must_equal(
      "[WARNING]: Skipping plugin (#{File.expand_path(broken)}), cannot load: No module named 'toml'"
    )
    later_captured.to_s.must_equal("")
  end

  it "stays silent for a marker-bearing templating that uses no filter ({{ 1 + 1 }} shape)" do
    # ansible-playbook 2.19.11 prints NOTHING for a play whose only
    # templated string is `{{ 1 + 1 }}` even with a broken filter_plugins
    # file in scope (issue #307's fix verification): the Templar builds
    # its filter set only when a template USES a filter - a bare
    # expression, a test-only `x is defined` or block tags never do. The
    # gate must therefore key on filter use, not on marker presence.
    root = PluginSpecHelper.tmp_path("filter-silent-no-filter-use")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    broken = File.join(root, "filter_plugins", "to_toml.py")
    File.write(broken, "import toml\n")

    captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = captured
      Krikri::PythonFilterRunner.register_role_plugin_roots(root)
      Krikri::PythonFilterRunner.scan_for_filter_expression("1 + 1", nil)
      Krikri::PythonFilterRunner.scan_for_filter_expression("nope is defined", nil)
    ensure
      Krikri::PythonFilterRunner.warning_sink = previous
      Krikri::PythonFilterRunner.unregister_role_plugin_roots_under(root)
    end

    captured.to_s.must_equal("")
  end

  it "keeps template-less and filter-less plays silent and the first filter-using one loud (binary, issue #307 shape)" do
    # End-to-end against the compiled binary, following the live-verified
    # ansible matrix (issue #307): the broken file's own filter appears
    # in NO task of any play, yet the play whose first templated task
    # uses a filter still gets the warning (and only once), while the
    # template-less play AND the filter-less `{{ 1 + 1 }}` play stay
    # silent - the previously eager-scan behaviour announced the broken
    # file (notmycloud.podman_systemd's `import toml`) before PLAY even
    # ran.
    silent_root = File.tempname("filter-e2e-silent")
    filterless_root = File.tempname("filter-e2e-filterless")
    filter_root = File.tempname("filter-e2e-first-render")
    begin
      {silent_root, filterless_root, filter_root}.each do |root|
        Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
        Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
        File.write(File.join(root, "roles", "myrole", "filter_plugins", "to_toml.py"), <<-PYTHON)
          import toml


          class FilterModule(object):
              def filters(self):
                  return {"to_toml": self.to_toml}

              def to_toml(self, value):
                  return toml.dumps(value)
          PYTHON
      end
      File.write(File.join(filter_root, "roles", "myrole", "filter_plugins", "good.py"), <<-PYTHON)
        class FilterModule(object):
            def filters(self):
                return {"double": lambda x: x * 2}
        PYTHON
      File.write(File.join(silent_root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: no Jinja markers anywhere
          ansible.builtin.command: echo hi
        YAML
      File.write(File.join(filterless_root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: marker-bearing but filter-free templating
          ansible.builtin.debug:
            msg: "{{ 1 + 1 }}"
        YAML
      File.write(File.join(filter_root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: the play's first filter-using templating
          ansible.builtin.debug:
            msg: "{{ 21 | double }}"
        YAML

      play = <<-YAML
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      silent_status, silent_output = run_playbook(silent_root, play)
      filterless_status, filterless_output = run_playbook(filterless_root, play)
      filter_status, filter_output = run_playbook(filter_root, play)

      silent_status.success?.must_equal(true, silent_output)
      silent_output.wont_include("Skipping plugin", silent_output)

      filterless_status.success?.must_equal(true, filterless_output)
      filterless_output.must_include("\"msg\": 2", filterless_output)
      filterless_output.wont_include("Skipping plugin", filterless_output)

      filter_status.success?.must_equal(true, filter_output)
      filter_output.must_include("42", filter_output)
      filter_output.scan("Skipping plugin").size.must_equal(
        1, filter_output
      )
    ensure
      FileUtils.rm_rf(silent_root) if silent_root
      FileUtils.rm_rf(filterless_root) if filterless_root
      FileUtils.rm_rf(filter_root) if filter_root
    end
  end
end

describe "role-local filter_plugins import-time deprecations" do
  it "shows a broken file's import-time deprecations after its skip warning (round 29908360)" do
    root = File.tempname("filter-import-deprecations")
    begin
      Dir.mkdir_p(File.join(root, "filter_plugins"))
      broken = File.join(root, "filter_plugins", "util.py")
      good = File.join(root, "filter_plugins", "good.py")
      # The filter-side twin of round 29908360's test-plugin shape
      # (constrict0r.unify's util.py): a plugin file importing the
      # deprecated ansible.module_utils._text names before an import
      # that fails - ansible displays one [DEPRECATION WARNING] per
      # imported name plus the one-time "deprecation_warnings=False"
      # hint after the "Skipping plugin" line.
      File.write(broken, <<-PYTHON)
        from ansible.module_utils._text import to_bytes
        from ansible.module_utils._text import to_text
        from collections import Sequence


        class FilterModule(object):
            def filters(self):
                return {"noop": self.noop}

            def noop(self, value):
                return value
        PYTHON
      File.write(good, <<-PYTHON)
        class FilterModule(object):
            def filters(self):
                return {"double": lambda x: x * 2}
        PYTHON

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: the play's first filter-using templating
              ansible.builtin.debug:
                msg: "{{ 21 | double }}"
        YAML

      status.success?.must_equal(true, output)
      output.must_include("42", output)
      output.scan("Skipping plugin").size.must_equal(1, output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.").size.must_equal(1, output)
    ensure
      FileUtils.rm_rf(root) if root
    end
  end

  it "shows a role plugin's import-time deprecations when the chain's undefined source fails first (issue #1772)" do
    root = File.tempname("filter-import-deprecations-undefined-source")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "text_helpers.py"), <<-PYTHON)
        from ansible.module_utils._text import to_bytes
        from ansible.module_utils._text import to_text


        class FilterModule(object):
            def filters(self):
                return {"shout": self.shout}

            def shout(self, value):
                return to_text(value).upper()
        PYTHON
      # znerol.wkd_gpg's own loop source (issue #1772): real imports the
      # role's filter_plugins files when it compiles this template, so the
      # plugin's deprecations print even though the undefined source fails
      # the task before any filter runs.
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: loop source whose filter chain starts at an undefined name
          ansible.builtin.debug:
            msg: "{{ item }}"
          loop: "{{ nosuch_source | shout }}"
        YAML

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(false, output)
      output.must_include("'nosuch_source' is undefined", output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.").size.must_equal(1, output)
    ensure
      FileUtils.rm_rf(root) if root
    end
  end

  # The check-phase twin of #1772 (issue #1782): --check does not change how the
  # failing loop source is evaluated, and real still compiles the filter-bearing
  # template and imports the role's filter_plugins files, so a check-mode run
  # must carry the same import-time deprecation block as a real one.
  it "shows a role plugin's import-time deprecations in --check when the chain's undefined source fails first (issue #1782)" do
    root = File.tempname("filter-import-deprecations-undefined-source-check")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "text_helpers.py"), <<-PYTHON)
        from ansible.module_utils._text import to_bytes
        from ansible.module_utils._text import to_text


        class FilterModule(object):
            def filters(self):
                return {"shout": self.shout}

            def shout(self, value):
                return to_text(value).upper()
        PYTHON
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: loop source whose filter chain starts at an undefined name
          ansible.builtin.debug:
            msg: "{{ item }}"
          loop: "{{ nosuch_source | shout }}"
        YAML

      status, output = run_playbook(root, <<-YAML, ["--check"])
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(false, output)
      output.must_include("'nosuch_source' is undefined", output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
      output.scan("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.").size.must_equal(1, output)
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end

describe "a wrapper-level introspection failure is not cached as an empty name set" do
  exclusive! # ENV["PATH"] is process-wide: no other test may overlap the blank window

  it "retries the filter wrapper after a spawn failure instead of poisoning the names cache" do
    root = PluginSpecHelper.tmp_path("filter-transient-spawn")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    good = File.join(root, "filter_plugins", "good.py")
    File.write(good, <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"double": lambda x: x * 2}
      PYTHON

    # A controller where python3 cannot be spawned at all is the
    # deterministic stand-in for the transient fork/exec/OOM failure
    # issue #675 saw under heavily loaded parallel runs: the first
    # lookup fails, and (the bug) that failure used to be CACHED as the
    # file's empty name set, so every later lookup - including the
    # render path's one-chance role-local retry - kept answering
    # "No filter named" for the rest of the run.
    real_path = ENV["PATH"]?
    begin
      ENV.delete("PATH")
      Krikri::PythonFilterRunner.filter_names([good]).includes?("double").must_equal(false)
    ensure
      ENV["PATH"] = real_path if real_path
    end

    # with the interpreter reachable again, the SAME process must find
    # the filter - the failed introspection was never cached
    Krikri::PythonFilterRunner.filter_names([good]).includes?("double").must_equal(true)
  end

  it "retries the test wrapper after a spawn failure instead of poisoning the names cache" do
    root = PluginSpecHelper.tmp_path("test-transient-spawn")
    Dir.mkdir_p(File.join(root, "test_plugins"))
    good = File.join(root, "test_plugins", "good.py")
    File.write(good, <<-PYTHON)
      class TestModule(object):
          def tests(self):
              return {"is_even": lambda x: x % 2 == 0}
      PYTHON

    real_path = ENV["PATH"]?
    begin
      ENV.delete("PATH")
      Krikri::PythonTestRunner.test_names([good]).includes?("is_even").must_equal(false)
    ensure
      ENV["PATH"] = real_path if real_path
    end

    Krikri::PythonTestRunner.test_names([good]).includes?("is_even").must_equal(true)
  end

  # Issue #705: the KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE hook names a
  # counter file - while it holds a positive integer, each python3 spawn
  # attempt consumes one count and fails with a simulated
  # environment-level spawn error (Krikri::SpawnError), so the real
  # transient fork/exec/OOM class (#675/#695) is forceable deterministically.

  it "reports a wrapper-level spawn failure on stderr and does not cache it (filter runner)" do
    root = PluginSpecHelper.tmp_path("filter-spawn-report")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    good = File.join(root, "filter_plugins", "good.py")
    File.write(good, <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"double": lambda x: x * 2}
      PYTHON
    counter = File.join(root, "spawn-counter")
    File.write(counter, "999")

    captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = captured
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = counter
      Krikri::PythonFilterRunner.filter_names([good]).includes?("double").must_equal(false)
    ensure
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = nil
      Krikri::PythonFilterRunner.warning_sink = previous
    end

    # the spawn failure's own text reaches stderr - the introspection
    # path has no exception to carry it, so without this line the
    # failure only ever surfaced as a misleading "No filter named"
    warning = captured.to_s
    warning.must_match(/\[WARNING\]: Filter plugin introspection failed/)
    warning.must_match(/Failed to spawn process/)
    warning.must_match(/simulated spawn failure/)
    warning.must_match(/#{Regex.escape(File.expand_path(good))}/)

    # and the failed introspection was not cached: with spawning working
    # again the SAME process finds the filter (the #675 guarantee)
    Krikri::PythonFilterRunner.filter_names([good]).includes?("double").must_equal(true)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "reports a wrapper-level spawn failure on stderr and does not cache it (test runner)" do
    root = PluginSpecHelper.tmp_path("test-spawn-report")
    Dir.mkdir_p(File.join(root, "test_plugins"))
    good = File.join(root, "test_plugins", "good.py")
    File.write(good, <<-PYTHON)
      class TestModule(object):
          def tests(self):
              return {"is_even": lambda x: x % 2 == 0}
      PYTHON
    counter = File.join(root, "spawn-counter")
    File.write(counter, "999")

    captured = IO::Memory.new
    previous = Krikri::PythonTestRunner.warning_sink
    begin
      Krikri::PythonTestRunner.warning_sink = captured
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = counter
      Krikri::PythonTestRunner.test_names([good]).includes?("is_even").must_equal(false)
    ensure
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = nil
      Krikri::PythonTestRunner.warning_sink = previous
    end

    warning = captured.to_s
    warning.must_match(/\[WARNING\]: Test plugin introspection failed/)
    warning.must_match(/Failed to spawn process/)
    warning.must_match(/simulated spawn failure/)

    Krikri::PythonTestRunner.test_names([good]).includes?("is_even").must_equal(true)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "absorbs two transient spawn failures within one introspection and then succeeds" do
    root = PluginSpecHelper.tmp_path("filter-spawn-retry")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    good = File.join(root, "filter_plugins", "good.py")
    File.write(good, <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"double": lambda x: x * 2}
      PYTHON
    counter = File.join(root, "spawn-counter")
    File.write(counter, "2")

    ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = counter
    begin
      # the targeted spawn-only retry window (#695's 3-try shape) must
      # absorb exactly the two forced failures and land the real spawn
      Krikri::PythonFilterRunner.filter_names([good]).includes?("double").must_equal(true)
      File.read(counter).strip.must_equal("0")
    ensure
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = nil
    end
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "does not retry a wrapper that ran and failed, and does not cache it (filter runner)" do
    root = PluginSpecHelper.tmp_path("filter-ran-and-failed")
    Dir.mkdir_p(File.join(root, "filter_plugins"))
    broken = File.join(root, "filter_plugins", "boom.py")
    counter = File.join(root, "call-counter")
    File.write(broken, <<-PYTHON)
      import os
      with open("#{counter}", "a") as handle:
          handle.write("x\\n")
      os._exit(1)
      PYTHON

    captured = IO::Memory.new
    previous = Krikri::PythonFilterRunner.warning_sink
    begin
      Krikri::PythonFilterRunner.warning_sink = captured
      Krikri::PythonFilterRunner.filter_names([broken]).empty?.must_equal(true)
    ensure
      Krikri::PythonFilterRunner.warning_sink = previous
    end

    # the wrapper RAN and died (os._exit(1)) - that is not a spawn
    # failure, so no retry (exactly one attempt) and no spawn warning:
    # reporting stays exactly as it was before #705
    File.read(counter).lines.size.must_equal(1)
    captured.to_s.must_equal("")

    # and a ran-and-failed introspection is not cached either (#675):
    # fixing the file and re-asking must actually re-introspect
    File.write(broken, <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"double": lambda x: x * 2}
      PYTHON
    Krikri::PythonFilterRunner.filter_names([broken]).includes?("double").must_equal(true)
    File.read(counter).lines.size.must_equal(1)
  ensure
    FileUtils.rm_rf(root) if root
  end
end

# Integers wider than Int64 (issue #695): a role-local filter returns
# Python ints (unbounded) - the wrapper's stdout is parsed bigint-aware
# and the serialized payload back INTO Python unquotes the marker, so
# the filter round-trips a real int. Live-verified vs ansible-playbook
# 2.19.11 with the same shape: `debug: var=big` prints `big:
# 1606938044258990275541962092341162602522202993782792835301376`
# (unquoted), `{{ big | type_debug }}` prints int, `{{ big | to_json }}`
# embeds the bare digits, `big > 2**64` is true, and
# `{{ big | plus_one }}` proves Python received an int (a str would
# raise TypeError).
describe "role-local filters carrying integers wider than Int64" do
  it "carries a filter's wide int out, renders it unquoted, and round-trips it back into Python" do
    root = File.tempname("filter-plugins-bigint")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "filter_plugins", "bigint.py"), <<-PYTHON)
      class FilterModule(object):
          def filters(self):
              return {"wide_num": self.wide_num, "wide_neg": self.wide_neg,
                      "wide_nested": self.wide_nested, "plus_one": self.plus_one}

          def wide_num(self, x):
              return 2 ** 200

          def wide_neg(self, x):
              return -(2 ** 70)

          def wide_nested(self, x):
              return {"n": 2 ** 100, "l": [2 ** 70], "s": "123456789012345678901234567890"}

          def plus_one(self, x):
              return x + 1
      PYTHON
    written = File.join(root, "dump.json")
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: source wide ints from the custom filters
        set_fact:
          big: "{{ 0 | wide_num }}"
          neg: "{{ 0 | wide_neg }}"
          nested: "{{ 0 | wide_nested }}"
      - name: debug var prints the int unquoted
        debug:
          var: big
      - name: neg via debug var
        debug:
          var: neg
      - name: nested members via debug var
        debug:
          var: nested
      - name: type_debug says int
        debug:
          msg: "{{ big | type_debug }}"
      - name: comparison against a wider-than-Int64 literal
        debug:
          msg: "RUN {{ big > 18446744073709551616 }} neg {{ neg < 0 }}"
      - name: "comparison in when"
        debug:
          msg: "RUN when big >= 18446744073709551616"
        when: "big >= 18446744073709551616"
      - name: round-trip back into Python
        debug:
          msg: "{{ big | plus_one }}"
      - name: round-trip keeps it an int
        debug:
          msg: "{{ (big | plus_one) | type_debug }}"
      - name: the round-tripped int compares exactly
        debug:
          msg: "RUN {{ (big | plus_one) > big }}"
      - name: to_json embeds the digits unquoted
        copy:
          content: "{{ {'w': big, 'nested': nested} | to_json }}\\n"
          dest: #{written}
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    big = (BigInt.new(2) ** 200).to_s
    big_plus = ((BigInt.new(2) ** 200) + 1).to_s
    neg = (-(BigInt.new(2) ** 70)).to_s
    two_pow_100 = (BigInt.new(2) ** 100).to_s
    two_pow_70 = (BigInt.new(2) ** 70).to_s

    status.success?.must_equal(true, output)
    # The marker must never leak into any rendered output.
    output.includes?("\u{E000}").must_equal(false, "sentinel marker leaked into output:\n#{output}")
    # debug: var= prints Python's repr - unquoted digits.
    output.must_include(%("big": #{big}))
    output.must_include(%("neg": #{neg}))
    output.must_include(%("n": #{two_pow_100}))
    output.must_include(%("s": "123456789012345678901234567890"))
    # type_debug says int.
    output.must_include(%("msg": "int"))
    # comparisons ran against the numbers.
    output.must_include(%("msg": "RUN True neg True"))
    output.must_include("RUN when big >= 18446744073709551616")
    # round-trip: Python got a real int (plus_one returned big + 1).
    output.must_include(%("msg": #{big_plus}))
    output.must_include(%("msg": "int"))
    output.must_include(%("msg": "RUN True"))
    # to_json: bare digits for the ints, the lookalike string stays quoted.
    dumped = File.read(written)
    dumped.includes?("\u{E000}").must_equal(false, "sentinel marker leaked into to_json output")
    dumped.must_include(%("w": #{big}))
    dumped.must_include(%("n": #{two_pow_100}))
    dumped.must_include(%("l": [#{two_pow_70}]))
    dumped.must_include(%("s": "123456789012345678901234567890"))
  ensure
    FileUtils.rm_rf(root) if root
  end
end

# The filter load's own import deprecations (issue #1180's test-side
# twin): ansible-core 2.21's `ansible.module_utils._text` shim deprecates
# every name a plugin file imports from it AT IMPORT - including the
# names an unloadable file imported before its failing statement - and
# real's task-result display prints those [DEPRECATION WARNING] lines
# (behind the one-time "can be disabled" hint) right after the load's
# "Skipping plugin" warning block.
describe "role-local filter_plugins import deprecation display (issue #1180)" do
  it "prints the load's warnings first and the fired shim deprecations second" do
    root = File.tempname("filter-plugins-import-deprecations")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "util.py"), <<-PYTHON)
        from ansible.module_utils._text import to_bytes
        from ansible.module_utils._text import to_text
        from collections import Sequence


        class FilterModule(object):
            def filters(self):
                return {"to_toml": lambda value: value}
        PYTHON
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "good.py"), <<-PYTHON)
        class FilterModule(object):
            def filters(self):
                return {"double": lambda x: x * 2}
        PYTHON
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: use a custom filter
          ansible.builtin.debug:
            msg: "{{ 10 | double }}"
        YAML

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(true, output)
      hint = "[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg."
      to_bytes_text = "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. " \
                      "This feature will be removed from ansible-core version 2.24. " \
                      "Use ansible.module_utils.common.text.converters instead."
      to_text_text = "Importing 'to_text' from 'ansible.module_utils._text' is deprecated. " \
                     "This feature will be removed from ansible-core version 2.24. " \
                     "Use ansible.module_utils.common.text.converters instead."
      skip_idx = output.index("[WARNING]: Skipping plugin (#{File.join(root, "roles", "myrole", "filter_plugins", "util.py")}), cannot load: cannot import name 'Sequence' from 'collections'")
      hint_idx = output.index(hint)
      bytes_idx = output.index(to_bytes_text)
      text_idx = output.index(to_text_text)
      flunk("expected Skipping plugin -> hint -> to_bytes -> to_text within:\n#{output}") unless skip_idx && hint_idx && bytes_idx && text_idx &&
                                                                                                 skip_idx < hint_idx && hint_idx < bytes_idx && bytes_idx < text_idx
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end

# f500.php7_dev's filter_plugins/prefix.py (issue #1565) imports
# `ansible.errors` BEFORE the deprecated `_text` name, so the import runs
# in ansible's controller context: real displays that deprecation through
# Display straight to stderr at the import, never through the
# `_global_deprecations` buffer the wrapper's response replays.
describe "role-local filter_plugins import deprecation in controller context (issue #1565)" do
  it "prints a deprecation fired after the plugin imported ansible.errors" do
    root = File.tempname("filter-controller-context-deprecation")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "prefix.py"), <<-PYTHON)
        from ansible import errors
        from ansible.module_utils._text import to_text


        def prefix(value, prefix):
            try:
                return prefix + value
            except TypeError:
                raise errors.AnsibleFilterError('This filter only works on a string, offending value: ' + to_text(value))


        class FilterModule(object):
            def filters(self):
                return {'prefix': prefix}
        PYTHON
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: map the role's filter over a list
          ansible.builtin.debug:
            msg: "{{ ['json'] | map('prefix', 'php-') | list }}"
        YAML

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(true, output)
      output.must_include("php-json", output)
      output.scan("[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end

# A plugin that imports ansible.errors (switching module_utils to
# controller context) and then _text prints its deprecation straight to
# the wrapper's stderr, including Display's one-time hint line. Real's
# TaskExecutor still puts the load's "Skipping plugin" warning ahead of
# those deprecations, and never reports Display's hint as worker stderr
# noise (guidugli.samba's nt_hash.py, issue #3159).
describe "role-local filter_plugins controller-context unloadable import (issue #3159)" do
  it "keeps the skip warning before the deprecation and drops the leaked hint from worker noise" do
    root = File.tempname("filter-controller-context-broken")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "nt_hash.py"), <<-PYTHON)
        from ansible.errors import AnsibleFilterError
        from ansible.module_utils._text import to_bytes
        import toml


        class FilterModule(object):
            def filters(self):
                return {'nt_hash': lambda value: value}
        PYTHON
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: use a filter
          ansible.builtin.debug:
            msg: "{{ 7 | int }}"
        YAML

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(true, output)
      output.wont_include("WorkerProcess", output)
      hint = "[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg."
      to_bytes_text = "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. " \
                      "This feature will be removed from ansible-core version 2.24. " \
                      "Use ansible.module_utils.common.text.converters instead."
      skip_idx = output.index("[WARNING]: Skipping plugin (#{File.join(root, "roles", "myrole", "filter_plugins", "nt_hash.py")}), cannot load: No module named 'toml'")
      hint_idx = output.index(hint)
      bytes_idx = output.index(to_bytes_text)
      unless skip_idx && hint_idx && bytes_idx && skip_idx < hint_idx && hint_idx < bytes_idx
        flunk("expected Skipping plugin -> hint -> to_bytes within:\n#{output}")
      end
      output.scan(hint).size.must_equal(1, output)
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end

# Batching only engages off the local connection, so this ordering case
# needs a real sshd (it skips without one; the throwaway server
# task_timeout_ssh_loop_test.cr's header documents works, override
# KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY to point elsewhere).
private FILTER_SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private FILTER_SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private FILTER_SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private FILTER_SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private def filter_sshd_reachable? : Bool
  return false unless File.exists?(FILTER_SSHD_KEY)
  TCPSocket.new(FILTER_SSHD_HOST, FILTER_SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

# Batch-build renders later members' args up front, so the filter plugin's
# import deprecation used to print ahead of every member that runs (issue
# #1565, f500.php7_dev over SSH). Real shows it at the task whose
# templating resolves the filter, after the earlier member's own block.
describe "batch-built filter_plugins import deprecation (issue #1565)" do
  it "prints at the member that resolves the filter, after an earlier member's block" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless filter_sshd_reachable?

    root = File.tempname("filter-batch-import-deprecation")
    begin
      Dir.mkdir_p(File.join(root, "filter_plugins"))
      File.write(File.join(root, "filter_plugins", "prefix.py"), <<-PYTHON)
        from ansible import errors
        from ansible.module_utils._text import to_text


        def prefix(value, prefix):
            try:
                return prefix + value
            except TypeError:
                raise errors.AnsibleFilterError('This filter only works on a string, offending value: ' + to_text(value))


        class FilterModule(object):
            def filters(self):
                return {'prefix': prefix}
        PYTHON
      inventory = File.join(root, "inv.ini")
      File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{FILTER_SSHD_HOST} " \
                            "ansible_user=#{FILTER_SSHD_USER} ansible_port=#{FILTER_SSHD_PORT} " \
                            "ansible_ssh_private_key_file=#{FILTER_SSHD_KEY} " \
                            "ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null " \
                            "-o IdentitiesOnly=yes -o ConnectTimeout=5'\n")
      File.write(File.join(root, "pb.yml"), <<-YAML)
        - hosts: target
          gather_facts: true
          tasks:
            - name: reads a top-level fact
              ansible.builtin.command: echo "{{ ansible_os_family }}"
            - name: uses the custom filter
              ansible.builtin.command: echo "{{ ['a'] | map('prefix', 'php-') | list }}"
        YAML

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(BINARY, ["-i", inventory, "pb.yml"], output: stdout, error: stderr, chdir: root)
      output = stderr.to_s

      status.success?.must_equal(true, output)
      fact_idx = output.index("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
      filter_idx = output.index("[DEPRECATION WARNING]: Importing 'to_text'")
      flunk("expected the fact block before the filter import's block within:\n#{output}") unless fact_idx && filter_idx && fact_idx < filter_idx
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end

# A role-local filter plugin is imported controller-side, so anything its file
# writes straight to stderr lands in the worker's own stream instead of going
# through Display. Real's WorkerProcess reports that as a [WARNING] naming the
# host and the role-qualified task the worker ran (issue #2206: kawaz.
# postfix_relay's to_smtp_credentials.py imports an invalid escape sequence, so
# Python 3.12+'s SyntaxWarning vanished here while ansible printed it).
describe "role-local filter_plugins direct stderr writes" do
  it "reports a plugin's import-time stderr write as real's WorkerProcess warning (issue #2206)" do
    root = File.tempname("filter-plugin-worker-stderr")
    begin
      Dir.mkdir_p(File.join(root, "roles", "myrole", "filter_plugins"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "filter_plugins", "noisy.py"), <<-PYTHON)
        import sys
        sys.stderr.write("plugin import noise\\n")


        class FilterModule(object):
            def filters(self):
                return {"double": lambda x: x * 2}
        PYTHON
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: use noisy filter
          ansible.builtin.debug:
            msg: "{{ 21 | double }}"
        YAML

      status, output = run_playbook(root, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          roles:
            - myrole
        YAML

      status.success?.must_equal(true, output)
      output.must_include("42", output)
      output.scan("errantly sent data directly to stderr").size.must_equal(1, output)
      output.must_include("[WARNING]: WorkerProcess for [localhost/TASK: myrole : use noisy filter] " \
                          "errantly sent data directly to stderr instead of using Display:\n    plugin import noise")
    ensure
      FileUtils.rm_rf(root) if root
    end
  end
end
