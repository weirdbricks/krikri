require "../minitest_helper"

require "socket"

# ansible-core 2.21 tags every fact it ALSO injects at the top level as
# `ansible_<fact>` (INJECT_FACTS_AS_VARS defaulting to True) and prints
# this deprecation the first time a template reads one - issue #962,
# alecunsolo.cockpit: the role's
# `when: (ansible_os_family | lower) == "debian"` task made real ansible
# print the whole block where this engine stayed silent. Every expected
# shape below was byte-compared against the locally installed
# ansible-core 2.21.6.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# The `<path>:<line>:<col>` Origin ansible reports for *token* on the first
# line of *file* containing *needle* (issue #3467: derived from the written
# file so a playbook-text edit shifts the expectation with it, instead of
# hardcoding line/col/caret columns). `token` defaults to *needle*.
private def depr_origin(file : String, needle : String, token : String? = nil) : String
  lines = File.read_lines(file)
  line = lines.index! { |text| text.includes?(needle) }
  column = lines[line].index!(token || needle) + 1
  "#{file}:#{line + 1}:#{column}"
end

# The bare `:<line>:<col>` suffix of the same Origin, for assertions that
# only pin the position (the file is already named by a neighbouring check).
private def depr_origin_pos(file : String, needle : String, token : String? = nil) : String
  lines = File.read_lines(file)
  line = lines.index! { |text| text.includes?(needle) }
  column = lines[line].index!(token || needle) + 1
  ":#{line + 1}:#{column}"
end

# The caret line ansible prints under an Origin at *column* on *line_no*:
# `" " * line_no.to_s.size + " " + " " * (column - 1) + "^ column N"`
# (SourceContext.from_origin, mirrored by origin_context_block).
private def depr_caret(line_no : Int32, column : Int32) : String
  " " * line_no.to_s.size + " " + " " * (column - 1) + "^ column #{column}"
end

# The full caret line for the Origin depr_origin computes.
private def depr_caret_at(file : String, needle : String, token : String? = nil) : String
  lines = File.read_lines(file)
  line = lines.index! { |text| text.includes?(needle) }
  column = lines[line].index!(token || needle) + 1
  depr_caret(line + 1, column)
end

