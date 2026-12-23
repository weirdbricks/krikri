require "file_utils"
require "../minitest_helper"

# Runs the compiled binary against a real playbook - the environment:
# keyword's strict-undefined behavior lives in TaskExecutor#substitute_
# task_environment (private, called from the "finalization of task args"
# block), so only a full run can prove both the failure and the success
# shapes end to end.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "environment: keyword strict-undefined" do
  # ryandaniels.server_update_reboot (round 300094): its apt/yum tasks set
  # `environment: "{{ proxy_env }}"` with proxy_env defined NOWHERE in the
  # role (it comes from the caller's inventory/vars). ansible-playbook
  # fails each such task with "Error processing keyword 'environment':
  # 'proxy_env' is undefined"; krikri's parser silently dropped the
  # non-hash form and the executor substituted the (never-parsed) values
  # leniently, so the tasks ran with no env at all.
  it "fails the task when the referenced variable is undefined" do
    playbook = File.tempname("environment-strict-undefined", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: apt-like task with undefined proxy_env
            ansible.builtin.command: /bin/true
            environment: "{{ proxy_env }}"
          - name: after
            ansible.builtin.debug:
              msg: still running
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("'proxy_env' is undefined")
    output.to_s.must_include("Error processing keyword 'environment'")
    output.to_s.must_include("failed=1")
  end

  it "fails the task for an undefined value inside a dict-form environment" do
    playbook = File.tempname("environment-dict-strict-undefined", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: dict-form environment with undefined value
            ansible.builtin.command: /bin/true
            environment:
              MISSING_VAR: "{{ never_defined_anywhere }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("'never_defined_anywhere' is undefined")
    output.to_s.must_include("failed=1")
  end

  # ansible-core 2.19 prints ONE [ERROR] block for an undefined variable in
  # a string-form environment: the keyword chain ("Task failed." at the
  # name: key, "Error processing keyword 'environment'." with no Origin and
  # the raw value's python repr, then the bare "'proxy_env' is undefined"
  # at the value's first character) - not the "Finalization of task args"
  # chain a task-arg failure gets (live-captured, issue #625).
  it "prints the keyword chain block for a string-form environment with an undefined variable" do
    playbook = File.tempname("environment-string-chain", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: string-form environment with undefined variable
            ansible.builtin.command: /bin/true
            environment: "{{ proxy_env }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("Error processing keyword 'environment'.\nOrigin: <unknown>")
    output.to_s.must_include("['{{ proxy_env }}']")
    output.to_s.wont_include("Finalization of task args")
    output.to_s.must_include("\"msg\": \"Task failed: Error processing keyword 'environment': 'proxy_env' is undefined\"")
    # ansible-core leaves a blank line between the value's caret and the fatal: line
    output.to_s.must_match(/\^ column \d+\n\nfatal: /)
  end

  # buluma.passenger (round round29944940, issue #2452): a dict-form
  # environment whose value names an undefined variable AND, past it, reads
  # a top-level fact. ansible-core prints two things krikri got wrong: the
  # Origin-less segment body is textwrap.shorten'd to `.../bin:{{ [...]`
  # rather than dumped whole, and the `ansible_env` read still trips its
  # INJECT_FACTS_AS_VARS block because jinja2 resolves every name the
  # template's root frame loads before any output node runs (live-captured
  # from 2.21.6).
  it "truncates the raw value and warns for a fact read past the undefined name" do
    playbook = File.tempname("environment-undefined-before-fact", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Install ruby 2.3.1
            ansible.builtin.command: echo hi
            vars:
              rbenv_root: /usr/local/rbenv
              rbenv_ruby_version: 2.3.1
            environment:
              CONFIGURE_OPTS: '--disable-install-doc'
              RBENV_ROOT: '{{ rbenv_root }}'
              PATH: '{{ rbenv_root }}/bin:{{ rbenv_root }}/shims:{{ rbenv_plugins }}/ruby-build/bin:{{ ansible_env.PATH }}'
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("'rbenv_plugins' is undefined")
    output.to_s.must_include("'PATH': '{{ rbenv_root }}/bin:{{ [...]")
    output.to_s.wont_include("{{ ansible_env.PATH }}'}]")
    output.to_s.must_include("INJECT_FACTS_AS_VARS default to `True` is deprecated")
    # the block names the PATH entry (line 13, its value token at column 15),
    # the value that reads the fact
    output.to_s.must_match(/INJECT_FACTS_AS_VARS.*\nOrigin: .*:13:15\n/)
  end

  it "treats a bare environment: key with no value as no environment, not a crash" do
    # lifeofguenter.nginx round 5250092's "Configure" task has a bare
    # `environment:` with no value. ansible-playbook 2.19.11 treats a
    # null environment as "no environment" and runs the task; krikri
    # used to stringify the null into an empty environment_raw, which
    # env finalization JSON.parsed and crashed on ("unexpected token
    # '<EOF>' at line 1, column 1") before the task ever ran.
    playbook = File.tempname("environment-null-value", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          nginx_compile_modsecurity: ''
        tasks:
          - name: Configure
            ansible.builtin.command: >
              echo configured
              {{ nginx_compile_modsecurity }}
            args:
              chdir: /tmp
            environment:
            changed_when: true
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("failed=0")
    output.to_s.must_include("changed=1")
    output.to_s.wont_include("<EOF>")
  end

  it "still applies the env vars when the variable IS defined" do
    playbook = File.tempname("environment-defined", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          proxy_env:
            KRIKRI_ENV_PROBE: "hello-from-env"
        tasks:
          - name: shell reads the env var
            ansible.builtin.shell: echo "$KRIKRI_ENV_PROBE"
            environment: "{{ proxy_env }}"
            register: probe
          - name: show it
            ansible.builtin.debug:
              var: probe.stdout
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("hello-from-env")
  end

  # sigma.coreos-bootstrap (issue #831): the role's
  # `environment: "{{bootstrap_environment}}"` points at a dict whose
  # VALUES are themselves templates (`PKG_HOME: "{{coreos_pkg_home}}"`).
  # ansible-playbook renders those nested templates before the script
  # runs; krikri passed them through raw, so the script's own `set -x`
  # trace showed `'{{coreos_pkg_home}}'` and curl got a malformed
  # `{{coreos_pypy_url}}/...` URL (exit 3) where ansible failed later,
  # at the sha256 check (rc 1).
  it "renders nested templates inside a string-form environment's values" do
    playbook = File.tempname("environment-nested-values", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          bootstrap_home: /tmp/krikri-env-nested
          bootstrap_environment:
            PKG_HOME: "{{bootstrap_home}}"
            NESTED_URL: "{{bootstrap_home}}/download"
        tasks:
          - name: shell reads the env vars
            ansible.builtin.shell: echo "$PKG_HOME $NESTED_URL"
            environment: "{{ bootstrap_environment }}"
            register: probe
          - name: show it
            ansible.builtin.debug:
              var: probe.stdout
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("/tmp/krikri-env-nested /tmp/krikri-env-nested/download")
    output.to_s.wont_include("{{bootstrap_home}}")
  end

  it "treats a non-dict environment value (e.g. an empty list) as no environment, not a task failure" do
    # ryandaniels.connectivity_test (round 601446): a role default like
    # `proxy_env: []`, meant to be overridden by the caller with a real
    # dict but left as an empty list otherwise. Ansible warns
    # "could not parse environment value, skipping" and runs the task
    # with no extra env; krikri used to raise
    # "Error processing keyword 'environment': expected a dict, got []"
    # and fail the task outright.
    playbook = File.tempname("environment-non-dict-value", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          proxy_env: []
        tasks:
          - name: task with a non-dict environment value
            ansible.builtin.command: /bin/true
            environment: "{{ proxy_env }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("failed=0")
  end

  it "warns and runs the task when the environment value renders to a non-object JSON list" do
    # ansible-playbook 2.19.11 prints
    # "[WARNING]: could not parse environment value, skipping:
    # ['{{ proxy_env }}']" for `proxy_env: []` and still runs the task;
    # krikri used to fail it (round 601446) and later swallowed the
    # warning silently.
    playbook = File.tempname("environment-list-warning", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          proxy_env: []
        tasks:
          - name: task with a non-dict environment value
            ansible.builtin.command: /bin/true
            environment: "{{ proxy_env }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include(
      "[WARNING]: could not parse environment value, skipping: ['{{ proxy_env }}']"
    )
    output.to_s.must_include("failed=0")
  end

  it "warns and succeeds when the environment value is a literal non-JSON string" do
    # `environment: "foo bar"` renders to a string no JSON parser
    # accepts; ansible-playbook 2.19.11 warns `['foo bar']` and the
    # task succeeds. krikri used to raise "Unexpected char 'o'" out of
    # JSON.parse and fail the task.
    playbook = File.tempname("environment-non-json-string", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: task with a literal non-JSON environment
            ansible.builtin.command: /bin/true
            environment: "foo bar"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include(
      "[WARNING]: could not parse environment value, skipping: ['foo bar']"
    )
    output.to_s.must_include("failed=0")
  end

  it "skips the could-not-parse warning for a when-false task with an unparseable environment" do
    # Ansible finalizes the environment keyword only for tasks that
    # actually run: a `when:`-skipped task prints no warning even
    # though its environment value would fail to parse.
    playbook = File.tempname("environment-skipped-no-warning", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          proxy_env: []
        tasks:
          - name: skipped task with a non-dict environment value
            ansible.builtin.command: /bin/true
            environment: "{{ proxy_env }}"
            when: false
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.wont_include("could not parse environment value")
  end

  # AdopteUnOps.rancher-scale-service (issue #3230): real post-validates
  # environment: ahead of the module args (and the later Task keywords), so
  # an undefined environment variable wins over an undefined shell arg.
  it "fails on an undefined environment before finalizing an undefined module arg" do
    playbook = File.tempname("environment-precedes-args", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          rancher_master_url: "http://localhost:8080"
        tasks:
          - name: Scaling service {{ service_fqdn }}
            environment:
              RANCHER_URL: "{{rancher_master_url}}"
              RANCHER_ACCESS_KEY: "{{ rancher_api_key }}"
              RANCHER_SECRET_KEY: "{{ rancher_api_secret }}"
            shell: "rancher scale {{ service_fqdn }}={{ service_scale }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("Task failed: Error processing keyword 'environment': 'rancher_api_key' is undefined")
    output.to_s.wont_include("Error while resolving value for '_raw_params'")
    output.to_s.wont_include("Finalization of task args")
  end

  # The same fattribute order puts environment: before ignore_errors: and
  # timeout:, so those undefined/invalid Task keywords lose to it.
  it "fails on an undefined environment before an undefined ignore_errors" do
    playbook = File.tempname("environment-precedes-ignore-errors", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: environment before ignore_errors
            environment:
              A: "{{ env_missing }}"
            ignore_errors: "{{ ie_missing }}"
            shell: echo hi
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("Task failed: Error processing keyword 'environment': 'env_missing' is undefined")
    output.to_s.wont_include("Error processing keyword 'ignore_errors'")
  end

  it "still honours a literal ignore_errors: true when environment fails" do
    playbook = File.tempname("environment-ignore-errors-literal", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: environment before literal ignore_errors
            environment:
              A: "{{ env_missing }}"
            ignore_errors: true
            shell: echo hi
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("Task failed: Error processing keyword 'environment': 'env_missing' is undefined")
    output.to_s.must_include("ignored=1")
  end

  it "fails on an undefined environment before an invalid timeout keyword" do
    playbook = File.tempname("environment-precedes-timeout", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: environment before timeout
            environment:
              A: "{{ env_missing }}"
            timeout: banana
            shell: echo hi
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("Task failed: Error processing keyword 'environment': 'env_missing' is undefined")
    output.to_s.wont_include("Error processing keyword 'timeout'")
  end
end
