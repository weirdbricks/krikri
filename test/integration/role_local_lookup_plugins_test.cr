require "../minitest_helper"
require "file_utils"

# Role-local custom `lookup_plugins/*.py` support - Ansible loads a
# role's own lookup_plugins/ directory on the CONTROLLER (a lookup
# plugin's name IS its file name) and runs its LookupModule's
# `run(terms, variables, **kwargs)`. Before this, any lookup()/query()
# through such a name silently degraded to "undefined"/[] - which
# collapses a `loop: "{{ query(...) }}"` to ZERO iterations where
# ansible-playbook executes once per result. Found via manala.environment
# and manala.accounts. See PythonLookupRunner for the mechanism.
#
# The dispatch specs here require the controller python3 to import the
# `Ansible` package; on a controller without it every dispatch
# degrades to the previous undefined/[] behavior instead (asserted in
# the last spec, which passes either way).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

private def write_role_with_lookup(root : String) : Nil
  Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
  Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
  File.write(File.join(root, "roles", "myrole", "lookup_plugins", "mylookup.py"), <<-PYTHON)
    from ansible.plugins.lookup import LookupBase

    class LookupModule(LookupBase):
        def run(self, terms, variables=None, **kwargs):
            prefix = kwargs.get('prefix', '')
            return [prefix + str(t) for t in self._flatten(terms)]
    PYTHON
end

private def run_playbook(root : String, playbook_body : String,
                         env : Hash(String, String)? = nil) : {Process::Status, String}
  File.write(File.join(root, "pb.yml"), playbook_body)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, "pb.yml"],
    output: output, error: output, chdir: root, env: env)
  {status, output.to_s}
end