private def run_playbook(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
  {stderr.to_s, playbook}
end

# Both streams of one local run, for specs that assert on either or both.
# `check:` adds --check. Returns {stdout, stderr, playbook_path}.
private def run_playbook_pair(playbook_text : String, check : Bool = false) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-pair")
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

# The same run with both streams on ONE file, so the transcript keeps the
# order the engine wrote them in: a deprecation block goes to stderr and a
# failed task's [ERROR] chain to stdout, and real's callback shows the
# blocks first. A FileDescriptor is handed to the child directly, so there
# are no copy fibers that could reorder the two streams.
private def run_playbook_merged(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-merged")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  transcript = File.join(dir, "transcript.txt")
  File.open(transcript, "w") do |io|
    Process.run(BINARY, ["-i", "localhost,", playbook], output: io, error: io, chdir: dir)
  end
  {File.read(transcript), playbook}
end

# A role whose meta/argument_specs.yml default: reads a top-level fact, run
# in check mode. Real templates the whole spec while finalizing the
# synthesized validation task's args, so the read is Origin'd at the spec
# file's own `default:` value token, as its own templating operation
# (robertdebock.prosody, issue #1435, byte-compared vs ansible-core 2.21.6).
private def run_role_spec_playbook(argument_specs : String, role_defaults : String) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-spec")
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
  {stderr.to_s, File.join(role, "meta", "argument_specs.yml"), File.join(role, "defaults", "main.yml")}
end

# Batching only engages off the local connection, so the batch-shape cases
# below need a real sshd; they skip without one. The same throwaway server
# batch_when_error_side_effects_test.cr's header documents works; override
# KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY to point elsewhere.
private DEPR_SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private DEPR_SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private DEPR_SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private DEPR_SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

# Memoized per process (issue #3467): the 4 sshd specs otherwise each pay a
# 1s connect_timeout probe, and a bare rescue would swallow real errors.
private module DeprSshdProbe
  @@reachable : Bool? = nil

  def self.reachable? : Bool
    cached = @@reachable
    return cached unless cached.nil?
    reachable = begin
      if File.exists?(DEPR_SSHD_KEY)
        TCPSocket.new(DEPR_SSHD_HOST, DEPR_SSHD_PORT, connect_timeout: 1).close
        true
      else
        false
      end
    rescue Socket::ConnectError | Socket::Addrinfo::Error | IO::TimeoutError | IO::Error
      false
    end
    @@reachable = reachable
    reachable
  end
end

private def depr_sshd_reachable? : Bool
  DeprSshdProbe.reachable?
end

private def run_batched_playbook(playbook_text : String) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-batch")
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
  {stdout.to_s, stderr.to_s, playbook}
end

# Same shape with a role alongside the playbook, so a first_found lookup can
# chain through the role's own vars/main.yml the way real roles spell it.
private def run_batched_role_playbook(role_name : String, role_vars : String, role_tasks : String, playbook_text : String) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-ffrole")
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
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    # The Origin block: the when: value's first character ('a' of
    # ansible_os_family), with the two context lines above and the caret
    # under it - derived from the written playbook (issue #3467).
    stderr.must_include("Origin: #{depr_origin(playbook, "when: ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include("6       debug:\n")
    stderr.must_include("8       when: ansible_os_family | length > 0\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_os_family | length > 0", "ansible_os_family"))
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # Jinja resolves a template's filter and test NAMES while compiling it, so a
  # clause naming one nothing implements fails before a single variable is
  # resolved, and real prints no block for the fact it would have read.
  # dotstrap.sensible's `when: ansible_user_shell | match(...)` is exactly
  # that shape: ansible-core 2.21.6 has a `match` TEST but no `match` FILTER,
  # so both engines fail the task with "No filter named 'match'." while
  # krikri used to add an INJECT_FACTS_AS_VARS block first (issue #1967,
  # live-verified against 2.21.6: the error, no deprecation).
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
    stdout.must_include("Syntax error in expression: No filter named 'match'.")
    stdout.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  # The same compile-first rule covers the WHOLE-TEMPLATE spelling of a
  # clause: `when: "{{ x | nogone }}"` renders the span, and the render
  # resolves `x` before it reaches the filter - the one fact read real never
  # makes, because jinja2 rejects the name while COMPILING. azavea.scala's
  # meta/main.yml dependency gate is exactly this shape, and krikri printed
  # the block where ansible-core 2.21.6 prints the [ERROR] chain alone (issue
  # #2399, live-verified: 838 vs 783 bytes in the round's cold and warm runs).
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

    stdout.must_include("Syntax error in template: No filter named 'nogone'.")
    stdout.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
    stderr.includes?("INJECT_FACTS_AS_VARS").must_equal(false)
  end

  # assert: evaluates each `that:` item as its own expression, so an item
  # naming a filter nothing implements fails before its own names resolve
  # while the items it already rendered keep the block real prints for them -
  # the per-item form of the same gate, on the call site whose reads ride no
  # when: site at all (issue #2399, live-verified vs 2.21.6: one block, for
  # the first item only, and the chain's Origin on the failing item).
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

    stdout.must_include("Syntax error in expression: No filter named 'nogone'.")
    stderr.scan("INJECT_FACTS_AS_VARS default").size.must_equal(1)
    stderr.must_include(depr_origin_pos(_playbook, "- ansible_os_family == 'Debian'", "ansible_os_family"))
  end

  # Real evaluates the task's conditional BEFORE it re-raises an undefined
  # loop source, so the clause's fact read still warns - and does so as its
  # OWN templating operation, not as part of the loop source. brentwg.docker's
  # import-line `when: ansible_os_family == 'RedHat'` gating a
  # `with_items: "{{ docker_packages_old }}"` import lost the block entirely
  # because this engine failed on the loop source first (issue #1089,
  # live-verified against ansible-core 2.21.6: the warning prints before the
  # [ERROR] block, Origin'd at the clause value token).
  it "warns for a when: clause even when the loop source above it is undefined" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "when: ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include("8       when: ansible_os_family | length > 0\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_os_family | length > 0", "ansible_os_family"))
  end

  # A block-sequence param value is a set of independent YAML scalars, and
  # real pins the read at the ITEM that named the fact, not at the param's
  # key line (fabiohbarbosa.synapse's role banner, issue #1089,
  # live-verified against 2.21.6: 5:9 - the banner item - where this engine
  # reported 3:9, the `msg:` key).
  it "pins a fact read inside a block-sequence param value at its own item" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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

    stderr.must_include("#{depr_origin_pos(playbook, "Running for {{ ansible_distribution }}", "\"")}\n")
    stderr.must_include("9           - \"Running for {{ ansible_distribution }}\"\n")
    stderr.must_include(depr_caret_at(playbook, "Running for {{ ansible_distribution }}", "\""))
    stderr.includes?(depr_origin_pos(playbook, "msg:", "msg:")).must_equal(false)
  end

  # A module called in its free-form key=value form writes its params inside
  # the action directive's own scalar, so the `<key>:` line scan finds
  # nothing. Real still warns for a fact the value reads, anchored at the
  # `<key>=` token on the directive's line - fabiohbarbosa.synapse's failing
  # `fail: msg="... {{ ansible_distribution }} ..."` reported 9:9 (issue
  # #1089, live-verified against 2.21.6).
  it "places a free-form action param's fact read at its key= token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: unsupported
            fail: msg="Role not compatibility for {{ ansible_distribution }}"
      PLAYBOOK

    stderr.must_include("INJECT_FACTS_AS_VARS")
    stderr.must_include("#{depr_origin_pos(playbook, "fail: msg=", "msg=")}\n")
    stderr.must_include("6       fail: msg=\"Role not compatibility for {{ ansible_distribution }}\"\n")
    stderr.must_include(depr_caret_at(playbook, "fail: msg=", "msg="))
  end

  # A free-form param spelled `name=` shares its key with the task's own
  # `- name:` line, which opens the task's mapping above it. Real anchors
  # the read inside the param's value at the `name=` token in the
  # directive, never at the task name - live-verified against 2.21.6:
  # anarcher.docker's `apt: name="linux-image-extra-{{ ansible_kernel }}"`
  # under `- name: Add linux-image-extra package (for AUFS)` reported
  # 3:8 (issue #1993).
  it "places a free-form name= param's fact read at its key= token, not the task name" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Add linux-image-extra package (for AUFS)
            debug: name="linux-image-extra-{{ ansible_kernel }}"
      PLAYBOOK

    stderr.must_include("INJECT_FACTS_AS_VARS")
    stderr.must_include("#{depr_origin_pos(playbook, "debug: name=", "name=")}\n")
    stderr.must_include("6       debug: name=\"linux-image-extra-{{ ansible_kernel }}\"\n")
    stderr.must_include(depr_caret_at(playbook, "debug: name=", "name="))
    stderr.wont_include(depr_origin(playbook, "- name: Add linux-image-extra", "name:"))
  end

  # The whole free-form args string is ONE YAML scalar to real, so a read
  # in a LATER param is not anchored at that param's own `<key>=` token:
  # it carries the scalar's start mark, the first param's token. The
  # cases above all read the FIRST param, where the two positions
  # coincide - CSCfi.389-ds' lineinfile (the failing task of issue #2475,
  # live-verified against 2.21.6) reads `ansible_default_ipv4.address`
  # in `regexp=` and again in `line=`, and real Origins both reads at the
  # `dest=` that opens the scalar.
  it "places a later free-form param's fact read at the args scalar's start" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - lineinfile: dest=/nonexistent-krikri-2475-hosts regexp="^{{ ansible_default_ipv4.address }}" line="{{ ansible_default_ipv4.address }} x"
      PLAYBOOK

    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("#{depr_origin_pos(playbook, "lineinfile: dest=", "dest=")}\n")
    stderr.must_include(depr_caret_at(playbook, "lineinfile: dest=", "dest="))
  end

  it "attributes a role task file's filtered when: Origin to the clause value token" do
    # The cockpit shape: the clause lives in the role's own tasks/main.yml
    # and filters the fact before comparing, so the Origin must point into
    # that file (line 6, column 9 - where the value's `(` starts) rather
    # than at the playbook that ran the role.
    dir = PluginSpecHelper.tmp_path("inject-facts-role")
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
    tasks_file = File.join(tasks_dir, "main.yml")
    origin = depr_origin(tasks_file, "when: (ansible_os_family", "(")
    stderr.to_s.must_include("#{origin}\n")
    stderr.to_s.must_include("4     msg: '{{ cockpit_networkmanager_package }}'\n")
    stderr.to_s.must_include("5     verbosity: 0\n")
    stderr.to_s.must_include("6   when: (ansible_os_family | lower) == \"debian\"\n")
    stderr.to_s.must_include(depr_caret_at(tasks_file, "when: (ansible_os_family", "("))
  end

  it "prints the warning once for a looped clause, deduped per Origin" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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

  # ansible compiles a conditional as a Jinja expression, and jinja2's
  # expression frame resolves every name it loads before any operator runs
  # - so a fact named in an arm that a false first operand short-circuits
  # is read anyway. andyceo.users' ssh task (`when: users.ssh.fetch_key
  # and users.ssh.deploy_key_user and ansible_hostname != item`, both role
  # defaults false) printed the block on real 2.21.6 where this engine's
  # hand-rolled operator split never reached the second operand (issue
  # #1225, live-verified against the role on real hosts and locally).
  it "warns for a fact an earlier operand short-circuits, once for the loop" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "when: false and ansible_os_family", "false")}\n")
    stderr.must_include("7         msg: \"{{ item }}\"\n")
    stderr.must_include("8       loop: [testhost, otherhost]\n")
    stderr.must_include("9       when: false and ansible_os_family == \"Debian\"\n")
    stderr.must_include(depr_caret_at(playbook, "when: false and ansible_os_family", "false"))
  end

  # The eager read and the evaluation's own read of the same clause belong
  # to ONE templating operation, so the shared deprecate tag keeps the
  # first - two facts named in an `or`, both really read, still print one
  # block (live-verified vs 2.21.6).
  it "prints one block when the eager fact read is reached again by the evaluation" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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

  # The disable-hint is one-per-RUN across every deprecation kind (real
  # Display dedups it process-wide). The parse-time action-mapping warning
  # and the executor's INJECT_FACTS warning kept separate once-flags, so a
  # run hitting both printed the hint twice - farynam.mfitbs_openvpn_easyrsa
  # in check mode, issue #1149.
  it "prints the disable hint once when parse-time and executor deprecations share a run" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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
    # The is-defined test never goes through the substitutor, so the read
    # produced no deprecation at all (live-verified vs 2.21.6, which prints
    # the whole block Origin'd at the when: value token like any other read).
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "when: ansible_os_family is defined", "ansible_os_family")}\n")
    stderr.must_include("8       when: ansible_os_family is defined\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_os_family is defined", "ansible_os_family"))
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "stays silent for an is defined test on a name that is not a top-level fact" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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
    # Issue #1599, opendevshop.users' tasks/prepare-user.yml:
    # `when: getent_passwd is defined` reads the injected `getent_passwd`
    # fact. The lenient is-defined handler answers the test without sending
    # the name through the substitutor, and the scan that covers that gap
    # only recognized `ansible_`-prefixed spellings, so no block printed.
    # Real 2.21.6 warns for a bare fact key exactly like the prefixed one,
    # Origin'd at the when: item token (byte-compared).
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "- getent_passwd is defined", "getent_passwd")}\n")
    stderr.must_include("13         - getent_passwd is defined\n")
    stderr.must_include(depr_caret_at(playbook, "- getent_passwd is defined", "getent_passwd"))
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    stderr.scan(/DEPRECATION WARNING\]: #{Regex.escape(fact_text)}/).size.must_equal(1)
  end

  it "attributes a loop source's fact read to the candidate element that named it" do
    # mullholland.ntp's "Include distribution specific variables" (issue
    # #956): a with_first_found: candidate list of template strings. Real
    # renders the whole candidate list as ONE templating operation and
    # tags the deprecation at the first candidate that named a fact, never
    # at the `with_first_found:` keyword line - one block for the task,
    # live-verified against 2.21.6.
    dir = PluginSpecHelper.tmp_path("inject-facts-loop")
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

    # The candidate on line 8 (its opening quote, column 11) is the first
    # element naming a fact, and it is the only block the task gets.
    candidate = depr_origin(playbook, "- '{{ ansible_distribution }}-{{ ansible_distribution_major_version }}.yml'", "'")
    stderr.to_s.must_include("Origin: #{candidate}\n")
    stderr.to_s.must_include("8         - '{{ ansible_distribution }}-{{ ansible_distribution_major_version }}.yml'\n")
    stderr.to_s.must_include(depr_caret_at(playbook, "- '{{ ansible_distribution }}-{{ ansible_distribution_major_version }}.yml'", "'"))
    stderr.to_s.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.to_s.wont_include("Origin: #{playbook}#{depr_origin_pos(playbook, "with_first_found:", "with_first_found:")}")
  end

  # A loop source written as one bare `{{ name }}` hands the loop the
  # container's own leaves, and a leaf that merely REFERENCES another
  # variable is rendered lazily by ansible-core at that point - so the fact
  # read inside that inner value reports the INNER value's own declaration.
  # jgeusebroek.mariadb's `mariadb_python_client: "{% if
  # ansible_distribution_major_version ... %}"` reached from
  # `with_items: '{{ mariadb_packages }}'` printed no block at all here
  # (issue #1219; the 2.21.6 block is at the client value's opening quote).
  it "attributes a fact read inside a loop item's referenced variable to that value's declaration" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "client:", "\"")}\n")
    stderr.must_include("5     client: \"{% if ansible_distribution_major_version < '8' %}MySQL-python{% else %}python3-PyMySQL{% endif %}\"\n")
    stderr.must_include(depr_caret_at(playbook, "client:", "\""))
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end

  # Issue #979 (6nsh.zabbix_proxy, ginsys.nginx / round 29902182): a batch
  # group's later members are evaluated and prepared during batch-build -
  # their when:, and for a template: the whole file render - so a fact read
  # there printed the block even when the group's FIRST member failed and
  # the play ended before that task was ever reached. Real printed nothing.
  it "stays silent for batch members a failed neighbour keeps the play from reaching" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    template = PluginSpecHelper.tmp_path("inject-facts-batch.j2")
    File.write(template, "distro {{ ansible_distribution_major_version }}\n")
    begin
      stdout, stderr, _playbook = run_batched_playbook(<<-PLAYBOOK)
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

  # The other half of the same rule: the warning a batch build merely
  # prepared must still reach stderr once its task is really reached.
  it "still warns for a batch member that is reached" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    stdout, stderr, _playbook = run_batched_playbook(<<-PLAYBOOK)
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

  # jetune.docker_swarm_master's `when:` lists (issue #990): real evaluates
  # each item as its own templating operation, so a two-item list prints two
  # blocks, each pinned at the item that named the fact - never at the
  # `when:` key line, and never just one block for the whole list.
  # Live-verified vs 2.21.6.
  it "pins each block-sequence when: item's read at its own item token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include("8       when:\n")
    stderr.must_include("9         - ansible_os_family | length > 0\n")
    stderr.must_include(depr_caret_at(playbook, "- ansible_os_family | length > 0", "ansible_os_family"))
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_architecture | length > 0", "ansible_architecture")}\n")
    stderr.must_include("10         - ansible_architecture | length > 0\n")
  end

  # mullholland.swap's "Enabling swap" gate (issue #1027): each of its
  # three items reads the SAME fact, and real evaluates every item as its
  # own templating operation with its own deprecate-tag audit context -
  # one block per item, each at its own item token. Pinning every read at
  # whichever item merely named the fact first collapsed all three
  # Origins onto item 1, and the display's per-Origin dedupe dropped the
  # rest (one block where real prints three).
  #
  # The role's own literals (docker/containerd/container) can't be
  # compared against verbatim here: real short-circuits a when: list at
  # its first false item (2.21's conditional loop returns on the first
  # falsy item without templating the rest), so on a host whose gathered
  # ansible_virtualization_type IS "docker" - CI's job container - only
  # item 1 would ever be templated and the run would legitimately print
  # one block. Comparing against values no host's virtualization fact can
  # take keeps every item truthy (hence every item templated) on every
  # host; pinning the fact itself as a higher-precedence var is not an
  # option, because a shadowing var reads untagged and silences the
  # deprecation altogether.
  it "prints one block per when: item reading the same fact, each at its own item token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_virtualization_type != \"notdocker\"", "ansible_virtualization_type")}\n")
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_virtualization_type != \"notcontainerd\"", "ansible_virtualization_type")}\n")
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_virtualization_type != \"notcontainer\"", "ansible_virtualization_type")}\n")
    stderr.must_include("9         - ansible_virtualization_type != \"notdocker\"\n")
    stderr.must_include("11         - ansible_virtualization_type != \"notcontainer\"\n")
    stderr.must_include(depr_caret_at(playbook, "- ansible_virtualization_type != \"notdocker\"", "ansible_virtualization_type"))
  end

  # YAML lets a block sequence's items sit at their parent key's own
  # indent, and Ansible-Security-Compliance's rhel7-role-C2S writes its
  # `when:` lists that way: real anchors each item's scalar token the same
  # as a deeper-indented one (tasks/main.yml:19:7 live-captured vs
  # ansible-playbook 2.21, issue #1017), where this engine reported the
  # `when:` key line's own value position (18:10) instead.
  it "pins a same-indent block-sequence when: item's read at its own item token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-same-indent")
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
    c2s_tasks = File.join(tasks_dir, "main.yml")
    stderr.to_s.must_include("#{depr_origin(c2s_tasks, "- (ansible_virtualization_role", "(")}\n")
    stderr.to_s.must_include("7     - two\n")
    stderr.to_s.must_include("8     when:\n")
    stderr.to_s.must_include("9     - (ansible_virtualization_role != \"guest\" or ansible_virtualization_type != \"docker\")\n")
    stderr.to_s.must_include("\n" + depr_caret_at(c2s_tasks, "- (ansible_virtualization_role", "("))
    stderr.to_s.includes?(depr_origin_pos(c2s_tasks, "when:", "when:")).must_equal(false)
  end

  # YAML folds a block-sequence item's wrapped continuation lines into ONE
  # scalar, and real templates that whole item, so the fact read on its
  # second physical line still belongs to the item's own token. Matching
  # only each item's first line missed both the evaluated clause and the
  # fact name and fell through to the `when:` key's value token (issue
  # #1965: RedHatOfficial.rhel8_anssi_bp28_high's multi-line bullet).
  # Live-verified vs ansible-core 2.21.6.
  it "pins a wrapped block-sequence when: item's read at the item's own token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "- ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include("9         - ansible_os_family | length > 0\n")
    stderr.must_include("#{depr_origin_pos(playbook, "- ( \"unused\" in", "(")}\n")
    stderr.must_include("10         - ( \"unused\" in [\"notused\"] ) or ( \"true\" == \"true\" and\n")
    stderr.must_include(depr_caret_at(playbook, "- ansible_os_family | length > 0", "ansible_os_family"))
    stderr.includes?(depr_origin_pos(playbook, "when:", "when:")).must_equal(false)
  end

  # A dynamic include's loaded tasks inherit the enclosing BLOCK's when:
  # through real's parent chain, so the block's fact read is reported after
  # the first included task's banner, Origin'd at the block's own clause
  # item (jetune.docker's main.yml/initialize.yml shape, issue #990).
  # Live-verified vs 2.21.6; the include statement's OWN when: stays silent
  # (issue #974), which is why the clause lives on the block here.
  it "warns for the block when: a dynamic include's tasks inherit" do
    dir = PluginSpecHelper.tmp_path("inject-facts-block-include")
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
    stderr.must_include("#{depr_origin(playbook, "- ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include(" 8           include_tasks: inner.yml\n")
    stderr.must_include(" 9       when:\n")
    stderr.must_include("10         - ansible_os_family | length > 0\n")
    stderr.must_include(depr_caret_at(playbook, "- ansible_os_family | length > 0", "ansible_os_family"))
  end

  # The skipped half of the same inheritance: a block inside the included
  # file that is itself skipped still evaluates the inherited clause for
  # each child, and real pins that read at the OUTER block's item - not at
  # the inner block's own `when:` line (issue #990, live-verified vs 2.21.6).
  it "keeps the outer block's Origin for a skipped block inside an include" do
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-block")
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
    stderr.must_include("#{depr_origin(playbook, "- ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.includes?("inner.yml:#{File.read_lines(File.join(dir, "inner.yml")).index! { |text| text.includes?("when: false") } + 1}:").must_equal(false)
  end

  # The FAILING half of a dynamic include's own when: clause: real holds the
  # clause's readings until the include's fate is known and shows them for a
  # skip (issue #974) as well as for a clause that RAISES - the failed
  # include's result still carries them, and the callback prints them ahead of
  # the error. A host whose ansible_lsb has no `id` reads the top-level fact,
  # then fails on the attribute, and ansible-core 2.21.6 prints the block
  # (issue #1900: adminsnzh.update_el8's `when: ansible_lsb.id ==
  # 'RedHatEnterprise'` on the round's Rocky host). Krikri flushed only the
  # skip case, and a failed host is in neither the run nor the skip set, so
  # the buffer was dropped.
  it "warns for a dynamic include whose when: clause raises" do
    dir = PluginSpecHelper.tmp_path("inject-facts-when-error")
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
    stderr.must_include("#{depr_origin(playbook, "when: ansible_env.KRIKRI_1900_MISSING_KEY", "ansible_env")}\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_env.KRIKRI_1900_MISSING_KEY", "ansible_env"))
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # One templating operation's several reads collapse to ONE block however
  # late that block displays: this include's `when:` is evaluated per loop
  # item with the include's warnings held back, and its truthiness probe
  # renders every leaf of the loop source's container. Real replayed only
  # the operation's FIRST such read, so a held-back read must keep the
  # operation's record instead of replaying one block per leaf (issue
  # #2274, sbaerlocher.qemu-guest-agent's arillso.repositories loop;
  # live-verified vs 2.21.6: one block, at the first leaf).
  it "replays one block for a deferred operation's several leaf reads" do
    dir = PluginSpecHelper.tmp_path("inject-facts-deferred-op")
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
    stderr.must_include("#{depr_origin(playbook, "repo: '{{ ansible_distribution_release }} one'", "'")}\n")
    stderr.must_include(depr_caret_at(playbook, "repo: '{{ ansible_distribution_release }} one'", "'"))
    stderr.includes?(depr_origin(playbook, "repo: '{{ ansible_distribution_release }} two'", "'")).must_equal(false)
    stderr.includes?(depr_origin(playbook, "repo: '{{ ansible_distribution_release }} three'", "'")).must_equal(false)
  end

  # The RUNNING half of the same inheritance: real evaluates the block's
  # when: as its own clause on every child (afpacket.devops_tools's
  # `when: ansible_os_family == "RedHat"` wrapping per-tool blocks, issue
  # #1144), so the fact read warns once, Origin'd at the BLOCK's clause
  # site - never once per child at each child's own `when:` token, which
  # is what a merged-into-one-string condition produced (live-verified
  # vs 2.21.6: one block, under the first child's banner).
  it "keeps the block's clause Origin for a running block's children" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    # The outer block's own `when:` value token (line 19, column 13) - not
    # the children's clause tokens at 13:17 / 18:17.
    stderr.must_include("#{depr_origin_pos(playbook, "when: ansible_os_family | length > 0", "ansible_os_family")}\n")
    stderr.must_include("when: ansible_os_family | length > 0\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_os_family | length > 0", "ansible_os_family"))
    stderr.includes?(depr_origin_pos(playbook, "when: serverless|bool", "serverless")).must_equal(false)
    stderr.includes?(depr_origin_pos(playbook, "when: helm|bool", "helm")).must_equal(false)
  end

  # Issue #995 (roxxers.certbot): the role's tasks/main.yml gates
  # `import_tasks: setup-RedHat.yml` on `ansible_os_family == 'RedHat'`
  # and that imported file is a block:. The import's clause is evaluated
  # FIRST and, being False off a RedHat host, short-circuits the block's
  # own clauses - real 2.21.6 prints exactly one block, Origin'd at the
  # import line's `when:` token in tasks/main.yml, where krikri stayed
  # silent (the merged condition text exists nowhere in the imported
  # file, so the own-file scan found no clause to label).
  it "attributes a skipped imported block's Origin to the import's when: token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block")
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
    main_file = File.join(tasks_dir, "main.yml")
    stderr.must_include("Origin: #{depr_origin(main_file, "when: ansible_os_family == 'NotARealFamily'", "ansible_os_family")}\n")
    stderr.must_include("3   when: ansible_os_family == 'NotARealFamily'\n")
    stderr.must_include(depr_caret_at(main_file, "when: ansible_os_family == 'NotARealFamily'", "ansible_os_family"))
    # Nothing past the False import clause is templated, so the block's
    # own fact reads cannot be labeled.
    stderr.wont_include("setup-RedHat.yml:")
  end

  # The complement: an import clause that PASSES still gets its own block
  # and the block's own clause then evaluates too, so both deprecate - the
  # import's first, in evaluation order (live-verified vs 2.21.6).
  it "prints one block per evaluated clause, the import's before the block's own" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block")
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
    main_origin = depr_origin(File.join(tasks_dir, "main.yml"), "when: ansible_os_family != 'NotARealFamily'", "ansible_os_family")
    setup_origin = depr_origin(File.join(tasks_dir, "setup-RedHat.yml"), "when: ansible_distribution == 'NotARealDistro'", "ansible_distribution")
    stderr.must_include("Origin: #{main_origin}\n")
    stderr.must_include("Origin: #{setup_origin}\n")
    (stderr.index!("Origin: #{main_origin}") < stderr.index!("Origin: #{setup_origin}")).must_equal(true)
  end

  # Issue #1099 (brentwg.docker): the same import clause, but the imported
  # file holds plain tasks rather than a block: - every one of them inherits
  # the False clause, yet real 2.21.6 prints the deprecation exactly once, at
  # the import's own `when:` token, and never at the imported file (verified
  # in normal and --check mode alike). The role's main.yml carries a task
  # before the import, so the Origin is not at line 1.
  it "prints one deprecation for an import clause inherited by plain imported tasks" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-plain")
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
    main_file = File.join(tasks_dir, "main.yml")
    stderr.must_include("Origin: #{depr_origin(main_file, "when: ansible_os_family == 'RedHat'", "ansible_os_family")}\n")
    stderr.must_include("7 - import_tasks: setup-RedHat.yml\n")
    stderr.must_include("8   when: ansible_os_family == 'RedHat'\n")
    stderr.must_include(depr_caret_at(main_file, "when: ansible_os_family == 'RedHat'", "ansible_os_family"))
    stderr.wont_include("setup-RedHat.yml:")
  end

  # Issue #1396 (securCom.repo_nginx): the same inherited import clause, but
  # the imported task is LOOPED over an undefined source. Real decides the
  # task from the import's clause (one block, at the import line's `when:`
  # token) and never labels anything at the imported file. krikri's probe of
  # the undefined loop source re-evaluated the merged `(import) and (child)`
  # string - a text no per-clause position record matches - so the fact read
  # fell back to the child's own `when:` line and printed a second block
  # there.
  it "keeps a looped imported task's fact read at the import's when: token" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-loop")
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
    main_file = File.join(tasks_dir, "main.yml")
    stderr.must_include("Origin: #{depr_origin(main_file, "when: ansible_distribution == 'NotARealDistro'", "ansible_distribution")}\n")
    stderr.must_include("3   when: ansible_distribution == 'NotARealDistro'\n")
    stderr.must_include(depr_caret_at(main_file, "when: ansible_distribution == 'NotARealDistro'", "ansible_distribution"))
    stderr.wont_include("inner.yml:")
  end

  # afpacket.devops_tools (issue #1130): a block:'s own when: reads the fact
  # and each child carries its own when:. Real evaluates the block clause
  # per child as the FIRST conditional of the child's parent chain, so the
  # deprecation prints ONCE, Origin'd at the block's own when: value token
  # - never at the children's when: tokens (live-verified vs 2.21.6).
  # krikri used to hand running children only the merged condition STRING,
  # pinning the read at each child's own when: position.
  it "keeps a running block when:'s fact read at the block's own when: token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "when: ansible_os_family == \"Debian\"", "ansible_os_family")}\n")
    stderr.must_include("22       when: ansible_os_family == \"Debian\"\n")
    stderr.must_include(depr_caret_at(playbook, "when: ansible_os_family == \"Debian\"", "ansible_os_family"))
    stderr.includes?(depr_origin_pos(playbook, "when: serverless|bool", "serverless")).must_equal(false)
    stderr.includes?(depr_origin_pos(playbook, "when: helm", "helm")).must_equal(false)
    stderr.includes?("when: serverless|bool").must_equal(false)
  end

  # Issue #2236 (oatakan.rhn): the role's tasks/main.yml gates
  # `import_tasks:` on a when: LIST whose clauses each read a fact. Real
  # evaluates them as the imported task's first conditionals - one
  # templating operation each, so each read prints its own block, Origin'd
  # at the import line's ITEM. krikri answers a whole `is defined` test
  # leniently, and the scan that fills that gap searched only the imported
  # task's own file, where the clause exists nowhere: the label fell back
  # to whichever `when:` that task happens to have (register.yml:22's
  # `ansible_distribution_major_version` clause printed a block of its
  # own, at its own token, for the import's clause) and the import's first
  # clause printed nothing at all.
  it "labels an inherited import clause at the import line's item, not the child's own when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-list")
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
    main_file = File.join(tasks_dir, "main.yml")
    stderr.must_include("Origin: #{depr_origin(main_file, "- ansible_distribution is defined", "ansible_distribution")}\n")
    stderr.must_include("5     - ansible_distribution is defined\n")
    stderr.must_include("Origin: #{depr_origin(main_file, "- ansible_distribution_major_version | int < 0", "ansible_distribution_major_version")}\n")
    stderr.must_include("6     - ansible_distribution_major_version | int < 0\n")
    # The child's own clause is past the False import clause, so real never
    # templates it - and the import's clauses live in the import's file.
    stderr.wont_include("child.yml:")
    stderr.wont_include("when: ansible_hostname is defined")
  end

  # Issue #2236 (oatakan.rhn) once more: a skipped block:'s inherited
  # clauses are still the child's own conditionals in real, printed after
  # that child's banner. krikri also PRE-evaluates the block's chain to
  # decide whether the block runs at all, and the is-defined scan fired
  # there too - ahead of the banner, at the block's own when: token.
  it "prints a skipped imported block's read after the child's banner, not at the block's when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-import-block-skip")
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
    main_file = File.join(tasks_dir, "main.yml")
    stderr.must_include("Origin: #{depr_origin(main_file, "- ansible_distribution is defined", "ansible_distribution")}\n")
    stderr.wont_include("setup.yml:")
    stderr.wont_include("when: keep_going | bool")
  end

  # The same shape with a failing child: the block clause's read is still
  # the one real records (the child's own clause reads no fact), so the
  # block prints once here too, Origin'd at the block's own when: token.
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

    stdout.must_include("skipping: [localhost]")
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("#{depr_origin_pos(_playbook, "when: ansible_os_family == \"Debian\"", "ansible_os_family")}\n")
    stderr.must_include("18       when: ansible_os_family == \"Debian\"\n")
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a role's argument_specs.yml default:" do
  it "origins the spec default's read at its value token, before the role default's" do
    stderr, spec_file, defaults_file = run_role_spec_playbook(<<-SPECS, <<-DEFAULTS)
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
    stderr.must_include("Origin: #{depr_origin(spec_file, "default:", "\"")}\n")
    stderr.must_include("Origin: #{depr_origin(defaults_file, "spec_domain:", "\"")}\n")
    stderr.must_include(depr_caret_at(spec_file, "default:", "\""))
    spec_pos = depr_origin_pos(spec_file, "default:", "\"")
    defaults_pos = depr_origin_pos(defaults_file, "spec_domain:", "\"")
    spec_at = stderr.index!("argument_specs.yml#{spec_pos}")
    defaults_at = stderr.index!("defaults/main.yml#{defaults_pos}")
    (spec_at < defaults_at).must_equal(true)
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a templated action's own render" do
  # ansible-core's linear strategy renders a task's action: field once in the
  # MAIN process, to decide whether the action is `meta:` or a
  # BYPASS_HOST_LOOP plugin, and swallows the undefined variable a loop
  # template raises there (`except AnsibleUndefinedVariable: pass`). That
  # render runs outside the task's DeferredWarningContext and before the
  # task-start banner, so a fact read inside the directive warns even when a
  # `when:` skips the task, and one that later runs still gets exactly one
  # block (AlbanAndrieu.ansible_jenkins_slave's check-mode round printed the
  # two skipped `jenkins_jdk8_enable: false` openjdk tasks' blocks as well as
  # the running ones' - issue #1356, live-verified against 2.21.6).
  it "warns for a fact read inside an action template, skipped or not" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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

    # One block per directive, including the loop template real never
    # resolves at strategy time - and no second one for the task that runs.
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(3)
    stderr.must_include("#{depr_origin_pos(playbook, "action: \"{{ ansible_pkg_mgr }} name=foo", "\"")}\n")
    stderr.must_include("6       action: \"{{ ansible_pkg_mgr }} name=foo state=present\"\n")
    stderr.must_include("#{depr_origin_pos(playbook, "action: \"{{ ansible_pkg_mgr }} name={{ item }}", "\"")}\n")
    stderr.must_include("#{depr_origin_pos(playbook, "action: \"{{ 'debug' }} msg={{ ansible_pkg_mgr }}", "\"")}\n")
  end
