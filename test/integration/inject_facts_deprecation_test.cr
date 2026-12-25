require "../minitest_helper"

require "socket"

# ansible-core 2.21 tags top-level injected facts as `ansible_<fact>`
# (INJECT_FACTS_AS_VARS) and prints a deprecation on first template read
# (issue #962). Expected shapes are byte-compared against 2.21.6.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_playbook(playbook_text : String) : String
  dir = PluginSpecHelper.tmp_path("inject-facts-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
  stderr.to_s
end

# Both streams of one local run, for specs that assert on either or both.
# `check:` adds --check. Returns {stdout, stderr, playbook_path}.
private def run_playbook_pair(playbook_text : String, check : Bool = false) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-pair-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  args = ["-i", "localhost,"]
  args << "--check" if check
  args << playbook
  Process.run(BINARY, args, output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s, playbook}
end

# Same run with both streams on one file so transcript order matches the
# engine's writes: deprecation blocks precede a failed task's [ERROR] chain.
private def run_playbook_merged(playbook_text : String) : String
  dir = PluginSpecHelper.tmp_path("inject-facts-merged-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  transcript = File.join(dir, "transcript.txt")
  File.open(transcript, "w") do |io|
    Process.run(BINARY, ["-i", "localhost,", playbook], output: io, error: io, chdir: dir)
  end
  File.read(transcript)
end

# Role argument_specs.yml `default:` fact read in check mode: Origin at the
# spec's value token (issue #1435; byte-compared against 2.21.6).
private def run_role_spec_playbook(argument_specs : String, role_defaults : String) : String
  dir = PluginSpecHelper.tmp_path("inject-facts-spec-#{Random::Secure.hex(4)}")
  role = File.join(dir, "roles", "specfact")
  FileUtils.mkdir_p(File.join(role, "meta"))
  FileUtils.mkdir_p(File.join(role, "tasks"))
  FileUtils.mkdir_p(File.join(role, "defaults"))
  File.write(File.join(role, "meta", "argument_specs.yml"), argument_specs)
  File.write(File.join(role, "defaults", "main.yml"), role_defaults)
  File.write(File.join(role, "tasks", "main.yml"),
    "---\n- name: consume the default\n  ansible.builtin.debug:\n    msg: \"{{ spec_domain }}\"\n")
  playbook = File.join(dir, "play.yml")
  File.write(playbook, <<-PLAYBOOK)
    - hosts: localhost
      connection: local
      gather_facts: true
      roles:
        - specfact
    PLAYBOOK
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", "--check", playbook], output: stdout, error: stderr, chdir: dir)
  stderr.to_s
end

# Batch-shape cases need a real sshd and skip without one; override
# KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY to point elsewhere.
private DEPR_SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private DEPR_SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private DEPR_SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private DEPR_SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private def depr_sshd_reachable? : Bool
  return false unless File.exists?(DEPR_SSHD_KEY)
  TCPSocket.new(DEPR_SSHD_HOST, DEPR_SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

private def run_batched_playbook(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-batch-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  inventory = File.join(dir, "inv.ini")
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{DEPR_SSHD_HOST} " \
                        "ansible_user=#{DEPR_SSHD_USER} ansible_port=#{DEPR_SSHD_PORT} " \
                        "ansible_ssh_private_key_file=#{DEPR_SSHD_KEY} " \
                        "ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null " \
                        "-o IdentitiesOnly=yes -o ConnectTimeout=5'\n")
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", inventory, playbook], output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s}
end

# Same shape with a role alongside the playbook, so a first_found lookup can
# chain through the role's own vars/main.yml the way real roles spell it.
private def run_batched_role_playbook(role_name : String, role_vars : String, role_tasks : String, playbook_text : String) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-ffrole-#{Random::Secure.hex(4)}")
  role_dir = File.join(dir, "roles", role_name)
  FileUtils.mkdir_p(File.join(role_dir, "vars"))
  FileUtils.mkdir_p(File.join(role_dir, "tasks"))
  File.write(File.join(role_dir, "vars", "main.yml"), role_vars)
  File.write(File.join(role_dir, "tasks", "main.yml"), role_tasks)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  inventory = File.join(dir, "inv.ini")
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{DEPR_SSHD_HOST} " \
                        "ansible_user=#{DEPR_SSHD_USER} ansible_port=#{DEPR_SSHD_PORT} " \
                        "ansible_ssh_private_key_file=#{DEPR_SSHD_KEY} " \
                        "ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null " \
                        "-o IdentitiesOnly=yes -o ConnectTimeout=5'\n")
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", inventory, playbook], output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s, File.join(role_dir, "vars", "main.yml")}
end

describe "INJECT_FACTS_AS_VARS deprecation from a when: clause" do
  it "attributes the Origin to the when: value token and prints the help hint" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated by a top-level fact
            debug:
              msg: hi
            when: ansible_os_family | length > 0
      PLAYBOOK

    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24.")
    # The Origin block: 'a' of ansible_os_family at column 13 of line 8, with the
    # two context lines above and the caret under it.
    stderr.must_include("Origin: ")
    stderr.must_include(":8:13\n")
    stderr.must_include("6       debug:\n")
    stderr.must_include("8       when: ansible_os_family | length > 0\n")
    stderr.must_include("              ^ column 13")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # Jinja resolves filter/test names at compile time, so a clause naming an
  # unknown filter fails before any variable read and prints no deprecation
  # (issue #1967).
  it "prints no block for a clause whose filter name does not resolve" do
    stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated by a filter nothing implements
            debug:
              msg: hi
            when: ansible_user_shell | match(".*(bash|zsh)")
      PLAYBOOK

    # The failed task's [ERROR] block is play output (stdout); the deprecation
    # block, were there one, would be on stderr.
    stdout.to_s.must_include("Syntax error in expression: No filter named 'match'.")
    stdout.to_s.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
    stderr.to_s.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  # Same compile-first rule for whole-template clauses (`when: "{{ x | nogone }}"`):
  # the error prints with no deprecation (issue #2399).
  it "prints no block for a fact the doomed render of a braced clause would read" do
    stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated by a whole-template clause reading a fact
            debug:
              msg: hi
            when: "{{ ansible_os_family | nogone('Debian') }}"
      PLAYBOOK

    stdout.to_s.must_include("Syntax error in template: No filter named 'nogone'.")
    stdout.to_s.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
    stderr.to_s.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  # assert: evaluates each `that:` item as its own expression; items before the
  # failing one still warn, with the failing item's Origin on the error
  # (issue #2399).
  it "prints the block for evaluated that: items only up to an uncompilable one" do
    stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: assert with an uncompilable that item
            assert:
              that:
                - ansible_os_family == 'Debian'
                - ansible_distribution_version | nogone('16.04', '<')
      PLAYBOOK

    stdout.to_s.must_include("Syntax error in expression: No filter named 'nogone'.")
    stderr.to_s.scan("INJECT_FACTS_AS_VARS default").size.must_equal(1)
    stderr.to_s.must_include(":8:13")
  end

  # The task conditional is evaluated before an undefined loop source is
  # re-raised, as its own operation, Origin'd at the clause value token
  # (issue #1089).
  it "warns for a when: clause even when the loop source above it is undefined" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: loop over an undefined list
            debug:
              msg: "{{ item }}"
            when: ansible_os_family | length > 0
            with_items: "{{ no_such_list }}"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include(":8:13\n")
    stderr.must_include("8       when: ansible_os_family | length > 0\n")
    stderr.must_include("              ^ column 13")
  end

  # A block-sequence param value pins each read at the item scalar that named the
  # fact, not the param key line (issue #1089).
  it "pins a fact read inside a block-sequence param value at its own item" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: banner
            debug:
              msg:
                - "***************************************"
                - "Running for {{ ansible_distribution }}"
                - "***************************************"
      PLAYBOOK

    stderr.must_include(":9:13\n")
    stderr.must_include("9           - \"Running for {{ ansible_distribution }}\"\n")
    stderr.must_include("^ column 13")
    stderr.includes?(":7:11").must_equal(false)
  end

  # Free-form key=value params anchor reads at the `<key>=` token in the
  # directive line, not a `<key>:` line (issue #1089).
  it "places a free-form action param's fact read at its key= token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: unsupported
            fail: msg="Role not compatibility for {{ ansible_distribution }}"
      PLAYBOOK

    stderr.must_include("INJECT_FACTS_AS_VARS")
    stderr.must_include(":6:13\n")
    stderr.must_include("6       fail: msg=\"Role not compatibility for {{ ansible_distribution }}\"\n")
    stderr.must_include("              ^ column 13")
  end

  # A free-form `name=` param anchors at its `name=` token, never the task's
  # `- name:` line (issue #1993).
  it "places a free-form name= param's fact read at its key= token, not the task name" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Add linux-image-extra package (for AUFS)
            debug: name="linux-image-extra-{{ ansible_kernel }}"
      PLAYBOOK

    stderr.must_include("INJECT_FACTS_AS_VARS")
    stderr.must_include(":6:14\n")
    stderr.must_include("6       debug: name=\"linux-image-extra-{{ ansible_kernel }}\"\n")
    stderr.must_include("               ^ column 14")
    stderr.includes?(":5:13").must_equal(false)
  end

  # The whole free-form args string is one YAML scalar, so a read in a later
  # param takes the first param's token as Origin (issue #2475).
  it "places a later free-form param's fact read at the args scalar's start" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - lineinfile: dest=/nonexistent-krikri-2475-hosts regexp="^{{ ansible_default_ipv4.address }}" line="{{ ansible_default_ipv4.address }} x"
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include(":5:19\n")
    stderr.must_include("                    ^ column 19")
  end

  it "attributes a role task file's filtered when: Origin to the clause value token" do
    # The clause lives in the role's tasks/main.yml and Origin points there
    # (line 6, column 9) rather than at the playbook.
    dir = PluginSpecHelper.tmp_path("inject-facts-role-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "cockpit_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    FileUtils.mkdir_p(File.join(dir, "roles", "cockpit_like", "defaults"))
    File.write(File.join(dir, "roles", "cockpit_like", "defaults", "main.yml"), <<-YAML)
      ---
      cockpit_networkmanager_package: cockpit-networkmanager
      YAML
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - name: Ensure cockpit component is installed [{{ cockpit_networkmanager_package }}]
        ansible.builtin.debug:
          msg: '{{ cockpit_networkmanager_package }}'
          verbosity: 0
        when: (ansible_os_family | lower) == "debian"
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - cockpit_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [cockpit_like : Ensure cockpit component is installed")
    stderr.to_s.must_include("Origin: ")
    stderr.to_s.must_include("/roles/cockpit_like/tasks/main.yml:6:9\n")
    stderr.to_s.must_include("4     msg: '{{ cockpit_networkmanager_package }}'\n")
    stderr.to_s.must_include("5     verbosity: 0\n")
    stderr.to_s.must_include("6   when: (ansible_os_family | lower) == \"debian\"\n")
    stderr.to_s.must_include("          ^ column 9")
  end

  it "prints the warning once for a looped clause, deduped per Origin" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped gate
            debug:
              msg: "{{ item }}"
            loop: [1, 2, 3]
            when: ansible_os_family | length > 0
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end

  # Jinja compiles a conditional expression and resolves all loaded names before
  # operators run, so a short-circuited arm still reads its fact (issue #1225).
  it "warns for a fact an earlier operand short-circuits, once for the loop" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: deploy to every other host
            debug:
              msg: "{{ item }}"
            loop: [testhost, otherhost]
            when: false and ansible_os_family == "Debian"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include(":9:13\n")
    stderr.must_include("7         msg: \"{{ item }}\"\n")
    stderr.must_include("8       loop: [testhost, otherhost]\n")
    stderr.must_include("9       when: false and ansible_os_family == \"Debian\"\n")
    stderr.must_include("              ^ column 13")
  end

  # The eager read and clause evaluation share one templating operation, so two
  # facts in an `or` print one block.
  it "prints one block when the eager fact read is reached again by the evaluation" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: two facts in one clause
            debug:
              msg: hi
            when: ansible_os_family == "Debian" or ansible_hostname == "otherhost"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end

  # The disable-hint is deduplicated once per run across every deprecation kind
  # (issue #1149).
  it "prints the disable hint once when parse-time and executor deprecations share a run" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: mapping form local_action
            local_action:
              module: file
              path: /tmp/krikri-hint-once-check
              state: directory
            when: false
          - name: gated by a top-level fact
            debug:
              msg: hi
            when: ansible_os_family | length > 0
      PLAYBOOK

    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    stderr.must_include("[DEPRECATION WARNING]: Using a mapping for `action` is deprecated.")
    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change.")
    stderr.scan(/Deprecation warnings can be disabled/).size.must_equal(1)
  end

  it "does not warn for a magic ansible_* variable that is not a top-level fact" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: magic var gate
            debug:
              msg: hi
            when: not ansible_check_mode
      PLAYBOOK

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "prints it for a whole `is defined` test, which resolves the name leniently" do
    # The is-defined test never reaches the substitutor; real still warns with the
    # block Origin'd at the when: value token.
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated by an is defined test
            debug:
              msg: hi
            when: ansible_os_family is defined
      PLAYBOOK

    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24.")
    stderr.must_include(":8:13\n")
    stderr.must_include("8       when: ansible_os_family is defined\n")
    stderr.must_include("              ^ column 13")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "stays silent for an is defined test on a name that is not a top-level fact" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated by a plain variable
            debug:
              msg: hi
            when: not_a_fact is defined
      PLAYBOOK

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "prints it for a whole `is defined` test on a bare, unprefixed fact spelling" do
    # A bare fact key in an `is defined` test warns just like an `ansible_`-prefixed
    # one, Origin'd at the when: item token (issue #1599).
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: produce the bare fact
            ansible.builtin.getent:
              database: passwd
              key: root
          - name: gated by a bare is defined test
            ansible.builtin.debug:
              msg: hi
            when:
              - getent_passwd is defined
      PLAYBOOK

    fact_text = "INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24."
    stderr.must_include("[DEPRECATION WARNING]: #{fact_text}\n")
    stderr.must_include(":13:11\n")
    stderr.must_include("13         - getent_passwd is defined\n")
    stderr.must_include("             ^ column 11")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    stderr.scan(/DEPRECATION WARNING\]: #{Regex.escape(fact_text)}/).size.must_equal(1)
  end

  it "attributes a loop source's fact read to the candidate element that named it" do
    # with_first_found: renders its whole candidate list as one operation and warns
    # at the first fact-naming candidate, not the keyword line (issue #956).
    dir = PluginSpecHelper.tmp_path("inject-facts-loop-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "default.yml"), "---\nntp_package: ntp\n")
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Include distribution specific variables
            ansible.builtin.include_vars: "{{ item }}"
            with_first_found:
              - '{{ ansible_distribution }}-{{ ansible_distribution_major_version }}.yml'
              - '{{ ansible_distribution }}.yml'
              - '{{ ansible_os_family }}.yml'
              - 'default.yml'
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    # Line 8's opening quote (column 11) is the first fact-naming candidate and the
    # task's only block.
    stderr.to_s.must_include("Origin: #{playbook}:8:11\n")
    stderr.to_s.must_include("8         - '{{ ansible_distribution }}-{{ ansible_distribution_major_version }}.yml'\n")
    stderr.to_s.must_include("            ^ column 11")
    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.wont_include("Origin: #{playbook}:7:")
  end

  # A bare `{{ name }}` loop source renders nested leaves lazily, so a fact read
  # warns at the inner value's declaration (issue #1219).
  it "attributes a fact read inside a loop item's referenced variable to that value's declaration" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          client: "{% if ansible_distribution_major_version < '8' %}MySQL-python{% else %}python3-PyMySQL{% endif %}"
          packages: ["MariaDB-server", "{{ client }}"]
        tasks:
          - name: loop over the packages
            debug:
              msg: "{{ item }}"
            with_items: "{{ packages }}"
      PLAYBOOK

    stderr.must_include("Origin: ")
    stderr.must_include(":5:13\n")
    stderr.must_include("5     client: \"{% if ansible_distribution_major_version < '8' %}MySQL-python{% else %}python3-PyMySQL{% endif %}\"\n")
    stderr.must_include("              ^ column 13")
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end

  # Batch-build only prepares later group members; their fact reads must not
  # display if an earlier member fails before they are reached (issue #979).
  it "stays silent for batch members a failed neighbour keeps the play from reaching" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    template = PluginSpecHelper.tmp_path("inject-facts-batch-#{Random::Secure.hex(4)}.j2")
    File.write(template, "distro {{ ansible_distribution_major_version }}\n")
    begin
      stdout, stderr = run_batched_playbook(<<-PLAYBOOK)
        - hosts: target
          gather_facts: true
          tasks:
            - name: fail first
              ansible.builtin.command: /bin/false
            - name: gated by a top-level fact
              ansible.builtin.command: /bin/true
              when: ansible_os_family | length > 0
            - name: render a template that reads a fact
              ansible.builtin.template:
                src: #{template}
                dest: /tmp/krikri-979-never-reached.txt
                mode: '0644'
        PLAYBOOK

      stdout.wont_include("gated by a top-level fact")
      stdout.wont_include("render a template that reads a fact")
      stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
    ensure
      File.delete(template) if File.exists?(template)
    end
  end

  # A prepared batch warning still prints once its task is reached.
  it "still warns for a batch member that is reached" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    stdout, stderr = run_batched_playbook(<<-PLAYBOOK)
      - hosts: target
        gather_facts: true
        tasks:
          - name: first member succeeds
            ansible.builtin.command: /bin/true
          - name: gated by a top-level fact
            ansible.builtin.command: /bin/true
            when: ansible_os_family | length > 0
      PLAYBOOK

    stdout.must_include("gated by a top-level fact")
    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24.")
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end

  # Each `when:` list item is its own templating operation and prints its own
  # block at the item token (issue #990).
  it "pins each block-sequence when: item's read at its own item token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: item gate
            debug:
              msg: hi
            when:
              - ansible_os_family | length > 0
              - ansible_architecture | length > 0
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_include(":9:11\n")
    stderr.must_include("8       when:\n")
    stderr.must_include("9         - ansible_os_family | length > 0\n")
    stderr.must_include("            ^ column 11")
    stderr.must_include(":10:11\n")
    stderr.must_include("10         - ansible_architecture | length > 0\n")
  end

  # Each `when:` item reading the same fact warns separately at its own item
  # token, never collapsed by Origin dedupe (issue #1027). Values no host's
  # ansible_virtualization_type can take keep every item truthy so all template.
  it "prints one block per when: item reading the same fact, each at its own item token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Enabling swap
            ansible.builtin.command: /bin/true
            changed_when: false
            when:
              - ansible_virtualization_type != "notdocker"
              - ansible_virtualization_type != "notcontainerd"
              - ansible_virtualization_type != "notcontainer"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(3)
    stderr.must_include(":9:11\n")
    stderr.must_include(":10:11\n")
    stderr.must_include(":11:11\n")
    stderr.must_include("9         - ansible_virtualization_type != \"notdocker\"\n")
    stderr.must_include("11         - ansible_virtualization_type != \"notcontainer\"\n")
    stderr.must_include("            ^ column 11")
  end

  # Same-indent when: list items anchor at each item's scalar token, not the
  # `when:` key's value position (issue #1017).
  it "pins a same-indent block-sequence when: item's read at its own item token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-same-indent-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "c2s_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      -   name: gated by a top-level fact
          debug:
              msg: hi
          tags:
          - one
          - two
          when:
          - (ansible_virtualization_role != "guest" or ansible_virtualization_type != "docker")
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - c2s_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.must_include("/roles/c2s_like/tasks/main.yml:9:7\n")
    stderr.to_s.must_include("7     - two\n")
    stderr.to_s.must_include("8     when:\n")
    stderr.to_s.must_include("9     - (ansible_virtualization_role != \"guest\" or ansible_virtualization_type != \"docker\")\n")
    stderr.to_s.must_include("\n        ^ column 7")
    stderr.to_s.includes?(":8:10").must_equal(false)
  end

  # A wrapped multi-line when: item is one scalar and anchors at its own token
  # (issue #1965).
  it "pins a wrapped block-sequence when: item's read at the item's own token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: wrapped gate
            debug:
              msg: hi
            when:
              - ansible_os_family | length > 0
              - ( "unused" in ["notused"] ) or ( "true" == "true" and
                ansible_virtualization_type | length > 0 )
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_include(":9:11\n")
    stderr.must_include("9         - ansible_os_family | length > 0\n")
    stderr.must_include(":10:11\n")
    stderr.must_include("10         - ( \"unused\" in [\"notused\"] ) or ( \"true\" == \"true\" and\n")
    stderr.must_include("^ column 11")
    stderr.includes?(":8:12\n").must_equal(false)
  end

  # Tasks loaded by a dynamic include inherit the enclosing block's when: and
  # report its read after the first included task's banner, at the block's
  # clause item (issue #990); the include's own when: stays silent (issue #974).
  it "warns for the block when: a dynamic include's tasks inherit" do
    dir = PluginSpecHelper.tmp_path("inject-facts-block-include-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), <<-YAML)
      ---
      - name: inner task
        debug:
          msg: hi
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: outer
            block:
              - name: include inner
                include_tasks: inner.yml
            when:
              - ansible_os_family | length > 0
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [inner task]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("/play.yml:10:11\n")
    stderr.must_include(" 8           include_tasks: inner.yml\n")
    stderr.must_include(" 9       when:\n")
    stderr.must_include("10         - ansible_os_family | length > 0\n")
    stderr.must_include("             ^ column 11")
  end

  # A skipped block inside an included file still evaluates the inherited clause
  # per child and pins the read at the outer block's item (issue #990).
  it "keeps the outer block's Origin for a skipped block inside an include" do
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-block-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), <<-YAML)
      ---
      - name: inner block
        block:
          - name: inner task
            debug:
              msg: hi
        when: false
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: outer
            block:
              - name: include inner
                include_tasks: inner.yml
            when:
              - ansible_os_family | length > 0
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("skipping: [localhost]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("/play.yml:10:11\n")
    stderr.includes?("/inner.yml:7:").must_equal(false)
  end

  # A dynamic include's when: readings display for a failed clause too, ahead of
  # the error (issue #1900; skip case is issue #974).
  it "warns for a dynamic include whose when: clause raises" do
    dir = PluginSpecHelper.tmp_path("inject-facts-when-error-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), <<-YAML)
      ---
      - name: inner task
        debug:
          msg: hi
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: include inner
            include_tasks: inner.yml
            when: ansible_env.KRIKRI_1900_MISSING_KEY == 'x'
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("object of type 'dict' has no attribute 'KRIKRI_1900_MISSING_KEY'")
    stdout.to_s.includes?("TASK [inner task]").must_equal(false)
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("/play.yml:7:13\n")
    stderr.must_include("^ column 13")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # A held-back include when: keeps one operation record, so several leaves
  # print one block at the first leaf (issue #2274).
  it "replays one block for a deferred operation's several leaf reads" do
    dir = PluginSpecHelper.tmp_path("inject-facts-deferred-op-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), <<-YAML)
      ---
      - name: inner task
        debug:
          msg: hi
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          repos:
            - repo: '{{ ansible_distribution_release }} one'
            - repo: '{{ ansible_distribution_release }} two'
            - repo: '{{ ansible_distribution_release }} three'
        tasks:
          - name: include inner
            include_tasks: inner.yml
            loop: "{{ repos }}"
            when: repos | default(false)
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("Conditionals must have a boolean result")
    stdout.to_s.includes?("TASK [inner task]").must_equal(false)
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("/play.yml:6:15\n")
    stderr.must_include("^ column 15")
    stderr.includes?("/play.yml:7:15").must_equal(false)
    stderr.includes?("/play.yml:8:15").must_equal(false)
  end

  # A block's when: evaluates as its own clause per child but warns once, at the
  # block's clause site under the first child's banner (issue #1144).
  it "keeps the block's clause Origin for a running block's children" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          serverless: true
          helm: true
        tasks:
          - name: redhat only
            block:
              - name: package dependencies
                debug:
                  msg: pkg
                when: serverless|bool

              - name: helm step
                debug:
                  msg: helm
                when: helm|bool
            when: ansible_os_family | length > 0
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    # The outer block's own `when:` value token (19:13), not the children's tokens.
    stderr.must_include(":19:13\n")
    stderr.must_include("when: ansible_os_family | length > 0\n")
    stderr.must_include("              ^ column 13")
    stderr.includes?(":13:17").must_equal(false)
    stderr.includes?(":18:17").must_equal(false)
  end

  # An import_tasks: clause that is false short-circuits the imported block's
  # clauses and prints exactly one block at the import line's when: token
  # (issue #995).
  it "attributes a skipped imported block's Origin to the import's when: token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "certbot_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - import_tasks: setup-RedHat.yml
        when: ansible_os_family == 'NotARealFamily'

      - name: keep the play alive
        ansible.builtin.debug:
          msg: done
      YAML
    File.write(File.join(tasks_dir, "setup-RedHat.yml"), <<-YAML)
      ---
      - block:

        - name: redhat only step
          ansible.builtin.debug:
            msg: redhat

        when:
          - ansible_distribution == 'NotARealDistro'
          - ansible_distribution_major_version | int >= 8
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - certbot_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [certbot_like : redhat only step]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:3:9\n")
    stderr.must_include("3   when: ansible_os_family == 'NotARealFamily'\n")
    stderr.must_include("          ^ column 9")
    # Nothing past the false import clause is templated.
    stderr.wont_include("setup-RedHat.yml:")
  end

  # A passing import clause still prints its block before the block's own clause.
  it "prints one block per evaluated clause, the import's before the block's own" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "certbot_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - import_tasks: setup-RedHat.yml
        when: ansible_os_family != 'NotARealFamily'

      - name: keep the play alive
        ansible.builtin.debug:
          msg: done
      YAML
    File.write(File.join(tasks_dir, "setup-RedHat.yml"), <<-YAML)
      ---
      - block:

        - name: redhat only step
          ansible.builtin.debug:
            msg: redhat

        when: ansible_distribution == 'NotARealDistro'
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - certbot_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [certbot_like : redhat only step]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:3:9\n")
    stderr.must_include("Origin: #{File.join(tasks_dir, "setup-RedHat.yml")}:8:9\n")
    (stderr.index!("main.yml:3:9") < stderr.index!("setup-RedHat.yml:8:9")).must_equal(true)
  end

  # With plain imported tasks, a false import clause warns once at the import's
  # when: token, never at the imported file (issue #1099).
  it "prints one deprecation for an import clause inherited by plain imported tasks" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-plain-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "docker_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - name: keep the play alive
        ansible.builtin.debug:
          msg: done

      # Perform OS-specific family tasks
      - import_tasks: setup-RedHat.yml
        when: ansible_os_family == 'RedHat'
      YAML
    File.write(File.join(tasks_dir, "setup-RedHat.yml"), <<-YAML)
      ---
      - name: redhat only step one
        ansible.builtin.debug:
          msg: one

      - name: redhat only step two
        ansible.builtin.debug:
          msg: two
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - docker_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("skipping: [localhost]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:8:9\n")
    stderr.must_include("7 - import_tasks: setup-RedHat.yml\n")
    stderr.must_include("8   when: ansible_os_family == 'RedHat'\n")
    stderr.must_include("          ^ column 9")
    stderr.wont_include("setup-RedHat.yml:")
  end

  # A looped imported task over an undefined source is decided by the import
  # clause and warns once at the import line's when: token (issue #1396).
  it "keeps a looped imported task's fact read at the import's when: token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-loop-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "repo_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - import_tasks: inner.yml
        when: ansible_distribution == 'NotARealDistro'
      YAML
    File.write(File.join(tasks_dir, "inner.yml"), <<-YAML)
      ---
      - name: looped step
        ansible.builtin.debug:
          msg: "{{ pkg }}"
        loop: "{{ no_such_loop_source }}"
        loop_control:
          loop_var: pkg
        when: keep_going
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          keep_going: true
        roles:
          - repo_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("skipping: [localhost]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:3:9\n")
    stderr.must_include("3   when: ansible_distribution == 'NotARealDistro'\n")
    stderr.must_include("          ^ column 9")
    stderr.wont_include("inner.yml:")
  end

  # A block's when: evaluates once per child as the first parent conditional but
  # warns once at the block's own when: token (issue #1130).
  it "keeps a running block when:'s fact read at the block's own when: token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          serverless: True
          helm: True
        tasks:
          - block:
              - name: one
                debug:
                  msg: hello
                when: serverless|bool

              - name: two
                debug:
                  msg: world
                when: helm

              - name: three
                debug:
                  msg: three
            when: ansible_os_family == "Debian"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: ")
    stderr.must_include(":22:13\n")
    stderr.must_include("22       when: ansible_os_family == \"Debian\"\n")
    stderr.must_include("               ^ column 13")
    stderr.includes?(":12:17").must_equal(false)
    stderr.includes?(":17:17").must_equal(false)
    stderr.includes?("when: serverless|bool").must_equal(false)
  end

  # An import_tasks: when: list evaluates each item as its own operation and
  # warns at the import item token, including lenient `is defined` tests
  # (issue #2236).
  it "labels an inherited import clause at the import line's item, not the child's own when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-list-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "rhn_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - name: imported
        ansible.builtin.import_tasks: child.yml
        when:
          - ansible_distribution is defined
          - ansible_distribution_major_version | int < 0
      YAML
    File.write(File.join(tasks_dir, "child.yml"), <<-YAML)
      ---
      - name: one
        ansible.builtin.debug:
          msg: hi
        when: ansible_hostname is defined
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - rhn_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [rhn_like : one]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:5:7\n")
    stderr.must_include("5     - ansible_distribution is defined\n")
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:6:7\n")
    stderr.must_include("6     - ansible_distribution_major_version | int < 0\n")
    # The child's own clause is past the false import clause.
    stderr.wont_include("child.yml:")
    stderr.wont_include("when: ansible_hostname is defined")
  end

  # A skipped block's inherited clauses still print after the child's banner,
  # not ahead of it at the block's token (issue #2236).
  it "prints a skipped imported block's read after the child's banner, not at the block's when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block-skip-#{Random::Secure.hex(4)}")
    tasks_dir = File.join(dir, "roles", "blk_like", "tasks")
    FileUtils.mkdir_p(tasks_dir)
    File.write(File.join(tasks_dir, "main.yml"), <<-YAML)
      ---
      - name: imported
        ansible.builtin.import_tasks: setup.yml
        when:
          - ansible_distribution is defined
          - not_a_flag | bool
      YAML
    File.write(File.join(tasks_dir, "setup.yml"), <<-YAML)
      ---
      - name: blk
        block:
          - name: inner
            ansible.builtin.debug:
              msg: hi
        when: keep_going | bool
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          keep_going: true
          not_a_flag: false
        roles:
          - blk_like
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [blk_like : inner]")
    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(tasks_dir, "main.yml")}:5:7\n")
    stderr.wont_include("setup.yml:")
    stderr.wont_include("when: keep_going | bool")
  end

  # With a failing child, the block clause read still prints once at the block's
  # when: token.
  it "keeps the block's Origin when a block child's own when: fails" do
    stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          serverless: True
          helm: False
        tasks:
          - block:
              - name: runs
                debug:
                  msg: hello
                when: serverless|bool

              - name: skipped
                debug:
                  msg: world
                when: helm
            when: ansible_os_family == "Debian"
      PLAYBOOK

    stdout.to_s.must_include("skipping: [localhost]")
    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.must_include(":18:13\n")
    stderr.to_s.must_include("18       when: ansible_os_family == \"Debian\"\n")
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a role's argument_specs.yml default:" do
  it "origins the spec default's read at its value token, before the role default's" do
    stderr = run_role_spec_playbook(<<-SPECS, <<-DEFAULTS)
      argument_specs:
        main:
          short_description: spec
          options:
            spec_domain:
              type: "str"
              default: "{{ ansible_fqdn }}"
              description: "the domain"
      SPECS
      ---
      # defaults file
      spec_domain: "{{ ansible_fqdn }}"
      DEFAULTS

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_match(/Origin: .*argument_specs\.yml:7:18\n/)
    stderr.must_match(/Origin: .*defaults\/main\.yml:3:14\n/)
    stderr.must_match(/ {19}\^ column 18\n/)
    spec_at = stderr.index!("argument_specs.yml:7:18")
    defaults_at = stderr.index!("defaults/main.yml:3:14")
    (spec_at < defaults_at).must_equal(true)
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a templated action's own render" do
  # Linear strategy renders a task's action: field once in the main process
  # (outside DeferredWarningContext, before the banner) to check meta: or
  # BYPASS_HOST_LOOP; a fact read there warns even when `when:` skips the task
  # and once when it runs (issue #1356).
  it "warns for a fact read inside an action template, skipped or not" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: skipped plain action
            action: "{{ ansible_pkg_mgr }} name=foo state=present"
            when: false

          - name: skipped looped action
            action: "{{ ansible_pkg_mgr }} name={{ item }} state=present"
            with_items:
              - foo
            when: false

          - name: running action
            action: "{{ 'debug' }} msg={{ ansible_pkg_mgr }}"
      PLAYBOOK

    # One block per directive, including a loop template real never resolves, and
    # no second block for the running task.
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(3)
    stderr.must_include(":6:15\n")
    stderr.must_include("6       action: \"{{ ansible_pkg_mgr }} name=foo state=present\"\n")
    stderr.must_include(":10:15\n")
    stderr.must_include(":16:15\n")
  end
end

# The template action eagerly re-renders every stored value, but a value
# nothing consumes must stay silent (issue #1091).
describe "INJECT_FACTS_AS_VARS deprecation from a template task's variable scope" do
  private def template_role_dir(name : String) : String
    dir = PluginSpecHelper.tmp_path("#{name}-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "roles", "vm_like", "vars"))
    FileUtils.mkdir_p(File.join(dir, "roles", "vm_like", "defaults"))
    FileUtils.mkdir_p(File.join(dir, "roles", "vm_like", "tasks"))
    FileUtils.mkdir_p(File.join(dir, "roles", "vm_like", "templates"))
    File.write(File.join(dir, "roles", "vm_like", "vars", "main.yml"), <<-YAML)
      ---
      go_arch_map:
        i386: '386'
        x86_64: 'amd64'
        aarch64: 'arm64'

      go_arch: "{{ go_arch_map[ansible_architecture] | default(ansible_architecture) }}"
      YAML
    File.write(File.join(dir, "roles", "vm_like", "defaults", "main.yml"), <<-YAML)
      ---
      vm_like_repo_url: "https://example.invalid/releases"
      vm_like_download_url: "{{ vm_like_repo_url }}/{{ go_arch }}-v1.0.0.tar.gz"
      vm_like_mail_host: "{{ ansible_fqdn }}"
      YAML
    File.write(File.join(dir, "roles", "vm_like", "tasks", "main.yml"), <<-YAML)
      ---
      - name: keep the play alive
        ansible.builtin.debug:
          msg: done

      - name: render a config file
        ansible.builtin.template:
          src: "config.j2"
          dest: "#{dir}/rendered.txt"
          mode: "0644"
      YAML
    File.write(File.join(dir, "play.yml"), <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - vm_like
      PLAYBOOK
    dir
  end

  it "stays silent for a scope value the template never consumes" do
    dir = template_role_dir("inject-facts-template-silent")
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"), "hello\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [vm_like : render a config file]")
    stderr.to_s.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "warns at the forwarding chain's innermost fact declaration when the template reads it" do
    dir = template_role_dir("inject-facts-template-chain")
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"), "{{ vm_like_download_url }}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "roles", "vm_like", "vars", "main.yml")}:7:10\n")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # A template over a role default whose leaves only forward to other values
  # Origins at the address leaf two containers down (issue #2005).
  it "warns at the innermost declaration of a container leaf that only forwards" do
    dir = template_role_dir("inject-facts-template-container-chain")
    File.write(File.join(dir, "roles", "vm_like", "defaults", "main.yml"), <<-YAML)
      ---
      hosts_default_ipv4_hosts:
        address: "{{ ansible_default_ipv4.address }}"
        hostnames:
          - "{{ inventory_hostname }}"

      hosts_default_hosts:
        - "{{ hosts_default_ipv4_hosts }}"

      hosts_all_hosts: "{{ hosts_default_hosts | union([]) }}"
      YAML
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"),
      "{% for definition in hosts_all_hosts %}{{ definition.address }}\n{% endfor %}")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "roles", "vm_like", "defaults", "main.yml")}:3:12\n")
  end

  # A template reaching a fact both indirectly and directly is one operation and
  # warns once, at the reached value's declaration (issue #1603).
  it "prints one block for a direct fact read that follows a reached value's own read" do
    dir = template_role_dir("inject-facts-template-mixed")
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"),
      "{{ vm_like_mail_host | default(ansible_fqdn) }}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "roles", "vm_like", "defaults", "main.yml")}:4:20\n")
  end

  # A template included inside another render reports its fact read at the outer
  # file's Origin (issue #1603).
  it "warns at the including file's origin for a fact read only an include makes" do
    dir = template_role_dir("inject-facts-template-include")
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"), <<-TEMPLATE)
      {% for part in ['part'] %}
      {% include part + '.j2' %}
      {% endfor %}
      TEMPLATE
    File.write(File.join(dir, "roles", "vm_like", "templates", "part.j2"), "{{ ansible_fqdn }}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "roles", "vm_like", "templates", "config.j2")}\n")
  end
end

# Jinja resolves a frame's names when the frame starts: a dead `{% if %}`
# branch's name still warns, while a `{% for %}` body's names resolve per
# iteration and do not warn if the iterable fails first (issue #1167).
describe "INJECT_FACTS_AS_VARS deprecation vs a render that dies before a loop frame ran" do
  private def failing_render_playbook_dir(name : String, template_text : String) : String
    dir = PluginSpecHelper.tmp_path("#{name}-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "fact.j2"), template_text)
    File.write(File.join(dir, "play.yml"), <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: render
            ansible.builtin.template:
              src: fact.j2
              dest: #{dir}/rendered.txt
            ignore_errors: true
      PLAYBOOK
    dir
  end

  it "prints no block when the render dies on an undefined loop iterable" do
    dir = failing_render_playbook_dir("inject-facts-loop-fail", <<-TEMPLATE)
      {% for repo in apt_sources_repos %}
      {% if repo != ansible_distribution_release + "-backports" %}
      deb http://example.invalid {{ repo }} main
      {% endif %}
      {% endfor %}
      TEMPLATE

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("'apt_sources_repos' is undefined")
    stderr.to_s.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "still prints the block for a top-level read that ran before a later failure" do
    dir = failing_render_playbook_dir("inject-facts-top-fail", "{{ ansible_os_family }}{{ also_missing }}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.must_include("Origin: #{File.join(dir, "fact.j2")}\n")
  end

  it "still prints the block for a dead-branch read when the render succeeds" do
    dir = failing_render_playbook_dir("inject-facts-dead-branch", "{% if false %}{{ ansible_os_family }}{% endif %}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stdout.to_s.must_include("TASK [render]")
    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.must_include("Origin: #{File.join(dir, "fact.j2")}\n")
  end
end

# Task deprecations display at the task result's display point, after the
# module's own warnings (issue #1138).
describe "INJECT_FACTS_AS_VARS deprecation vs a module's own warnings" do
  it "displays the module's [WARNING] before the arg-templating [DEPRECATION WARNING] block" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Find configs
            ansible.builtin.find:
              paths: "/nonexistent-krikri-1138/{{ 'cfg' if ansible_python.version.major == 3 else 'other' }}"
              patterns: "*.conf"
      PLAYBOOK

    # The find module's own warning prints before the args' deprecation block.
    stderr.must_include("[WARNING]: Skipped '/nonexistent-krikri-1138/cfg' path due to this access issue")
    warning_at = stderr.index!("[WARNING]: Skipped")
    deprecation_at = stderr.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    (warning_at < deprecation_at).must_equal(true)
    # The block still lands before the run ends.
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "does the same for a batched member over ssh" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    stdout, stderr = run_batched_playbook(<<-PLAYBOOK)
      - hosts: target
        gather_facts: true
        tasks:
          - name: first member succeeds
            ansible.builtin.command: /bin/true
          - name: Find configs
            ansible.builtin.find:
              paths: "/nonexistent-krikri-1138/{{ 'cfg' if ansible_python.version.major == 3 else 'other' }}"
              patterns: "*.conf"
      PLAYBOOK

    stdout.must_include("TASK [Find configs]")
    warning_at = stderr.index!("[WARNING]: Skipped")
    deprecation_at = stderr.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    (warning_at < deprecation_at).must_equal(true)
  end

  # Each loop iteration has its own DeferredWarningContext, so an item's arg
  # blocks print with that item's result, after its module warnings
  # (issue #1563).
  it "keeps a looped item's arg-templating blocks behind its module warnings" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Find configs
            ansible.builtin.find:
              paths: "/nonexistent-krikri-1563/{{ item }}"
              patterns: "*.conf"
            with_items:
              - "{{ ansible_nodename }}"
      PLAYBOOK

    stderr.must_include("[WARNING]: Skipped '/nonexistent-krikri-1563/")
    warning_at = stderr.index!("[WARNING]: Skipped")
    # The loop source's block is controller-side beside the task banner; the item's
    # args block belongs to the item result.
    args_block_at = stderr.index!("paths: \"/nonexistent-krikri-1563/{{ item }}\"")
    (warning_at < args_block_at).must_equal(true)
    # The blocks are still shown, with the argument they came from.
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item'")
  end
end

# A lookup's internal param renderer must use the calling host's identity, not
# "localhost", or remote Origin attribution is lost (issue #1169).
describe "INJECT_FACTS_AS_VARS deprecation from a first_found lookup's param rendering" do
  it "warns on a remote host when the lookup's candidates chain through fact-reading role vars" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    role_vars = <<-VARS
      ---
      __ff_distro: >-
        {{ ansible_distribution | lower }}

      __ff_first:
        - '{{ __ff_distro }}'
        - 'exists'

      __ff_template:
        files: >-
          {{
            __ff_first |
              map('regex_replace', '^', 'ff_') |
              map('regex_replace', '$', '.yml') |
              list
          }}
        paths:
          - files
      VARS
    role_tasks = <<-TASKS
      ---
      - name: find os file
        ansible.builtin.template:
          src: '{{ lookup("first_found", __ff_template) }}'
          dest: /tmp/krikri-1169-ff.txt
          mode: '0644'
      TASKS
    playbook = <<-PLAYBOOK
      - hosts: target
        become: true
        gather_facts: true
        roles:
          - ff_like_nsswitch
      PLAYBOOK

    stdout, stderr, role_vars_path = run_batched_role_playbook("ff_like_nsswitch", role_vars, role_tasks, playbook)

    # The lookup exhausts and fails; the deprecation block still prints ahead of
    # the failure.
    stdout.must_include("TASK [ff_like_nsswitch : find os file]")
    stdout.must_include("No file was found when using first_found")
    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24.")
    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    # The block Origins at the fact-reading value in the role's vars file (2:14
    # here; original role vars/main.yml:7:20).
    stderr.must_include("Origin: #{role_vars_path}:2:14\n")
    stderr.must_include("2 __ff_distro: >-\n")
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end
end

# Jinja resolves a frame's names on frame entry and fires the tag on access:
# a `{% for %}` body warns only if it iterates, an uncalled macro never, and a
# root-frame read warns even if the render fails later (issue #1179, #1097).
describe "INJECT_FACTS_AS_VARS deprecation and a template's unentered frames" do
  private def run_template_file(template_text : String) : {String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-frames-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    template = File.join(dir, "t.j2")
    File.write(template, template_text)
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: render t.j2
            ansible.builtin.template:
              src: #{template}
              dest: #{File.join(dir, "out.txt")}
              mode: "0644"
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    {stdout.to_s, stderr.to_s}
  end

  it "stays silent when the render dies at the loop header before its body" do
    stdout, stderr = run_template_file("{% for repo in apt_sources_repos %}\n" \
                                       "{% if repo != ansible_distribution_release %}x{% endif %}\n" \
                                       "{% endfor %}\n")

    stdout.must_include("'apt_sources_repos' is undefined")
    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "stays silent for a for body that never iterates" do
    _stdout, stderr = run_template_file("{% for x in [] %}{{ ansible_distribution }}{% endfor %}ok\n")

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "warns for a for body the loop really enters" do
    _stdout, stderr = run_template_file("{% for x in ['a'] %}{{ ansible_distribution }}{% endfor %}ok\n")

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: ")
  end

  it "warns after a top-level set the render binds" do
    _stdout, stderr = run_template_file("{% set x = 1 %}{{ x }}" \
                                        "{% for i in ['a'] %}{{ ansible_distribution }}{% endfor %}ok\n")

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: ")
  end

  it "warns after a set a taken branch binds" do
    _stdout, stderr = run_template_file("{% if true %}{% set x = 1 %}{% endif %}{{ x }}" \
                                        "{% for i in ['a'] %}{{ ansible_distribution }}{% endfor %}ok\n")

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: ")
  end

  it "stays silent for a macro body the template never calls" do
    _stdout, stderr = run_template_file("{% macro m() %}{{ ansible_distribution }}{% endmacro %}ok\n")

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  # A `{% from ... import %}` macro body renders in the outer template's
  # operation, so its fact reads Origin at the vars-file value (issue #1861).
  it "warns for an imported macro body the outer template calls" do
    dir = PluginSpecHelper.tmp_path("inject-facts-imported-macro-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "defs.yml"), <<-VARS)
      ---
      pkg_defaults:
        os_name: "{{ ansible_distribution }}"
      VARS
    File.write(File.join(dir, "macros.j2"), <<-MACROS)
      {% macro body_option(key, override) -%}
      {%   if override is defined %}{{ override }}{% elif pkg_defaults[key] is defined %}{{ pkg_defaults[key] }}{% endif %}
      {%- endmacro %}
      MACROS
    File.write(File.join(dir, "t.j2"), <<-TEMPLATE)
      {% from 'macros.j2' import body_option -%}
      {{ body_option("os_name", pkg_os_name) }}
      TEMPLATE
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars_files:
          - defs.yml
        tasks:
          - name: render t.j2
            ansible.builtin.template:
              src: #{File.join(dir, "t.j2")}
              dest: #{File.join(dir, "out.txt")}
              mode: "0644"
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "defs.yml")}:3:12")
  end

  it "stays silent for a loop inside a branch that never runs" do
    _stdout, stderr = run_template_file("{% if false %}{% for x in ['a'] %}{{ ansible_distribution }}{% endfor %}{% endif %}ok\n")

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "stays silent for a loop the render dies before reaching" do
    stdout, stderr = run_template_file("{{ totally_undefined_var }}{% for x in ['a'] %}{{ ansible_distribution }}{% endfor %}\n")

    stdout.must_include("'totally_undefined_var' is undefined")
    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "warns for a root-frame read in a branch that never runs" do
    _stdout, stderr = run_template_file("{% if false %}{{ ansible_distribution }}{% endif %}ok\n")

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: ")
  end

  # A role default's value is its own template rendered where the task consumes
  # it; root-frame hoisting still warns from a false `is defined` branch
  # (issue #1725).
  it "warns at the default's own line for a root-frame read in a branch that never runs" do
    dir = PluginSpecHelper.tmp_path("inject-facts-default-frame-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "dflt")
    FileUtils.mkdir_p(File.join(role, "defaults"))
    FileUtils.mkdir_p(File.join(role, "tasks"))
    File.write(File.join(role, "defaults", "main.yml"), <<-DEFAULTS)
      conf: |-
        {% if unset_mail is defined %}
        mail "{{ mail_sender }}";
        {% endif %}
      mail_sender: 'root@{{ ansible_fqdn }}'
      DEFAULTS
    File.write(File.join(role, "tasks", "main.yml"),
      "---\n- name: render the default\n  ansible.builtin.debug:\n    msg: \"{{ conf }}\"\n")
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - dflt
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(role, "defaults", "main.yml")}:5:14")
  end
end

# A loop item holding a bare `{{ ansible_<fact> }}` keeps the fact's tag, so
# later reads (task param, label) warn again in their own operations
# (issue #1221).
describe "INJECT_FACTS_AS_VARS deprecation from a loop item that is a fact value" do
  it "warns at the loop source, the task param and the item label" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          docker_users: ["{{ ansible_user_id }}"]
        tasks:
          - name: add users
            debug:
              msg: "{{ item }}"
            loop: "{{ docker_users }}"
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    # The loop source's own render: the leaf's declaration.
    stderr.must_match(/:5:20\n/)
    # The task param's read of `item`.
    stderr.must_match(/:9:14\n/)
    stderr.must_include("msg: \"{{ item }}\"")
    stderr.must_include("^ column 14")
    # The label render: the loop variable's NAME is the template, and a
    # default `item` spelling carries no Origin.
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end

  it "origins the item label block at loop_control.loop_var" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: renamed loop var
            debug:
              msg: "{{ u }}"
            loop:
              - "{{ ansible_user_id }}"
            loop_control:
              loop_var: u
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    stderr.must_match(/:9:11\n/)
    stderr.must_match(/:7:14\n/)
    # An explicitly named loop variable is a real YAML scalar ansible tags,
    # so the block keeps the plain headline and points at its token.
    stderr.must_match(/:11:19\n/)
    stderr.must_include("loop_var: u")
    stderr.includes?("While processing 'u'").must_equal(false)
  end

  it "warns once for a mixed-text item, which builds a fresh untagged value" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: mixed item
            debug:
              msg: "{{ item }}"
            loop:
              - "{{ ansible_user_id }}-x"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_match(/:9:11\n/)
  end

  # with_items: flattens one level, so a bare list fact hands out elements that
  # carry no tag: only the source warns, unlike array-wrapped `loop:` (issue #1788).
  it "warns only at the source for a with_items entry holding a bare list fact" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: list fact items
            debug:
              msg: "{{ item }}"
            with_items:
              - "{{ ansible_interfaces }}"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    # The loop source's own render: the entry's declaration.
    stderr.must_match(/:9:11\n/)
    stderr.includes?("While processing 'item'").must_equal(false)
  end
end

# A skipped looped include_tasks: warns twice: at the leaf declaration while
# building items, then at the loop_var label; a stray null list entry is
# dropped silently (issue #1417).
describe "INJECT_FACTS_AS_VARS deprecation from a skipped looped include" do
  it "orders the loop source leaf and loop_var blocks and drops a null imported entry" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-loop-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "dztest")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))

    defaults = File.join(role, "defaults", "main.yml")
    File.write(defaults, <<-YAML)
      ---
      gitlab_runner_registration_token: ''

      gitlab_runner_runners:
          # The identifier of the runner.
        - name: '{{ ansible_hostname }}'
          # set to 'absent' to delete the runner.
          state: present
      YAML

    tasks = File.join(role, "tasks", "main.yml")
    File.write(tasks, <<-YAML)
      ---
      - name: Set global options
        import_tasks: global-setup.yml

      - name: Register GitLab Runner
        include_tasks: register-runner.yml
        when: gitlab_runner_registration_token != ''
        loop: "{{ gitlab_runner_runners }}"
        loop_control:
          index_var: gitlab_runner_index
          loop_var: gitlab_runner

      - name: Configure GitLab Runner
        include_tasks: config-runners.yml
      YAML

    File.write(File.join(role, "tasks", "register-runner.yml"), <<-YAML)
      ---
      - name: Register noop
        debug:
          msg: register
      YAML

    # The trailing `- ` is the role's stray null list entry.
    File.write(File.join(role, "tasks", "global-setup.yml"), <<-YAML)
      ---
      - name: Set concurrent option
        debug:
          msg: concurrent
      -
      YAML

    File.write(File.join(role, "tasks", "config-runners.yml"), <<-YAML)
      ---
      - include_tasks: config-runner.yml
        loop: "{{ runner_configs }}"
        loop_control:
          index_var: runner_config_index
          loop_var: runner_config
      YAML

    config_runner = File.join(role, "tasks", "config-runner.yml")
    File.write(config_runner, <<-YAML)
      ---
      - name: Isolate runner configuration
        debug:
          msg: isolate

      - include_tasks: update-config-runner.yml
        when:
          - ('name = "'+gitlab_runner.name|default(ansible_hostname+'-'+gitlab_runner_index|string)+'"') in runner_config
          - gitlab_runner.state|default('present') == 'present'
        loop: "{{ gitlab_runner_runners }}"
        loop_control:
          index_var: gitlab_runner_index
          loop_var: gitlab_runner
      YAML

    File.write(File.join(role, "tasks", "update-config-runner.yml"), <<-YAML)
      ---
      - name: Update noop
        debug:
          msg: update
      YAML

    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          runner_configs:
            - 'concurrent = 2'
          runner_config: 'no match'
        roles:
          - dztest
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    # Real never mentions the null entry.
    (stdout.to_s + stderr.to_s).includes?("Skipping task").must_equal(false)

    output = stderr.to_s
    output.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    # Leaf declaration first, then the skipped item's loop_var label.
    output.must_include("Origin: #{defaults}:6:11\n")
    output.must_include("Origin: #{tasks}:11:15\n")
    output.must_include("Origin: #{config_runner}:8:7\n")
    output.must_include("Origin: #{config_runner}:13:15\n")
    leaf_at = output.index!("Origin: #{defaults}:6:11")
    skipped_label_at = output.index!("Origin: #{tasks}:11:15")
    when_at = output.index!("Origin: #{config_runner}:8:7")
    include_label_at = output.index!("Origin: #{config_runner}:13:15")
    (leaf_at < skipped_label_at).must_equal(true)
    (skipped_label_at < when_at).must_equal(true)
    (when_at < include_label_at).must_equal(true)
    # Both loop_var label blocks carry the loop variable's own token.
    output.scan(/loop_var: gitlab_runner\n/).size.must_equal(2)
  end
end

# A loop item built from a whole-span fact reference warns at the leaf, each
# consuming operation, and the item label's unplaced form (issue #1223);
# free-form key=value params share one operation.
describe "INJECT_FACTS_AS_VARS deprecation from a with_nested: item" do
  private def run_nested_playbook(playbook_text : String) : {String, String}
    _stdout, stderr, playbook = run_playbook_pair(playbook_text)
    {stderr, playbook}
  end

  it "prints the source leaf, the consuming param and the item-label blocks" do
    stderr, playbook = run_nested_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          affected_users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: nested over a fact-bearing list
            debug:
              msg: "{{ item[0] }}/{{ item[1] }}"
            with_nested:
              - "{{ affected_users }}"
              - [ '.bash_profile' ]
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    stderr.must_include("Origin: #{playbook}:6:9\n")
    stderr.must_include("6       - \"{{ ansible_user_id }}\"\n")
    stderr.must_include("Origin: #{playbook}:10:14\n")
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end

  it "warns once for a free-form directive's two fact-reading params" do
    # lineinfile's free-form args render as one template, so its params share one
    # block at the directive (issue #1223).
    stderr, playbook = run_nested_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          affected_users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: free-form with two fact-reading params
            file: path=/tmp/krikri-absent-{{ item[0] }} state=absent owner={{ item[0] }}
            with_nested:
              - "{{ affected_users }}"
              - [ '.bash_profile' ]
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    stderr.must_include("Origin: #{playbook}:6:9\n")
    stderr.scan(/Origin: #{Regex.escape(playbook)}:9:/).size.must_equal(1)
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
  end

  it "keeps the block for a mixed-text leaf out of the item, but not its consumers" do
    # A non-whole-span leaf renders to a new untagged string, so only the source
    # read warns (issue #1092).
    stderr, playbook = run_nested_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          affected_users:
            - "user-{{ ansible_user_id }}"
        tasks:
          - name: nested over a mixed-text list
            debug:
              msg: "{{ item[0] }}/{{ item[1] }}"
            with_nested:
              - "{{ affected_users }}"
              - [ '.bash_profile' ]
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("Origin: #{playbook}:6:9\n")
    stderr.includes?("While processing").must_equal(false)
    stderr.includes?(":10:14").must_equal(false)
  end
end

# A looped include_vars: literal item template warns at the item while the loop
# source renders, ahead of the next task's when: block (issue #1421).
describe "INJECT_FACTS_AS_VARS deprecation from a looped include_vars: item" do
  it "origins the item render at the with_items: entry, ahead of the next task's when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "vars"))
    File.write(File.join(dir, "vars", "Debian.yml"), "---\ndummy: 1\n")
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: include distribution dependency variables
            include_vars: "{{ item }}"
            with_items:
              - "{{ ansible_distribution_file_variety }}.yml"

          - name: gated by a top-level fact
            debug:
              msg: hi
            when: ansible_os_family | length > 0
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    err = stderr.to_s

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{playbook}:8:11\n")
    err.must_include("8         - \"{{ ansible_distribution_file_variety }}.yml\"")
    err.must_include("Origin: #{playbook}:13:13\n")
    (err.index!("Origin: #{playbook}:8:11") < err.index!("Origin: #{playbook}:13:13")).must_equal(true)
  end

  it "origins a literal loop: item the same way (issue #2075)" do
    # A looped include_vars: written with `loop:` records the keyword site and
    # warns at the fact-naming entry (issue #2075).
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars-loop-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "vars"))
    File.write(File.join(dir, "vars", "Debian.yml"), "---\ndummy: 1\n")
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: include distribution dependency variables
            include_vars: "{{ item }}"
            loop:
              - "{{ ansible_distribution_file_variety }}.yml"

          - name: gated by a top-level fact
            debug:
              msg: hi
            when: ansible_os_family | length > 0
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    err = stderr.to_s

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{playbook}:8:11\n")
    err.must_include("Origin: #{playbook}:13:13\n")
    (err.index!("Origin: #{playbook}:8:11") < err.index!("Origin: #{playbook}:13:13")).must_equal(true)
  end
end

# A looped include_tasks: literal loop:/with_items: entry warns at that entry
# (issue #2075).
describe "INJECT_FACTS_AS_VARS deprecation from a looped include_tasks: item" do
  it "origins each literal loop keyword's item render at its own entry" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-tasks-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), "- debug:\n    msg: inner\n")
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped include
            include_tasks: inner.yml
            loop:
              - "{{ ansible_distribution_file_variety }}"

          - name: with_items include
            include_tasks: inner.yml
            with_items:
              - "{{ ansible_os_family }}"
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    err = stderr.to_s

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{playbook}:8:11\n")
    err.must_include("Origin: #{playbook}:13:11\n")
    (err.index!("Origin: #{playbook}:8:11") < err.index!("Origin: #{playbook}:13:11")).must_equal(true)
  end
