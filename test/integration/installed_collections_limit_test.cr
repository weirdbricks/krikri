require "../minitest_helper"
require "file_utils"

# Issue #2831: a role or a python module living in an INSTALLED collection
# tree - `<HOME>/.local/lib/python3.*/site-packages/ansible_collections/...`,
# or anywhere a controller put one on PYTHONPATH - resolves under real
# ansible and not under krikri. Real's finder extends the configured
# COLLECTIONS_PATHS with every python `sys.path` entry carrying an
# `ansible_collections` tree; krikri searches only its explicit play input
# (the playbook-adjacent `collections/` dir and COLLECTIONS_PATHS). This is a
# deliberate limit with the reasoning and the measurements in KNOWN_MISSING.md
# ("Collections on the controller's python sys.path are not searched"): the
# controller's install is ambient state, and executing its release would mix
# collection releases with the captured argspec/version tables.
#
# These specs pin BOTH halves of the decision, so a future change has to be
# deliberate: the installed tree is not searched, and the supported route
# (COLLECTIONS_PATHS) does resolve the role - while a collection's MODULE
# still only runs from the playbook-adjacent tree (the layout a role round
# hard-links). The collection namespace is unique to this file so no
# controller install can shadow it.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")
private NAMESPACE    = "krikrilimit"
private COLLECTION   = "syspath"

private def installed_tree : String
  root = PluginSpecHelper.tmp_path("installed-collections-limit")
  tree = File.join(root, "ansible_collections", NAMESPACE, COLLECTION)
  FileUtils.mkdir_p(File.join(tree, "meta"))
  FileUtils.mkdir_p(File.join(tree, "roles", "installed_role", "tasks"))
  FileUtils.mkdir_p(File.join(tree, "plugins", "modules"))
  File.write(File.join(tree, "galaxy.yml"),
    "namespace: #{NAMESPACE}\nname: #{COLLECTION}\nversion: 1.0.0\nauthors: [krikri]\n")
  File.write(File.join(tree, "meta", "runtime.yml"), "requires_ansible: \">=2.9\"\n")
  File.write(File.join(tree, "roles", "installed_role", "tasks", "main.yml"), <<-YAML)
    - name: from the installed collection role
      ansible.builtin.debug:
        msg: installed collection role ran
    YAML
  File.write(File.join(tree, "plugins", "modules", "installed_module.py"),
    "#!/usr/bin/python\nfrom ansible.module_utils.basic import AnsibleModule\n")
  root
end

private def run_playbook(playbook_yaml : String, env : Hash(String, String?)) : {Int32, String, String}
  playbook = PluginSpecHelper.tmp_path("installed-collections-limit-play-")
  File.write(playbook, playbook_yaml)
  home = PluginSpecHelper.tmp_path("installed-collections-limit-home")
  FileUtils.mkdir_p(home)
  # HOME is pinned so a user-site tree on the test machine is not what the
  # spec measures; ANSIBLE_COLLECTIONS_PATH is cleared unless the caller sets
  # it. PYTHONPATH is the installed-tree route under test.
  full_env = {"HOME" => home, "PYTHONPATH" => nil, "ANSIBLE_COLLECTIONS_PATH" => nil}.merge(env)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: stdout, error: stderr, env: full_env)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "a collection installed on the controller's python sys.path" do
  it "is not searched for a role: real finds it, krikri reports role-not-found (issue #2831)" do
    root = installed_tree
    playbook = <<-YAML
      - hosts: localhost
        gather_facts: false
        roles:
          - #{NAMESPACE}.#{COLLECTION}.installed_role
      YAML
    status, _stdout, stderr = run_playbook(playbook, {"PYTHONPATH" => root})
    status.must_equal(1)
    stderr.must_include("'#{NAMESPACE}.#{COLLECTION}.installed_role' was not found in")
  end

  it "is not searched for a module: real resolves it, krikri refuses the load (issue #2831)" do
    root = installed_tree
    playbook = <<-YAML
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: installed collection module
            #{NAMESPACE}.#{COLLECTION}.installed_module:
      YAML
    status, _stdout, stderr = run_playbook(playbook, {"PYTHONPATH" => root})
    status.must_equal(4)
    stderr.must_include("couldn't resolve module/action '#{NAMESPACE}.#{COLLECTION}.installed_module'")
  end

  it "resolves the role once the tree is in COLLECTIONS_PATHS, the supported route" do
    root = installed_tree
    playbook = <<-YAML
      - hosts: localhost
        gather_facts: false
        roles:
          - #{NAMESPACE}.#{COLLECTION}.installed_role
      YAML
    status, stdout, _stderr = run_playbook(playbook, {"ANSIBLE_COLLECTIONS_PATH" => root})
    status.must_equal(0)
    stdout.must_include("installed collection role ran")
  end

  it "still refuses the module under COLLECTIONS_PATHS: collection modules run only from the playbook-adjacent tree" do
    root = installed_tree
    playbook = <<-YAML
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: installed collection module
            #{NAMESPACE}.#{COLLECTION}.installed_module:
      YAML
    status, _stdout, stderr = run_playbook(playbook, {"ANSIBLE_COLLECTIONS_PATH" => root})
    status.must_equal(4)
    stderr.must_include("couldn't resolve module/action '#{NAMESPACE}.#{COLLECTION}.installed_module'")
  end
end