end

# The template action hands the engine its whole variable scope up front, so
# it re-renders every stored value eagerly - while ansible-core templates a
# value lazily at the render that consumes it. A value nothing consumes must
# therefore stay silent (issue #1091, msterhuj.victoriametrics_single's
# `go_arch`, live-verified against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a template task's variable scope" do
  private def template_role_dir(name : String) : String
    dir = PluginSpecHelper.tmp_path("#{name}")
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
    stderr.must_include("Origin: #{depr_origin(File.join(dir, "roles", "vm_like", "vars", "main.yml"), "go_arch:", "\"")}\n")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # Issue #2005 (ajsalminen.hosts): the template loops a role default whose
  # leaves only FORWARD to other values, so no leaf of that container names
  # the fact itself - real templates each leaf lazily and Origin'd the block
  # at the address leaf two containers down, while krikri's container scan
  # stopped at "no leaf names a fact" (live-verified against 2.21.6).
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
    stderr.must_include("Origin: #{depr_origin(File.join(dir, "roles", "vm_like", "defaults", "main.yml"), "address:", "\"")}\n")
  end

  # Issue #1603 (Anthony25.postfix): a template that BOTH reaches a fact
  # through another value's own template and names the fact directly is
  # still ONE templating operation, and real keeps only its first access -
  # one block, at the reached value's declaration (live-verified against
  # 2.21.6: `{{ v | default(ansible_fqdn) }}` warns once, at `v`'s line).
  it "prints one block for a direct fact read that follows a reached value's own read" do
    dir = template_role_dir("inject-facts-template-mixed")
    File.write(File.join(dir, "roles", "vm_like", "templates", "config.j2"),
      "{{ vm_like_mail_host | default(ansible_fqdn) }}\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(BINARY, ["-i", "localhost,", File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)

    stderr = stderr.to_s
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    stderr.must_include("Origin: #{depr_origin(File.join(dir, "roles", "vm_like", "defaults", "main.yml"), "vm_like_mail_host:", "\"")}\n")
  end

  # Issue #1603: an included template renders INSIDE the outer file's
  # templating operation, so real reports its fact read at the outer
  # file's Origin - and since the outer file's own AST names no fact,
  # krikri printed no block at all (live-verified against 2.21.6).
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

