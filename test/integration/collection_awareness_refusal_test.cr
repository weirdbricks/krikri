require "../minitest_helper"
require "file_utils"

# A module name krikri cannot resolve inside a collection its captured tables
# DID see no longer refuses the WHOLE playbook at load, and nothing about it
# depends on what this controller has installed. krikri resolves module names
# from its OWN baked tables (CollectionIndex: the pinned ansible-core
# name/redirect tables and the captured collections' file trees) and leaves
# such a name to the executor's unavailable-module flow: a `when:`-gated task
# skips cleanly (round 811000), a genuinely reached one is reported and the
# run exit(4)s at the end. A load-time refusal is kept only where the miss is
# decidable from those tables - an FQCN under a collection the capture never
# saw at all (issue #1909), a BARE name ansible-core's runtime data redirects
# into one (issue #2476), or any other name the tables prove nothing resolves
# (issue #2895) - because real's loader refuses the whole playbook there too.
#
# The earlier "controller collection-set awareness" refused the whole run
# (rc=4, zero tasks) whenever real's installed set would have, which made
# the same playbook behave differently on two controllers - it was never
# approved and is gone. These specs pin the new contract, including the
# part that matters most: pointing ANSIBLE_COLLECTIONS_PATH at a fixture
# tree (which used to flip the verdict) changes nothing.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# A controller-shaped collection tree, pointed at via
# ANSIBLE_COLLECTIONS_PATH for the spawned binary only. Under the old
# resolution these files decided whether a name resolved; now nothing may
# read them.
private def fixture_collections_root : String
  root = PluginSpecHelper.tmp_path("collection-awareness-fixture")
  FileUtils.mkdir_p(File.join(root, "ansible_collections", "community", "docker", "plugins", "modules"))
  FileUtils.mkdir_p(File.join(root, "ansible_collections", "kubernetes", "core", "plugins", "modules"))
  File.write(File.join(root, "ansible_collections", "kubernetes", "core", "plugins", "modules", "helm_repository.py"), "#!/usr/bin/python\n")
  File.write(File.join(root, "ansible_collections", "community", "docker", "plugins", "modules", "added_by_fixture.py"), "#!/usr/bin/python\n")
  root
end

