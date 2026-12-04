require "../minitest_helper"
require "file_utils"

# A BARE module name a role's own `library/` serves makes real's loader
# resolve that local file through the legacy path before any collection
# lookup, so a collection redirect's deprecation never fires for it -
# neither the console [DEPRECATION WARNING] block nor the `deprecations`
# entry on the task result (issue #2329: webplates.xtrabackup ships
# library/mysql_user.py and its `mysql_user:` task printed no
# community.mysql.mysql_user warning, while the identical task in a role
# without the file did - live-verified vs ansible-core 2.21.6, where the
# FQCN spelling keeps warning either way).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private MYSQL_USER_DEPRECATION =
  "[DEPRECATION WARNING]: community.mysql.mysql_user has been deprecated. " \
  "Use ansible.mysql.mysql_user instead. " \
  "This feature will be removed from collection 'community.mysql' version 6.0.0."

# The stub module executes for real (it prints a plain JSON result), so
# the assertions can also see which `deprecations` entry the result
# carries.
private STUB_MODULE = <<-PYTHON
  #!/usr/bin/python
  import json
  print(json.dumps({"changed": False, "msg": "stub ran"}))
  PYTHON

# `gated`'s `when: false` keeps a variant that is only about the
# load-time console line from reaching the module itself.
private def run_role_library_deprecation(module_key : String, with_library_module : Bool, gated : Bool = false) : {String, String}
  tempdir = File.tempname("role-lib-deprecation").tap { |dir| Dir.mkdir(dir) }
  role = File.join(tempdir, "roles", "libmodrole")
  FileUtils.mkdir_p(File.join(role, "tasks"))
  if with_library_module
    FileUtils.mkdir_p(File.join(role, "library"))
    File.write(File.join(role, "library", "mysql_user.py"), STUB_MODULE)
  end
  gate = gated ? "\n  when: false" : ""
  File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
    - name: Create a MySQL backup user
      #{module_key}:
        name: foo
        host: localhost
        password: bar
        state: present#{gate}
      register: r
    - name: show
      ansible.builtin.debug:
        msg: "deprecations={{ r.deprecations | default('NONE') }}"
    YAML
  playbook = File.join(tempdir, "site.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      roles:
        - libmodrole
    YAML
  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {output.to_s, File.join(tempdir, "roles", "libmodrole", "tasks", "main.yml")}
ensure
  FileUtils.rm_rf(tempdir) if tempdir
end

describe "role library module shadows a collection redirect deprecation" do
  it "emits neither the console warning nor the result's deprecations entry for a bare name the role's library serves" do
    text, _task_file = run_role_library_deprecation("mysql_user", with_library_module: true)

    text.wont_include(MYSQL_USER_DEPRECATION)
    # Real omits the "Deprecation warnings can be disabled" hint too: no
    # deprecation fired in the run at all.
    text.wont_include("[WARNING]: Deprecation warnings can be disabled")
    text.wont_include("Origin: <unknown>")
    # The role's own module is what executed, and its result carries no
    # `deprecations` entry - real only records one for the collection
    # module the bare name would otherwise have redirected to.
    text.must_include("ok: [localhost]")
    text.must_include("deprecations=NONE")
  end

  it "still warns for the same bare name when no role library serves it" do
    text, _task_file = run_role_library_deprecation("mysql_user", with_library_module: false, gated: true)

    text.must_include(MYSQL_USER_DEPRECATION)
    text.must_include("[WARNING]: Deprecation warnings can be disabled")
    text.must_include("Origin: <unknown>")
  end

  it "still warns for the FQCN spelling beside the shadowing library file" do
    text, task_file = run_role_library_deprecation("community.mysql.mysql_user", with_library_module: true, gated: true)

    text.must_include(MYSQL_USER_DEPRECATION)
    text.must_include("[WARNING]: Deprecation warnings can be disabled")
    # An as-written FQCN bypasses the legacy path, so real resolves the
    # collection module itself and keeps the YAML tag on the name: the
    # Origin block is positioned at the module key, never `<unknown>`.
    text.must_include("Origin: #{task_file}:2:3")
    text.wont_include("Origin: <unknown>")
  end
end