# Issue #1167 (bramford.apt-sources, round 29908271): real trips the
# top-level fact deprecation DURING the template render, and jinja2
# resolves a frame's names only when that frame's code starts - a
# top-level dead `{% if %}` branch's name joins the prologue (still
# warns), while a `{% for %}` body's names resolve per iteration, so a
# render that dies on an undefined iterable before the first iteration
# prints NO block for them (live-verified against 2.21.6 and Jinja
# 3.1.6's compiled code). Krikri keyed the whole probe off the static
# AST and warned for the loop body's `ansible_distribution_release`
# reads real never reached.
describe "INJECT_FACTS_AS_VARS deprecation vs a render that dies before a loop frame ran" do
  private def failing_render_playbook_dir(name : String, template_text : String) : String
    dir = PluginSpecHelper.tmp_path("#{name}")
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

# Issue #1138 (nekeal.postgresql_db, round 29907013): real's TaskExecutor
# runs each task inside a DeferredWarningContext, so a deprecation raised
# while the task runs - here an INJECT_FACTS_AS_VARS read templating the
# task's own args - displays at the result's display point, AFTER every
# warning the module's own result carries (the callback's _handle_warnings
# prints warnings first, then deprecations; live-verified against 2.21.6
# with a `find:` task whose paths template reads a fact and whose run
# warns about an inaccessible path). Krikri printed the block at read
# time, before the module ever ran, ahead of the module's [WARNING] line.
describe "INJECT_FACTS_AS_VARS deprecation vs a module's own warnings" do
  it "displays the module's [WARNING] before the arg-templating [DEPRECATION WARNING] block" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Find configs
            ansible.builtin.find:
              paths: "/nonexistent-krikri-1138/{{ 'cfg' if ansible_python.version.major == 3 else 'other' }}"
              patterns: "*.conf"
      PLAYBOOK

    # The find module's own access-issue warning comes back in its result
    # and must print before the deprecation block the args' fact read
    # produced.
    stderr.must_include("[WARNING]: Skipped '/nonexistent-krikri-1138/cfg' path due to this access issue")
    warning_at = stderr.index!("[WARNING]: Skipped")
    deprecation_at = stderr.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    (warning_at < deprecation_at).must_equal(true)
    # The block still lands with its task - before the run ends.
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "does the same for a batched member over ssh" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless depr_sshd_reachable?

    stdout, stderr, _playbook = run_batched_playbook(<<-PLAYBOOK)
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

  # Issue #1563 (charliemaiors.shinobi_db, round 29917406): each loop
  # iteration runs in its own DeferredWarningContext in real, so a looped
  # item's arg-templating blocks belong to THAT item's result and print
  # after its module warnings (live-verified vs 2.21.6 on exactly this
  # shape: the find module's [WARNING] first, then the paths argument's
  # block, then the "While processing 'item'" one, then the item's line).
  # Krikri emitted them at read time, so every item's blocks led both the
  # module's warnings and the earlier items' own output.
  it "keeps a looped item's arg-templating blocks behind its module warnings" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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
    # The loop SOURCE's own block is controller-side and prints with the
    # task banner (real does the same); the item's ARGS block is the one
    # that belongs to the item's result.
    args_block_at = stderr.index!("paths: \"/nonexistent-krikri-1563/{{ item }}\"")
    (warning_at < args_block_at).must_equal(true)
    # The blocks are still shown, with the argument they came from.
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item'")
  end
end

# Issue #1169 (idiv_biodiversity.nsswitch, round 29908264): the role's
# `lookup('first_found', __nsswitch_template)` chains through role vars whose
# values read top-level facts. The lookup's internal param renderer hardcoded
# the host identity "localhost", so on any REMOTE target every per-host Origin
# attribution inside that render missed (the origin lookup registry is keyed
# by the calling host) and the whole block stayed silent where real printed
# it - on a local connection the host happened to BE localhost and the same
# role printed the block, which is why every local repro passed.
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

    # The role ships no matching template, so the lookup exhausts and fails
    # the task exactly like idiv_biodiversity.nsswitch's round run did - the
    # deprecation block must still print (real printed it ahead of the
    # failure).
    stdout.must_include("TASK [ff_like_nsswitch : find os file]")
    stdout.must_include("No file was found when using first_found")
    stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24.")
    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    # The block is Origin'd at the fact-reading value's own declaration in the
    # role's vars file (real live-verified vs 2.21.6 on the original role:
    # vars/main.yml:7:20, the `__nsswitch_distro` line - here the same
    # declaration sits at 2:14).
    stderr.must_include("Origin: #{depr_origin(role_vars_path, "__ff_distro:", ">-")}\n")
    stderr.must_include("2 __ff_distro: >-\n")
    stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
  end
end

