require "../minitest_helper"
require "file_utils"

# The UnresolvedModuleError hard-stop, end to end. A tombstoned-removed
# module name like `ec2_remote_facts` - one Ansible ITSELF refuses
# to resolve anywhere, at its own playbook-load time - must refuse to
# run the playbook AT ALL, rc=4, no PLAY RECAP, nothing executes,
# matching Ansible's own playbook-load module-resolution check
# (verified live against ansible-core 2.19.4, including the when:-gated
# variant: the resolution check is a playbook-LOAD check there, not a
# per-task one).
#
# A plain "krikri simply hasn't implemented this" module is DIFFERENT
# (0.9.1050, reversing 0.9.903's unconditional hard-stop, round 811000):
# Ansible resolves a task's module lazily, per task, only once the
# task is actually about to run - after its own `when:` evaluated true -
# so krikri must not abort the whole load at parse time for a task that
# would never run. The task parses through with unavailable_module set
# and takes the graceful runtime skip path; the safety net is that
# reachable_unavailable_modules records the module name if its own
# `when:` would have let it run for at least one host at RUNTIME (after
# facts are gathered), and the run still exit(4)s at the very end - a
# genuinely-reached unimplemented module is never silently swallowed.
# Round 811000 found the old parse-time hard-stop aborting 25 real
# roles outright for when:-gated modules: robertdebock.podman
# (containers.podman.podman_container behind `when: podman_containers is
# defined`, false on the role's own defaults - Ansible ok=7
# changed=2, krikri rc=4 with zero tasks run), mashimom.oh-my-zsh (apk:
# behind `when: ansible_pkg_mgr == 'apk'` on a Debian host -
# Ansible's only failure was a later, unrelated one), and ~23 more of
# the same shape (Windows-only modules, OS-family branches, feature-flag
# definedness checks).
#
# The ONLY module resolving to nothing krikri ships that RUNS is a
# role-private `library/<name>.py` (or playbook-adjacent `library/`)
# source, executed via PythonModuleRunner - that's not "unimplemented",
# it's a real module this engine executes.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# The lazy-path specs here pin the round-811000 flow for modules krikri
# hasn't ported (kubernetes.core.helm_repository,
# junipernetworks.junos.junos_netconf - containers.podman.podman_container
# belonged to this list until issue #1156 ported its pre-execution
# surface)
# - a flow that only applies when the CONTROLLER can resolve the name. A
# controller without those collections refuses them at playbook load
# before any lazy path can apply, so the spawned binary gets a
# controller-shaped fixture tree (ANSIBLE_COLLECTIONS_PATH, child env
# only) whose collections ship the module files: the names resolve for
# real, stay unported in krikri, and the lazy flow under test applies
# identically on any controller. Tombstoned names (ec2_remote_facts,
# community.docker.docker_compose) refuse regardless of the fixture.
private def fixture_collections_root : String
  root = PluginSpecHelper.tmp_path("unresolved-module-collections")
  {"kubernetes/core/helm_repository", "junipernetworks/junos/junos_netconf"}.each do |leaf|
    dir = File.join(root, "ansible_collections", File.dirname(leaf), "plugins", "modules")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, File.basename(leaf) + ".py"), "#!/usr/bin/python\n")
  end
  root
end