private def run_playbook(pb : String, env : Hash(String, String)? = nil) : {Process::Status, String, String}
  playbook = File.tempname("collection-awareness", ".yml")
  File.write(playbook, pb)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: stdout, error: stderr, env: env)
  {status, stdout.to_s, stderr.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "unresolvable module names keep only the decidable load-time refusals" do
  it "runs the other tasks and reports an unimplemented FQCN from a captured collection as unimplemented (exit 4)" do
    # kubernetes.core is one of the collections krikri's capture saw, so the
    # controller real runs on has it installed and the FQCN resolves there;
    # krikri just has not ported helm_repository (issue #1909 narrowed the
    # old FQCN-blind rule: an FQCN under a collection the capture never saw
    # is a load-time refusal instead).
    status, stdout, stderr = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: normal
            ansible.builtin.debug: msg=hi
          - name: unported coll module
            kubernetes.core.helm_repository:
              repo_name: foo
      YAML
    status.exit_code.must_equal(4, "stderr:\n#{stderr}")
    stdout.must_include("TASK [normal]")
    stdout.must_include("TASK [unported coll module]")
    stdout.must_include("PLAY RECAP")
    stdout.must_include("uses unimplemented plugin: kubernetes.core.helm_repository")
    stderr.wont_include("couldn't resolve module/action")
    stderr.wont_include("Error loading plugin")
  end

  it "refuses at load for a bare name real cannot resolve either (docker)" do
    # community.docker's captured release ships no `docker` module (the
    # spelling went away with docker_compose v1), so nothing on real's search
    # path answers it: real refuses the whole playbook at load -
    # live-verified vs 2.21.6, rc=4, no PLAY output, the couldn't-resolve line
    # plus the task's Origin (issue #2895). This used to run the play and
    # report the task as an unimplemented plugin after a full recap.
    status, stdout, stderr = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: bare docker
            docker:
              state: present
      YAML
    status.exit_code.must_equal(4, "stderr:\n#{stderr}")
    stderr.must_include("couldn't resolve module/action 'docker'")
    stdout.wont_include("PLAY RECAP")
    stdout.wont_include("TASK [")
  end

  it "refuses at load for a bare name whose builtin redirect lands in an uncaptured collection" do
    # community.google (where ansible-core's runtime data sends bare
    # `gc_storage`) is a collection no capture ever saw, so nothing on real's
    # search path imports it: real follows the routing entry, fails to import
    # the collection and refuses the whole playbook at load - live-verified vs
    # 2.21.6, rc=4 with the couldn't-resolve line plus the task's Origin and
    # no PLAY. This used to run and report the task as an unimplemented
    # plugin after a full recap; same shape as issue #2476's bare
    # `dellos9_config`.
    status, stdout, stderr = run_playbook(<<-YAML, {"ANSIBLE_COLLECTIONS_PATH" => fixture_collections_root})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: dead redirect
            gc_storage:
              bucket: x
      YAML
    status.exit_code.must_equal(4, "stderr:\n#{stderr}")
    stderr.must_include("couldn't resolve module/action 'gc_storage'")
    stdout.wont_include("PLAY RECAP")
    stdout.wont_include("TASK [")
  end

  it "keeps a when:-gated unimplemented module on the lazy skip path" do
    status, stdout, stderr = run_playbook(<<-YAML, {"ANSIBLE_COLLECTIONS_PATH" => fixture_collections_root})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: first
            ansible.builtin.debug:
              msg: hi
          - name: gated unported
            kubernetes.core.helm_repository:
              repo_name: foo
            when: false
      YAML
    status.success?.must_equal(true, stderr)
    stdout.must_include("PLAY RECAP")
    stdout.must_include("skipping: [localhost]")
    stderr.wont_include("couldn't resolve module/action")
  end

  it "answers identically with the collection env pointed at a fixture tree" do
    # The fixture ships a module file the old index would have resolved
    # (community.docker.added_by_fixture) and helm_repository for
    # kubernetes.core. The baked tables decide either way: community.docker's
    # captured release ships no added_by_fixture, and krikri's answers never
    # read COLLECTIONS_PATHS (issue #2831), so the playbook is refused at load
    # in both runs - real refuses it too wherever its own copy of the release
    # ships no such file (live-verified vs 2.21.6 without the fixture tree,
    # issue #2895) - and not one line of output may differ.
    dir = PluginSpecHelper.tmp_path("collection-awareness-env")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: normal
            ansible.builtin.debug: msg=hi
          - name: fixture-provided
            community.docker.added_by_fixture:
          - name: gated unported
            kubernetes.core.helm_repository:
              repo_name: foo
            when: false
      YAML
    runs = [nil, {"ANSIBLE_COLLECTIONS_PATH" => fixture_collections_root}].map do |env|
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(BINARY, ["-i", INVENTORY, playbook],
        output: stdout, error: stderr, env: env)
      {status.exit_code, stdout.to_s, stderr.to_s}
    end
    plain_status, plain_out, plain_err = runs[0]
    fixture_status, fixture_out, fixture_err = runs[1]

    fixture_status.must_equal(plain_status)
    fixture_status.must_equal(4)
    fixture_out.must_equal(plain_out)
    fixture_err.must_equal(plain_err)
    plain_err.must_include("couldn't resolve module/action 'community.docker.added_by_fixture'")
    plain_out.wont_include("PLAY RECAP")
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "resolves a bare module name through the play's collections: keyword" do
    status, stdout, stderr = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        collections:
          - community.crypto
        tasks:
          - name: keyword-resolved module
            x509_certificate:
              path: /tmp/collection-awareness-x.pem
            when: false
      YAML
    status.success?.must_equal(true, stderr)
    stdout.must_include("keyword-resolved module")
    stderr.wont_include("couldn't resolve module/action")
  end

  it "resolves a bare module name through the role's meta/main.yml collections:" do
    # community.crypto is one of the captured collections, so the bare
    # spelling resolves onto krikri's own x509_certificate plugin - the
    # role's meta declaration is read from the ROLE (not from any
    # installation).
    role_root = File.join(PluginSpecHelper.tmp_path("collection-role-meta"), "role_meta")
    FileUtils.mkdir_p(File.join(role_root, "meta"))
    FileUtils.mkdir_p(File.join(role_root, "tasks"))
    File.write(File.join(role_root, "meta", "main.yml"),
      "collections:\n  - community.crypto\n")
    File.write(File.join(role_root, "tasks", "main.yml"),
      "- name: role-meta-resolved module\n  x509_certificate:\n    path: /tmp/role-meta-x.pem\n  when: false\n")
    playbook = File.tempname("collection-role-meta", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - #{role_root}
    YAML
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: stdout, error: stderr)
    status.success?.must_equal(true, stderr.to_s)
    stdout.to_s.must_include("role-meta-resolved module")
    stderr.to_s.wont_include("couldn't resolve module/action")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