# Jinja2 resolves the names a frame loads when the frame is ENTERED
# (compiler.py's enter_frame hoists the resolve() calls) and the
# deprecation tag fires when the tagged value is ACCESSED - so a fact read
# in a `{% for %}` body warns only when the loop really iterates and an
# uncalled macro's body warns never, while a root-frame read warns even
# when the render dies before its expression runs. bramford.apt-sources'
# sources.list.j2 reads `ansible_distribution_release` inside
# `{% for repo in apt_sources_repos %}` and, off Debian/Ubuntu hosts, the
# render dies on the undefined iterable at the loop header with the body
# frame never entered - real prints no block at the file (issue #1179,
# previously #1097, live-verified against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation and a template's unentered frames" do
  private def run_template_file(template_text : String) : {String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-frames")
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

  # A `{% from ... import %}` splits a macro's call from its body: the outer
  # template names the macro, the imported file holds it. Real renders both in
  # one templating operation, so the body's fact reads warn - here through a
  # vars-file dict value, the ISU-Ansible.realmd shape (`realmd_defaults[key]`
  # read inside its imported `body_option` macro, issue #1861, live-verified
  # against 2.21.6: Origin points at the value in the vars file).
  it "warns for an imported macro body the outer template calls" do
    dir = PluginSpecHelper.tmp_path("inject-facts-imported-macro")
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
    stderr.must_include("Origin: #{depr_origin(File.join(dir, "defs.yml"), "os_name:", "\"")}")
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

  # A role default's VALUE is a template of its own, rendered where the task
  # param consuming it asks for the value - and the same root-frame hoisting
  # applies there. Turgon37.apt's `50unattended-upgrades` content names
  # `apt__unattended_upgrades_mail_sender` only inside an
  # `apt__unattended_upgrades_mail is defined` branch that is false on every
  # host; real still reads the mail_sender default's `ansible_fqdn` and
  # prints the block at that default's own declaration (issue #1725,
  # live-verified against 2.21.6).
  it "warns at the default's own line for a root-frame read in a branch that never runs" do
    dir = PluginSpecHelper.tmp_path("inject-facts-default-frame")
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
    stderr.must_include("Origin: #{depr_origin(File.join(role, "defaults", "main.yml"), "mail_sender:", "'")}")
  end
end

# ansible-core tags the deprecated fact's VALUE, not just its name, and a
# loop source only holds such a value when an item's own template was one
# bare `{{ ansible_<fact> }}` reference. Every later read of that item
# therefore trips the deprecation again, in that read's own templating
# operation - issue #1221, msltwtf.docker: its `docker_users` default is a
# one-element list holding `"{{ ansible_user_id }}"`, and the role's
# `user:` task with `name: "{{ item }}"` printed two more blocks after the
# loop source's own (live-verified against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a loop item that is a fact value" do
  it "warns at the loop source, the task param and the item label" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "docker_users:", "\""))}\n/)
    # The task param's read of `item`.
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "msg:", "\""))}\n/)
    stderr.must_include("msg: \"{{ item }}\"")
    stderr.must_include(depr_caret_at(playbook, "msg:", "\""))
    # The label render: the loop variable's NAME is the template, and a
    # default `item` spelling carries no Origin.
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end

  it "origins the item label block at loop_control.loop_var" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "- \"{{ ansible_user_id }}\"", "\""))}\n/)
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "msg:", "\""))}\n/)
    # An explicitly named loop variable is a real YAML scalar ansible tags,
    # so the block keeps the plain headline and points at its token.
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "loop_var: u", "u"))}\n/)
    stderr.must_include("loop_var: u")
    stderr.includes?("While processing 'u'").must_equal(false)
  end

  it "warns once for a mixed-text item, which builds a fresh untagged value" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "- \"{{ ansible_user_id }}-x\"", "\""))}\n/)
  end

  # Issue #1788, YasuhiroABE.homegw-network: with_items: resolves its source
  # and then flattens one level, so a one-element entry around a bare
  # top-level LIST fact hands the list's own ELEMENTS to the loop. Ansible
  # tags the list value itself, never what iterating it hands out, so the
  # later `{{ item }}` read and the item label make no block - only the
  # source's own (live-verified against 2.21.6). The array-wrapped `loop:`
  # form keeps the container as the item, so it still warns, see above.
  it "warns only at the source for a with_items entry holding a bare list fact" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_match(/#{Regex.escape(depr_origin_pos(playbook, "- \"{{ ansible_interfaces }}\"", "\""))}\n/)
    stderr.includes?("While processing 'item'").must_equal(false)
  end
end

# Issue #1417, dzangolab.gitlab_runner: ansible-playbook 2.21.6 prints two
# blocks for a when:-skipped looped include_tasks: whose items come from a
# role default holding `- name: '{{ ansible_hostname }}'` - the LEAF's own
# declaration while the loop source's items template, then the loop_var
# label's block the skip line's label read trips. Its tasks/global-setup.yml
# also ends in a stray null list entry (`- ` with nothing after it), which
# real silently drops while this engine warned about it. Neither block was
# attributed: the leaf render carried no Origin at all (so that block
# surfaced late, at a later task's own loop) and the skipped include's label
# read emitted nothing. Live-verified against 2.21.6.
describe "INJECT_FACTS_AS_VARS deprecation from a skipped looped include" do
  it "orders the loop source leaf and loop_var blocks and drops a null imported entry" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-loop")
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

    # The trailing `- ` is the stray null entry the role's own
    # global-setup.yml ends with.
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

    # Real never mentions the null entry - it is not a task at all.
    (stdout.to_s + stderr.to_s).includes?("Skipping task").must_equal(false)

    output = stderr.to_s
    output.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    # The loop source's leaf first (what real templated when it built the
    # items), then the skipped item's loop_var label: that order is the
    # divergence this test guards.
    o1 = depr_origin(defaults, "- name: '{{ ansible_hostname }}'", "'")
    o2 = depr_origin(tasks, "loop_var: gitlab_runner", "gitlab_runner")
    o3 = depr_origin(config_runner, "- ('name = \"'", "(")
    o4 = depr_origin(config_runner, "loop_var: gitlab_runner", "gitlab_runner")
    output.must_include("Origin: #{o1}\n")
    output.must_include("Origin: #{o2}\n")
    output.must_include("Origin: #{o3}\n")
    output.must_include("Origin: #{o4}\n")
    leaf_at = output.index!("Origin: #{o1}")
    skipped_label_at = output.index!("Origin: #{o2}")
    when_at = output.index!("Origin: #{o3}")
    include_label_at = output.index!("Origin: #{o4}")
    (leaf_at < skipped_label_at).must_equal(true)
    (skipped_label_at < when_at).must_equal(true)
    (when_at < include_label_at).must_equal(true)
    # Both loop_var label blocks carry the loop variable's own token.
    output.scan(/loop_var: gitlab_runner\n/).size.must_equal(2)
  end
end

# ansible-core tags a loop item built out of a still-templated fact read,
# so a with_nested: whose source list holds a whole-span fact reference
# warns three times in one task: once when the item renders (the leaf's
# own declaration), once per consuming templating operation (the task
# param), and once for the item label's own resolution of the loop
# variable, which has no Origin and prints the "While processing" form.
# Meuk.osxc-common-env's check-mode run lost all three - issue #1223,
# live-verified against 2.21.6. A free-form key=value directive is ONE
# templating operation, so its fact-reading params share one block.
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
    stderr.must_include("Origin: #{depr_origin(playbook, "- \"{{ ansible_user_id }}\"", "\"")}\n")
    stderr.must_include("6       - \"{{ ansible_user_id }}\"\n")
    stderr.must_include("Origin: #{depr_origin(playbook, "msg:", "\"")}\n")
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end

  it "warns once for a free-form directive's two fact-reading params" do
    # The role's own shape: lineinfile's free-form `dest=... owner=...`
    # both read item[0], and real renders the whole args scalar as one
    # template - one block at the directive, not one per k=v param.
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
    stderr.must_include("Origin: #{depr_origin(playbook, "- \"{{ ansible_user_id }}\"", "\"")}\n")
    stderr.scan(/Origin: #{Regex.escape(playbook)}:#{File.read_lines(playbook).index! { |text| text.includes?("file: path=") } + 1}:/).size.must_equal(1)
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
  end

  it "keeps the block for a mixed-text leaf out of the item, but not its consumers" do
    # A leaf that is not one whole-span fact reference renders to a NEW
    # untagged string in real, so only the source read warns - the item
    # label and the consuming param stay silent (live-verified against
    # 2.21.6, same shape as issue #1092's role-default leaf).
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
    stderr.must_include("Origin: #{depr_origin(playbook, "- \"user-{{ ansible_user_id }}\"", "\"")}\n")
    stderr.includes?("While processing").must_equal(false)
    stderr.includes?(depr_origin_pos(playbook, "msg:", "\"")).must_equal(false)
  end
end

# Issue #1421, mahdi22.puppet_agent: a looped `include_vars:` whose literal
# with_items: entry is itself a template reading a top-level fact. Real
# prints the INJECT_FACTS_AS_VARS block while it renders that loop source -
# Origin'd at the entry that named the fact - and then the next task's own
# when: block (live-verified against 2.21.6). include_vars' item render ran
# outside the loop-source registration the general looped-task path uses, so
# the read had no placeable Origin and the first block vanished.
describe "INJECT_FACTS_AS_VARS deprecation from a looped include_vars: item" do
  it "origins the item render at the with_items: entry, ahead of the next task's when:" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars")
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
    item_origin = depr_origin(playbook, "- \"{{ ansible_distribution_file_variety }}.yml\"", "\"")
    when_origin = depr_origin(playbook, "when: ansible_os_family | length > 0", "ansible_os_family")
    err.must_include("Origin: #{item_origin}\n")
    err.must_include("8         - \"{{ ansible_distribution_file_variety }}.yml\"")
    err.must_include("Origin: #{when_origin}\n")
    (err.index!("Origin: #{item_origin}") < err.index!("Origin: #{when_origin}")).must_equal(true)
  end

  it "origins a literal loop: item the same way (issue #2075)" do
    # Issue #2075, PowerDNS.pdns' "Include OS-specific variables": the same
    # looped include_vars: written with `loop:` instead of `with_items:`
    # printed NO block for its item. The dedicated include_vars: parser
    # recorded task.loop_items for a literal `loop:` list but never the
    # keyword, so the item render had no loop-source site and the fact read
    # stayed unplaceable (live-verified against 2.21.6: one block at the
    # entry that named the fact, ahead of the next task's when:).
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars-loop")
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
    item_origin = depr_origin(playbook, "- \"{{ ansible_distribution_file_variety }}.yml\"", "\"")
    when_origin = depr_origin(playbook, "when: ansible_os_family | length > 0", "ansible_os_family")
    err.must_include("Origin: #{item_origin}\n")
    err.must_include("Origin: #{when_origin}\n")
    (err.index!("Origin: #{item_origin}") < err.index!("Origin: #{when_origin}")).must_equal(true)
  end
end

# Issue #2075's other half: the dedicated include_tasks: parser skipped the
# same literal-keyword record for both loop: and with_items:, so a looped
# include_tasks: whose entry read a top-level fact printed no block while
# real prints one at that entry (live-verified against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a looped include_tasks: item" do
  it "origins each literal loop keyword's item render at its own entry" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-tasks")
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
    loop_origin = depr_origin(playbook, "- \"{{ ansible_distribution_file_variety }}\"", "\"")
    with_origin = depr_origin(playbook, "- \"{{ ansible_os_family }}\"", "\"")
    err.must_include("Origin: #{loop_origin}\n")
    err.must_include("Origin: #{with_origin}\n")
    (err.index!("Origin: #{loop_origin}") < err.index!("Origin: #{with_origin}")).must_equal(true)
  end
end

# Issue #1516, cchurch.uwsgi: the role's `set_fact` values read their facts
# only from an arm `and` short-circuits (`uwsgi_install != 'pkg' and
# (... ansible_os_family ...)` with uwsgi_install 'pkg'). jinja2 resolves
# every name a template loads as the frame opens, so real prints one block
# per value anyway (live-verified against ansible-core 2.21.6: origins at
# the value token each, first: then second:).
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
    first_origin = depr_origin(playbook, "first:", "\"")
    second_origin = depr_origin(playbook, "second:", "\"")
    err.must_include("Origin: #{first_origin}\n")
    err.must_include("Origin: #{second_origin}\n")
    (err.index!("Origin: #{first_origin}") < err.index!("Origin: #{second_origin}")).must_equal(true)
  end

  # The read order is the OUTER value's: real templates `os_packages`'
  # expression, whose frame-open resolution reads `ansible_pkg_mgr` before
  # the nested `inner_pkgs` leaf (which real keeps lazy and only renders
  # when the resulting list is consumed) is ever reached. Rendering that
  # leaf eagerly first attributed the block to the leaf's own line
  # (live-verified against 2.21.6: the outer value's token, not the leaf).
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
    err.must_include("Origin: #{depr_origin(playbook, "os_packages:", "\"")}\n")
    err.includes?("#{playbook}:#{File.read_lines(playbook).index! { |text| text.includes?("inner_pkgs:") } + 1}:").must_equal(false)
  end

  # Issue #1524, cchurch.uwsgi: `when: uwsgi_install != 'pkg' and
  # uwsgi_user_group.group | default('')` on a 'pkg' install. The clause's
  # frame-open resolution renders the String-valued `uwsgi_user_group`
  # declared as a template reading `ansible_pkg_mgr`, so real prints the
  # deprecation at THAT value's line even though the arm it sits in is the
  # one short-circuited away (live-verified against 2.21.6).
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
    err.must_include("Origin: #{depr_origin(playbook, "user_group:", "\"")}\n")
  end

  # The same frame-open read for an EXPRESSION's untaken arm (a ternary,
  # not a when: clause) - the renderer's expression path shares the rule
  # (live-verified against 2.21.6: one block at the value's line).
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
    err.must_include("Origin: #{depr_origin(playbook, "user_group:", "\"")}\n")
  end

  # 2.21 keeps CONTAINER values lazy, so a dict merely mentioned in an
  # unused arm renders none of its leaves and prints nothing - the
  # String-only render above must not reach into them (live-verified
  # against 2.21.6 with the same dict and string values side by side).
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