private def run_playbook(pb : String) : {Process::Status, String}
  playbook = File.tempname("unresolved-module", ".yml")
  File.write(playbook, pb)
  captured = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: captured, error: captured,
    env: {"ANSIBLE_COLLECTIONS_PATH" => fixture_collections_root})
  {status, captured.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "unresolvable module names hard-stop the run (UnresolvedModuleError)" do
  it "fails a fired HANDLER fatally when its unimplemented module's own when: raises (undefined var), instead of silently skipping" do
    # Handler-path twin of the task-path regression examples below
    # (fixed in the same spirit as the 0.9.1175 task-path fix): Ansible evaluates a
    # fired handler's `when:` BEFORE it ever resolves the handler's
    # module, so a when: referencing a genuinely undefined variable is
    # a fatal conditional error (rc=2, failed=1, "Error while
    # evaluating conditional: '...' is undefined") even when that
    # handler's module is ALSO unresolvable (verified live against
    # ansible-core 2.19.11 with kubernetes.core.helm_repository behind
    # a raised notify). The old code short-circuited the
    # unavailable-module handler straight to "skipping" via
    # register_reachable_unavailable_module's `rescue false`, turning
    # that real fatal into a silent rc=0 skip.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: changed task that notifies the handler
            ansible.builtin.command: "true"
            notify: unported handler
        handlers:
          - name: unported handler
            kubernetes.core.helm_repository:
              repo_name: foo
            when: some_genuinely_undefined_var == 'x'
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(2, output)
    output.must_include("Error while evaluating conditional: 'some_genuinely_undefined_var' is undefined", output)
    output.must_include("failed=1", output)
    output.wont_include("skipping: [localhost]", output)
  end

  it "still cleanly skips a fired unimplemented-module handler behind a literal `when: false`" do
    # The inverse guard on the same handler code path (handler-path
    # twin of the task-path `when: false` example below): Ansible
    # checks the handler's when: FIRST, and a false condition means
    # module resolution is never even attempted - so an
    # unavailable-module handler + when:-false remains a plain rc=0
    # skip (verified live against ansible-core 2.19.11), never a
    # newly-fatal handler and never an unavailable-modules exit 4.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: changed task that notifies the handler
            ansible.builtin.command: "true"
            notify: unported handler
        handlers:
          - name: unported handler
            kubernetes.core.helm_repository:
              repo_name: foo
            when: false
      YAML
    status.success?.must_equal(true, output)
    output.must_include("HANDLER [unported handler]", output)
    output.must_include("skipping: [localhost]", output)
    output.must_include("PLAY RECAP", output)
    output.wont_include("unavailable modules", output)
  end

  it "aborts before any task runs for a bare module removed from ansible-core (ec2_remote_facts)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: removed module
            ec2_remote_facts:
          - name: normal
            ansible.builtin.debug: msg=hi
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("[ERROR]: couldn't resolve module/action 'ec2_remote_facts'", output)
    output.wont_include("PLAY RECAP", output)
    output.wont_include("TASK [", output)
    output.wont_include("Gathering Facts", output)
  end

  it "aborts before any task runs for a bare module ansible-core redirects into an uncaptured collection" do
    # `dellos9_config` is a name ansible-core moved out of core and routes to
    # dellemc.os9.os9_config. Real's loader follows that routing entry, cannot
    # import dellemc.os9 and refuses the whole load - rc=4 and no PLAY output,
    # even though the task's own `when:` is false on this host (issue #2476,
    # live-verified vs 2.21.6 on Dell-Networking.dellos-logging, whose role
    # declares no collections; the round saw the play run and skip instead).
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: provisioning logging configuration for dellos9
            dellos9_config:
              src: dellos9_logging.j2
            when: (ansible_network_os is defined and ansible_network_os == "dellos9")
            register: output
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("[ERROR]: couldn't resolve module/action 'dellos9_config'", output)
    output.wont_include("PLAY RECAP", output)
    output.wont_include("TASK [", output)
    output.wont_include("Gathering Facts", output)
  end

  it "aborts for a legacy-core collection name the pinned release ships neither half of" do
    # ansible.netcommon is one of the legacy-core collections whose names
    # krikri resolves unconditionally, but the PINNED netcommon 8.1.0 moved
    # cli_parse to ansible.utils: real's loader finds no module file and no
    # action plugin, refuses the whole playbook at load - rc=4 and no PLAY
    # output, even behind a `when:` that would have decided the task first
    # (issue #2497, live-verified vs 2.21.6 with that release installed on
    # maxrainer.network_reporting's include_tasks'd inventories.yml). This
    # engine used to run the tasks - `included:`, then the when:'s own
    # undefined-variable failure, rc=2.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: parse inventory
            ansible.netcommon.cli_parse:
              command: "show inventory"
              parser:
                name: ansible.netcommon.pyats
            when: ansible_network_os == 'ios'
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("[ERROR]: couldn't resolve module/action 'ansible.netcommon.cli_parse'", output)
    output.wont_include("PLAY RECAP", output)
    output.wont_include("TASK [", output)
    output.wont_include("Gathering Facts", output)
  end

  it "exits 1 (not 4) for a removed module whose tombstone carries its own removal message" do
    # Ansible raises the custom removal message at RUN time (exit 1),
    # unlike the generic couldn't-resolve playbook-load refusal (exit
    # 4) - live-verified both against ansible-core 2.19.11
    # (sorrowless.* round 5210000: real rc=1, this engine used to exit
    # 4 on the identical message).
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: removed module with custom message
            community.docker.docker_compose:
              services: []
          - name: normal
            ansible.builtin.debug: msg=hi
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(1, output)
    output.must_include("module has been removed", output)
    output.wont_include("PLAY RECAP", output)
    output.wont_include("TASK [", output)
  end

  it "runs to completion when a when:-gated unimplemented module's gate is false" do
    # kubernetes.core is a real, commonly-installed collection
    # ansible-playbook would resolve and run fine here - krikri simply
    # hasn't ported this specific module. Round 811000: the module name
    # must be resolved lazily like Ansible does (only once the
    # task is about to run, after its when: evaluates), so a gate that
    # is false on this host (`ansible_os_family == "Windows"` on a
    # Linux-family run) means the task is cleanly skipped and the rest
    # of the play runs to a green recap - the old parse-time hard-stop
    # aborted the whole load before a single task executed.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: normal
            ansible.builtin.debug: msg=hi
          - name: unported collection, when-gated - cleanly skipped
            kubernetes.core.helm_repository:
              repo_name: foo
            when: ansible_os_family == "Windows"
      YAML
    status.success?.must_equal(true, output)
    output.must_include("PLAY RECAP", output)
    output.must_include("TASK [normal]", output)
    output.must_include("skipping: [localhost]", output)
    output.wont_include("unavailable modules", output)
  end

  it "exit-4s at the END of the run for a genuinely-reached unimplemented module, after a full recap" do
    # The inverse, safety side of the reversal: with NO when: gate the
    # task is genuinely reached, so the run still fails - but now via
    # the runtime reachable_unavailable_modules machinery (exit 4 after
    # the recap, from krikri-playbook.cr's end-of-run check) rather
    # than a parse-time abort, so the other tasks in the play actually
    # ran and show in the PLAY RECAP - matching Ansible's own
    # per-task resolution timing.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unimplemented builtin
            ansible.builtin.macports:
          - name: normal
            ansible.builtin.debug: msg=hi
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("PLAY RECAP", output)
    output.must_include("TASK [normal]", output)
  end

  it "exit-4s for a FIRED handler backed by an unimplemented module, but never fires one behind an unchanged notify" do
    # juju4.falco's own shape: kubernetes.core.helm_repository as a
    # notified handler. A handler only runs when a task that reported
    # CHANGED notifies it (Ansible: an ok/skipped task notifies
    # nothing), so the fired case is genuinely reached and exit-4s at
    # the end of the run via reachable_unavailable_modules - while an
    # unchanged notify (the debug task below) leaves the handler
    # unfired and the run green, exactly like Ansible.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: changed task that notifies the handler
            ansible.builtin.command: "true"
            notify: unported handler
        handlers:
          - name: unported handler
            kubernetes.core.helm_repository:
              repo_name: foo
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("HANDLER [unported handler]", output)
    output.must_include("PLAY RECAP", output)

    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unchanged task that notifies the handler
            ansible.builtin.debug: msg=hi
            notify: unported handler
        handlers:
          - name: unported handler
            kubernetes.core.helm_repository:
              repo_name: foo
      YAML
    status.success?.must_equal(true, output)
    output.must_include("PLAY RECAP", output)
    output.wont_include("unported handler", output)
  end

  it "runs an unrelated LATER task after a when:-gated unimplemented one (round 811000, robertdebock.podman's shape)" do
    # The exact real-world shape that motivated the reversal: an
    # earlier task, then a when:-gated task using an unimplemented
    # module whose gate is false (podman_containers left undefined -
    # robertdebock.podman's own defaults), then a later unrelated task.
    # ansible-playbook: all three run/skip cleanly, green recap.
    # The old parse-time hard-stop killed the whole play before the
    # first task; the fixed engine must run the earlier task, skip the
    # gated one, and still execute the later one. The module under the
    # gate is kubernetes.core.helm_repository since issue #1156 ported
    # containers.podman.podman_container's pre-execution surface.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: earlier unrelated task
            ansible.builtin.debug: msg=before
          - name: manage podman containers (unimplemented module, false gate)
            kubernetes.core.helm_repository:
              name: foo
            when: podman_containers is defined and podman_containers | length > 0
          - name: later unrelated task
            ansible.builtin.debug: msg=after
      YAML
    status.success?.must_equal(true, output)
    output.must_include("TASK [earlier unrelated task]", output)
    output.must_include("TASK [manage podman containers (unimplemented module, false gate)]", output)
    output.must_include("TASK [later unrelated task]", output)
    output.must_include("PLAY RECAP", output)
    output.wont_include("unavailable modules", output)
  end

  it "still exit-4s when the gate on the unimplemented module evaluates TRUE (never silently swallow a reached module)" do
    # Same shape with the gate TRUE: the module really would run, so
    # the run must still fail - exit 4 from the end-of-run
    # unavailable-modules check, with the play's tasks and recap
    # showing first (Ansible would fail the task itself mid-run).
    # containers.podman.podman_container used to be the module here
    # (round 811000's shape); it is a real ported plugin since issue
    # #1156, so the pinned flow runs on kubernetes.core.helm_repository
    # (same fixture-shipped unresolvable-for-real name the task-path
    # specs above use).
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          podman_containers:
            - name: foo
        tasks:
          - name: earlier unrelated task
            ansible.builtin.debug: msg=before
          - name: manage podman containers (unimplemented module, true gate)
            kubernetes.core.helm_repository:
              name: foo
            when: podman_containers is defined and podman_containers | length > 0
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(4, output)
    output.must_include("TASK [earlier unrelated task]", output)
    output.must_include("PLAY RECAP", output)
  end

  it "still runs a role-private library/*.py module (the one exception - genuinely runs here, not unimplemented)" do
    root = File.tempname("role-private-module-still-runs")
    Dir.mkdir_p(File.join(root, "roles", "reprorole", "library"))
    Dir.mkdir_p(File.join(root, "roles", "reprorole", "tasks"))
    File.write(File.join(root, "roles", "reprorole", "library", "reprofilter.py"), <<-PYTHON)
      #!/usr/bin/python
      print('{"changed": true, "msg": "ran"}')
      PYTHON
    File.write(File.join(root, "roles", "reprorole", "tasks", "main.yml"), <<-YAML)
      - name: dispatch a role-private python module
        reprofilter:
          name: x
      YAML
    File.write(File.join(root, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - reprorole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: root)

    status.success?.must_equal(true, output.to_s)
    output.to_s.must_include("PLAY RECAP", output.to_s)
    output.to_s.wont_include("krikri does not yet have module", output.to_s)
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "fails the task fatally when the unimplemented module's own when: raises (undefined var), instead of silently skipping" do
    # Ansible evaluates a non-looped task's `when:` BEFORE it ever
    # attempts module resolution - so a when: referencing a genuinely
    # undefined variable is a fatal conditional error (rc=2, failed=1,
    # "Error while evaluating conditional: '...' is undefined") even
    # when that same task's module is ALSO unresolvable (verified live
    # against ansible-core 2.19.11 with junipernetworks.junos.junos_netconf).
    # Round 900000-900999 (lukapetrovic-git.azure_ad_app,
    # CyVerse-Ansible.rabbitmq_vhost): the old code short-circuited an
    # unavailable-module task straight to "skipping" without evaluating
    # when: at all, turning that real fatal into a silent rc=0 skip.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unresolvable module, undefined var in when
            junipernetworks.junos.junos_netconf:
            when: some_genuinely_undefined_var == 'x'
      YAML
    status.success?.must_equal(false, output)
    status.exit_code.must_equal(2, output)
    output.must_include("Error while evaluating conditional: 'some_genuinely_undefined_var' is undefined", output)
    output.must_include("failed=1", output)
    output.wont_include("skipping: [localhost]", output)
  end

  it "still cleanly skips an unimplemented module behind a literal `when: false`" do
    # The inverse guard on the same code path: Ansible checks when:
    # FIRST, and a false condition means module resolution is never even
    # attempted - so unavailable-module + when:-false remains a plain
    # rc=0 skip (verified live against ansible-core 2.19.11), never a
    # newly-fatal task and never an unavailable-modules exit 4.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unresolvable module, when false
            junipernetworks.junos.junos_netconf:
            when: false
      YAML
    status.success?.must_equal(true, output)
    output.must_include("skipping: [localhost]", output)
    output.must_include("PLAY RECAP", output)
    output.wont_include("unavailable modules", output)
  end
end