end

# Jinja resolves all loaded names on frame open, so facts in a short-circuited
# `and` arm still warn, one block per value (issue #1516).
describe "INJECT_FACTS_AS_VARS deprecation from an arm and/or never evaluates" do
  it "warns once per set_fact value, Origin'd at that value" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          install: pkg
        tasks:
          - name: facts inside short-circuited arms
            set_fact:
              first: "{{ install != 'pkg' and ansible_os_family == 'Debian' }}"
              second: "{{ install != 'pkg' and ansible_distribution == 'Ubuntu' }}"
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{playbook}:9:16\n")
    err.must_include("Origin: #{playbook}:10:17\n")
    (err.index!("Origin: #{playbook}:9:16") < err.index!("Origin: #{playbook}:10:17")).must_equal(true)
  end

  # Read order follows the outer value's frame-open resolution before any lazy
  # nested leaf render (issue #1516).
  it "origins a param's fact read at the consuming value, not a nested leaf" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          inner_pkgs:
            apt:
              - "{{ (ansible_distribution_major_version is version('20', '>=')) | ternary('a', 'b') }}"
          os_packages: "{{ inner_pkgs[ansible_pkg_mgr] }}"
        tasks:
          - name: read the outer default
            debug:
              msg: "{{ os_packages }}"
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    err.must_include("Origin: #{playbook}:8:18\n")
    err.includes?("#{playbook}:6:").must_equal(false)
  end

  # A when: clause's frame-open resolution renders a template-valued string var
  # even in a short-circuited arm, warning at that value's line (issue #1524).
  it "renders a String-valued variable an arm names but never evaluates" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK, check: true)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          install: pkg
          default_groups:
            apt:
              name: www-data
          user_group: "{{ default_groups[ansible_pkg_mgr] | default({}) }}"
        tasks:
          - name: short-circuited arm names a String-valued variable
            debug:
              msg: hi
            when: install != 'pkg' and user_group.name | default('')
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    err.must_include("Origin: #{playbook}:9:17\n")
  end

  # The same frame-open read applies to an expression's untaken ternary arm.
  it "renders a String-valued variable named only in an untaken ternary arm" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK, check: true)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          default_groups:
            apt:
              name: www-data
          user_group: "{{ default_groups[ansible_pkg_mgr] | default({}) }}"
        tasks:
          - name: ternary with an unused arm naming a String-valued variable
            debug:
              msg: "{{ user_group.name | default('none') if false else 'taken' }}"
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    err.must_include("Origin: #{playbook}:8:17\n")
  end

  # 2.21 keeps container values lazy, so an unused arm's dict leaves do not warn.
  it "leaves an unused arm's container value unrendered" do
    _stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK, check: true)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          default_groups:
            apt:
              name: www-data
          container:
            name: "{{ default_groups[ansible_pkg_mgr] | default({}) }}"
        tasks:
          - name: unused arm naming a container value
            debug:
              msg: hi
            when: false and container.name == 'x'
      PLAYBOOK
    err = stderr

    err.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end