# Issue #1526, robertdebock.sudo_pair: its `Build sudo_pair` command task
# sets `environment: PATH: "{{ ansible_env.PATH }}:/usr/local/bin"`. Real
# templates the environment: keyword's dict leaves as tagged YAML scalars,
# so the top-level fact read warns with the Origin at THAT entry's own value
# token, even in check mode; this engine rendered the leaves with no
# templated-param site registered, so the read had no placeable Origin and
# the block vanished from the check run (byte-compared against
# ansible-core 2.21.6: one block per fact-reading entry, each at its own
# value token).
private def run_check_playbook(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-env")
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
    stderr.must_include("Origin: #{depr_origin(playbook, "PATH:", "\"")}\n")
    stderr.must_include("10         PATH: \"{{ ansible_env.PATH }}:/usr/local/bin\"\n")
    stderr.must_include(depr_caret_at(playbook, "PATH:", "\""))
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
    path_origin = depr_origin(playbook, "PATH:", "\"")
    home_origin = depr_origin(playbook, "HOME2:", "\"")
    stderr.must_include("Origin: #{path_origin}\n")
    stderr.must_include("Origin: #{home_origin}\n")
    (stderr.index!("Origin: #{path_origin}") < stderr.index!("Origin: #{home_origin}")).must_equal(true)
    stderr.includes?("While processing").must_equal(false)
  end

  # Issue #2249, lfit.python-install: the same keyword written on the
  # enclosing BLOCK reaches the child task as an inherited layer, and real
  # still origins the read at the block's own entry - the leaf it templated -
  # not at the child task that consumed the dict. The inherited layer was
  # rendered with no templated-param site, so this block vanished while the
  # task- and block-level `when:` reads still warned.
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
    stderr.must_include("Origin: #{depr_origin(playbook, "PATH:", "'")}\n")
    stderr.must_include("8         PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'\n")
    stderr.must_include(depr_caret_at(playbook, "PATH:", "'"))
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  # ...and the layer a PLAY writes warns the same way, at the play's own
  # token: real merges play > block > task environments before templating
  # them, so a play-level entry keeps its own position (live-verified
  # against 2.21.6, which reports playbook.yml:5:11 for the play below).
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
    stderr.must_include("Origin: #{depr_origin(playbook, "PATH:", "'")}\n")
    stderr.must_include("5     PATH: '/playlevel/bin:{{ ansible_env.PATH }}'\n")
    stderr.must_include(depr_caret_at(playbook, "PATH:", "'"))
  end
end

# This engine pre-renders a task-level `vars:` value to decide whether the
# undefined name its render consumed must keep the value raw, and the
# krikri-only probe used to display the fact reads it made - while real
# ansible never templates a value nothing consumes (issue #1573,
# vbotka.freebsd_ports' skipped debug task: its `msg:` block reads a role
# default that spells a top-level fact). The same value split across two
# tasks below - one skipped, one consuming - shows the block belongs to
# the consuming render only.
private def run_vars_probe_role_playbook(consume_fact : Bool) : {String, String}
  dir = PluginSpecHelper.tmp_path("inject-facts-probe")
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
    stderr.must_include("Origin: #{depr_origin(defaults, "fact_default:", "\"")}\n")
    stderr.must_include("2 fact_default: \"{{ ansible_distribution_major_version }}\"\n")
    stderr.must_include(depr_caret_at(defaults, "fact_default:", "\""))
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a fact read inside a loop item's mapping" do
  # Issue #1602, wasilak.centos-docker: a with_items: entry written as a
  # flow mapping puts the fact-naming template one level INSIDE the item,
  # where the loop source's `- ` element scan cannot see it - the read had
  # no placeable Origin and printed nothing. Real tags every stored YAML
  # scalar, so the block points at the leaf's own value token (the opening
  # quote), for a hostvars-mediated read exactly as for a bare fact name
  # (live-verified against 2.21.6).
  it "origins a hostvars read at the item's own leaf value token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "baseurl:", "'")}\n")
    stderr.must_include(" 9       - {\n")
    stderr.must_include("11           baseurl: 'https://example/{{ hostvars[inventory_hostname][\"ansible_distribution_major_version\"] }}/x'\n")
    stderr.must_include(depr_caret_at(playbook, "baseurl:", "'"))
    stderr.must_include("#{depr_origin_pos(playbook, "when: hostvars", "hostvars")}\n")
    stderr.must_include("13       when: hostvars[inventory_hostname][\"ansible_distribution\"] == \"CentOS\"\n")
    stderr.must_include(depr_caret_at(playbook, "when: hostvars", "hostvars"))
  end

  # Issue #3049, fpiesche.raspi_setup: a block-sequence loop source whose
  # mapping item names a fact in its inline first key's VALUE. Real tags that
  # value scalar, so the Origin is the value's first character, not the key
  # after `- ` (live-verified against 2.21.6).
  it "origins a block mapping item's inline value token" do
    stderr, playbook = run_playbook(<<-PLAYBOOK)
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
    stderr.must_include("#{depr_origin_pos(playbook, "- name: net.ipv6.conf.{{ network_interface", "net.ipv6")}\n")
    stderr.must_include(" 9         - name: net.ipv6.conf.all.disable_ipv6\n")
    stderr.must_include("11         - name: net.ipv6.conf.{{ network_interface | default(ansible_default_ipv4.interface) }}.disable_ipv6\n")
    stderr.must_include(depr_caret_at(playbook, "- name: net.ipv6.conf.{{ network_interface", "net.ipv6"))
  end
end

# Issue #1773 (Anthony25.letsencrypt, round 29925788): under --check a
# looped command module skips every item, and real still templates (and
# labels) those items exactly as in a real run - the skip comes from the
# module's own check-mode gate, after arg finalization. Real therefore
# prints the loop source's block, the args' block and the item label's
# "While processing 'item'" block, all ahead of the skipping line. Krikri's
# loop display printed the skipped item's line without flushing the
# per-item capture window that the executed-item display path flushes, so
# only the loop-source block survived.
describe "INJECT_FACTS_AS_VARS deprecation from a check-mode-skipped loop item" do
  private def run_check_loop_playbook(playbook_text : String) : {String, String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-check")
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
    stderr.must_include("Origin: #{depr_origin(playbook, "- \"{{ ansible_fqdn }}\"", "\"")}\n")
    stderr.must_include("Origin: #{depr_origin(playbook, "command:", "\"")}\n")
    stderr.must_include("9       command: \"echo {{ item }} {{ ansible_domain }}\"\n")
    stderr.must_include(depr_caret_at(playbook, "command:", "\""))
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.must_include("Origin: <unknown>\n\nitem\n")
  end
end

# A role's defaults can hold a dict whose leaves each read a different
# top-level fact, and its vars/main.yml can consume that dict through
# combine(). Real evaluates assert:'s `that:` in one templating operation,
# whose audit context keeps only the FIRST fact access - so the whole dict
# prints ONE block, at the earliest fact-naming leaf (suzuki-shunsuke
# .consul_config's `consul_default_config`, issue #1827, live-verified
# against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a container value read in assert's that:" do
  it "prints one block at the first fact-naming leaf of the container" do
    dir = PluginSpecHelper.tmp_path("inject-facts-dict-assert")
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
    stderr.must_include("Origin: #{depr_origin(File.join(role, "defaults", "main.yml"), "node_name:", "\"")}")
    stderr.includes?(depr_origin_pos(File.join(role, "defaults", "main.yml"), "bind_addr:", "\"")).must_equal(false)
  end
end

# Issue #2149, wcm_io_devops.aem_dispatcher: `tarball_name.yml` builds a list
# whose leaf is a CONDITIONAL handing the fact through
# (`{{ ansible_architecture if ... else ansible_architecture | ... }}`) and
# then rewrites it from itself (`tokens: "{{ tokens + [token] }}"`). Real
# tags the fact's own object, which the taken arm returns as-is and the list
# `+` hands through, so every later template reading the name trips the
# block again - one per write (live-verified against 2.21.6: origins at the
# list leaf's own value token, the self-referencing rewrite and the join).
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
    leaf_origin = depr_origin(playbook, "- \"{{ ansible_system | lower }}\"", "\"")
    rewrite_origin = depr_origin(playbook, "tokens: \"{{ tokens +", "\"")
    tarball_origin = depr_origin(playbook, "tarball:", "\"")
    err.must_include("Origin: #{leaf_origin}\n")
    err.must_include("Origin: #{rewrite_origin}\n")
    err.must_include("Origin: #{tarball_origin}\n")
    (err.index!("Origin: #{rewrite_origin}") < err.index!("Origin: #{tarball_origin}")).must_equal(true)
  end

  # The other half of the same rule: only the ARM THAT RAN hands its object
  # back, and only a leaf a write actually carried keeps the tag. A
  # conditional whose taken arm is a literal prints nothing at its later
  # read, and a chain started from an untagged list stays silent however
  # often it is rewritten from itself (live-verified against 2.21.6).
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
    err.must_include("Origin: #{depr_origin(playbook, "- \"{{ 'literal' if true else ansible_system }}\"", "\"")}\n")
  end
end

# A whole-condition `is defined` test is answered leniently here, but real
# answers it by TEMPLATING the name it tests - so an included vars file's
# value that reads a top-level fact warns at the VALUE's own declaration,
# once per clause that resolves it (issue #2162:
# andrewrothstein.pkg-upgrade's vars/RedHat.yml defines
# pkg_upgrade_update_cmd and pkg_upgrade_upgrade_cmd, both subscripting a
# dict with `ansible_distribution_major_version`, and the role gates one
# task on each - real 2.21.6, live-verified, prints a block at each value
# where krikri printed neither).
describe "INJECT_FACTS_AS_VARS deprecation from an is-defined test on a fact-reading value" do
  it "warns at each value's own declaration" do
    dir = PluginSpecHelper.tmp_path("inject-facts-defined-value")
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
    err.must_include("Origin: #{depr_origin(vars_file, "pkg_update_cmd:", "'")}\n")
    err.must_include("Origin: #{depr_origin(vars_file, "pkg_upgrade_cmd:", "'")}\n")
  end
end

# `lookup('first_found', <var>)` renders the candidate leaves of that
# variable itself - a task argument is a strict span, so the container
# reaches the lookup with every nested `{{ }}` still in place. Real tags
# those leaves with their own declarations, so a fact named in one warns
# there rather than at the argument holding the lookup (issue #2162:
# l3d.ntp's `file: "{{ lookup('first_found', ntp__vars) }}"` over
# `files: ["{{ ansible_os_family }}.yml", 'fallback.yml']`, live-verified
# against 2.21.6, reports the list item's column where krikri printed no
# block at all).
describe "INJECT_FACTS_AS_VARS deprecation from a first_found lookup's params variable" do
  it "warns at the candidate leaf's own declaration" do
    dir = PluginSpecHelper.tmp_path("inject-facts-ff-params")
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
    err.must_include("Origin: #{depr_origin(vars_file, "- \"{{ ansible_system }}.yml\"", "\"")}\n")
  end
end

# Issue #2177, riemers.ansible-gitlab-runner: a looped include_tasks: whose
# `vars:` value reads the loop item, where that item's leaf is a top-level
# fact's own value. Real tags the item's leaf while it builds the loop
# items (the leaf's declaration) AND re-trips the block at the include's
# `vars:` value token when a task the include loaded consumes the value -
# that task's own render of the inherited value is the templating
# operation. The second block was missing: the include's readings were
# dropped when the loaded task's render of the (already resolved) value
# read nothing. Byte-compared against ansible-core 2.21.6.
describe "INJECT_FACTS_AS_VARS deprecation from a looped include's vars: value" do
  it "warns at the include's vars: token when a loaded task consumes the value" do
    dir = PluginSpecHelper.tmp_path("inject-facts-include-vars")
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
    err.must_include("Origin: #{depr_origin(defaults, "- name:", "\"")}\n")
    # Then the include's `vars:` value token, when a loaded task reads it.
    err.must_include("Origin: #{depr_origin(tasks, "runner_name:", "\"")}\n")
  end