describe "role-local lookup_plugins/*.py custom lookups" do
  it "resolves query() with kwargs in the hand-rolled {{ }} evaluator" do
    root = File.tempname("lookup-plugins-hand-rolled")
    write_role_with_lookup(root)
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use custom lookup
        ansible.builtin.set_fact:
          result: "{{ query('mylookup', ['a', 'b', 'c'], prefix='x-') }}"
      - ansible.builtin.debug:
          var: result
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("x-a", output)
    output.must_include("x-c", output)
  end

  it "resolves query() inside a Jinja for-loop block (the {{ }}-path's Jinja engine renderer)" do
    root = File.tempname("lookup-plugins-jinja-block")
    write_role_with_lookup(root)
    dest = File.join(root, "out.txt")
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render custom lookup through block tags
        ansible.builtin.copy:
          dest: #{dest}
          content: |
            {% for item in query('mylookup', ['p','q'], prefix='y-') %}
            GOT: {{ item }}
            {% endfor %}
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    body = File.read(dest)
    body.must_include("GOT: y-p", body)
    body.must_include("GOT: y-q", body)
    body.wont_include("{%", body)
  end

  it "resolves lookup() in a real .j2 template file (the template action's own fresh Jinja engine environment)" do
    root = File.tempname("lookup-plugins-jinja-template")
    write_role_with_lookup(root)
    Dir.mkdir_p(File.join(root, "roles", "myrole", "templates"))
    dest = File.join(root, "out.conf")
    File.write(File.join(root, "roles", "myrole", "templates", "out.conf.j2"), <<-J2)
      {% for item in query('mylookup', ['m','n']) %}
      line: {{ item }}
      {% endfor %}
      J2
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render template using custom lookup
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
    body = File.read(dest)
    body.must_include("line: m", body)
    body.must_include("line: n", body)
  end

  it "surfaces the plugin's own failure as a real task failure" do
    root = File.tempname("lookup-plugins-failure")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "boom.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      from ansible.errors import AnsibleError

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              raise AnsibleError('exploding on purpose')
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use a lookup that raises internally
        ansible.builtin.set_fact:
          boom: "{{ query('boom', ['x']) }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("The lookup plugin 'boom' failed: exploding on purpose", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "words an import failure while loading the plugin as 'failed to load'" do
    root = File.tempname("lookup-plugins-load-failure")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "badimport.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      import krikri_no_such_module

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use a lookup whose file cannot import
        ansible.builtin.set_fact:
          x: "{{ query('badimport', ['x']) }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include("The lookup plugin 'badimport' failed to load: No module named 'krikri_no_such_module'", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # ansible's lookup() resolves the plugin - which IMPORTS the file -
  # before it templates the lookup terms, so a term that is an undefined
  # variable never wins over a plugin that cannot load:
  # maxrainer.firewall_generic's `lookup('rules', fw_rules_file)` has
  # fw_rules_file undefined and a `rules` plugin that imports pandas, and
  # ansible-core reports only the load failure (issue #2496). The reason
  # stays INLINE on the params stanza too - a bare import error gives
  # ansible's Display no cause to walk - so no fourth stanza follows.
  it "reports an unloadable plugin ahead of an undefined lookup term" do
    root = File.tempname("lookup-plugins-load-before-terms")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "badimport.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      import krikri_no_such_module

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: read variable for rules from Excel file
        ansible.builtin.set_fact:
          x: "{{ lookup('badimport', missing_var) }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include(
      "Error while resolving value for 'x': The lookup plugin 'badimport' failed to load: No module named 'krikri_no_such_module'\n",
      output)
    output.wont_include("'missing_var' is undefined", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # ... and on the third dispatch: a real .j2 template file renders through
  # the krikri-jinja engine's own lookup(), which never reaches the
  # hand-rolled evaluator at all.
  it "reports an unloadable plugin ahead of an undefined term inside a .j2 template" do
    root = File.tempname("lookup-plugins-load-before-terms-template")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "templates"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "badimport.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      import krikri_no_such_module

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON
    File.write(File.join(root, "roles", "myrole", "templates", "out.conf.j2"), <<-J2)
      value: {{ lookup('badimport', missing_var) }}
      J2
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render the template
        ansible.builtin.template:
          src: out.conf.j2
          dest: #{root}/out.conf
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include(
      "The lookup plugin 'badimport' failed to load: No module named 'krikri_no_such_module'", output)
    output.wont_include("'missing_var' is undefined", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # The same ordering on the hand-rolled dispatch: a param that is not one
  # whole `{{ }}` span renders through the hand-rolled evaluator, whose
  # undefined-term check sits in front of its own plugin dispatch.
  it "reports an unloadable plugin ahead of an undefined term on the hand-rolled route" do
    root = File.tempname("lookup-plugins-load-before-terms-hand-rolled")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "badimport.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      import krikri_no_such_module

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: read variable for rules from Excel file
        ansible.builtin.set_fact:
          x: "prefix {{ lookup('badimport', missing_var) }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(false, output)
    output.must_include(
      "Error while resolving value for 'x': The lookup plugin 'badimport' failed to load: No module named 'krikri_no_such_module'\n",
      output)
    output.wont_include("'missing_var' is undefined", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # ansible's lookup()/query() accept only a Sequence from the plugin:
  # one returning a bare str fails the task with "returned <class 'str'>
  # instead of <class 'list'>" (live-verified vs 2.21.6), and the generic
  # errors= option turns that into an empty result instead. krikri used
  # to render the scalar through.
  it "fails a plugin whose run() returns a non-Sequence like ansible" do
    root = File.tempname("lookup-plugins-non-sequence")
    Dir.mkdir_p(File.join(root, "lookup_plugins"))
    File.write(File.join(root, "lookup_plugins", "scalar.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return 'undefined'
      PYTHON

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain lookup
            ansible.builtin.set_fact:
              scalar: "{{ lookup('scalar') }}"
      YAML

    status.success?.must_equal(false, output)
    output.must_include("The lookup plugin 'scalar' failed: returned <class 'str'> instead of <class 'list'>", output)

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: lookup with errors=ignore
            ansible.builtin.set_fact:
              ignored: "{{ lookup('scalar', errors='ignore') }}"
          - ansible.builtin.debug:
              var: ignored
      YAML

    status.success?.must_equal(true, output)
    output.must_include("\"ignored\": null", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "fails an unknown lookup name like ansible instead of a silent empty list (issue #751)" do
    root = File.tempname("lookup-plugins-none")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: unknown custom lookup, no lookup_plugins/ at all
        ansible.builtin.set_fact:
          missing: "{{ query('no_such_lookup_xyz', ['a']) }}"
      - ansible.builtin.debug:
          var: missing
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    # Originally pinned the pre-custom-lookup-support degradation (query()
    # collapsing the unknown lookup to an empty list, the run proceeding);
    # real ansible-core 2.19 task-fails the name that exists nowhere with
    # its own not-found message (issue #751, live-verified), so the run
    # must fail the same way.
    status.success?.must_equal(false, output)
    output.must_include("The lookup plugin 'no_such_lookup_xyz' was not found.", output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end

# Issue #778: the same custom-lookup mechanism for a `lookup_plugins/
# directory NEXT TO THE PLAYBOOK (the reproduction in the issue) rather
# than inside a role, plus the two configured search roots Ansible's own
# PluginLoader also honours: `ANSIBLE_LOOKUP_PLUGINS` and the default
# `~/.ansible/plugins/lookup`. All three were reported as "The lookup
# plugin 'X' was not found." (env/user dir) or silently null before.
private ISSUE_778_PLAYBOOK = <<-YAML
  - hosts: localhost
    connection: local
    gather_facts: false
    tasks:
      - ansible.builtin.set_fact:
          pk: "{{ query('mylist') }}"
      - ansible.builtin.debug:
          var: pk
      - ansible.builtin.debug:
          msg: "{{ query('mylist') | length }}"
  YAML

private def write_playbook_adjacent_lookup(root : String) : Nil
  Dir.mkdir_p(File.join(root, "lookup_plugins"))
  File.write(File.join(root, "lookup_plugins", "mylist.py"), <<-PYTHON)
    from ansible.plugins.lookup import LookupBase

    class LookupModule(LookupBase):
        def run(self, terms, variables=None, **kwargs):
            return ["alpha", "beta"]
    PYTHON
end

describe "playbook-adjacent lookup_plugins/*.py custom lookups (issue #778)" do
  it "resolves the issue's own query()/set_fact/debug repro" do
    root = File.tempname("lookup-plugins-playbook-adjacent")
    write_playbook_adjacent_lookup(root)
    status, output = run_playbook(root, ISSUE_778_PLAYBOOK)

    status.success?.must_equal(true, output)
    output.must_include("\"alpha\"", output)
    output.must_include("\"beta\"", output)
    output.must_include("\"msg\": 2", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "resolves a plugin from a directory named by ANSIBLE_LOOKUP_PLUGINS" do
    root = File.tempname("lookup-plugins-env-root")
    plugin_dir = File.join(root, "elsewhere", "lookups")
    Dir.mkdir_p(plugin_dir)
    File.write(File.join(plugin_dir, "mylist.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ["gamma"]
      PYTHON

    status, output = run_playbook(root, ISSUE_778_PLAYBOOK,
      {"ANSIBLE_LOOKUP_PLUGINS" => plugin_dir})
    status.success?.must_equal(true, output)
    output.must_include("\"gamma\"", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "resolves a plugin from the default ~/.ansible/plugins/lookup directory" do
    root = File.tempname("lookup-plugins-user-dir")
    home = File.join(root, "home")
    Dir.mkdir_p(File.join(home, ".ansible", "plugins", "lookup"))
    File.write(File.join(home, ".ansible", "plugins", "lookup", "mylist.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ["delta"]
      PYTHON

    status, output = run_playbook(root, ISSUE_778_PLAYBOOK, {"HOME" => home})
    status.success?.must_equal(true, output)
    output.must_include("\"delta\"", output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end

describe "collection lookup plugins" do
  it "executes a collection FQCN lookup plugin that imports its collection module_utils" do
    root = File.tempname("collection-lookup-fqcn")
    collection = File.join(root, "collections", "ansible_collections", "acme", "demos")
    Dir.mkdir_p(File.join(collection, "plugins", "lookup"))
    Dir.mkdir_p(File.join(collection, "plugins", "module_utils"))
    File.write(File.join(collection, "plugins", "module_utils", "helper.py"), <<-PYTHON)
      def decorate(value):
          return "collection:" + str(value)
      PYTHON
    File.write(File.join(collection, "plugins", "lookup", "echo.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      from ansible_collections.acme.demos.plugins.module_utils.helper import decorate


      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return [decorate(term) for term in terms]
      PYTHON

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "{{ query('acme.demos.echo', 'hi') }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include("collection:hi", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "executes a bare lookup name redirected to its collection plugin" do
    root = File.tempname("collection-lookup-bare-redirect")
    collection = File.join(root, "collections", "ansible_collections", "community", "general")
    Dir.mkdir_p(File.join(collection, "plugins", "lookup"))
    File.write(File.join(collection, "plugins", "lookup", "dig.py"), <<-PYTHON)
      from ansible.plugins.lookup import LookupBase


      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ["dns:" + str(term) for term in self._flatten(terms)]
      PYTHON

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "{{ lookup('dig', 'example.com') }}"
          - ansible.builtin.debug:
              msg: "{{ item }}"
            with_dig: [example.com]
      YAML

    status.success?.must_equal(true, output)
    output.scan("\"msg\": \"dns:example.com\"").size.must_equal(2, output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end

# The lookup-side twin of the filter case issue #1565 reported: a plugin
# that imports `ansible.errors` before the deprecated `_text` name puts its
# import in ansible's controller context, where real displays the
# deprecation through Display straight to stderr instead of the
# `_global_deprecations` buffer a wrapper response replays.
describe "role-local lookup_plugins import deprecation in controller context (issue #1565)" do
  it "prints a deprecation fired after the plugin imported ansible.errors" do
    root = File.tempname("lookup-plugins-controller-context-deprecation")
    Dir.mkdir_p(File.join(root, "roles", "myrole", "lookup_plugins"))
    Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
    File.write(File.join(root, "roles", "myrole", "lookup_plugins", "looked.py"), <<-PYTHON)
      from ansible import errors
      from ansible.module_utils._text import to_text
      from ansible.plugins.lookup import LookupBase


      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              try:
                  return [to_text(term) + '-looked' for term in terms]
              except TypeError:
                  raise errors.AnsibleError('not convertible')
      PYTHON
    File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: use the role's lookup
        ansible.builtin.debug:
          msg: "{{ lookup('looked', 'x') }}"
      YAML

    status, output = run_playbook(root, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    status.success?.must_equal(true, output)
    output.must_include("x-looked", output)
    output.scan("[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. This feature will be removed from ansible-core version 2.24. Use ansible.module_utils.common.text.converters instead.").size.must_equal(1, output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end