end

# environment: dict leaves are tagged YAML scalars, Origin'd at each entry's
# value token, including in check mode (issue #1526).
private def run_check_playbook(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-env-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", "--check", playbook], output: stdout, error: stderr, chdir: dir)
  {stderr.to_s, playbook}
end

describe "INJECT_FACTS_AS_VARS deprecation from an environment: value" do
  it "origins the read at the entry's own value token in check mode" do
    stderr, playbook = run_check_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: build sudo_pair
            ansible.builtin.command:
              cmd: cargo build --release
              creates: /tmp/krikri-absent-artifact.so
            environment:
              PATH: "{{ ansible_env.PATH }}:/usr/local/bin"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{playbook}:10:15\n")
    stderr.must_include("10         PATH: \"{{ ansible_env.PATH }}:/usr/local/bin\"\n")
    stderr.must_include("                 ^ column 15")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "warns once per fact-reading entry, each at its own value token" do
    stderr, playbook = run_check_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: two env entries
            ansible.builtin.command:
              cmd: cargo build --release
              creates: /tmp/krikri-absent-artifact.so
            environment:
              PATH: "{{ ansible_env.PATH }}:/usr/local/bin"
              HOME2: "{{ ansible_env.HOME }}"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(2)
    stderr.must_include("Origin: #{playbook}:10:15\n")
    stderr.must_include("Origin: #{playbook}:11:16\n")
    (stderr.index!("Origin: #{playbook}:10:15") < stderr.index!("Origin: #{playbook}:11:16")).must_equal(true)
    stderr.includes?("While processing").must_equal(false)
  end

  # A block-level environment: layer origins at the block's entry token, not the
  # child task consuming it (issue #2249).
  it "origins a block-level entry at the block's own value token" do
    stderr, playbook = run_check_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: pyenv block
            environment:
              PYENV_ROOT: /opt/pyenv
              PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'
            block:
              - name: install pyenv
                ansible.builtin.command:
                  cmd: cargo build --release
                  creates: /tmp/krikri-absent-artifact.so
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{playbook}:8:15\n")
    stderr.must_include("8         PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'\n")
    stderr.must_include("                ^ column 15")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # A play-level environment: entry keeps its own token (merged play > block >
  # task before templating) (issue #1526).
  it "origins a play-level entry at the play's own value token" do
    stderr, playbook = run_check_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        environment:
          PATH: '/playlevel/bin:{{ ansible_env.PATH }}'
        tasks:
          - name: build sudo_pair
            ansible.builtin.command:
              cmd: cargo build --release
              creates: /tmp/krikri-absent-artifact.so
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{playbook}:5:11\n")
    stderr.must_include("5     PATH: '/playlevel/bin:{{ ansible_env.PATH }}'\n")
    stderr.must_include("            ^ column 11")
  end
end

# A task-level vars: value nothing consumes must not warn; only the consuming
# render owns the block (issue #1573).
private def run_vars_probe_role_playbook(consume_fact : Bool) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-probe-#{Random::Secure.hex(4)}")
  role = File.join(dir, "roles", "probefact")
  FileUtils.mkdir_p(File.join(role, "defaults"))
  FileUtils.mkdir_p(File.join(role, "tasks"))
  File.write(File.join(role, "defaults", "main.yml"), <<-DEFAULTS)
    ---
    fact_default: "{{ ansible_distribution_major_version }}"
    flag: false
    DEFAULTS
  consumer = consume_fact ? <<-CONSUMER : ""
    - name: consumes the fact-reading default
      ansible.builtin.debug:
        msg: "{{ fact_default }}"
    CONSUMER
  File.write(File.join(role, "tasks", "main.yml"), <<-TASKS)
    ---
    - name: "skipped with flag={{ flag }}"
      ansible.builtin.debug:
        msg: hi
      vars:
        text: |-
          fact_default: {{ fact_default }}
          broken: {{ nope_undefined }}
      when: false
    #{consumer}
    TASKS
  playbook = File.join(dir, "play.yml")
  File.write(playbook, <<-PLAYBOOK)
    - hosts: localhost
      connection: local
      gather_facts: true
      roles:
        - probefact
    PLAYBOOK
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
  {stderr.to_s, File.join(role, "defaults", "main.yml")}
end

describe "INJECT_FACTS_AS_VARS deprecation from the strict-undefined vars probe" do
  it "stays silent when only the skipped task's own probe makes the read" do
    stderr, _defaults = run_vars_probe_role_playbook(consume_fact: false)

    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  it "still prints the block at the default's declaration when a running task consumes it" do
    stderr, defaults = run_vars_probe_role_playbook(consume_fact: true)

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{defaults}:2:15\n")
    stderr.must_include("2 fact_default: \"{{ ansible_distribution_major_version }}\"\n")
    stderr.must_include("                ^ column 15")
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a fact read inside a loop item's mapping" do
  # A with_items: flow-mapping item puts the fact template one level inside, and
  # Origins at the leaf's value token (issue #1602).
  it "origins a hostvars read at the item's own leaf value token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: add docker repo
            debug:
              msg: "{{ item.name }}"
            with_items:
            - {
                name: "docker-ce-stable",
                baseurl: 'https://example/{{ hostvars[inventory_hostname]["ansible_distribution_major_version"] }}/x'
              }
            when: hostvars[inventory_hostname]["ansible_distribution"] == "CentOS"
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    stderr.must_include("Origin: ")
    stderr.must_include(":11:20\n")
    stderr.must_include(" 9       - {\n")
    stderr.must_include("11           baseurl: 'https://example/{{ hostvars[inventory_hostname][\"ansible_distribution_major_version\"] }}/x'\n")
    stderr.must_include("                      ^ column 20")
    stderr.must_include(":13:13\n")
    stderr.must_include("13       when: hostvars[inventory_hostname][\"ansible_distribution\"] == \"CentOS\"\n")
    stderr.must_include("               ^ column 13")
  end

  # Block-sequence mapping items Origin at the inline first key's value token,
  # not the key after `- ` (issue #3049).
  it "origins a block mapping item's inline value token" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: disable ipv6
            debug:
              msg: "{{ item.name }}"
            loop:
              - name: net.ipv6.conf.all.disable_ipv6
                value: 1
              - name: net.ipv6.conf.{{ network_interface | default(ansible_default_ipv4.interface) }}.disable_ipv6
                value: 1
            when: false
      PLAYBOOK

    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("Origin: ")
    stderr.must_include(":11:17\n")
    stderr.must_include(" 9         - name: net.ipv6.conf.all.disable_ipv6\n")
    stderr.must_include("11         - name: net.ipv6.conf.{{ network_interface | default(ansible_default_ipv4.interface) }}.disable_ipv6\n")
    stderr.must_include("                   ^ column 17")
  end
end

# Under --check a looped command module still templates and labels skipped
# items, so source, args and label blocks print before the skip line
# (issue #1773).
describe "INJECT_FACTS_AS_VARS deprecation from a check-mode-skipped loop item" do
  private def run_check_loop_playbook(playbook_text : String) : {String, String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-check-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "play.yml")
    File.write(playbook, playbook_text)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", "--check", playbook], output: stdout, error: stderr, chdir: dir)
    {stderr.to_s, stdout.to_s, playbook}
  end

  it "prints the source, args and item-label blocks with a skipping item" do
    stderr, stdout, playbook = run_check_loop_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          domains:
            - "{{ ansible_fqdn }}"
        tasks:
          - name: looped command reading a fact in its args
            command: "echo {{ item }} {{ ansible_domain }}"
            with_items: "{{ domains }}"
      PLAYBOOK

    stdout.must_include("skipping: [localhost] => (item=")
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    stderr.must_include("Origin: #{playbook}:6:9\n")
    stderr.must_include("Origin: #{playbook}:9:16\n")
    stderr.must_include("9       command: \"echo {{ item }} {{ ansible_domain }}\"\n")
    stderr.must_include("                 ^ column 16")
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end
end

# assert:'s `that:` is one templating operation: a dict whose leaves read
# facts prints one block at the earliest fact-naming leaf (issue #1827).
describe "INJECT_FACTS_AS_VARS deprecation from a container value read in assert's that:" do
  it "prints one block at the first fact-naming leaf of the container" do
    dir = PluginSpecHelper.tmp_path("inject-facts-dict-assert-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "dictfacts")
    FileUtils.mkdir_p(File.join(role, "defaults"))
    FileUtils.mkdir_p(File.join(role, "vars"))
    FileUtils.mkdir_p(File.join(role, "tasks"))
    File.write(File.join(role, "defaults", "main.yml"), <<-DEFAULTS)
      consul_default_config:
        node_name: "{{ansible_hostname}}"
        bind_addr: "{{(ansible_default_ipv4|default({})).address|default('0.0.0.0')}}"
        data_dir: /var/consul
      consul_config: {}
      DEFAULTS
    File.write(File.join(role, "vars", "main.yml"),
      "---\nconsul_merged_config: \"{{consul_default_config|combine(consul_config)}}\"\n")
    File.write(File.join(role, "tasks", "main.yml"), <<-TASKS)
      ---
      - name: check config is defined
        assert:
          that:
            - consul_merged_config is defined
            - consul_merged_config.data_dir is defined
      TASKS
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - dictfacts
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{File.join(role, "defaults", "main.yml")}:2:14")
    stderr.includes?(":3:14").must_equal(false)
  end
end

# A conditional hands the fact's tagged object through and a list `+` rewrite
# keeps the tag, so each later read warns at its own value token (issue #2149).
describe "INJECT_FACTS_AS_VARS deprecation from a set_fact value a later write names" do
  it "keeps the tag a conditional leaf carried through a self-referencing rewrite" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: build the token list
            set_fact:
              tokens:
                - "dispatcher"
                - "{{ ansible_system | lower }}"
                - "{{ ansible_architecture if '4.3.3' is version('4.3.3', '>=') else ansible_architecture | regex_replace('_', '-') }}"
          - name: add a token from the list itself
            set_fact:
              tokens: "{{ tokens + ['ssl'] }}"
          - name: build the tarball name from the list
            set_fact:
              tarball: "{{ tokens | join('-') }}.tar.gz"
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    err.must_include("Origin: #{playbook}:9:13\n")
    err.must_include("Origin: #{playbook}:13:17\n")
    err.must_include("Origin: #{playbook}:16:18\n")
    (err.index!("Origin: #{playbook}:13:17") < err.index!("Origin: #{playbook}:16:18")).must_equal(true)
  end

  # Only the taken arm's object and leaves a write carried keep the tag.
  it "stays silent when the taken arm or the rewritten list carries no tag" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          plain_list:
            - "alpha"
        tasks:
          - name: a literal arm wins over the fact arm
            set_fact:
              picked:
                - "{{ 'literal' if true else ansible_system }}"
          - name: read the picked list
            debug:
              msg: "{{ picked | join('-') }}"
          - name: start a chain from an untagged list
            set_fact:
              chain: "{{ plain_list + ['a'] }}"
          - name: rewrite the chain from itself
            set_fact:
              chain: "{{ chain + ['b'] }}"
          - name: read the chain
            debug:
              msg: "{{ chain | join('-') }}"
      PLAYBOOK
    err = stderr

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    err.must_include("Origin: #{playbook}:11:13\n")
  end
end

# Real answers `is defined` by templating the name, so a value reading a fact
# warns at its declaration once per resolving clause (issue #2162).
describe "INJECT_FACTS_AS_VARS deprecation from an is-defined test on a fact-reading value" do
  it "warns at each value's own declaration" do
    dir = PluginSpecHelper.tmp_path("inject-facts-defined-value-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    vars_file = File.join(dir, "platform-vars.yml")
    File.write(vars_file, <<-VARS)
      ---
      pkg_cmds:
        '1':
          update: yum update -q -y
          upgrade: yum upgrade -q -y

      pkg_update_cmd: '{{ pkg_cmds[ansible_distribution_major_version]["update"] }}'
      pkg_upgrade_cmd: '{{ pkg_cmds[ansible_distribution_major_version]["upgrade"] }}'
      VARS
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: load the platform vars
            include_vars: platform-vars.yml
          - name: update
            debug:
              msg: update
            when: pkg_update_cmd is defined
          - name: upgrade
            debug:
              msg: upgrade
            when: pkg_upgrade_cmd is defined
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    err = stderr.to_s

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{vars_file}:7:17\n")
    err.must_include("Origin: #{vars_file}:8:18\n")
  end
end

# `lookup('first_found', <var>)` renders the variable's candidate leaves with
# their own declarations as Origin (issue #2162).
describe "INJECT_FACTS_AS_VARS deprecation from a first_found lookup's params variable" do
  it "warns at the candidate leaf's own declaration" do
    dir = PluginSpecHelper.tmp_path("inject-facts-ff-params-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "Linux.yml"), "---\nff_loaded: true\n")
    vars_file = File.join(dir, "role-vars.yml")
    File.write(vars_file, <<-VARS)
      ---
      ntp__vars:
        files:
          - "{{ ansible_system }}.yml"
          - fallback.yml
        paths:
          - '{{ playbook_dir }}'
      VARS
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars_files:
          - role-vars.yml
        tasks:
          - name: load the OS vars
            include_vars:
              file: "{{ lookup('first_found', ntp__vars) }}"
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    err = stderr.to_s
    stdout.to_s.must_include("TASK [load the OS vars]")

    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    err.must_include("Origin: #{vars_file}:4:7\n")
  end
end

# A looped include_tasks: vars: value reading the loop item warns at the leaf
# declaration and again at the include's vars: token when a loaded task
# consumes it (issue #2177).
describe "INJECT_FACTS_AS_VARS deprecation from a looped include's vars: value" do
  it "warns at the include's vars: token when a loaded task consumes the value" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "runvars")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))

    defaults = File.join(role, "defaults", "main.yml")
    File.write(defaults, <<-YAML)
      ---
      runners:
        - name: "{{ ansible_hostname }}"
      YAML

    tasks = File.join(role, "tasks", "main.yml")
    File.write(tasks, <<-YAML)
      ---
      - name: Validate runner configuration
        ansible.builtin.include_tasks: inner.yml
        vars:
          runner_name: "{{ runner.name | default(ansible_facts['hostname'] + '-' + runner_index | string) }}"
        loop: "{{ runners }}"
        loop_control:
          index_var: runner_index
          loop_var: runner
      YAML

    File.write(File.join(role, "tasks", "inner.yml"), <<-YAML)
      ---
      - name: Show runner
        ansible.builtin.debug:
          msg: "{{ runner_name }}"
      YAML

    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - runvars
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    err = stderr.to_s
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    # The loop item's own leaf declaration, while the loop source renders.
    err.must_include("Origin: #{defaults}:3:11\n")
    # Then the include's `vars:` value token, when a loaded task reads it.
    err.must_include("Origin: #{tasks}:5:18\n")
  end
end

# Loop item members stay lazy, so a when: reading an untagged sibling never
# runs the tagged leaf's template and prints no block (issue #2183).
describe "INJECT_FACTS_AS_VARS deprecation from a tagged loop item's sibling" do
  it "stays silent at a when: that reads only a sibling of the tagged leaf" do
    dir = PluginSpecHelper.tmp_path("inject-facts-sibling-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "regsib")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))

    defaults = File.join(role, "defaults", "main.yml")
    File.write(defaults, <<-YAML)
      ---
      registration_token: ''

      runners:
        - name: "{{ ansible_hostname }}"
          state: present
      YAML

    tasks = File.join(role, "tasks", "main.yml")
    File.write(tasks, <<-YAML)
      ---
      - name: Register runner
        ansible.builtin.include_tasks: inner.yml
        vars:
          runner_name: "{{ runner.name | default(ansible_facts['hostname'] + '-' + runner_index | string) }}"
        when: runner.token is defined or registration_token | string | length > 0
        loop: "{{ runners }}"
        loop_control:
          index_var: runner_index
          loop_var: runner
      YAML

    File.write(File.join(role, "tasks", "inner.yml"), <<-YAML)
      ---
      - name: Show runner
        ansible.builtin.debug:
          msg: "{{ runner_name }}"
      YAML

    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - regsib
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    err = stderr.to_s
    stdout.to_s.must_include("skipping: [localhost]")
    # The item leaf's own declaration and the skipped item's loop_var label - never
    # the when: clause, whose read renders no member.
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{defaults}:5:11\n")
    err.includes?("runner.token is defined").must_equal(false)
  end

  it "prints no block at a task param that reads only a sibling" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - name: "{{ ansible_user_id }}"
              shell: /bin/bash
        tasks:
          - name: read the sibling
            debug:
              msg: "{{ item.shell }}"
            loop: "{{ users }}"
      PLAYBOOK

    # The item's own leaf declaration plus real's "While processing 'item'" label
    # form - never the msg: token.
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    stderr.must_include("While processing 'item'")
    stderr.includes?("msg: \"{{ item.shell }}\"").must_equal(false)
  end
end

# A container member renders lazily at each access, so two task params reading
# two leaves are two operations with their own blocks (issue #2283).
describe "INJECT_FACTS_AS_VARS deprecation from a cached container's second leaf" do
  it "warns at each param's own leaf of one defaults dict" do
    dir = PluginSpecHelper.tmp_path("inject-facts-cached-leaf-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "aptrepo")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))

    defaults = File.join(role, "defaults", "main.yml")
    File.write(defaults, <<-YAML)
      ---
      apt_repo:
        name: icinga2
        uris: http://packages.example.com/{{ ansible_distribution | lower }}
        suites: icinga-{{ ansible_distribution_release }}
      YAML

    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - name: Configure the apt repository
        ansible.builtin.deb822_repository:
          name: "{{ apt_repo.name }}"
          types: "deb"
          uris: "{{ apt_repo.uris }}"
          suites: "{{ apt_repo.suites }}"
          state: absent
      YAML

    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - aptrepo
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)

    err = stderr.to_s
    stdout.to_s.must_include("ok: [localhost]")
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{defaults}:5:11\n")
    err.must_include("Origin: #{defaults}:4:9\n")
  end
end

# A loop item echoed into registered results keeps the fact's tag, so a later
# read of the aggregate warns at that read site (issue #2296).
describe "INJECT_FACTS_AS_VARS deprecation from a registered loop result" do
  # The seed loop's own blocks: the default's fact read, the item read at the
  # debug param, and the one ansible prints while labelling the item.
  SEED_BLOCKS = 3

  it "warns at the loop of a task iterating the aggregate the item was echoed into" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: Seed
            ansible.builtin.debug:
              msg: "{{ item }}"
            register: seed
            loop: "{{ users }}"

          - name: Read the aggregate
            ansible.builtin.debug:
              msg: done
            loop: "{{ seed.results }}"
      PLAYBOOK

    err.scan(/^Origin: /m).size.must_equal(SEED_BLOCKS + 1)
    # The block carries the reading value's own excerpt, the loop keyword.
    err.must_include(%(loop: "{{ seed.results }}"))
  end

  it "stays silent for a filter that consumes the aggregate without walking it" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: Seed
            ansible.builtin.debug:
              msg: "{{ item }}"
            register: seed
            loop: "{{ users }}"

          - name: Consume the aggregate
            ansible.builtin.debug:
              msg: "{{ seed.results | length }}"
      PLAYBOOK

    err.scan(/^Origin: /m).size.must_equal(SEED_BLOCKS)
  end

  # A with_items: source renders inside invoke_lookup() with no position, giving
  # the constant `Origin: <unknown>` that dedups to one block (issue #2376).
  it "warns once, unplaced, for a with_items: source over the aggregate" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: Seed
            ansible.builtin.debug:
              msg: "{{ item }}"
            register: seed
            loop: "{{ users }}"

          - name: First consumer
            ansible.builtin.debug:
              msg: one
            with_items: "{{ seed.results }}"

          - name: Second consumer
            ansible.builtin.debug:
              msg: two
            with_items: "{{ seed.results }}"
      PLAYBOOK

    err.scan(/^Origin: /m).size.must_equal(SEED_BLOCKS + 1)
    err.must_include("[DEPRECATION WARNING]: While processing 'invoke_lookup()': INJECT_FACTS_AS_VARS")
    err.must_include("Origin: <unknown>\n\ninvoke_lookup()\n")
    # Neither `with_items:` keyword line is the block's Origin - the invocation has
    # no position to name.
    err.wont_include("with_items: \"{{ seed.results }}\"\n            ^")
  end

  # loop_control.label renders as its own operation against tagged item members,
  # warning at the label token when it reaches one (issue #2376).
  it "warns at the label only when it reaches the echoed tagged member" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - "{{ ansible_user_id }}"
        tasks:
          - name: Seed
            ansible.builtin.debug:
              msg: "{{ item }}"
            register: seed
            loop: "{{ users }}"

          - name: Label reaches the echoed item
            ansible.builtin.debug:
              msg: reaching
            with_items: "{{ seed.results }}"
            loop_control:
              label: "{{ item.item }}"

          - name: Label reads a sibling member
            ansible.builtin.debug:
              msg: sibling
            with_items: "{{ seed.results }}"
            loop_control:
              label: "{{ item.changed }}"
      PLAYBOOK

    err.must_include("label: \"{{ item.item }}\"\n                  ^ column 16")
    err.wont_include("label: \"{{ item.changed }}\"")
    # The reaching label adds one block beyond the seed's three and the unplaced
    # source block.
    err.scan(/^Origin: /m).size.must_equal(SEED_BLOCKS + 2)
  end

  # On the batched loop path the label read must still land in the item's
  # `deprecations` list (issue #2376). A task-level `connection: ssh` reaches it
  # from localhost; debug: is an action plugin and gathers facts locally.
  it "files a batched loop item's label read on its own result" do
    stdout, stderr, _playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Seed
            ansible.builtin.debug:
              msg: "{{ item }}"
            register: seed
            loop:
              - "{{ ansible_user_id }}"
            connection: ssh

          - name: Label reaches the echoed item
            ansible.builtin.debug:
              msg: reaching
            with_items: "{{ seed.results }}"
            loop_control:
              label: "{{ item.item }}"
            register: lab
            connection: ssh

          - name: Show the item's deprecations
            ansible.builtin.debug:
              msg: "{{ lab.results | map(attribute='deprecations', default='NONE') | list }}"
      PLAYBOOK

    out = stdout.to_s
    out.wont_include("\"NONE\"")
    err = stderr.to_s
    err.must_include("label: \"{{ item.item }}\"\n                  ^ column 16")
    # Real's shape for that item: exactly the label's own block.
    out.scan(/"msg": "INJECT_FACTS_AS_VARS default/).size.must_equal(1)
  end
end

# PlayContext templates remote_user: as its own operation before
# become:/become_user:, including block-level values inherited by children
# (issue #2376).
describe "INJECT_FACTS_AS_VARS deprecation from the remote_user: keyword" do
  it "prints it for a block-level keyword, ahead of the become_user: one" do
    _stdout, stderr, playbook = run_playbook_pair(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Store the fact values
            ansible.builtin.set_fact:
              remote: "{{ ansible_user_id | default(omit) }}"
              becomes: "{{ ansible_user_id | default(omit) }}"

          - block:
              - name: Inner task
                ansible.builtin.debug:
                  msg: inner
            remote_user: "{{ nobody_here.root | default(remote) }}"
            become_user: "{{ nobody_here.root | default(becomes) }}"
      PLAYBOOK
    err = stderr
    err.must_include("Origin: #{playbook}:14:20\n")
    err.must_include("14       remote_user: \"{{ nobody_here.root | default(remote) }}\"\n                      ^ column 20")
    err.must_include("Origin: #{playbook}:15:20\n")
    # PlayContext's field order renders remote_user: first, so its block leads the
    # become_user: one for a task naming a value in both.
    (err.index!("Origin: #{playbook}:14:20\n") <
      err.index!("Origin: #{playbook}:15:20\n")).must_equal(true)
  end

  # A host variable naming the connection user makes real render remote_user: in
  # post-validate after become:/become_user: and before args (issue #2376).
  it "prints it after the become_user: one when the inventory names the user" do
    dir = PluginSpecHelper.tmp_path("inject-facts-remote-user-var-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "play.yml")
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "[target]\ntesthost ansible_connection=local ansible_user=root\n")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: testhost
        gather_facts: true
        tasks:
          - name: Store the fact values
            ansible.builtin.set_fact:
              remote: "{{ ansible_user_id | default(omit) }}"
              becomes: "{{ ansible_user_id | default(omit) }}"

          - block:
              - name: Inner task
                ansible.builtin.debug:
                  msg: inner
            remote_user: "{{ nobody_here.root | default(remote) }}"
            become_user: "{{ nobody_here.root | default(becomes) }}"
      PLAYBOOK
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", inventory, playbook], output: stdout, error: stderr, chdir: dir)

    err = stderr.to_s
    err.must_include("Origin: #{playbook}:13:20\n")
    err.must_include("Origin: #{playbook}:14:20\n")
    (err.index!("Origin: #{playbook}:14:20\n") <
      err.index!("Origin: #{playbook}:13:20\n")).must_equal(true)
  end
end

# A failed result prints its captured deprecation blocks before the [ERROR]
# chain of the same result (issue #2376).
describe "INJECT_FACTS_AS_VARS ahead of a task-arg finalization [ERROR] chain" do
  it "prints a solo task's block before the chain" do
    transcript = run_playbook_merged(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Fails while reading a fact
            ansible.builtin.debug:
              msg: "{{ ansible_user_id.no_such_attribute }}"
      PLAYBOOK

    transcript.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    (transcript.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS") <
      transcript.index!("[ERROR]: Task failed: Finalization of task args")).must_equal(true)
  end

  it "prints a looped item's label block before the chain" do
    case_playbook = File.expand_path(
      "../fixtures/divergence/2376-galaxyproject-pulsar-group-names/playbook.yml", __DIR__)
    transcript = run_playbook_merged(File.read(case_playbook))

    label_block = transcript.index!("label: \"{{ item.item }}\"")
    chain = transcript.index!(
      "[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.getent'")
    (label_block < chain).must_equal(true)
  end

  # Jinja hoists root-frame resolve() calls above output nodes, so a render that
  # dies on an undefined name still warns for names after it (issue #2452).
  it "prints the block for a fact read past the undefined name that aborts the render" do
    transcript = run_playbook_merged(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Fails on an undefined name before a fact read
            ansible.builtin.debug:
              msg: "{{ nope_var }}{{ ansible_env.HOME }}"
      PLAYBOOK

    transcript.must_include("'nope_var' is undefined")
    transcript.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    # The read is pinned at the msg: value token, the operation real tags.
    transcript.must_match(/INJECT_FACTS_AS_VARS.*\nOrigin: .*:7:14\n/)
    (transcript.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS") <
      transcript.index!("[ERROR]: Task failed: Finalization of task args")).must_equal(true)
  end
end

# A pre-keyword skip whose export crashes (no_log omit sentinel, see
# ResultDisplay.skip_result_displayed?) is never labelled, so its label's
# deprecation block is not printed (issue #2384).
describe "INJECT_FACTS_AS_VARS deprecation from a skipped loop's item label" do
  it "drops the item-label block when the skip's export dies" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: skipped loop under an omitted no_log
            debug:
              msg: "{{ item }}"
            loop:
              - "{{ ansible_user_id }}"
            no_log: "{{ secret_flag | default(omit) }}"
            when: false
      PLAYBOOK

    # Only the loop source's own render warns; the label's block rides a display
    # real never reaches.
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("Callback dispatch 'v2_runner_item_on_skipped' failed")
    stderr.includes?("While processing 'item'").must_equal(false)
  end

  it "keeps the item-label block when the same no_log resolves false" do
    stderr = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          secret_flag: false
        tasks:
          - name: skipped loop under a falsy no_log
            debug:
              msg: "{{ item }}"
            loop:
              - "{{ ansible_user_id }}"
            no_log: "{{ secret_flag }}"
            when: false
      PLAYBOOK

    # The loop source's block and the label's - a displayed skip is labelled, so
    # its block prints (as the no-no_log cases above show).
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.wont_include("Callback dispatch")
  end
end

# A filter chain (`with_items: "{{ directive | dict2items }}"`) walks the
# container's leaves, warning at each fact-bearing leaf's declaration; results
# that drop the members (`to_json`/`combine({})`) do not warn (issue #2430).
describe "INJECT_FACTS_AS_VARS deprecation from a filter chain over a role default" do
  private def run_dict2items_role_playbook(tasks : String) : {String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-filter-chain-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "cfsslmini")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))

    defaults = File.join(role, "defaults", "main.yml")
    File.write(defaults, <<-YAML)
      ---
      directive:
        ca:
          path: "/etc/ssl/ca"
        node_certificate:
          path: "/etc/ssl/node/{{ ansible_hostname }}"
      YAML

    File.write(File.join(role, "tasks", "main.yml"), tasks)

    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - cfsslmini
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
    {stdout.to_s, stderr.to_s}
  end

  it "warns at the leaf a dict2items loop source renders" do
    stdout, stderr = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Show vars directive
        debug:
          var: item
        with_items: "{{ directive | dict2items }}"
      YAML

    stdout.must_include("ok: [localhost]")
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("defaults/main.yml:6:11")
    stderr.must_include(%(path: "/etc/ssl/node/{{ ansible_hostname }}"))
  end

  it "warns at a combine result's fact-reading nested leaf" do
    # Nested defaults dict leaves are finalized by a set_fact combine, so each
    # fact-reading leaf warns (issue #2988).
    stdout, stderr = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Merge the directive
        set_fact:
          merged: "{{ directive | combine({}, recursive=True) }}"
      YAML

    stdout.must_include("ok: [localhost]")
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("defaults/main.yml:6:11")
    stderr.must_include(%(path: "/etc/ssl/node/{{ ansible_hostname }}"))
  end

  it "stays silent for a chain whose result drops the container's members" do
    _stdout, stderr = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Serialize the directive
        debug:
          msg: "{{ directive | to_json }}"
      YAML

    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end
end

# A dict2items role-default loop remembers which item read the fact and
# displays that block at the item's line; the loop source block stays at the
# earliest fact-naming leaf (issue #2438).
describe "INJECT_FACTS_AS_VARS for a dict2items loop whose items carry a fact value" do
  private def run_tagged_item_role_transcript : String
    dir = PluginSpecHelper.tmp_path("inject-facts-dict2items-item-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "taggeditem")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    File.write(File.join(role, "defaults", "main.yml"), <<-YAML)
      ---
      directive:
        plain:
          name: one
        tagged:
          name: two
          host: "{{ ansible_hostname }}"
      YAML
    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - name: Show vars directive
        debug:
          var: item
        with_items: "{{ directive | dict2items }}"
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - taggeditem
      PLAYBOOK

    transcript = File.join(dir, "transcript.txt")
    File.open(transcript, "w") do |io|
      Process.run(BINARY, ["-i", "localhost,", playbook], output: io, error: io, chdir: dir)
    end
    File.read(transcript)
  end

  it "prints the source's block first and the reading item's own at its line" do
    transcript = run_tagged_item_role_transcript
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    transcript.must_include("defaults/main.yml:7:11")
    transcript.must_include("While processing 'item'")
    transcript.must_include("tasks/main.yml:4:")

    source_leaf = transcript.index!("defaults/main.yml:7:11")
    plain_item = transcript.index!("'key': 'plain'")
    while_processing = transcript.index!("While processing 'item'")
    tagged_item = transcript.index!("'key': 'tagged'")
    (source_leaf < plain_item).must_equal(true)
    (plain_item < while_processing).must_equal(true)
    (while_processing < tagged_item).must_equal(true)
  end
end

# A skipped block still renders items for per-item labels; that label render
# re-reads the item and trips its fact (issue #2451). All label renderers go
# through TaskExecutor#emit_loop_item_label_fact_deprecation.
describe "INJECT_FACTS_AS_VARS deprecation from a skipped block's loop item label" do
  private def run_skipped_block_loop_transcript(item_value : String) : String
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-block-label-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "sec")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    File.write(File.join(role, "defaults", "main.yml"), <<-YAML)
      ---
      sec_conf:
        - name: "Header set X-Content-Type-Options:"
          value: "nosniff"
        - name: "ServerName"
          value: "#{item_value}"
        - name: "ServerTokens"
          value: "Prod"
      YAML
    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - block:
          - name: Harden Apache security configuration
            debug:
              msg: "{{ item.name }} {{ item.value }}"
            with_items: "{{ sec_conf }}"

        when: false
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - sec
      PLAYBOOK

    transcript = File.join(dir, "transcript.txt")
    File.open(transcript, "w") do |io|
      Process.run(BINARY, ["-i", "localhost,", playbook], output: io, error: io, chdir: dir)
    end
    File.read(transcript)
  end

  it "prints the item-label block between the skipped item lines" do
    transcript = run_skipped_block_loop_transcript("{{ ansible_hostname }}")
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    transcript.must_include("defaults/main.yml:6:")
    transcript.must_include("While processing 'item'")

    plain_item = transcript.index!("(item={'name': 'Header set X-Content-Type-Options:'").not_nil!
    while_processing = transcript.index!("While processing 'item'").not_nil!
    tagged_item = transcript.index!("(item={'name': 'ServerName'").not_nil!
    (plain_item < while_processing).must_equal(true)
    (while_processing < tagged_item).must_equal(true)
  end

  it "stays silent when no item carries a fact-reading member" do
    transcript = run_skipped_block_loop_transcript("Prod")
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).empty?.must_equal(true)
  end
end

# A skipped looped task labels every item; the loop keyword's render is one
# operation, so a dict list with many fact-reading leaves prints one block at
# the earliest leaf (issue #2477).
describe "INJECT_FACTS_AS_VARS deprecation from a skipped loop's item render" do
  private def run_skipped_loop_item_render_transcript : String
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-loop-render-#{Random::Secure.hex(4)}")
    role = File.join(dir, "roles", "probe")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "vars"))
    File.write(File.join(role, "vars", "main.yml"), <<-YAML)
      ---
      _probe_url:
        default: "https://example.invalid/{{ ansible_distribution }}_{{ ansible_distribution_major_version }}"
        Other: "https://example.invalid/other/{{ ansible_distribution_version }}"
      probe_url: "{{ _probe_url[ansible_os_family] | default(_probe_url['default']) }}"
      probe_list:
        - name: one
          baseurl: "{{ probe_url }}"
      YAML
    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - name: first
        ansible.builtin.debug:
          msg: "{{ item.baseurl }}"
        loop: "{{ probe_list }}"
        when:
          - ansible_pkg_mgr == "no-such-pkg-mgr"

      - name: block
        when:
          - ansible_pkg_mgr == "no-such-pkg-mgr"
        block:
          - name: second
            ansible.builtin.debug:
              msg: "{{ item.baseurl }}"
            loop: "{{ probe_list }}"
            when:
              - ansible_pkg_mgr in [ "apt" ]
      YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - probe
      PLAYBOOK

    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", playbook], output: Process::Redirect::Close, error: stderr, chdir: dir)
    stderr.to_s
  end

  it "keeps one block per templating operation for each skipped loop" do
    err = run_skipped_loop_item_render_transcript
    # probe_url's own declaration, then each task's own when: clause. Neither
    # skipped loop adds a block for the dict leaves its item render walked.
    err.scan(/^Origin: /m).size.must_equal(3)
    err.must_include("vars/main.yml:5:12")
    err.must_include("tasks/main.yml:7:7")
    err.must_include("tasks/main.yml:11:7")
    err.wont_include("vars/main.yml:3:")
    err.wont_include("vars/main.yml:4:")
  end
end

# set_fact stores the templated object, so tagged members stay tagged and every
# later operation reaching one warns: lookup source, when: subscript, template
# file, per-item label (issue #2451). Decisions live in
# VarSubstitutor#stored_tagged_value_paths, emitting in
# VarSubstitutor#emit_stored_tagged_value_read_deprecation.
describe "INJECT_FACTS_AS_VARS deprecation from a set_fact's stored tagged value" do
  # The set_fact write's own block, at the value it rendered.
  WRITE_BLOCKS = 1

  it "warns at each read that reaches the stored tagged member" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          cfg:
            MaxClientsPerIP: "{{ ansible_processor_cores }}"
            MaxClientsNumber: '10'
        tasks:
          - name: Compile
            ansible.builtin.set_fact:
              compiled: "{{ cfg }}"

          - name: Read it through a with_dict source
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict: "{{ compiled }}"
      PLAYBOOK

    # The write, the lookup invocation, the msg read and the item label.
    err.scan(/^Origin: /m).size.must_equal(WRITE_BLOCKS + 3)
    err.must_include("[DEPRECATION WARNING]: While processing 'invoke_lookup()': INJECT_FACTS_AS_VARS")
    err.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    # The msg's own read is Origin'd at its value token, the label's is not -
    # the two shapes the shared emitter decides between.
    err.must_include(%(msg: "{{ item }}"))
  end

  it "warns at a when: clause subscripting the tagged member only" do
    err = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          cfg:
            MaxClientsPerIP: "{{ ansible_processor_cores }}"
            MaxClientsNumber: '10'
        tasks:
          - name: Compile
            ansible.builtin.set_fact:
              compiled: "{{ cfg }}"

          - name: Tagged member
            ansible.builtin.debug:
              msg: "{{ item }}"
            when: compiled[item] is not defined
            with_items:
              - MaxClientsPerIP

          - name: Untagged member
            ansible.builtin.debug:
              msg: "{{ item }}"
            when: compiled[item] is not defined
            with_items:
              - MaxClientsNumber
      PLAYBOOK

    err.scan(/^Origin: /m).size.must_equal(WRITE_BLOCKS + 1)
    err.must_include("when: compiled[item] is not defined")
    err.must_include("^ column 13")
  end
end

# ansible-core 2.19 defers per-output-node errors to template finalization, so
# a raising `{{ }}` span does not stop later spans from warning; a failed
# render replays the whole template's root-frame reads on the strict-undefined
# probe too (issue #2526).
describe "INJECT_FACTS_AS_VARS deprecation from a span after one that failed" do
  it "prints the block for the later span's fact read, Origin'd at the vars file" do
    dir = PluginSpecHelper.tmp_path("inject-facts-aborted-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "vars_main.yml"), <<-VARS)
      nc_status: "{{ _nc_status.stdout |from_json }}"
      nc_archive_name: >-
        {{ 'nextcloud' }}_nextcloud-{{ nc_status.versionstring }}_{{ ansible_date_time.iso8601_basic_short }}
      VARS
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars_files:
          - vars_main.yml
        tasks:
          - name: skipped status call leaves stdout empty
            ansible.builtin.command: "true"
            register: _nc_status
            changed_when: false

          - name: consume the value the failed span belongs to
            ansible.builtin.set_fact:
              nc_archive_path: "/opt/backups/{{ nc_archive_name }}"
      PLAYBOOK

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", "--check", playbook], output: stdout, error: stderr, chdir: dir)

    err = stderr.to_s
    err.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change.")
    # The block is Origin'd at `nc_archive_name`'s own declaration, whose value is
    # the template that reads the fact - not at the task param that merely used it.
    err.must_include("vars_main.yml:2:18")
    err.must_include("2 nc_archive_name: >-")
    err.must_include("^ column 18")
    err.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    # The failing span's own error is still the task's failure - the replayed read
    # must not swallow it.
    stdout.to_s.must_include("The filter plugin 'ansible.builtin.from_json' failed: Expecting value: line 1 column 1 (char 0)")
  end
end

# A list-of-dicts loop source filtered with `flatten(1)`/`list` renders the
# fact-bearing leaf at its declaration and keeps the tag on the item member, so
# later reads of owner/group/loop_var each warn (issue #3018).
describe "INJECT_FACTS_AS_VARS deprecation through a filtered loop source" do
  private def filtered_loop_playbook(loop_expression : String) : String
    <<-PLAYBOOK
      ---
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - user: "{{ ansible_user_id }}"
        tasks:
          - name: filtered loop
            ansible.builtin.file:
              path: "{{ playbook_dir }}/made"
              state: directory
              mode: 0750
              owner: "{{ u.user }}"
              group: "{{ u.user }}"
            loop: "#{loop_expression}"
            loop_control:
              loop_var: u
      PLAYBOOK
  end

  it "keeps the declaration block and every item-member read for flatten(1)" do
    err = run_playbook(filtered_loop_playbook("{{ users | flatten(1) }}"))
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    err.must_include("play.yml:7:15")
    err.must_include("play.yml:15:16")
    err.must_include("play.yml:14:16")
    err.must_include("play.yml:18:19")
  end

  it "keeps the declaration block and every item-member read for list" do
    err = run_playbook(filtered_loop_playbook("{{ users | list }}"))
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    err.must_include("play.yml:7:15")
    err.must_include("play.yml:15:16")
    err.must_include("play.yml:14:16")
    err.must_include("play.yml:18:19")
  end
end