end

# Issue #2183, riemers.ansible-gitlab-runner: the role's looped
# include_tasks: whose `when:` reads only a SIBLING of the item's tagged
# `name` leaf. Real keeps a loop item's members unrendered until an access
# reaches them, so `runner.token is defined` never runs the tagged leaf's
# template and prints no block at the when: token; the item skips, so
# nothing consumes the include's `vars:` value either. krikri charged every
# read of the loop variable with the tag and printed a block at the when:
# clause (byte-compared against ansible-core 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a tagged loop item's sibling" do
  it "stays silent at a when: that reads only a sibling of the tagged leaf" do
    dir = PluginSpecHelper.tmp_path("inject-facts-sibling")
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
    # The item leaf's own declaration and the skipped item's loop_var
    # label - never the when: clause, whose read renders no member.
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    err.must_include("Origin: #{depr_origin(defaults, "- name:", "\"")}\n")
    err.includes?("runner.token is defined").must_equal(false)
  end

  it "prints no block at a task param that reads only a sibling" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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

    # The item's own leaf declaration plus real's "While processing 'item'"
    # label form - never the msg: token.
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    stderr.must_include("While processing 'item'")
    stderr.includes?("msg: \"{{ item.shell }}\"").must_equal(false)
  end
end

# Issue #2283, adfinis-sygroup.icinga2_agent: one role-defaults dict whose two
# leaves each read a fact, templated into two params of the SAME task. Real
# renders a container member lazily, at the access that reaches it, so the two
# params are two templating operations and each warns for its own leaf; krikri
# rendered the container whole while the first param resolved, and the second
# param's read of the prepared value warned for nothing (byte-compared against
# ansible-core 2.21.6, which prints the later leaf's block first as it renders
# the args).
describe "INJECT_FACTS_AS_VARS deprecation from a cached container's second leaf" do
  it "warns at each param's own leaf of one defaults dict" do
    dir = PluginSpecHelper.tmp_path("inject-facts-cached-leaf")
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
    err.must_include("Origin: #{depr_origin(defaults, "suites:", "icinga-")}\n")
    err.must_include("Origin: #{depr_origin(defaults, "uris:", "http://")}\n")
  end
end

# ansible-core echoes the loop item back into every per-item result under the
# loop variable's name, and a deprecated fact's VALUE keeps its deprecate tag
# through that echo. A later templating operation reading the registered
# aggregate therefore trips the block again, Origin'd at the value being
# templated (the reading site), not at the item's declaration - so
# diodonfrost.p10k's `loop: "{{ p10k_users_register.results }}"` over a
# `["{{ ansible_user_id }}"]` default printed a block krikri never emitted
# (issue #2296, live-verified against 2.21.6).
describe "INJECT_FACTS_AS_VARS deprecation from a registered loop result" do
  # The seed loop's own blocks: the default's fact read, the item read at the
  # debug param, and the one ansible prints while labelling the item.
  SEED_BLOCKS = 3

  it "warns at the loop of a task iterating the aggregate the item was echoed into" do
    err, _playbook = run_playbook(<<-PLAYBOOK)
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
    err, _playbook = run_playbook(<<-PLAYBOOK)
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

  # A `with_items:` source renders its terms inside the lookup invocation,
  # which carries no source position at all: the block real prints for a
  # tagged aggregate loses the keyword's Origin and takes the
  # `While processing 'invoke_lookup()'` headline over a constant
  # `Origin: <unknown>`. That constant is what real's own display
  # de-duplication keys on, so the run prints it once however many
  # `with_items:` sources reach a tagged aggregate (issue #2376,
  # galaxyproject.pulsar, live-verified against 2.21.6).
  it "warns once, unplaced, for a with_items: source over the aggregate" do
    err, _playbook = run_playbook(<<-PLAYBOOK)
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
    # Neither `with_items:` keyword line is the block's Origin - the
    # invocation has no position to name.
    err.wont_include("with_items: \"{{ seed.results }}\"\n            ^")
  end

  # ansible labels a loop item after it ran, by templating
  # `loop_control.label` as its own operation against a context holding the
  # item's still-tagged members - so a label reaching the echoed member warns
  # at the label's value token, while one reading a sibling does not (issue
  # #2376, live-verified against 2.21.6).
  it "warns at the label only when it reaches the echoed tagged member" do
    err, playbook = run_playbook(<<-PLAYBOOK)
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

    err.must_include("label: \"{{ item.item }}\"\n" + depr_caret_at(playbook, "label: \"{{ item.item }}\"", "\""))
    err.wont_include("label: \"{{ item.changed }}\"")
    # The reaching label is the second consumer's one block, on top of the
    # seed's three and the `with_items:` source's unplaced one.
    err.scan(/^Origin: /m).size.must_equal(SEED_BLOCKS + 2)
  end

  # The same label read, over the BATCHED loop path. Real records the label
  # while it records the item's result, so the read lands in that item's own
  # `deprecations` list and not only on the console - krikri's batched path
  # ran the whole loop in one round trip and filed the read nowhere, leaving
  # a registered result's list empty where real's carried the entry (issue
  # #2376: galaxyproject.pulsar's `Get group names` loop over the registered
  # aggregate, whose failed items showed one deprecation fewer than real's on
  # the SSH round). A task-level `connection: ssh` is what reaches the batched
  # path from a localhost play (loop_batch_eligible? excludes local
  # connections) - debug: is an action plugin, so no connection is opened -
  # and the play still gathers real facts locally, which is what tags the
  # item in the first place.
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

    out = stdout
    out.wont_include("\"NONE\"")
    err = stderr
    err.must_include("label: \"{{ item.item }}\"\n" + depr_caret_at(_playbook, "label: \"{{ item.item }}\"", "\""))
    # Real's shape for that item: exactly the label's own block.
    out.scan(/"msg": "INJECT_FACTS_AS_VARS default/).size.must_equal(1)
  end
end

# PlayContext templates the remote_user: keyword as its own operation, ahead
# of become:/become_user:, and a BLOCK-level one reaches every child task.
# krikri copied the raw text into the connection vars and rendered it with no
# templating site, which dropped the block (and never inherited a block-level
# remote_user: at all) - issue #2376: galaxyproject.pulsar's block-level
# `remote_user: "{{ pulsar_remote_users.root | default(__pulsar_remote_user) }}"`,
# live-verified against 2.21.6.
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
    remote_origin = depr_origin(playbook, "remote_user:", "\"")
    become_origin = depr_origin(playbook, "become_user:", "\"")
    err.must_include("Origin: #{remote_origin}\n")
    err.must_include("14       remote_user: \"{{ nobody_here.root | default(remote) }}\"\n" + depr_caret_at(playbook, "remote_user:", "\""))
    err.must_include("Origin: #{become_origin}\n")
    # PlayContext's field order renders remote_user: first, so its block
    # leads the become_user: one for a task naming a value in both.
    (err.index!("Origin: #{remote_origin}\n") <
      err.index!("Origin: #{become_origin}\n")).must_equal(true)
  end

  # A host VARIABLE naming the connection user is the one case where real
  # does not render the keyword in PlayContext's early pass: its
  # magic-variable mapping overwrites remote_user with that variable's value
  # first, so the keyword's own template is only rendered by the task's
  # post-validate - after become:/become_user: and directly ahead of the
  # args (issue #2376's SSH round, whose inventory carried
  # `ansible_user=root`: galaxyproject.pulsar's block-level keyword printed
  # its block after become_user:'s, live-verified against 2.21.6).
  it "prints it after the become_user: one when the inventory names the user" do
    dir = PluginSpecHelper.tmp_path("inject-facts-remote-user-var")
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
    remote_origin = depr_origin(playbook, "remote_user:", "\"")
    become_origin = depr_origin(playbook, "become_user:", "\"")
    err.must_include("Origin: #{remote_origin}\n")
    err.must_include("Origin: #{become_origin}\n")
    (err.index!("Origin: #{become_origin}\n") <
      err.index!("Origin: #{remote_origin}\n")).must_equal(true)
  end
end

# A failed result reaches the console as its captured deprecation blocks and
# THEN the exception detail it carries: real's callback replays the
# DeferredWarningContext's entries before the [ERROR] chain of the same
# result, so a task whose args fail to finalize after reading a top-level
# fact prints that block ahead of the chain, never after it (live-verified
# vs 2.21.6 with galaxyproject.pulsar, issue #2376: the loop's label block
# came out below the chain krikri had already printed).
describe "INJECT_FACTS_AS_VARS ahead of a task-arg finalization [ERROR] chain" do
  it "prints a solo task's block before the chain" do
    transcript, _playbook = run_playbook_merged(<<-PLAYBOOK)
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
    transcript, _playbook = run_playbook_merged(File.read(case_playbook))

    label_block = transcript.index!("label: \"{{ item.item }}\"")
    chain = transcript.index!(
      "[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.getent'")
    (label_block < chain).must_equal(true)
  end

  # jinja2 hoists one `resolve()` per name a template's root frame loads
  # above every output node, so a value whose render DIES on an undefined
  # name still read the names after it - the fact read's block prints
  # ahead of the failure even though no output node reached it (issue
  # #2452; live-verified vs 2.21.6 on this exact msg:).
  it "prints the block for a fact read past the undefined name that aborts the render" do
    transcript, playbook = run_playbook_merged(<<-PLAYBOOK)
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
    transcript.must_match(/INJECT_FACTS_AS_VARS.*\nOrigin: .*#{Regex.escape(depr_origin_pos(playbook, "msg:", "\""))}\n/)
    (transcript.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS") <
      transcript.index!("[ERROR]: Task failed: Finalization of task args")).must_equal(true)
  end
end

# Issue #2384, stylers.ansible-gitlab-runner: real resolves a loop item's
# label while it DISPLAYS that item's result, so a pre-keyword skip whose
# own export crashes (a `no_log:` copying the omit sentinel, see
# ResultDisplay.skip_result_displayed?) never gets labelled - and the
# INJECT_FACTS_AS_VARS block the label read would have tripped does not
# appear either. The role's looped include iterates a default runner list
# whose `name:` is `{{ ansible_hostname }}` under exactly that no_log.
# Live-verified against 2.21.6: without the omit no_log the label block
# prints, with it only the dispatch warnings do.
describe "INJECT_FACTS_AS_VARS deprecation from a skipped loop's item label" do
  it "drops the item-label block when the skip's export dies" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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

    # Only the loop source's own render warns; the label's block rides a
    # display real never reaches.
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include("Callback dispatch 'v2_runner_item_on_skipped' failed")
    stderr.includes?("While processing 'item'").must_equal(false)
  end

  it "keeps the item-label block when the same no_log resolves false" do
    stderr, _playbook = run_playbook(<<-PLAYBOOK)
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

    # The loop source's block and the label's - a displayed skip is
    # labelled, so its block prints (as the no-no_log cases above show).
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': INJECT_FACTS_AS_VARS")
    stderr.wont_include("Callback dispatch")
  end
end

# A filter chain over a role default (`with_items: "{{ directive |
# dict2items }}"`) hands real the container's leaves to build the filter's
# input, so a top-level fact inside one of them warns at THAT leaf's own
# declaration. krikri's read-path walk only reached a filter's OPERANDS one
# level deep, and no preparing value covered the container while the filter
# chain rendered it, so entercloudsuite.ansible_cfssl's
# `certificate_directive` loop printed no block at all (issue #2430,
# live-verified against 2.21.6: one block at the `path:` leaf, and none for
# the same container through `| to_json`/`| combine({})`, whose result no
# longer holds the members).
describe "INJECT_FACTS_AS_VARS deprecation from a filter chain over a role default" do
  private def run_dict2items_role_playbook(tasks : String) : {String, String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-filter-chain")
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
    {stdout.to_s, stderr.to_s, defaults}
  end

  it "warns at the leaf a dict2items loop source renders" do
    stdout, stderr, defaults_file = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Show vars directive
        debug:
          var: item
        with_items: "{{ directive | dict2items }}"
      YAML

    stdout.must_include("ok: [localhost]")
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include(depr_origin(defaults_file, "path: \"/etc/ssl/node/{{ ansible_hostname }}\"", "\""))
    stderr.must_include(%(path: "/etc/ssl/node/{{ ansible_hostname }}"))
  end

  it "warns at a combine result's fact-reading nested leaf" do
    # Issue #2988: jaredledvina.sensu_go_ansible's defaults dict nests its
    # fact-reading repo lines under repos.apt.deb, and the set_fact combine
    # that consumes the whole dict makes real finalize every nested leaf.
    stdout, stderr, defaults_file = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Merge the directive
        set_fact:
          merged: "{{ directive | combine({}, recursive=True) }}"
      YAML

    stdout.must_include("ok: [localhost]")
    stderr.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    stderr.must_include(depr_origin(defaults_file, "path: \"/etc/ssl/node/{{ ansible_hostname }}\"", "\""))
    stderr.must_include(%(path: "/etc/ssl/node/{{ ansible_hostname }}"))
  end

  it "stays silent for a chain whose result drops the container's members" do
    _stdout, stderr, _defaults_file = run_dict2items_role_playbook(<<-YAML)
      ---
      - name: Serialize the directive
        debug:
          msg: "{{ directive | to_json }}"
      YAML

    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end
end

# issue #2438: entercloudsuite.ansible_cfssl loops a role default through
# `dict2items` and reads every item. Real remembers which ITEM read a fact
# (the deprecated fact's own value rides that item), so the blocks a reading
# item raises display at THAT item's line - after the earlier, non-reading
# items printed theirs. The one block the loop SOURCE render made stays
# pinned at the earliest fact-naming leaf, whichever shape that leaf has.
describe "INJECT_FACTS_AS_VARS for a dict2items loop whose items carry a fact value" do
  private def run_tagged_item_role_transcript : {String, String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-dict2items-item")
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
    {File.read(transcript), File.join(role, "defaults", "main.yml"), File.join(role, "tasks", "main.yml")}
  end

  it "prints the source's block first and the reading item's own at its line" do
    transcript, defaults_file, tasks_file = run_tagged_item_role_transcript
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(3)
    source_origin = depr_origin(defaults_file, "host:", "\"")
    transcript.must_include(source_origin)
    transcript.must_include("While processing 'item'")
    transcript.must_include("tasks/main.yml:#{File.read_lines(tasks_file).index! { |text| text.includes?("var: item") } + 1}:")

    source_leaf = transcript.index!(source_origin)
    plain_item = transcript.index!("'key': 'plain'")
    while_processing = transcript.index!("While processing 'item'")
    tagged_item = transcript.index!("'key': 'tagged'")
    (source_leaf < plain_item).must_equal(true)
    (plain_item < while_processing).must_equal(true)
    (while_processing < tagged_item).must_equal(true)
  end
end

# PeterMosmans.apache2's "Harden Apache security configuration" loop sits
# inside a block whose own `when:` is false, so nothing but the per-item
# LABEL ever rendered its items - and templating a label re-reads them,
# which trips the fact one item spells out (issue #2451). The skipped-block
# printer was the only label renderer that asked nothing; every other one
# already went through TaskExecutor#emit_loop_item_label_fact_deprecation,
# which now decides the "does this item carry a tag at all" verdict itself.
describe "INJECT_FACTS_AS_VARS deprecation from a skipped block's loop item label" do
  private def run_skipped_block_loop_transcript(item_value : String) : {String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-block-label")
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
    {File.read(transcript), File.join(role, "defaults", "main.yml")}
  end

  it "prints the item-label block between the skipped item lines" do
    transcript, defaults_file = run_skipped_block_loop_transcript("{{ ansible_hostname }}")
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    transcript.must_include("defaults/main.yml:#{File.read_lines(defaults_file).index! { |text| text.includes?("value: \"{{ ansible_hostname }}\"") } + 1}:")
    transcript.must_include("While processing 'item'")

    plain_item = transcript.index!("(item={'name': 'Header set X-Content-Type-Options:'").not_nil!
    while_processing = transcript.index!("While processing 'item'").not_nil!
    tagged_item = transcript.index!("(item={'name': 'ServerName'").not_nil!
    (plain_item < while_processing).must_equal(true)
    (while_processing < tagged_item).must_equal(true)
  end

  it "stays silent when no item carries a fact-reading member" do
    transcript, _defaults_file = run_skipped_block_loop_transcript("Prod")
    transcript.scan(/INJECT_FACTS_AS_VARS default to `True`/).empty?.must_equal(true)
  end
end

# A skipped LOOPED task still renders its items: real labels every item of the
# skip display, and templating the source's container walks whatever fact reads
# its leaves hold. That render is part of the loop keyword's own templating
# operation, whose shared deprecate tag keeps only the FIRST fact access, so a
# list of dicts whose dozen leaves each read a fact prints ONE block - not one
# per leaf at each leaf's declaration (issue #2477: adfinis.bareos_repository's
# bareos_repository_list, whose second skipped loop replayed the reads the
# first one cached). Live-verified against 2.21.6.
describe "INJECT_FACTS_AS_VARS deprecation from a skipped loop's item render" do
  private def run_skipped_loop_item_render_transcript : {String, String, String}
    dir = PluginSpecHelper.tmp_path("inject-facts-skipped-loop-render")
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
    {stderr.to_s, File.join(role, "vars", "main.yml"), File.join(role, "tasks", "main.yml")}
  end

  it "keeps one block per templating operation for each skipped loop" do
    err, vars_file, tasks_file = run_skipped_loop_item_render_transcript
    # probe_url's own declaration, then each task's own when: clause. Neither
    # skipped loop adds a block for the dict leaves its item render walked.
    err.scan(/^Origin: /m).size.must_equal(3)
    err.must_include(depr_origin(vars_file, "probe_url: \"{{ _probe_url", "\""))
    err.must_include(depr_origin(tasks_file, "- ansible_pkg_mgr == \"no-such-pkg-mgr\"", "ansible_pkg_mgr"))
    task_lines = File.read_lines(tasks_file)
    second_when = task_lines.each_index.select { |idx| task_lines[idx].includes?("- ansible_pkg_mgr ==") }.to_a[1]
    err.must_include("#{tasks_file}:#{second_when + 1}:#{task_lines[second_when].index!("ansible_pkg_mgr") + 1}")
    err.wont_include("vars/main.yml:#{File.read_lines(vars_file).index! { |text| text.includes?("default:") } + 1}:")
    err.wont_include("vars/main.yml:#{File.read_lines(vars_file).index! { |text| text.includes?("Other:") } + 1}:")
  end
end

# ansible stores the OBJECT a set_fact: value template produced, so a fact read
# that landed in one of its members stays tagged and EVERY later templating
# operation reaching that member warns again - a with_<lookup>: source's own
# invocation (unplaced), a when: clause that subscripts it (at the clause's
# value token), the template file that renders it, and the per-item label
# (live-verified against 2.21.6, issue #2451: apham0001.pure_ftpd's
# `set_fact: pureftpd_config_compiled`, whose MaxClientsPerIP member is a
# template reading ansible_processor_cores). The one decision lives in
# VarSubstitutor#stored_tagged_value_paths and the one emitter in
# VarSubstitutor#emit_stored_tagged_value_read_deprecation; these specs pin the
# call sites routed through them.
describe "INJECT_FACTS_AS_VARS deprecation from a set_fact's stored tagged value" do
  # The set_fact write's own block, at the value it rendered.
  WRITE_BLOCKS = 1

  it "warns at each read that reaches the stored tagged member" do
    err, _playbook = run_playbook(<<-PLAYBOOK)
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
    err, playbook = run_playbook(<<-PLAYBOOK)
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
    err.must_include(depr_caret_at(playbook, "when: compiled[item] is not defined", "compiled"))
  end
end

# Issue #2526 (aalaesar.backup_nextcloud, check mode): ansible-core 2.19's
# marker defers each output node's error to the template's finalization, so a
# `{{ }}` span that RAISES does not stop the ones after it from being read -
# a role vars value whose earlier span dies on a filter (`|from_json` over the
# empty stdout a check-mode-skipped `command:` registered) still tripped the
# block for the `{{ ansible_date_time... }}` span that follows it. This engine
# substitutes span by span and stops at the first failure, so a failed render
# replays the whole template's root-frame reads - which used to happen only on
# the paths `substitute` itself ran, not on the strict-undefined probe that
# re-renders a variable's own stored value.
describe "INJECT_FACTS_AS_VARS deprecation from a span after one that failed" do
  it "prints the block for the later span's fact read, Origin'd at the vars file" do
    dir = PluginSpecHelper.tmp_path("inject-facts-aborted")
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
    # The block is Origin'd at `nc_archive_name`'s own declaration, whose
    # value is the template that reads the fact - not at the task param that
    # merely used the variable.
    vars_file = File.join(dir, "vars_main.yml")
    err.must_include(depr_origin(vars_file, "nc_archive_name: >-", ">-"))
    err.must_include("2 nc_archive_name: >-")
    err.must_include(depr_caret_at(vars_file, "nc_archive_name: >-", ">-"))
    err.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    # The failing span's own error is still the task's failure - the replayed
    # read must not swallow it.
    stdout.to_s.must_include("The filter plugin 'ansible.builtin.from_json' failed: Expecting value: line 1 column 1 (char 0)")
  end
end

# A list-of-dicts loop source handed to a filter (`users | flatten(1)`,
# `users | list`): ansible renders the fact-bearing leaf at its declaration
# and keeps the tag on the resolved item member, so each later read of that
# member (`owner:`, `group:`, `loop_control.loop_var`) prints its own block
# (live-verified against 2.21.6, issue #3018).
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
    err, playbook = run_playbook(filtered_loop_playbook("{{ users | flatten(1) }}"))
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    err.must_include(depr_origin(playbook, "- user:", "\""))
    err.must_include(depr_origin(playbook, "owner:", "\""))
    err.must_include(depr_origin(playbook, "group:", "\""))
    err.must_include(depr_origin(playbook, "loop_var: u", "u"))
  end

  it "keeps the declaration block and every item-member read for list" do
    err, playbook = run_playbook(filtered_loop_playbook("{{ users | list }}"))
    err.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(4)
    err.must_include(depr_origin(playbook, "- user:", "\""))
    err.must_include(depr_origin(playbook, "owner:", "\""))
    err.must_include(depr_origin(playbook, "group:", "\""))
    err.must_include(depr_origin(playbook, "loop_var: u", "u"))
  end
end
