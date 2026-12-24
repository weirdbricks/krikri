require "../minitest_helper"

require "socket"

# ansible-core 2.21 deprecates reading a gathered fact's top-level
# `ansible_`-prefixed spelling (INJECT_FACTS_AS_VARS defaulting to True).
# Expected shapes were verified against real ansible-core 2.21.6: an
# Origin is the value token with two context lines above it and a caret
# under that column, and one warning prints per distinct Origin per run
# (two children evaluating the same inherited block condition warn once).
# Issue #957.
private PROJECT_ROOT            = File.expand_path("../..", __DIR__)
private BINARY                  = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private FACT_DEPRECATION_TEXT   = "INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24."
private FACT_DEPRECATION_MSG    = "INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change."
private FACT_DEPRECATION_HEADER = "[DEPRECATION WARNING]: #{FACT_DEPRECATION_TEXT}\n"
private FACT_VALUE_CACHE        = Hash(String, String).new
private FACT_VALUE_MUTEX        = Mutex.new

private def run(playbook_text : String) : {String, String}
  stdout, stderr, _dir = run_files({"play.yml" => playbook_text})
  {stdout, stderr}
end

# Writes *files* (playbook text keyed by path relative to a fresh scratch
# dir, roles included; the playbook itself is always "play.yml") and runs
# the binary there. Returns the scratch dir too, so a spec can assert the
# absolute Origins the engine prints. *args* extra flags go before the
# playbook path; *inventory* overrides the default `localhost,`.
private def run_files(files : Hash(String, String), args : Array(String) = [] of String, inventory : String = "localhost,") : {String, String, String}
  dir = PluginSpecHelper.tmp_path("fact-deprecation-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  files.each do |relative, content|
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", inventory] + args + [File.join(dir, "play.yml")], output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s, dir}
end

# Reads one gathered fact's value off the local host, so a spec can name the
# vars file an `include_vars: "{{ ansible_os_family }}.yml"` fixture needs
# without hard-coding this machine's OS. Memoized across specs.
private def fact_value(name : String) : String
  FACT_VALUE_MUTEX.synchronize do
    FACT_VALUE_CACHE[name] ||= begin
      stdout, _stderr = run(<<-PLAYBOOK)
        - hosts: localhost
          connection: local
          gather_facts: true
          tasks:
            - name: read fact
              debug:
                msg: "{{ #{name} }}"
        PLAYBOOK

      stdout.match!(/"msg": "([^"]+)"/)[1]
    end
  end
end

# Count INJECT_FACTS_AS_VARS deprecation blocks in *output*.
private def fact_deprecation_count(output : String) : Int32
  output.scan(/DEPRECATION WARNING\]: #{Regex.escape(FACT_DEPRECATION_TEXT)}/).size
end

# Shared role fixture for the dict-iteration specs.
private def dict_iteration_files(template : String) : Hash(String, String)
  {
    "play.yml" => <<-PLAYBOOK,
    - hosts: localhost
      connection: local
      gather_facts: true
      roles:
        - r
    PLAYBOOK
    "roles/r/defaults/main.yml" => <<-YAML,
    ---
    role_task:
      data:
        http_bind_address: "{{ ansible_default_ipv4.address | default('0.0.0.0') }}:9000"
    YAML
    "roles/r/tasks/main.yml" => <<-YAML,
    ---
    - name: configure graylog_config
      ansible.builtin.template:
        src: conf.j2
        dest: "{{ playbook_dir }}/out.txt"
    YAML
    "roles/r/templates/conf.j2" => template,
  }
end

# Shared deps role fixture for the local become_user specs; *child_when*
# gates the child task.
private def deps_role_files(child_when : String) : Hash(String, String)
  {
    "play.yml" => <<-PLAYBOOK,
    - hosts: localhost
      connection: local
      gather_facts: true
      roles:
        - deps
    PLAYBOOK
    "roles/deps/defaults/main.yml" => <<-YAML,
    ---
    deps_priv_esc: True
    deps_priv_esc_user: '{{ (ansible_os_family == "Windows") | ternary("System", "root") }}'
    YAML
    "roles/deps/tasks/main.yml" => <<-YAML,
    ---
    - name: install unarchive deps
      become: '{{ deps_priv_esc }}'
      become_user: '{{ deps_priv_esc_user }}'
      block:
        - name: install OS packages
          when: #{child_when}
          ansible.builtin.debug:
            msg: hi
    YAML
  }
end

describe "INJECT_FACTS_AS_VARS deprecation" do
  it "attributes a task's when: clause read to the clause value token" do
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: debian only
            debug:
              msg: hi
            when: ansible_os_family == 'Debian'
      PLAYBOOK

    stdout.must_match(/TASK \[debian only\]/)
    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    # The Origin block: the when: VALUE token - `ansible_os_family` starts
    # at column 13 of line 8 - with the two context lines above it and the
    # caret under that column.
    stderr.must_include("Origin: ")
    stderr.must_include(":8:13\n")
    stderr.must_include("6       debug:\n")
    stderr.must_include("7         msg: hi\n")
    stderr.must_include("8       when: ansible_os_family == 'Debian'\n")
    stderr.must_include("              ^ column 13")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "attributes a meta dependency's when: read to the dependency entry" do
    # Issue #1251, cmusei.fixbuf: the dependency entry's own `when:` is
    # merged onto EVERY task of the dependency, but real tags the clause
    # value itself, so all those evaluations report the DECLARING entry
    # (deduplicated into one block) - not the dependency task each
    # evaluation happened on. Both merged shapes are covered: a task with
    # an own scalar when: (joined into one string) and one with an own
    # when: list (the role clause is prepended as its first item).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - role: parent
      PLAYBOOK
      "roles/parent/meta/main.yml" => <<-META,
      ---
      dependencies:
        - role: dep
          when: ansible_os_family == 'NoSuchFamily'
      META
      "roles/parent/tasks/main.yml" => <<-TASKS,
      - name: parent task
        debug:
          msg: parent
      TASKS
      "roles/dep/tasks/main.yml" => <<-TASKS,
      - name: dep scalar when
        debug:
          msg: one
        when: 1 == 1
      - name: dep list when
        debug:
          msg: two
        when:
          - 1 == 1
      - name: dep no own when
        debug:
          msg: three
      TASKS
    })

    stdout.must_include("TASK [dep : dep scalar when]")
    stdout.must_include("TASK [dep : dep list when]")
    stdout.must_include("TASK [dep : dep no own when]")
    stderr.must_include("Origin: #{File.join(dir, "roles", "parent", "meta", "main.yml")}:4:11\n")
    stderr.must_include("2 dependencies:\n")
    stderr.must_include("3   - role: dep\n")
    stderr.must_include("4     when: ansible_os_family == 'NoSuchFamily'\n")
    stderr.must_include("^ column 11")
    stderr.wont_include("roles/dep/tasks/main.yml:")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns once per distinct block when: Origin" do
    # The role that reported this gates a whole `block:` - so the clause is
    # the BLOCK's, evaluated by each of its children (or re-evaluated by
    # the skip path for a block that does not run). Real prints one
    # warning per distinct Origin, though both children of the RedHat
    # block resolve the same inherited condition.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - block:
              - name: redhat one
                debug:
                  msg: rh1
              - name: redhat two
                debug:
                  msg: rh2
            when: ansible_os_family == 'RedHat'
          - block:
              - name: debian one
                debug:
                  msg: deb1
            when: ansible_os_family == 'Debian'
      PLAYBOOK

    stdout.must_include("TASK [redhat one]")
    stdout.must_include("TASK [redhat two]")
    stdout.must_include("TASK [debian one]")
    stderr.must_include("Origin: ")
    stderr.must_include(":12:13\n")
    stderr.must_include("10           debug:\n")
    stderr.must_include("12       when: ansible_os_family == 'RedHat'\n")
    stderr.must_include(":17:13\n")
    stderr.must_include("17       when: ansible_os_family == 'Debian'\n")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.scan(/:12:13/).size.must_equal(1)
    stderr.scan(/:17:13/).size.must_equal(1)
    # In the blocks' own order, the way ansible interleaves them with the
    # task output.
    (stderr.index!(":12:13") < stderr.index!(":17:13")).must_equal(true)
  end

  it "pins a skipped block's folded when: list item read at its own item token" do
    # Issue #3090, bodsch.icingadb: the block's when: item is a plain YAML
    # scalar folded across two physical lines. Real evaluates it on the
    # skipped children and reports the read at the item's own dash token,
    # not the block's whole `when:` value - the locator has to fold the
    # continuation line before matching the clause.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: folded gate block
            when:
              - ansible_os_family | lower == 'nosuchfamily' or
                ansible_distribution | lower | replace(' ', '') == 'nosuchdistro'
            block:
              - name: skipped child
                debug:
                  msg: hi
      PLAYBOOK

    stdout.must_include("TASK [skipped child]")
    stdout.must_include("skipping: [localhost]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include(":7:11\n")
    stderr.must_include("7         - ansible_os_family | lower == 'nosuchfamily' or\n")
    stderr.must_include("^ column 11")
  end

  it "prints a skipped loop child's loop-source read before the inherited block when:" do
    # Issue #2243, geerlingguy.repo-dotdeb: real templates a task's loop
    # source BEFORE its conditional - task_executor.py's run() calls
    # _get_loop_items first and the conditional is only reached inside
    # _run_loop/_execute - so a defaults-value read prints its block AHEAD
    # of the block when:'s own.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          dotdeb_sources:
            - "deb http://example.invalid {{ ansible_distribution_release }} all"
        tasks:
          - block:
              - name: skipped looped child
                debug:
                  msg: "{{ item }}"
                loop: "{{ dotdeb_sources }}"
            when: ansible_os_family == 'NoSuchFamily'
      PLAYBOOK

    stdout.must_include("TASK [skipped looped child]")
    stdout.must_include("skipping: [localhost] => (item=deb http://example.invalid ")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("- \"deb http://example.invalid {{ ansible_distribution_release }} all\"")
    stderr.must_include("when: ansible_os_family == 'NoSuchFamily'")
    loop_source_at = stderr.index!("{{ ansible_distribution_release }}").not_nil!
    inherited_when_at = stderr.index!("when: ansible_os_family == 'NoSuchFamily'").not_nil!
    (loop_source_at < inherited_when_at).must_equal(true)
  end

  it "prints no inherited block-when warning for a loop that resolved to zero items" do
    # Issue #2243's counterpart: with items == [] real's run() returns the
    # "No items in the list" skip straight from _get_loop_items and the
    # conditional is never evaluated, so the skipped block's clause read
    # prints nothing - the second block's non-looped child, skipped the
    # ordinary way, still warns.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - block:
              - name: empty loop child
                debug:
                  msg: "{{ item }}"
                loop: []
            when: ansible_os_family == 'RedHat'
          - block:
              - name: non-looped child
                debug:
                  msg: hi
            when: ansible_distribution == 'RedHat'
      PLAYBOOK

    lines = stdout.lines
    idx = lines.index! { |line| line.starts_with?("TASK [empty loop child]") }
    lines[idx + 1].must_equal("skipping: [localhost]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.wont_include("when: ansible_os_family == 'RedHat'")
    stderr.must_include("when: ansible_distribution == 'RedHat'")
  end

  it "stays silent for spellings real does not inject" do
    # clean_facts drops `ansible_*_interpreter`, so that alias never warns
    # even though this engine's fact store holds it for a local connection.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: interpreter alias
            debug:
              msg: "{{ ansible_python_interpreter | default('none') }}"
      PLAYBOOK

    stdout.must_include("TASK [interpreter alias]")
    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "attributes a read reached through a variable's value to that value's declaration" do
    # Issue #961, adzumatokaku.docker_role: nothing in the task's own text
    # names a fact - a var value does and the task only reads that variable.
    # Real templates the VALUE lazily and tags the warning at the opening
    # quote of the defaults/vars scalar (5:22 in the playbook below).
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          indirect_reader: "{{ ansible_os_family }}"
        tasks:
          - name: indirect read
            debug:
              msg: "{{ indirect_reader }}"
      PLAYBOOK

    stdout.must_include("TASK [indirect read]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:5:22\n")
    stderr.must_include("5     indirect_reader: \"{{ ansible_os_family }}\"\n")
    stderr.must_include("^ column 22")
    # One block total: the read belongs to the value, not to the param that
    # rendered the variable.
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a nested value's leaf read to the leaf's own declaration" do
    # Issue #1030, Turgon37.bind: a task param's subscript chain reads a
    # stored nested leaf (`{{ ansible_date_time.year~... }}`) while the
    # param's own text names no fact, so real tags the warning at the
    # nested LEAF's declaring scalar (the opening quote at 8:19 below),
    # not the `bind__zones_entry_default:` key line.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          bind__zones_entry_default:
            SOA:
              data:
                serial: "{{
                  ansible_date_time.year }}"
        tasks:
          - name: read the nested serial
            set_fact:
              _bind__zone_serial: "{{ bind__zones_entry_default['SOA']['data']['serial'] }}"
      PLAYBOOK

    stdout.must_include("TASK [read the nested serial]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:19\n")
    stderr.must_include("6       SOA:\n")
    stderr.must_include("8           serial: \"{{\n")
    stderr.must_include("^ column 19")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a template file's nested-leaf read to the leaf's declaration" do
    # Issue #1030's second operation: a .j2 file reading the same nested
    # leaf still pins the warning at the leaf's declaration, not the file.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          bind__zones_entry_default:
            SOA:
              data:
                serial: "{{
                  ansible_date_time.year }}"
        tasks:
          - name: render the serial into a file
            template:
              src: t.j2
              dest: out.txt
      PLAYBOOK
      "templates/t.j2" => "serial={{ bind__zones_entry_default['SOA']['data']['serial'] }}\n",
    })

    stdout.must_include("TASK [render the serial into a file]")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:19\n")
    stderr.wont_include("Origin: #{File.join(dir, "templates", "t.j2")}")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a template file's whole-container read to its first fact-naming leaf" do
    # Issue #1354, totaldebug.motd: motd.j2 loops a role-default dict whose
    # values each name a different fact. One templating operation keeps
    # only the first fact access, so the Origin is the FIRST fact-naming
    # leaf's declaration (7:23 below, the FQDN value's opening quote).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          motd_server_role: unknown
          motd_info:
            - " FQDN:    ": "{{ ansible_fqdn }} - {{ motd_server_role }}"
            - " Distro:  ": "{{ ansible_distribution }} {{ ansible_distribution_version }}"
        tasks:
          - name: render the motd
            template:
              src: motd.j2
              dest: motd.txt
      PLAYBOOK
      "templates/motd.j2" => <<-J2,
      {% for item in motd_info %}
      {% for key, value in item.items() %}
      {{ key }}{{ value }}
      {% endfor %}
      {% endfor %}
      J2
    })

    stdout.must_include("TASK [render the motd]")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:23\n")
    stderr.must_include(%(7       - " FQDN:    ": "{{ ansible_fqdn }} - {{ motd_server_role }}"\n))
    stderr.must_include("^ column 23")
    stderr.wont_include(":8:23")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a template file's single-leaf read to that leaf, not a fact-naming sibling" do
    # Issue #1354's counterpart: a container read through one subscript
    # reaches only that leaf, so `{{ holder.j }}` reports j's declaration
    # (7:10 below) and the fact-naming k sibling never gets the block.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          holder:
            k: "{{ ansible_distribution }}"
            j: "{{ ansible_os_family }}"
        tasks:
          - name: read the second leaf only
            template:
              src: leaf.j2
              dest: leaf.txt
      PLAYBOOK
      "templates/leaf.j2" => "{{ holder.j }}\n",
    })

    stdout.must_include("TASK [read the second leaf only]")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:10\n")
    stderr.must_include(%(7       j: "{{ ansible_os_family }}"\n))
    stderr.must_include("^ column 10")
    stderr.wont_include(":6:10")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a container's later read when the first read reaches no fact" do
    # Issue #1819, ben-le.awx_nginx: a .j2 reads one leaf of a role default
    # (`ALLOWED_HOSTS[0]`, naming no fact) and then the whole container
    # (`ALLOWED_HOSTS | join`), whose second leaf names a fact. Leaves
    # render lazily, so the SECOND read owns the block at its leaf's
    # declaration - even when the render then dies on an undefined name.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - awx
      PLAYBOOK
      "roles/awx/defaults/main.yml" => <<-YAML,
      ---
      awx_config:
        ALLOWED_HOSTS:
          - "{{ inventory_hostname }}"
          - "{{ ansible_default_ipv4.address }}"
      YAML
      "roles/awx/tasks/main.yml" => <<-TASKS,
      ---
      - name: render the nginx config
        ansible.builtin.template:
          src: awx_nginx.j2
          dest: awx.conf
      TASKS
      "roles/awx/templates/awx_nginx.j2" => <<-J2,
      access_log /var/log/nginx/sites/{{ awx_config.ALLOWED_HOSTS[0] }}.log;
      server_name {{ awx_config.ALLOWED_HOSTS | join(" ") }};
      proxy_pass http://{{ host_port }};
      J2
    })

    defaults = File.join(dir, "roles", "awx", "defaults", "main.yml")
    stdout.must_include("'host_port' is undefined")
    stderr.must_include("Origin: #{defaults}:5:7\n")
    stderr.must_include("4     - \"{{ inventory_hostname }}\"\n")
    stderr.must_include("5     - \"{{ ansible_default_ipv4.address }}\"\n")
    stderr.must_include("^ column 7")
    stderr.wont_include(":4:7")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a conditional leaf's read to the value its test names, not an arm" do
    # Issue #2193, galaxyproject.slurm: every leaf of its config dict is
    # a conditional, and real renders a leaf by reading the TEST first, so
    # the operation's one block names `debian_flag`'s declaration (2:14
    # below) - never `run_dir`'s on the arm.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - slurm
      PLAYBOOK
      "roles/slurm/defaults/main.yml" => <<-YAML,
      ---
      debian_flag: "{{ ansible_os_family == 'Debian' }}"
      log_dir: "{{ ansible_os_family ~ '/log' }}"
      run_dir: >-
        {{
          (ansible_distribution == 'Ubuntu')
          | ternary('/var/run/slurm-llnl', '/run')
        }}
      conf:
        LogFile: "{{ log_dir ~ '/slurmctld.log' if debian_flag else omit }}"
        PidFile: "{{ run_dir ~ '/slurmctld.pid' if debian_flag else omit }}"
      YAML
      "roles/slurm/tasks/main.yml" => <<-TASKS,
      ---
      - name: render the conf
        ansible.builtin.template:
          src: conf.j2
          dest: conf.txt
      TASKS
      "roles/slurm/templates/conf.j2" => <<-J2,
      {% for key in conf | sort %}
      {{ key }}={{ conf[key] }}
      {% endfor %}
      J2
    })

    defaults = File.join(dir, "roles", "slurm", "defaults", "main.yml")
    stdout.must_include("TASK [slurm : render the conf]")
    stderr.must_include("Origin: #{defaults}:2:14\n")
    stderr.must_include(%(2 debian_flag: "{{ ansible_os_family == 'Debian' }}"\n))
    stderr.must_include("^ column 14")
    stderr.wont_include("#{defaults}:4:")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a conditional leaf's read to its test even when an arm names the fact" do
    # Issue #2368, galaxyproject.postfix: a .j2 rendering a value whose
    # else arm names the fact is still ONE templating operation whose
    # first access is the value its TEST reads, so the block pins at that
    # value's declaration (2:15 below), not the arm.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - postfix_os
      PLAYBOOK
      "roles/postfix_os/defaults/main.yml" => <<-YAML,
      ---
      smartos_flag: "{{ ansible_os_family == 'Solaris' }}"
      os_name: "{{ 'smartos' if smartos_flag else ansible_os_family | lower }}"
      YAML
      "roles/postfix_os/tasks/main.yml" => <<-TASKS,
      ---
      - name: render the config
        ansible.builtin.template:
          src: t.j2
          dest: out.txt
      TASKS
      "roles/postfix_os/templates/t.j2" => "os={{ os_name }}\n",
    })

    defaults = File.join(dir, "roles", "postfix_os", "defaults", "main.yml")
    stdout.must_include("TASK [postfix_os : render the config]")
    stderr.must_include("Origin: #{defaults}:2:15\n")
    stderr.must_include(%(2 smartos_flag: "{{ ansible_os_family == 'Solaris' }}"\n))
    stderr.must_include("^ column 15")
    stderr.wont_include("#{defaults}:3:")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "ignores a loop target that shadows a same-named injected fact" do
    # Issue #1087, Turgon37.sssd: a loop target (`domain`) shadows a
    # same-named injected fact (`ansible_domain`) and resolves to the loop
    # binding, so the template prints no block; the sibling direct read
    # still warns.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          domains:
            - example.com
        tasks:
          - name: loop shadows the fact
            ansible.builtin.template:
              src: loop.j2
              dest: loop.txt
          - name: direct fact read
            ansible.builtin.template:
              src: direct.j2
              dest: direct.txt
      PLAYBOOK
      "loop.j2"   => "{% for domain in domains %}[domain/{{ domain }}]\n{% endfor %}",
      "direct.j2" => "domain={{ ansible_domain }}\n",
    })

    stdout.must_include("TASK [loop shadows the fact]")
    stdout.must_include("TASK [direct fact read]")
    stderr.wont_include("Origin: #{File.join(dir, "loop.j2")}")
    stderr.must_include("Origin: #{File.join(dir, "direct.j2")}\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "prints one block when a param and a template file read the same leaf" do
    # Issue #1030: a set_fact param then a template read the same nested
    # leaf; real prints the block ONCE (display dedups the formatted
    # message), at the leaf's declaration.
    _stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          bind__zones_entry_default:
            SOA:
              data:
                serial: "{{
                  ansible_date_time.year }}"
        tasks:
          - name: read the nested serial
            set_fact:
              _bind__zone_serial: "{{ bind__zones_entry_default['SOA']['data']['serial'] }}"
          - name: render the serial into a file
            template:
              src: t.j2
              dest: out.txt
      PLAYBOOK
      "templates/t.j2" => "serial={{ bind__zones_entry_default['SOA']['data']['serial'] }}\n",
    })

    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:19\n")
    stderr.scan(":8:19\n").size.must_equal(1)
  end

  it "attributes a role default's fact read to the defaults file, not the task" do
    # Issue #961's shape, from adzumatokaku.docker_role: a role default
    # naming a fact, read by a task that mentions no fact at all. The
    # Origin is the defaults file's own line and value column (6:22 for
    # this fixture).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - rdemo
      PLAYBOOK
      "roles/rdemo/defaults/main.yml" => <<-YAML,
        ---
        # Service options.
        docker_service_state: started

        # For RedHat/CentOS/Fedora.
        docker_yum_repo_url: https://download.docker.com/linux/{{ (ansible_distribution == "Fedora") | ternary("fedora","centos") }}/docker-ce.repo
        YAML
      "roles/rdemo/tasks/main.yml" => <<-YAML,
        ---
        - name: show repo url
          ansible.builtin.debug:
            msg: "{{ docker_yum_repo_url }}"
        YAML
    })

    defaults = File.join(dir, "roles", "rdemo", "defaults", "main.yml")
    stdout.must_include("TASK [rdemo : show repo url]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{defaults}:6:22\n")
    stderr.must_include("^ column 22")
    stdout.must_include("docker-ce.repo")
  end

  it "attributes a loop source's leaf read to the leaf's own declaration" do
    # Issue #1092, mullholland.gitlab_runner: `with_items` hands the loop
    # a defaults list whose two `name:` leaves hold the SAME template text.
    # One templating operation keeps only a fact's first access, so both
    # items report the FIRST leaf (defaults/main.yml:3:11 below).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - lr
      PLAYBOOK
      "roles/lr/defaults/main.yml" => <<-YAML,
        ---
        gitlab_runner_configs:
          - name: "{{ inventory_hostname }}/{{ ansible_distribution }}"
            executor: docker
          - name: "{{ inventory_hostname }}/{{ ansible_distribution }}"
            executor: docker
        YAML
      "roles/lr/tasks/main.yml" => <<-YAML,
        ---
        - name: show each config name
          ansible.builtin.debug:
            msg: "{{ item.name }}"
          with_items: "{{ gitlab_runner_configs }}"
        YAML
    })

    defaults = File.join(dir, "roles", "lr", "defaults", "main.yml")
    stdout.must_include("TASK [lr : show each config name]")
    stdout.scan(/\(item=\{'name': 'localhost\//).size.must_equal(2)
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{defaults}:3:11\n")
    stderr.must_include("3   - name: \"{{ inventory_hostname }}/{{ ansible_distribution }}\"\n")
    stderr.must_include("^ column 11")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a DOTTED loop source's leaf read to the leaf's own declaration" do
    # Issue #2419, godleon.docker: `loop: '{{ docker.users }}'` subscripts
    # a role default list holding a fact-valued item. Real hands the loop
    # the accessed SUBTREE, so the leaf keeps its declaring position at
    # defaults/main.yml:5:7, before the item's own reads and its
    # `While processing 'item'` entry.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - gd
      PLAYBOOK
      "roles/gd/defaults/main.yml" => <<-YAML,
        ---
        docker:
          version: "latest"
          users:
            - "{{ ansible_user_id }}"
        YAML
      "roles/gd/tasks/main.yml" => <<-YAML,
        ---
        - name: "Add specific users into Docker group"
          ansible.builtin.debug:
            msg: '{{ item }}'
          loop: '{{ docker.users }}'
          when:
          - docker.users is defined
        YAML
    })

    defaults = File.join(dir, "roles", "gd", "defaults", "main.yml")
    tasks = File.join(dir, "roles", "gd", "tasks", "main.yml")
    stdout.must_include("TASK [gd : Add specific users into Docker group]")
    stderr.must_include("Origin: #{defaults}:5:7\n")
    stderr.must_include("5     - \"{{ ansible_user_id }}\"\n")
    stderr.must_include("Origin: #{tasks}:4:10\n")
    stderr.must_include("[DEPRECATION WARNING]: While processing 'item': #{FACT_DEPRECATION_TEXT}\n")
    # Order matters: the loop source's leaf renders before the item's args.
    (stderr.index!("Origin: #{defaults}:5:7") < stderr.index!("Origin: #{tasks}:4:10")).must_equal(true)
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "attributes a one-element loop source's read to the value it references" do
    # Issue #1391, azmodude.pycharm: `with_items:` holding one bare
    # `{{ desktopicon_location }}` element makes real template that role
    # default's OWN value, so the fact read inside deprecates at the
    # value's declaration (defaults/main.yml:3:31), not the loop keyword.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - lv
      PLAYBOOK
      "roles/lv/defaults/main.yml" => <<-YAML,
        ---
        pycharm_installation_location: "{{ ansible_env.HOME }}/pycharm"
        pycharm_desktopicon_location: "{{ ansible_env.HOME }}/.local/share/applications"
        YAML
      "roles/lv/tasks/main.yml" => <<-YAML,
        ---
        - name: check install path
          debug:
            msg: "{{ pycharm_installation_location }}/bin/pycharm.sh"
        - name: create destination directories
          debug:
            msg: "{{ item }}"
          with_items:
            - "{{ pycharm_desktopicon_location }}"
        YAML
    })

    defaults = File.join(dir, "roles", "lv", "defaults", "main.yml")
    stdout.must_include("TASK [lv : create destination directories]")
    stdout.must_include("/.local/share/applications)")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{defaults}:3:31\n")
    stderr.must_include("3 pycharm_desktopicon_location: \"{{ ansible_env.HOME }}/.local/share/applications\"\n")
    stderr.must_include("^ column 31")
    fact_deprecation_count(stderr).must_equal(2)
    # Never pinned on the loop keyword's own line, which names the
    # variable rather than the fact.
    stderr.wont_include("Origin: #{File.join(dir, "roles", "lv", "tasks", "main.yml")}")
  end

  it "attributes a template file's indirect read to the value, not the file" do
    # A `.j2` that reads a variable whose own value names a fact: the
    # Origin is the value's declaration, not the file (unlike a direct
    # `{{ ansible_os_family }}` in a .j2, whose Origin is the file alone).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
        - hosts: localhost
          connection: local
          gather_facts: true
          vars:
            repo_url: "https://x/{{ ansible_distribution }}"
          tasks:
            - name: render file
              ansible.builtin.template:
                src: t.j2
                dest: out.txt
        PLAYBOOK
      "t.j2" => "url={{ repo_url }}\n",
    })

    stdout.must_include("TASK [render file]")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:5:15\n")
    stderr.wont_include("Origin: #{File.join(dir, "t.j2")}")
  end

  it "prints one block per templating operation, at the first fact it read" do
    # Issue #964, badsectorlabs.ludus_emux via geerlingguy.docker: one task
    # param that pulls in several defaults each naming a different fact.
    # Real keeps the deprecate tag's FIRST access per render (task 1 prints
    # only os_name's declaration), so the second value's Origin adds no
    # block; a later task reading it alone gets it at its own site.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          os_name: "{{ ansible_os_family }}"
          os_dist: "{{ ansible_distribution }}"
        tasks:
          - name: both vars at once
            debug:
              msg: "{{ os_name }} {{ os_dist }}"
          - name: the second var alone
            debug:
              msg: "{{ os_dist }}"
      PLAYBOOK

    stdout.must_include("TASK [both vars at once]")
    stdout.must_include("TASK [the second var alone]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:5:14\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:14\n")
    stderr.scan(":5:14\n").size.must_equal(1)
    stderr.scan(":6:14\n").size.must_equal(1)
    # In the tasks' own order, the way ansible interleaves them.
    (stderr.index!(":5:14") < stderr.index!(":6:14")).must_equal(true)
  end

  it "prints one block per param that reads the same fact" do
    # Issue #1249, abarrak.docker_server_role: two params both template
    # the same fact. Each param is its own templating operation (two
    # blocks, each at its own value token), even though the second read
    # resolves the value the first already prepared.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: two fact-reading params
            ansible.builtin.copy:
              content: "x{{ (ansible_distribution == 'Fedora') | ternary('fedora','centos') }}x"
              dest: "{{ (ansible_distribution == 'Fedora') | ternary('fedora','centos') }}-out.txt"
      PLAYBOOK

    stdout.must_include("TASK [two fact-reading params]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:18\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:15\n")
    stderr.scan(":7:18\n").size.must_equal(1)
    stderr.scan(":8:15\n").size.must_equal(1)
    # In the params' own operation order.
    (stderr.index!(":7:18") < stderr.index!(":8:15")).must_equal(true)
  end

  it "attributes a module name: list item read to that item, not the task name" do
    # Issue #1267, alexpdp7.ansible_puppet: a module `name:` holding a
    # block sequence has no inline value, so real reports the list item
    # that named the fact, not the task's own `name:` above it.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: install epel
            yum:
              name:
              - "https://example/{{ ansible_distribution_major_version }}.rpm"
      PLAYBOOK

    stdout.must_include("TASK [install epel]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:11\n")
    stderr.must_include("            ^ column 11")
    stderr.wont_include(":5:13\n")
  end

  it "attributes a multi-line module name: value read to that value, not the task name" do
    # Issue #1667, antmelekhin.postgres_exporter: a folded multi-line
    # module `name:` value reports the argument's value token, not the
    # task's own `name:` above it. The role's task is pinned by
    # test/fixtures/divergence/1667-postgres-exporter-selinux-package-fact-origin.
    # debug here only because it needs no package database: the task fails
    # on its unsupported `name:` afterwards, which is not what this pins.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: install the SELinux packages
            ansible.builtin.debug:
              name: "{{ ['policycoreutils-python']
                if ansible_python_version is version('3', '<')
                else ['policycoreutils-python-utils'] }}"
      PLAYBOOK

    stdout.must_include("TASK [install the SELinux packages]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:15\n")
    stderr.must_include("                ^ column 15")
    stderr.wont_include(":5:13\n")
  end

  it "attributes a backslash-continued module name: value read to that value, not the task name" do
    # Issue #2403, transitiv.nodesource: a double-quoted `name:` scalar
    # escaped across a line break joins with no space, so real tags the
    # read at the argument's own opening quote (setup-RedHat.yml:11:11).
    # The role's task is pinned by
    # test/fixtures/divergence/2403-nodesource-continued-name-origin.
    # set_fact here only because yum cannot run on a non-RHEL capture host:
    # any module taking a `name:` argument reaches the same scan.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          nodesource_version: 13
        tasks:
          - name: install the NodeSource repo RPM
            ansible.builtin.set_fact:
              name: "https://rpm.nodesource.com/pub_{{ nodesource_version }}.x/el/\
                     {{ ansible_distribution_major_version }}/{{ ansible_userspace_architecture }}/\
                     nodesource-release-el{{ ansible_distribution_major_version }}-1.noarch.rpm"
      PLAYBOOK

    stdout.must_include("TASK [install the NodeSource repo RPM]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:9:15\n")
    stderr.must_include("                ^ column 15")
    stderr.wont_include(":7:13\n")
  end

  it "attributes an include_vars path read to that argument's own value" do
    # Issue #974, nycrecords.nginx: `include_vars` reads the fact while
    # the executor templates the path, pinned on the path argument's VALUE
    # (the `include_vars:` key in the free-form form, `file:` in the
    # mapping form).
    family = fact_value("ansible_os_family")
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: free-form include_vars
            include_vars: "{{ ansible_os_family }}.yml"
          - name: mapping include_vars
            include_vars:
              file: "{{ ansible_os_family }}.yml"
      PLAYBOOK
      "#{family}.yml" => "---\nstub_user: www-data\n",
    })

    stdout.must_include("TASK [free-form include_vars]")
    stdout.must_include("TASK [mapping include_vars]")
    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:21\n")
    stderr.must_include("6       include_vars: \"{{ ansible_os_family }}.yml\"\n")
    stderr.must_include("^ column 21")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:9:15\n")
    stderr.must_include("^ column 15")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "attributes an unnamed task's dash-line action read to that argument's own value" do
    # Issue #1202, capitanh.rapiddeploy_ansible_role: an unnamed task is
    # written `- include_vars: "{{ansible_os_family}}-vars.yml"`, so the
    # action directive sits on the task's list-entry line; real anchors
    # the read on that line's value token.
    family = fact_value("ansible_os_family")
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - include_vars: "{{ ansible_os_family }}-vars.yml"
          - debug: msg="{{ ansible_os_family }}"
      PLAYBOOK
      "#{family}-vars.yml" => "---\nstub_user: www-data\n",
    })

    stdout.wont_include("FAILED")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:5:21\n")
    stderr.must_include("5     - include_vars: \"{{ ansible_os_family }}-vars.yml\"\n")
    stderr.must_include("^ column 21")
    # A free-form module call's param stays its `msg=` token on that line.
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:14\n")
    stderr.must_include("6     - debug: msg=\"{{ ansible_os_family }}\"\n")
    stderr.must_include("^ column 14")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "attributes a debug var: read to the argument's own value token" do
    # Issue #1770, publicarray.unbound: `debug: var:` resolves the fact
    # inside the action plugin, after normal task templating's param site
    # has been popped; real warns once per distinct `var:` value, Origin'd
    # at that value token.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Display init system
            debug:
              var: ansible_service_mgr
          - name: Get $PATH
            debug:
              var: ansible_env.PATH
      PLAYBOOK

    stdout.must_include("TASK [Display init system]")
    stdout.must_include("TASK [Get $PATH]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include(":7:14\n")
    stderr.must_include("7         var: ansible_service_mgr\n")
    stderr.must_include(":10:14\n")
    stderr.must_include("10         var: ansible_env.PATH\n")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "attributes a debug var: loop item's fact read to the item's own scalar" do
    # Issue #1904, eendroroy.rbenv: `debug: var: "{{ item }}"` over a
    # with_items list of fact NAMES. Real hands evaluate_expression the
    # argument's RESOLVED value and blames the item's own YAML scalar;
    # each item is its own templating operation, so each prints a block.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: Show information
            debug:
              var: "{{ item }}"
            with_items:
              - ansible_os_family
              - "ansible_distribution"
      PLAYBOOK

    stdout.must_include("TASK [Show information]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    # Unquoted item: the scalar's own start (the dash offset).
    stderr.must_include(":9:11\n")
    stderr.must_include("9         - ansible_os_family\n")
    stderr.must_include("^ column 11")
    # Quoted item: the OPENING QUOTE is the scalar's start.
    stderr.must_include(":10:11\n")
    stderr.must_include("10         - \"ansible_distribution\"\n")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "attributes an included task's read of its looped include item to the reading token" do
    # Issue #3019: the looped include propagates the item into the loaded
    # tasks as plain data, so reading u.user inside inner.yml must keep the
    # item's fact tag and warn at each value token the task templates, in
    # the order real's task post-validation renders them.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - user: "{{ ansible_user_id }}"
        tasks:
          - name: Include per-user tasks
            ansible.builtin.include_tasks: inner.yml
            loop: "{{ users }}"
            loop_control:
              loop_var: u
      PLAYBOOK
      "inner.yml" => <<-YAML,
      ---
      - name: Make dir
        ansible.builtin.file:
          path: "{{ playbook_dir }}/looped-item-dir"
          state: directory
          mode: 0750
          owner: "{{ u.user }}"
          group: "{{ u.user }}"
      YAML
    })

    inner = File.join(dir, "inner.yml")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(3)
    stderr.must_include("Origin: #{inner}:8:12\n")
    stderr.must_include("Origin: #{inner}:7:12\n")
    group_at = stderr.index("Origin: #{inner}:8:12\n")
    owner_at = stderr.index("Origin: #{inner}:7:12\n")
    assert group_at.not_nil! < owner_at.not_nil!, stderr
  end

  it "attributes an inner looped task's read of its looped include item to each token" do
    # Issue #3017: the included task's own loop pushes its iteration state
    # above the inherited include state, so reading the outer u.user from
    # the task's args must still reach the inherited tag and warn at each
    # value token.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - user: "{{ ansible_user_id }}"
        tasks:
          - name: Include per-user tasks
            ansible.builtin.include_tasks: inner.yml
            loop: "{{ users | flatten(1) }}"
            loop_control:
              loop_var: u
      PLAYBOOK
      "inner.yml" => <<-YAML,
      ---
      - name: Make dir
        ansible.builtin.file:
          path: "{{ playbook_dir }}/looped-outer-dir/{{ item }}"
          state: directory
          mode: 0750
          owner: "{{ u.user }}"
          group: "{{ u.user }}"
        loop:
          - one
          - two
      YAML
    })

    inner = File.join(dir, "inner.yml")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(3)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:15\n")
    stderr.must_include("Origin: #{inner}:8:12\n")
    stderr.must_include("Origin: #{inner}:7:12\n")
  end

  it "attributes an inner looped task's when: read of its looped include item" do
    # The same inherited tag has to reach the unbraced when: expression
    # probe, not just the per-name resolver reads.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          users:
            - user: "{{ ansible_user_id }}"
        tasks:
          - name: Include per-user tasks
            ansible.builtin.include_tasks: inner.yml
            loop: "{{ users }}"
            loop_control:
              loop_var: u
      PLAYBOOK
      "inner.yml" => <<-YAML,
      ---
      - name: Make dir
        ansible.builtin.debug:
          msg: "{{ u.user }}"
        loop:
          - one
        when: u.user != ''
      YAML
    })

    inner = File.join(dir, "inner.yml")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(3)
    stderr.must_include("Origin: #{inner}:7:9\n")
    stderr.must_include("Origin: #{inner}:4:10\n")
    when_at = stderr.index("Origin: #{inner}:7:9\n")
    msg_at = stderr.index("Origin: #{inner}:4:10\n")
    assert when_at.not_nil! < msg_at.not_nil!, stderr
  end

  it "attributes a debug var: read through another variable to its declaration" do
    # #1904's non-loop half: `var: "{{ fact_name_var }}"` passes the
    # stored value through, so real blames the read at that VALUE's
    # declaration, not the `var:` token.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          which_fact: ansible_os_family
        tasks:
          - name: Show information
            debug:
              var: "{{ which_fact }}"
      PLAYBOOK

    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include(":5:17\n")
    stderr.must_include("5     which_fact: ansible_os_family\n")
    stderr.must_include("^ column 17")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "attributes an unnamed role task's dash-line include_vars read to the role's own file" do
    # Issue #1194, capitanh.rapiddeploy_ansible_role: its roles/.../
    # tasks/main.yml line 3 is `- include_vars: "{{ansible_os_family}}-vars.yml"`,
    # and real anchors the warning on that scalar's value - 3:17, the
    # opening quote - inside the ROLE's file, never the playbook's.
    family = fact_value("ansible_os_family")
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - cr
      PLAYBOOK
      "roles/cr/tasks/main.yml" => <<-YAML,
        ---
        # OS specific config
        - include_vars: "{{ansible_os_family}}-vars.yml"
        - debug: msg="{{ stub_user }}"
        YAML
      "roles/cr/vars/#{family}-vars.yml" => "---\nstub_user: www-data\n",
    })

    role_tasks = File.join(dir, "roles", "cr", "tasks", "main.yml")
    stdout.must_include("TASK [cr : include_vars]")
    stdout.must_include("www-data")
    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{role_tasks}:3:17\n")
    stderr.must_include("3 - include_vars: \"{{ansible_os_family}}-vars.yml\"\n")
    stderr.must_include("^ column 17")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a failing include_tasks path read to that argument's own value" do
    # Issue #1093, shifteoops.apache_role: `include_tasks` reads the fact
    # while the executor templates the path, pinned on the path argument's
    # VALUE - the `include_tasks:` key in the free-form form, `file:` in
    # the mapping form - and shows it on the FAILED include's result,
    # before the [ERROR] line. One include per run: a failed host is
    # dropped for later plays.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: free-form include_tasks
            include_tasks: "nosuch-{{ ansible_os_family }}.yml"
      PLAYBOOK
    })

    stdout.must_include("TASK [free-form include_tasks]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:22\n")
    stderr.must_include("6       include_tasks: \"nosuch-{{ ansible_os_family }}.yml\"\n")
    stderr.must_include("^ column 22")
    fact_deprecation_count(stderr).must_equal(1)

    stdout2, stderr2, dir2 = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: mapping include_tasks
            include_tasks:
              file: "nosuch2-{{ ansible_os_family }}.yml"
      PLAYBOOK
    })

    stdout2.must_include("TASK [mapping include_tasks]")
    stderr2.must_include(FACT_DEPRECATION_HEADER)
    stderr2.must_include("Origin: #{File.join(dir2, "play.yml")}:7:15\n")
    stderr2.must_include("^ column 15")
    fact_deprecation_count(stderr2).must_equal(1)
  end

  it "drops a running include_tasks path read's deprecation" do
    # Issue #1187: ansible-core captures the read into the include task's
    # result, and the strategy's "included:" display never shows a
    # result's warnings, so when the file loads NOTHING prints. Only a
    # skipped or failed include shows what it captured (see the tests
    # above).
    family = fact_value("ansible_os_family")
    stdout, stderr, _dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: free-form include_tasks
            include_tasks: "runs-{{ ansible_os_family }}.yml"
          - name: mapping include_tasks
            include_tasks:
              file: "runs2-{{ ansible_os_family }}.yml"
      PLAYBOOK
      "runs-#{family}.yml"  => "- name: included one\n  debug: {msg: one}\n",
      "runs2-#{family}.yml" => "- name: included two\n  debug: {msg: two}\n",
    })

    stdout.must_include("TASK [free-form include_tasks]")
    stdout.must_include("TASK [mapping include_tasks]")
    stdout.must_include("included one")
    stdout.must_include("included two")
    stderr.wont_include(FACT_DEPRECATION_HEADER)
  end

  it "drops a passing dynamic include's own when: deprecation" do
    # Issue #974: ansible-core captures a task's warnings into its result,
    # and the strategy never displays an include result's - only a skipped
    # or failed include shows them.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: passing include
            include_tasks: inc.yml
            when: ansible_os_family != 'NoSuchFamily'
          - name: skipped include
            include_tasks: inc.yml
            when: ansible_os_family == 'NoSuchFamily'
      PLAYBOOK
      "inc.yml" => "---\n- name: inside include\n  debug:\n    msg: inside\n",
    })

    stdout.must_include("TASK [inside include]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:10:13\n")
    stderr.wont_include(":7:13")
  end

  it "drops a passing include_role's own when: deprecation" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: passing role
            include_role:
              name: rr
            when: ansible_os_family != 'NoSuchFamily'
          - name: skipped role
            include_role:
              name: rr
            when: ansible_os_family == 'NoSuchFamily'
      PLAYBOOK
      "roles/rr/tasks/main.yml" => "---\n- name: inside role\n  debug:\n    msg: inside role\n",
    })

    stdout.must_include("TASK [rr : inside role]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:12:13\n")
    stderr.wont_include(":8:13")
  end

  it "shows a failed include_role's own when: deprecation" do
    # Issue #2352, yourlabs.docker: a failed include_role shows the fact
    # read its when: captured ahead of the role-not-found block; a passing
    # include of the same statement stays silent (the test above).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: missing role
            include_role:
              name: nowhere
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
    })

    stdout.must_include("TASK [missing role]")
    stdout.must_include("The role 'nowhere' was not found in:")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:13\n")
    stderr.must_include("^ column 13")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "shows a missing include_tasks file's own when: deprecation" do
    # Same failed-result rule on the include_tasks side: a missing tasks
    # file and an undefined path argument both fail AFTER the when: passed,
    # so the captured read prints before the error text.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: missing tasks file
            include_tasks: nosuch.yml
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
    })

    stdout.must_include("Unable to retrieve file contents")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:13\n")
    fact_deprecation_count(stderr).must_equal(1)

    stdout2, stderr2, dir2 = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: undefined path
            include_tasks: "{{ nosuch_var }}.yml"
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
    })

    stdout2.must_include("Finalization of task args")
    stderr2.must_include(FACT_DEPRECATION_HEADER)
    stderr2.must_include("Origin: #{File.join(dir2, "play.yml")}:7:13\n")
    fact_deprecation_count(stderr2).must_equal(1)
  end

  it "shows an unconvertible include keyword's own when: deprecation" do
    # The statement's keyword post-validation fails it after the
    # conditional passed, and real shows the result's captured read before
    # that error chain too (`run_once: "definitely not a bool"`).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: bad keyword
            include_tasks: inc.yml
            run_once: "definitely not a bool"
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
      "inc.yml" => "---\n- name: inside include\n  debug:\n    msg: inside\n",
    })

    stdout.must_include("Error processing keyword 'run_once'")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:13\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "shows a loaded file's role-not-found failure's own when: deprecation" do
    # The statement's failure can also come from the file it loaded: a
    # static import_role: naming a missing role raises while the file is
    # parsed, still the include task's failed result, so real displays the
    # read its when: captured before the [ERROR] block.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: inc with missing role inside
            include_tasks: inc.yml
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
      "inc.yml" => "---\n- name: static import of a missing role\n  import_role:\n    name: nowhere\n",
    })

    stdout.must_include("The role 'nowhere' was not found in:")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:13\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "shows a loaded file's removed-action failure's own when: deprecation" do
    # Same rule for the removed-module/action flavor, through the LOOPED
    # include path (a looped include's load failure prints the error block
    # but no per-item fatal: line); real still prints the read its when:
    # captured (a bare `include:` in the loaded file).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped include with a removed module inside
            include_tasks: removed.yml
            loop: [1]
            when: ansible_distribution != 'CentOS'
      PLAYBOOK
      "removed.yml" => "---\n- name: bare include removed from core\n  include: sub.yml\n",
    })

    stdout.must_include("action plugin has been removed")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:8:13\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a templated action's module-name read to the directive's value" do
    # Issue #988, galexrt.ntp: `action: "{{ ansible_pkg_mgr }}"` makes the
    # module NAME a template, post-validated before the action runs, so
    # the fact it reads deprecates with the directive's VALUE token as
    # Origin. The fixture renders a harmless module and keeps the LOOPED
    # shape, which still warns once (6:15, one block for both items).
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: templated action
            action: "{{ 'debug' if ansible_os_family else 'fail' }}"
            args:
              msg: "item {{ item }}"
            with_items:
              - one
              - two
      PLAYBOOK

    stdout.must_include("TASK [templated action]")
    stdout.must_include("ok: [localhost] => (item=one)")
    stdout.must_include("ok: [localhost] => (item=two)")
    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:15\n")
    stderr.must_include("6       action: \"{{ 'debug' if ansible_os_family else 'fail' }}\"\n")
    stderr.must_include("^ column 15")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns once per task for a templated action on the task's own line" do
    # `- action: "{{ ... }}"` puts the directive on the list-entry line,
    # so the Origin comes from the parsed position. Two such tasks are two
    # templating operations, each printing a block (5:15 and 9:15).
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - action: "{{ 'debug' if ansible_os_family else 'fail' }}"
            args:
              msg: one
          - name: second
            action: "{{ 'debug' if ansible_os_family else 'fail' }}"
            args:
              msg: two
      PLAYBOOK

    stdout.must_include("\"msg\": \"one\"")
    stdout.must_include("\"msg\": \"two\"")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:5:15\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:9:15\n")
    stderr.must_include("5     - action: \"{{ 'debug' if ansible_os_family else 'fail' }}\"\n")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "attributes a mapping action's templated module: read to that value" do
    # The mapping form templates only the `module:` value, and real pins
    # the deprecation there (7:17), not the directive's line's first token.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: mapping action
            action:
              module: "{{ 'debug' if ansible_os_family else 'fail' }}"
              msg: hi
      PLAYBOOK

    stdout.must_include("TASK [mapping action]")
    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:17\n")
    stderr.must_include("7         module: \"{{ 'debug' if ansible_os_family else 'fail' }}\"\n")
    stderr.must_include("^ column 17")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a namespace-spelled include_vars path read to that argument's own value" do
    # Issue #1021, dtoch56.prepare_host: a namespaced
    # `ansible.builtin.include_vars:` free-form directive pins the read at
    # its value token (6:37, the directive's value quote).
    family = fact_value("ansible_os_family")
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: namespaced include_vars
            ansible.builtin.include_vars: "{{ ansible_os_family }}.yml"
      PLAYBOOK
      "#{family}.yml" => "---\nstub_user: www-data\n",
    })

    stdout.must_include("TASK [namespaced include_vars]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:6:37\n")
    stderr.must_include("6       ansible.builtin.include_vars: \"{{ ansible_os_family }}.yml\"\n")
    stderr.must_include("^ column 37")
  end

  it "warns at each when: item for a bare-key injected fact, pinned at the evaluated item" do
    # Issue #1021, dtoch56.prepare_host: service_facts injects under the
    # BARE cache key (`services`), tagged like any `ansible_*` value, so
    # each when: item prints its own block at its own item token (13:11 and
    # 14:11). Always-true items keep both evaluated on any host while
    # exercising same-fact disambiguation; the `ntp_enabled | bool` item
    # stays silent.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          ntp_enabled: true
        tasks:
          - name: Populate service facts.
            ansible.builtin.service_facts:
          - name: Disable systemd-timesyncd.
            ansible.builtin.command: /bin/true
            when:
              - ntp_enabled | bool
              - 'services | length >= 0'
              - 'services | string | length >= 0'
      PLAYBOOK

    stdout.must_include("TASK [Disable systemd-timesyncd.]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:13:11\n")
    stderr.must_include("13         - 'services | length >= 0'\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:14:11\n")
    stderr.must_include("14         - 'services | string | length >= 0'\n")
    stderr.must_include("^ column 11")
    stderr.wont_include(":12:11")
  end

  it "warns at each when: item that carries a trailing comment, pinned at that item" do
    # Issue #2137, pescobar.upgrade_all_packages: a `when:` item carrying
    # a trailing comment is evaluated without the comment, so each item
    # warns at its own token (9:11 and 10:11) rather than deduping onto
    # the first one.
    stdout, stderr, dir = run_files({"play.yml" => <<-PLAYBOOK})
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: commented when items
            ansible.builtin.debug:
              msg: hi
            when:
              - ansible_hostname | length > 0    # first commented item
              - ansible_hostname | length >= 0   # second commented item
      PLAYBOOK

    stdout.must_include("TASK [commented when items]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:9:11\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:10:11\n")
  end

  it "stays silent when a same-named play var shadows the injected fact" do
    # real tags the injected VALUE, not the name: a play var (whose tier
    # outranks the injected facts) resolves untagged, so reading it prints
    # no block even though the fact store holds a `services` fact too.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          services: shadow-value
        tasks:
          - name: Populate service facts.
            ansible.builtin.service_facts:
          - name: read shadowed bare name
            ansible.builtin.debug:
              msg: "{{ services }}"
      PLAYBOOK

    stdout.must_include("TASK [read shadowed bare name]")
    stdout.must_include("\"msg\": \"shadow-value\"")
    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "stays silent for a set_fact-written name" do
    # real's SET_FACT layer stores whatever object its value template
    # produced, and a literal is a fresh untagged one, so reading the name
    # prints no block. A copy of a fact's own value keeps the tag and DOES
    # warn (see "warns for a set_fact copy of a fact, at the reading
    # template").
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: produce
            ansible.builtin.set_fact:
              myfact: hello
          - name: consume
            ansible.builtin.debug:
              msg: "{{ myfact }}"
      PLAYBOOK

    stdout.must_include("\"msg\": \"hello\"")
    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "warns for a set_fact copy of a fact, at the reading template" do
    # Issue #1871, iancleary.nodejs: a bare `{{ ansible_<fact> }}` set_fact
    # copy stores the tagged fact value itself, so every later read warns
    # again, Origin'd at the reading value (7:17 and 10:14).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: produce
            ansible.builtin.set_fact:
              copied: "{{ ansible_system }}"
          - name: consume
            ansible.builtin.debug:
              msg: "{{ copied }}"
      PLAYBOOK

    stdout.must_include("\"msg\": \"Linux\"")
    stderr.must_include(":7:17\n")
    stderr.must_include(":10:14\n")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "warns for a set_fact default() fallback to a fact, at each later read" do
    # Issue #2107, Comcast.sdkman: `default(ansible_user_id)` takes the
    # fallback because its input is undefined, and jinja hands back the
    # injected fact's tagged value, so every later render warns again
    # (the write at 7:17, the read at 10:14).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: produce
            ansible.builtin.set_fact:
              copied: "{{ copied | default(ansible_system) }}"
          - name: consume
            ansible.builtin.debug:
              msg: "{{ copied }}"
      PLAYBOOK

    stdout.must_include("\"msg\": \"Linux\"")
    stderr.must_include(":7:17\n")
    stderr.must_include(":10:14\n")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "stays silent at a later read when a default() fallback's base is defined" do
    # The fallback is only taken for an undefined input; with the base
    # defined the write stores the base's untagged value. The fact read
    # inside the filter's ARGUMENT still happens eagerly, so the write's
    # block prints and the read's does not (one block, at 10:17).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: produce
            ansible.builtin.set_fact:
              base: hello
          - name: copy through a defined base
            ansible.builtin.set_fact:
              copied: "{{ base | default(ansible_system) }}"
          - name: consume
            ansible.builtin.debug:
              msg: "{{ copied }}"
      PLAYBOOK

    stdout.must_include("\"msg\": \"hello\"")
    stderr.must_include(":10:17\n")
    stderr.wont_include(":13:14\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns once per become keyword, in PlayContext's become-then-become_user order" do
    # become: and become_user: are two separate templating operations in
    # that order (PlayContext's field order), so a task naming a fact in
    # both prints one block per keyword (8:15 for become, 9:20 for
    # become_user).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: both keywords
            ansible.builtin.debug:
              msg: hi
            become: '{{ ansible_system == "x" }}'
            become_user: '{{ ansible_user_id }}'
      PLAYBOOK

    stdout.must_include("\"msg\": \"hi\"")
    become_at = stderr.index(":8:15\n")
    become_user_at = stderr.index(":9:20\n")
    become_at.wont_be_nil
    become_user_at.wont_be_nil
    assert become_at.not_nil! < become_user_at.not_nil!, stderr
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "warns at a container leaf and again at each later read of its list" do
    # Issue #2034, criecm.nginx: real tags fact VALUES, so the tag rides
    # the `name:` leaf of a set_fact list literal and survives the list
    # union() builds from it. Three blocks: the write at the leaf's value
    # token (9:19), then one per later read of the stored list (12:21,
    # 15:14 below).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: produce
            ansible.builtin.set_fact:
              tmpmon:
                - proto: http
                  name: '{{ ansible_fqdn }}'
          - name: copy it through a filter
            ansible.builtin.set_fact:
              to_monitor: '{{ to_monitor | default([]) | union(tmpmon) }}'
          - name: consume
            ansible.builtin.debug:
              var: to_monitor
      PLAYBOOK

    stdout.must_include("\"proto\": \"http\"")
    stderr.must_include(":9:19\n")
    stderr.must_include(":12:21\n")
    stderr.must_include(":15:14\n")
    fact_deprecation_count(stderr).must_equal(3)
  end

  it "stays silent for a dict member a subscript does not reach" do
    # Issue #2144, andrewrothstein.docker-compose: a variable's CONTAINER
    # stays lazy, so `parent_dir[persona]` templates only the member it
    # reaches and the sibling reading a fact never runs. A whole-value
    # read of the same dict still warns at its first fact-reading member.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          parent_dir:
            usr: '{{ ansible_env.HOME }}/.docker'
            sys: /usr/local/lib/docker
          persona: sys
          eff_dir: '{{ parent_dir[persona] }}/cli-plugins'
        tasks:
          - name: mkdir {{ eff_dir }}
            debug:
              msg: ok
          - name: whole value
            debug:
              msg: "{{ parent_dir }}"
      PLAYBOOK

    stdout.must_include("TASK [mkdir /usr/local/lib/docker/cli-plugins]")
    stdout.must_include("/.docker")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    fact_deprecation_count(stderr).must_equal(1)
    # The one block is the whole-value read's, at the fact-reading member
    # itself - never at the subscripted task's `mkdir` line.
    stderr.must_include(":6:12\n")
  end

  it "stays silent for a container read by a type test alone" do
    # Issue #2203, aalaesar.install_nextcloud: a type test
    # (`when: nextcloud_trusted_domain is string`) receives the container
    # itself, so the member's template never runs and no block prints; the
    # block belongs to the later read that consumes the member.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          domains:
            - '{{ ansible_fqdn }}'
          instance_name: '{{ domains | first }}'
        tasks:
          - name: type test
            debug:
              msg: skipped
            when: domains is string
          - name: consume the member
            debug:
              msg: "{{ instance_name }}"
      PLAYBOOK

    stdout.must_include("TASK [type test]")
    stdout.must_include("skipping: [localhost]")
    stdout.must_include("TASK [consume the member]")
    # One block, at the member's own declaration - never at the type test's
    # `when:` clause, which reaches no member at all.
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include(":6:9\n")
  end

  it "keeps a set_fact list a filter rebuilds from a fact untagged" do
    # Issue #2117, bodsch.snapd: real tags the list object the fact cache
    # injects, whose mount dicts are untagged, so a filter collecting a
    # new list from them stores an UNtagged value (the builtin chain
    # stands in for the role's own filter); later loop/when reads stay
    # silent, leaving only the write's block.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: find nap mountpoints
            ansible.builtin.set_fact:
              snap_mounts: "{{ ansible_mounts | map(attribute='mount') | select('search', '^/var/snap') | list }}"
          - name: unmount snap
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop:
              - "{{ snap_mounts }}"
            when:
              - snap_mounts | count > 0
      PLAYBOOK

    stdout.must_include("(item=[])")
    stderr.must_include(":7:22\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "stays silent for a set_fact list built around a fact comparison" do
    # Issue #2374, oatakan.rhel_template_build: a set_fact literal reads
    # the fact only inside a COMPARISON (`| int < 10`), and the fresh
    # boolean it yields is all the built list keeps - so the stored list is
    # untagged and the next task's render stays silent (--check: one block,
    # at the write's 7:28).
    _stdout, stderr = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: set package lists based on RHEL version
            ansible.builtin.set_fact:
              growpart_packages: "{{ ['cloud-utils-growpart'] + (['gdisk'] if ansible_distribution_major_version | int < 10 else []) }}"
          - name: ensure growpart packages are installed
            ansible.builtin.debug:
              msg: "{{ growpart_packages }}"
      PLAYBOOK
    }, ["--check"])

    stderr.must_include(":7:28\n")
    stderr.wont_include(":10:14\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns for a container literal holding a fact's own value" do
    # The tag rides the fact's VALUE, so a literal whose ELEMENT is that
    # value stores it and every later read warns again (`[ansible_fqdn]`
    # at 7:17/10:14, `['x'] + [ansible_distribution]` at 13:17/16:14).
    # A literal rebuilt through a filter (`[ansible_distribution | upper]`)
    # keeps nothing, so only its own write warns, at 19:17.
    _stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: bare fact inside a list literal
            ansible.builtin.set_fact:
              a_list: "{{ [ansible_fqdn] }}"
          - name: read the bare-fact literal
            ansible.builtin.debug:
              msg: "{{ a_list }}"
          - name: concat a literal holding the fact
            ansible.builtin.set_fact:
              b_list: "{{ ['x'] + [ansible_distribution] }}"
          - name: read the concatenated literal
            ansible.builtin.debug:
              msg: "{{ b_list }}"
          - name: literal rebuilt through a filter
            ansible.builtin.set_fact:
              c_list: "{{ [ansible_distribution | upper] }}"
          - name: read the filtered literal
            ansible.builtin.debug:
              msg: "{{ c_list }}"
      PLAYBOOK

    stderr.must_include(":7:17\n")
    stderr.must_include(":10:14\n")
    stderr.must_include(":13:17\n")
    stderr.must_include(":16:14\n")
    stderr.must_include(":19:17\n")
    stderr.wont_include(":22:14\n")
    fact_deprecation_count(stderr).must_equal(5)
  end

  it "warns at a folded block scalar loop item's own token" do
    # Issue #1871: a `- >-` loop item's text sits on indented lines BELOW
    # the dash; real anchors the read at the item's block indicator itself
    # (12:11 below), not the continuation line naming the fact.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: carried
            ansible.builtin.set_fact:
              copied: "{{ ansible_system }}"
          - name: loop over it
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop:
              - >-
                deb {{ copied }} main
      PLAYBOOK

    stdout.must_include("(item=deb Linux main)")
    stderr.must_include(":12:11\n")
    stderr.must_include("12         - >-\n")
    stderr.must_include("^ column 11")
    fact_deprecation_count(stderr).must_equal(2)
  end

  it "warns at a folded block scalar loop source's own token" do
    # Issue #2091, openmicroscopy.network-cloud-interfaces: a
    # `with_items: >` scalar is tagged at its START - the `>` indicator -
    # and renders as one templating operation, so the fact read warns at
    # 8:19 below.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: loop over a folded source
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: >
              {{
                ansible_interfaces | select('search', '^lo$') | list
              }}
      PLAYBOOK

    stdout.must_include("(item=lo)")
    stderr.must_include(":8:19\n")
    stderr.must_include("8       with_items: >\n")
    stderr.must_include("^ column 19")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns at a skipped block's when: clause that opens the task mapping" do
    # Issue #1022, dubzland.nginx's `tasks/packages.yml`: a nameless
    # block's `when:` can be the mapping's first key, on the dash line
    # itself; real still warns when the clause skips the block, Origin'd
    # at that line's value token (5:13 below).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - when: ansible_os_family == 'NoSuchFamily'
            block:
              - name: inner
                debug:
                  msg: x
      PLAYBOOK

    stdout.must_include("TASK [inner]")
    stdout.must_include("skipping: [localhost]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include(":5:13\n")
    stderr.must_include("5     - when: ansible_os_family == 'NoSuchFamily'\n")
    stderr.must_include("              ^ column 13")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "attributes a task vars: value's fact read to its own declaration" do
    # Issue #1022, dubzland.nginx's `tasks/variables.yml`: a fact read
    # inside a task-level `vars:` value warns at that value's declaration
    # (the `tv:` value token, 9:13 below), like play vars.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: indirect read
            debug:
              msg: "{{ tv }}"
            vars:
              tv: "{{ ansible_os_family }}.yml"
      PLAYBOOK

    stdout.must_include("TASK [indirect read]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include(":9:13\n")
    stderr.must_include("9         tv: \"{{ ansible_os_family }}.yml\"\n")
    stderr.must_include("              ^ column 13")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "prints one block at the first fact-reading leaf of a task vars: container" do
    # Issue #1022: a `vars:` dict whose list holds TWO fact-reading
    # templates is one templating operation, so only the first leaf's
    # declaration gets the block (11:15 below, nothing at 12:15).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: container leaves
            debug:
              msg: "{{ params.files }}"
            vars:
              params:
                files:
                  - "{{ ansible_os_family }}-{{ ansible_distribution_release }}.yml"
                  - "{{ ansible_os_family }}.yml"
                  - "default.yml"
      PLAYBOOK

    stdout.must_include("TASK [container leaves]")
    stderr.must_include(":11:15\n")
    stderr.must_include("11             - \"{{ ansible_os_family }}-{{ ansible_distribution_release }}.yml\"\n")
    stderr.must_include("^ column 15")
    stderr.wont_include(":12:15")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "prints one block when one param consumes two fact-reading task vars" do
    # The consuming RENDER is the templating operation: `msg: "{{ gv
    # }}/{{ gw }}"` reads two values that each name a fact, and prints one
    # block at the first value's declaration.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: one render two values
            debug:
              msg: "{{ gv }}/{{ gw }}"
            vars:
              gv: "{{ ansible_os_family }}.yml"
              gw: "{{ ansible_distribution }}.yml"
      PLAYBOOK

    stdout.must_include("TASK [one render two values]")
    stderr.must_include(":9:13\n")
    stderr.must_include("9         gv: \"{{ ansible_os_family }}.yml\"\n")
    stderr.wont_include(":10:13")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "stays silent for a task var that merely holds a fact's own text" do
    # Issue #1766's shape, minimal: a task var holding the fact's own text
    # through the UNTAGGED `ansible_facts[...]` spelling is an ordinary
    # author value, so reading it warns NOTHING - even though its text
    # equals the injected fact's value.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: task var equal to the fact text
            debug:
              msg: "{{ distribution }}"
            vars:
              distribution: "{{ ansible_facts['distribution'] }}"
      PLAYBOOK

    stdout.must_include("TASK [task var equal to the fact text]")
    stderr.wont_include("INJECT_FACTS_AS_VARS")
  end

  it "origins a with_first_found candidate's read at the task var's declaration" do
    # Issue #1766, lerwys.logrotate's own task verbatim: the candidate
    # list consumes task-level `vars:` values whose templates read the
    # distribution facts. Each value templates lazily at that render and
    # is tagged, so the block names the `distribution:` line (17:19
    # below), not the candidate element reading the variable.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - logrotate
      PLAYBOOK
      "roles/logrotate/tasks/main.yml" => <<-TASKS,
      ---
      - name: add OS specific variables
        include_vars: '{{ loop_vars }}'
        with_first_found:
          - files:
              - '{{ distribution }}-{{ distribution_version }}.yml'
              - '{{ distribution }}-{{ distribution_major_version }}.yml'
              - '{{ distribution }}.yml'
              - '{{ ansible_os_family }}.yml'
              - '{{ ansible_system }}.yml'
              - 'defaults.yml'
            paths:
              - 'vars'
        loop_control:
          loop_var: loop_vars
        vars:
          distribution: '{{ ansible_distribution }}'
          distribution_version: '{{ ansible_distribution_version }}'
          distribution_major_version: '{{ ansible_distribution_major_version }}'
      TASKS
      "roles/logrotate/vars/defaults.yml" => <<-VARS,
      ---
      logrotate_package: logrotate
      VARS
    })

    stdout.must_include("TASK [logrotate : add OS specific variables]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{dir}/roles/logrotate/tasks/main.yml:17:19\n")
    stderr.must_include("17     distribution: '{{ ansible_distribution }}'\n")
    stderr.must_include("^ column 19")
    stderr.wont_include(":6:15")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "reads a with_first_found candidate that comes after the one that matches" do
    # Issue #2002, lean_delivery.java's own "Perform tarball install": real
    # templates the whole candidate list in one templar call before
    # looking on disk, so the third entry's fact read warns even though
    # the second entry matches (9:9 below).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - java
      PLAYBOOK
      "roles/java/tasks/main.yml" => <<-TASKS,
      ---
      - name: 'Perform {{ java_binary_type }} install'
        ansible.builtin.include_tasks:
          file: "{{ item }}"
        with_first_found:
          - files:
            - '{{ java_distribution }}_{{ java_binary_type }}.yml'
            - '{{ java_binary_type }}.yml'
            - '{{ ansible_os_family }}.yml'
            paths:
            - tasks/Linux/install
      TASKS
      "roles/java/defaults/main.yml" => <<-DEFAULTS,
      java_distribution: openjdk
      java_binary_type: tarball
      DEFAULTS
      "roles/java/tasks/Linux/install/tarball.yml" => <<-INSTALL,
      ---
      - name: Inside the matched install file
        ansible.builtin.debug:
          msg: loaded
      INSTALL
    })

    stdout.must_include("TASK [java : Perform tarball install]")
    stdout.must_include("(item=#{dir}/roles/java/tasks/Linux/install/tarball.yml)")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{dir}/roles/java/tasks/main.yml:9:9\n")
    stderr.must_include("9       - '{{ ansible_os_family }}.yml'\n")
    stderr.must_include("^ column 9")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns for a task vars: value whose only consumer lookup runs in the when:" do
    # Issue #1731, lotusnoir.apps_snoopy's include_vars: `params` consumes
    # `params_` through lookup('first_found'), and the only render reading
    # `params` is the task's `when:`; both values template in that one
    # operation, printing params_'s block at its list entry (11:15 below).
    stdout, stderr, _dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: lookup through when
            debug:
              msg: hi
            vars:
              params_:
                files:
                  - "{{ ansible_os_family | lower }}.yml"
                  - default.yml
                paths:
                  - vars
              params: "{{ lookup('first_found', params_, errors='ignore') }}"
            when:
              - (params | length > 0)
      PLAYBOOK
      "vars/default.yml" => "marker: ok\n",
    })

    stdout.must_include("TASK [lookup through when]")
    stdout.wont_include("skipping: [localhost]")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include(":11:15\n")
    stderr.must_include("11             - \"{{ ansible_os_family | lower }}.yml\"\n")
    stderr.must_include("^ column 15")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "prints one block for the task name template and one for a same-named module param" do
    # Issue #1025, marauderxtreme.local_system: a task's own `name:`
    # template and a module `name:` param each read a top-level fact, and
    # ansible-core prints one block per render - the task name's at its
    # value token (tasks/prepare.yml:6:9), the param's at its
    # (tasks/prepare.yml:8:11).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: "Ensure {{ ansible_user_id }} is in group sudo"
            ansible.builtin.user:
              name: "{{ ansible_user_id }}"
              state: present
      PLAYBOOK

    stdout.must_include("TASK [Ensure ")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include(":5:13\n")
    stderr.must_include("5     - name: \"Ensure {{ ansible_user_id }} is in group sudo\"\n")
    stderr.must_include("              ^ column 13")
    stderr.must_include(":7:15\n")
    stderr.must_include("7         name: \"{{ ansible_user_id }}\"\n")
    stderr.must_include("                ^ column 15")
  end

  it "attributes a command-family free-form read to the directive's value token" do
    # Issue #1201, softasap.sa-mailhog: a `shell: |` embedding a fact
    # stores the whole free string as `_raw_params`, tagged at the value's
    # first token - the literal block's `|` - so it prints a block and the
    # when: clause prints its own.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: detect init system
            shell: |
              echo {{ ansible_service_mgr }}
            changed_when: false
          - name: install tools
            debug:
              msg: hi
            when: ansible_os_family == 'Debian'
      PLAYBOOK

    stdout.must_include("TASK [detect init system]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include(":6:14\n")
    stderr.must_include("4   tasks:\n")
    stderr.must_include("5     - name: detect init system\n")
    stderr.must_include("6       shell: |\n")
    stderr.must_include("               ^ column 14")
    stderr.must_include(":12:13\n")
  end

  it "attributes a free-form key=value param read to its key token, not a task name spelling it" do
    # A task's own `- name:` opens its mapping, not a module, so a name
    # spelling `msg=` is not the free-form directive: real anchors the
    # read at the `msg=` token on the module's own line.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: announce msg=opening
            debug: msg="{{ ansible_os_family }}"
      PLAYBOOK

    stdout.must_include("TASK [announce msg=opening]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include(":6:14\n")
    stderr.must_include("6       debug: msg=\"{{ ansible_os_family }}\"\n")
    stderr.must_include("               ^ column 14")
  end

  it "attributes a free-form action:'s command read to the inline module token" do
    # `_normalize_old_style_args` turns the rest of an `action: <module>
    # <args>` value into `_raw_params`, so the read is tagged where that
    # value opens - the module token.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: inlined shell
            action: shell echo {{ ansible_service_mgr }}
            changed_when: false
      PLAYBOOK

    stdout.must_include("TASK [inlined shell]")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include(":6:15\n")
    stderr.must_include("6       action: shell echo {{ ansible_service_mgr }}\n")
    stderr.must_include("                ^ column 15")
  end

  it "files a when: read on the task's own registered result" do
    # Issue #1351, jetune.git: real's TaskExecutor puts a task's raised
    # deprecations on the TASK RESULT, so `register:` sees them - the
    # [DEPRECATION WARNING] block is only their console form. The entry is
    # the same msg without the removal tail, under ansible.builtin, with
    # the version Display appends to the printed block.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gate the read
            block:
              - name: check the version
                command: echo hi
                changed_when: false
                register: version_result

              - name: print the result
                debug:
                  var: version_result
            when: ansible_os_family == ansible_os_family
      PLAYBOOK

    stdout.must_include("TASK [print the result]")
    stdout.scan(/"msg": "#{Regex.escape(FACT_DEPRECATION_MSG)}"/).size.must_equal(1)
    stdout.must_include("\"collection_name\": \"ansible.builtin\"")
    stdout.must_include("\"resolved_name\": \"ansible.builtin\"")
    stdout.must_include("\"type\": null")
    stdout.must_include("\"version\": \"2.24\"")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "files a skipped task's when: read on its registered result" do
    # A when: that ends up False is evaluated inside the same window, so
    # real's skipped result carries the entry too (`changed`, `deprecations`,
    # `failed`, `false_condition`, `skip_reason`, `skipped`).
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: never runs
            debug:
              msg: hi
            register: skipped_result
            when: ansible_os_family == 'NoSuchFamily'

          - name: print the skipped result
            debug:
              var: skipped_result
      PLAYBOOK

    stdout.must_include("TASK [print the skipped result]")
    stdout.must_include("\"skipped\": true")
    stdout.must_include("\"skip_reason\": \"Conditional result was False\"")
    stdout.must_include("\"msg\": \"#{FACT_DEPRECATION_MSG}\"")
    stdout.must_include("\"version\": \"2.24\"")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "files a looped module's read on each item's own result" do
    # Issue #1668, cameronbroe.nvm: real runs every loop ITERATION in its
    # own DeferredWarningContext, so a fact read while templating an item's
    # args rides THAT item's result. The loop aggregate extends its own
    # list from every item's, so the printed result holds one entry per
    # item twice over, while Display still prints one block per Origin.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped reads
            command: echo {{ item }}{{ ansible_os_family[:0] }}
            changed_when: false
            with_items:
              - one
              - two
            register: looped_reads

          - name: print the looped result
            debug:
              var: looped_reads
      PLAYBOOK

    stdout.must_include("TASK [print the looped result]")
    stdout.scan(/"msg": "#{Regex.escape(FACT_DEPRECATION_MSG)}"/).size.must_equal(4)
    stdout.scan(/"version": "2.24"/).size.must_equal(4)
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "files a looped controller-side action's read on each item's own result" do
    # Same per-item filing for the one-at-a-time path (an action the loop
    # executor never batches): the read is raised while the item's own args
    # template, so each of the two items holds one entry and the aggregate
    # extends to two more.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped reads
            debug:
              msg: "{{ item }}-{{ ansible_os_family[:0] }}"
            with_items:
              - one
              - two
            register: looped_reads

          - name: print the looped result
            debug:
              var: looped_reads
      PLAYBOOK

    stdout.must_include("TASK [print the looped result]")
    stdout.scan(/"msg": "#{Regex.escape(FACT_DEPRECATION_MSG)}"/).size.must_equal(4)
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "files a skipped loop item's when: read on that item's result" do
    # Issue #2360, uchida.nvidia-container-runtime: every iteration runs in
    # its own window even when its clause skips it, so each skipped item's
    # skip dict carries the read, printed in that item's own `item=` dict.
    # Real exports the blocks among the declared fields, between `skipped`
    # and `skip_reason`.
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: looped skip
            debug:
              msg: "{{ item }}"
            with_items:
              - one
              - two
            register: skipped_loop
            when: ansible_os_family == 'NoSuchFamily'

          - name: print each skipped item
            set_fact:
              seen: "{{ item }}"
            with_items: "{{ skipped_loop.results }}"
      PLAYBOOK

    stdout.must_include("TASK [print each skipped item]")
    stdout.scan(/'skipped': True, 'deprecations': \[\{'msg': '#{Regex.escape(FACT_DEPRECATION_MSG)}'/).size.must_equal(2)
    stdout.scan(/'skip_reason': 'Conditional result was False'/).size.must_equal(2)
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "leaves the deprecations key out of a -vvv result dump" do
    # CallbackBase._handle_warnings pops `warnings`/`deprecations` off the
    # result before `_dump_results`, at EVERY verbosity - so a -vvv dump
    # of a task whose when: read a fact shows the block and no
    # `deprecations` key, while the registered copy keeps it (see the
    # registered-result specs above).
    stdout, stderr, _dir = run_files({"play.yml" => <<-PLAYBOOK}, ["-vvv"])
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: gated command
            command: echo hi
            changed_when: false
            register: dumped_result
            when: ansible_os_family == ansible_os_family
      PLAYBOOK

    stdout.must_include("TASK [gated command]")
    stdout.must_include("ok: [localhost] => {")
    stdout.wont_include("\"deprecations\"")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "warns once for a with_flattened item list whose leaves read a fact" do
    # Issue #1392, ipr-cnrs.openmanage: a with_flattened repository list
    # holds `state` leaves computed from a default that reads a fact. Real
    # renders the whole list in one templar call and keeps only the first
    # fact access, printing ONE block at the first item's leaf declaration
    # (5:12 below).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - flat
      PLAYBOOK
      "roles/flat/defaults/main.yml" => <<-YAML,
        ---
        deploy_state: '{{ "present" if ansible_system_vendor is search("Dell") else "absent" }}'
        repos:
          - repo: one
            state: '{{ deploy_state if (ansible_distribution_release in ["bookworm"]) else "absent" }}'
          - repo: two
            state: '{{ deploy_state if (ansible_distribution_release in ["bookworm"]) else "absent" }}'
        YAML
      "roles/flat/tasks/main.yml" => <<-YAML,
        ---
        - name: add repo
          ansible.builtin.debug:
            msg: '{{ item.repo }} {{ item.state }}'
          with_flattened:
            - '{{ repos }}'
        YAML
    })

    defaults = File.join(dir, "roles", "flat", "defaults", "main.yml")
    stdout.must_include("TASK [flat : add repo]")
    stdout.scan(/\(item=\{'repo': 'one'/).size.must_equal(1)
    stdout.scan(/\(item=\{'repo': 'two'/).size.must_equal(1)
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{defaults}:5:12\n")
    stderr.must_include("5     state: '{{ deploy_state if (ansible_distribution_release in [\"bookworm\"]) else \"absent\" }}'\n")
    stderr.must_include("^ column 12")
    fact_deprecation_count(stderr).must_equal(1)
  end

  it "stays silent for a boolean fact, whatever reads it" do
    # Issue #2178, vihuhool.postgresql: ansible tags the injected fact
    # VALUE, and its datatag module keeps booleans and nulls untaggable,
    # so a boolean fact never trips the deprecation (`{{ ansible_fips }}`
    # and `when: not ansible_fips` print nothing) while the same shapes
    # over a string fact print their block.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: bool fact in a param
            debug:
              msg: "{{ ansible_fips }}"
          - name: bool fact in a when
            debug:
              msg: hi
            when: not ansible_fips
          - name: string fact still warns
            debug:
              msg: "{{ ansible_os_family }}"
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{playbook}:14:14\n")
  end

  it "warns for list items only up to the one real's render stops at" do
    # Issue #2252, timorunge.freeipa_client: `| join` over a role default's
    # list raises on its FIRST item (an unset caller variable) - real
    # renders a lazy list in order and never reaches the last item's
    # `default(ansible_fqdn)`, so the first task's transcript carries no
    # block. `ignore_errors` keeps the second task running, and real
    # renders the fact item BEFORE the undefined one, so that block is
    # real (one block, at 17:13).
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: unset item before the fact item
            command: "{{ opts | join(' ') }}"
            ignore_errors: true
            vars:
              opts:
                - "--domain={{ freeipa_client_domain }}"
                - "--hostname={{ freeipa_client_fqdn | default(ansible_fqdn) }}"
          - name: fact item before the unset item
            command: "{{ opts | join(' ') }}"
            ignore_errors: true
            vars:
              opts:
                - "--hostname={{ freeipa_client_fqdn | default(ansible_fqdn) }}"
                - "--domain={{ freeipa_client_domain }}"
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{playbook}:17:13\n")
    stderr.wont_include("Origin: #{playbook}:10:13\n")
    # Both tasks fail on the same unset name: 3 mentions per failure chain
    # (the headline, the module-arg msg and the innermost cause). The chain
    # goes to stdout; only the deprecation block reaches stderr.
    stdout.scan(/'freeipa_client_domain' is undefined/).size.must_equal(6)
  end
end

# Ansible post-validates the play context - including a task's own or its
# parent block's become_user: - BEFORE evaluating that task's when:
# (executor/task_executor.py's _execute), so a role default templating
# that keyword prints its block ahead of the clause's own. A conditional
# that then skips the task keeps that block and drops only the keyword
# ERROR the render raised (issue #1414).
describe "INJECT_FACTS_AS_VARS deprecation from a parent block's become_user" do
  it "prints the block before the when: clause the task is gated on" do
    stdout, stderr, dir = run_files(deps_role_files("ansible_os_family != \"Windows\""))

    defaults = File.join(dir, "roles", "deps", "defaults", "main.yml")
    tasks = File.join(dir, "roles", "deps", "tasks", "main.yml")
    stdout.must_include("TASK [deps : install OS packages]")
    fact_deprecation_count(stderr).must_equal(2)
    become_at = stderr.index("Origin: #{defaults}:3:21\n")
    when_at = stderr.index("Origin: #{tasks}:7:13\n")
    become_at.wont_be_nil
    when_at.wont_be_nil
    assert become_at.not_nil! < when_at.not_nil!, stderr
  end

  it "keeps the block for a skipping task instead of dropping it with the task" do
    stdout, stderr, dir = run_files(deps_role_files("false"))

    defaults = File.join(dir, "roles", "deps", "defaults", "main.yml")
    stdout.must_include("skipping: [localhost]")
    stdout.wont_include("FAILED")
    stderr.must_include("Origin: #{defaults}:3:21\n")
    fact_deprecation_count(stderr).must_equal(1)
  end

  # Batching (off the local connection) must still evaluate the parent
  # block's play-context keyword before a member's when: (issue #1427).
  # Needs a reachable test sshd (see batch_when_error_side_effects_test.cr's
  # header for the throwaway setup), like the other batch specs.
  it "prints the become_user block before a batched member's when: block" do
    host = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
    port = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
    user = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
    key = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"
    reachable = begin
      File.exists?(key) && (TCPSocket.new(host, port, connect_timeout: 1).close; true)
    rescue Socket::ConnectError | Socket::Addrinfo::Error | IO::TimeoutError
      false
    end
    skip "no reachable test sshd (see batch_when_error_side_effects_test.cr's header)" unless reachable

    inventory = "[target]\ntarget ansible_connection=ssh ansible_host=#{host} " \
                "ansible_user=#{user} ansible_port=#{port} " \
                "ansible_ssh_private_key_file=#{key} " \
                "ansible_ssh_common_args='-o StrictHostKeyChecking=no " \
                "-o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -o ConnectTimeout=5'\n"
    # become: stays False (the throwaway sshd has no become password), but
    # ansible still templates become_user: and so still reads the fact.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: target
        gather_facts: true
        roles:
          - deps
      PLAYBOOK
      "inventory.ini"                => inventory,
      "roles/deps/defaults/main.yml" => <<-YAML,
      ---
      deps_priv_esc: False
      deps_priv_esc_user: '{{ (ansible_os_family == "Windows") | ternary("System", "root") }}'
      YAML
      "roles/deps/tasks/main.yml" => <<-YAML,
      ---
      - name: install unarchive deps
        become: '{{ deps_priv_esc }}'
        become_user: '{{ deps_priv_esc_user }}'
        block:
          - name: install OS packages
            when: ansible_os_family != "Windows"
            ansible.builtin.debug:
              msg: hi
          - name: install PowerShell module
            when: ansible_os_family == "Windows"
            ansible.builtin.debug:
              msg: hi
      YAML
    }, ["--check"], inventory: "inventory.ini")

    defaults = File.join(dir, "roles", "deps", "defaults", "main.yml")
    tasks = File.join(dir, "roles", "deps", "tasks", "main.yml")
    stdout.must_include("skipping: [target]")
    fact_deprecation_count(stderr).must_equal(3)
    become_at = stderr.index("Origin: #{defaults}:3:")
    first_when_at = stderr.index("Origin: #{tasks}:7:")
    second_when_at = stderr.index("Origin: #{tasks}:11:")
    become_at.wont_be_nil
    first_when_at.wont_be_nil
    second_when_at.wont_be_nil
    assert become_at.not_nil! < first_when_at.not_nil!, stderr
    assert first_when_at.not_nil! < second_when_at.not_nil!, stderr
  end

  it "reports a hostvars-mediated fact read in a task param" do
    # Issue #1596's shape: fetching a gathered fact out of a
    # `hostvars[...]` entry reads the value ansible TAGGED at injection,
    # so it warns wherever the read happens (whole-span param, mixed
    # text), while merely sizing the entry never reads a tagged value.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: whole span
            debug:
              msg: "{{ hostvars[inventory_hostname]['ansible_default_ipv4']['address'] }}"
          - name: mixed text
            debug:
              msg: "family {{ hostvars[inventory_hostname]['ansible_os_family'] }}"
          - name: no fact read
            debug:
              msg: "keys {{ hostvars[inventory_hostname] | length }}"
      PLAYBOOK
    })

    stdout.must_include("TASK [no fact read]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:14\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:10:14\n")
  end

  it "reports a hostvars.get() entry read in a task param" do
    # Issue #2337, macunha1.confluent_kafka: ansible's HostVars is a
    # Mapping, so `.get(<host>)` funnels through __getitem__ and hands back
    # the SAME tagged entry as `hostvars[<host>]`; merely holding the
    # entry (sizing it) reads no tagged value and stays silent.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: whole span
            debug:
              msg: "{{ hostvars.get(inventory_hostname).ansible_default_ipv4.address }}"
          - name: mixed text
            debug:
              msg: "family {{ hostvars.get(inventory_hostname).ansible_os_family }}"
          - name: no fact read
            debug:
              msg: "keys {{ hostvars.get(inventory_hostname) | length }}"
      PLAYBOOK
    })

    stdout.must_include("TASK [no fact read]")
    fact_deprecation_count(stderr).must_equal(2)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:7:14\n")
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:10:14\n")
  end

  it "stays silent for a hostvars fact read on a host the inventory lacks" do
    # Issue #2218, scicore.slurm: hostvars hands back an undefined Marker
    # for a host the inventory does not carry, so no variable dict is
    # fetched and no tagged fact is read; reading a host that DOES exist
    # still warns.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          target_host: nope.cluster.com
        tasks:
          - name: missing host entry
            debug:
              msg: "family {{ hostvars[target_host]['ansible_os_family'] }}"
            ignore_errors: true
          - name: real host entry
            debug:
              msg: "family {{ hostvars[inventory_hostname]['ansible_os_family'] }}"
      PLAYBOOK
    })

    stdout.must_include("Error while resolving value for 'msg': hostvars['nope.cluster.com']")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{File.join(dir, "play.yml")}:13:14\n")
  end

  it "reports a hostvars-mediated fact read in a lookup('template') render" do
    # Issue #1596, jedimt.haproxy: a haproxy.j2 reading a hostvars fact
    # and then failing on an undefined `groups[...]` member prints the
    # block, Origin'd at the template FILE, before the render raises.
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - probe
      PLAYBOOK
      "roles/probe/tasks/main.yml" => <<-TASKS,
      - name: render from a role
        debug:
          msg: "{{ lookup('ansible.builtin.template', 'probe.j2') }}"
      TASKS
      "roles/probe/templates/probe.j2" => <<-TEMPLATE,
      address {{ hostvars[inventory_hostname]['ansible_default_ipv4']['address'] }}
      missing {{ groups['no_such_group'][0] }}
      TEMPLATE
    })

    template = File.join(dir, "roles", "probe", "templates", "probe.j2")
    stderr.must_include(FACT_DEPRECATION_HEADER)
    stderr.must_include("Origin: #{template}\n")
    # The render itself still fails on the later lookup, with the file as
    # the innermost Origin.
    stdout.must_include("has no attribute 'no_such_group'")
  end
end

# Real post-validates a task's play context - become: included - BEFORE it
# evaluates that task's when: (`executor/task_executor.py`'s `_execute`), so a
# conditional that skips the task keeps the block that render printed and
# drops only the keyword's own error (issue #1845).
describe "INJECT_FACTS_AS_VARS deprecation from a become: keyword" do
  it "prints a skipped block's block-level become: block before its when: block" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - block:
              - block:
                  - name: Force update brew after installation.
                    debug:
                      msg: ok
                become: "{{ (homebrew_user != ansible_user_id) | bool }}"
                become_user: "{{ homebrew_user }}"
            when: ansible_distribution == 'NoSuchOS'
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    stdout.must_include("TASK [Force update brew after installation.]")
    stdout.must_include("skipping: [localhost]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    become_at = stderr.index("Origin: #{playbook}:10:19\n")
    when_at = stderr.index("Origin: #{playbook}:12:13\n")
    become_at.wont_be_nil
    when_at.wont_be_nil
    assert become_at.not_nil! < when_at.not_nil!, stderr
  end

  it "prints a skipped task's own become: block" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: inner task
            debug:
              msg: ok
            become: "{{ ansible_user_id != '' }}"
            when: ansible_distribution == 'NoSuchOS'
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    stdout.must_include("skipping: [localhost]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    become_at = stderr.index("Origin: #{playbook}:8:15\n")
    when_at = stderr.index("Origin: #{playbook}:9:13\n")
    become_at.wont_be_nil
    when_at.wont_be_nil
    assert become_at.not_nil! < when_at.not_nil!, stderr
  end
end

# ansible templates each task keyword (`no_log:`, `ignore_errors:`, ...) as
# its own YAML scalar operation, so a top-level fact read inside a templated
# keyword deprecates at that keyword's value token. Both keywords below share
# the keyword-template-site wrapper - issue #3090, issmirnov.compile_zsh's
# failed `make install` task lost the no_log: block completely.
describe "INJECT_FACTS_AS_VARS deprecation from a templated task keyword" do
  it "prints a no_log: fact read at the keyword value token" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: no_log fact read
            ansible.builtin.command: /bin/false
            ignore_errors: yes
            no_log: "{{ ansible_os_family == ansible_os_family }}"
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    stdout.wont_include("FAILED! => {\"changed\": true")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{playbook}:8:15\n")
    stderr.must_include("8       no_log: \"{{ ansible_os_family == ansible_os_family }}\"\n")
    stderr.must_include("                ^ column 15")
  end

  it "prints an ignore_errors: fact read at the keyword value token" do
    _stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: ignore_errors fact read
            ansible.builtin.command: /bin/false
            ignore_errors: "{{ ansible_os_family == ansible_os_family }}"
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    fact_deprecation_count(stderr).must_equal(1)
    stderr.must_include("Origin: #{playbook}:7:22\n")
    stderr.must_include("7       ignore_errors: \"{{ ansible_os_family == ansible_os_family }}\"\n")
    stderr.must_include("                       ^ column 22")
  end
end

# A task a dynamic include loads is a real task of its own, so real's
# play-context post-validation re-templates the block-level become-family
# keywords it inherited - and a top-level fact read there warns at the
# BLOCK's value token, a line the loaded task's own file does not hold
# (Comcast.sdkman's "Run SDKMAN tasks" block, issue #2107). A block whose
# own when: is False keeps both keyword blocks too: real templates become:
# and become_user: before evaluating the conditional, in PlayContext's
# declared field order.
describe "INJECT_FACTS_AS_VARS deprecation from a block around a dynamic include" do
  it "prints both keyword blocks for a block its when: skips" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - block:
              - name: inner task
                debug:
                  msg: ok
            become: "{{ ansible_user_id == '' }}"
            become_user: "{{ ansible_user_id }}"
            when: false
      PLAYBOOK
    })

    playbook = File.join(dir, "play.yml")
    stdout.must_include("TASK [inner task]")
    stdout.must_include("skipping: [localhost]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    become_at = stderr.index("Origin: #{playbook}:9:15\n")
    become_user_at = stderr.index("Origin: #{playbook}:10:20\n")
    become_at.wont_be_nil
    become_user_at.wont_be_nil
    assert become_at.not_nil! < become_user_at.not_nil!, stderr
  end

  it "attributes an included task's inherited keyword reads to the block" do
    stdout, stderr, dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - block:
              - name: include inner
                include_tasks: inner.yml
            become: "{{ ansible_user_id == '' }}"
            become_user: "{{ ansible_user_id }}"
      PLAYBOOK
      "inner.yml" => <<-YAML,
      - name: inner task
        debug:
          msg: ok
      YAML
    })

    playbook = File.join(dir, "play.yml")
    stdout.must_include("TASK [inner task]")
    stdout.wont_include("FAILED")
    fact_deprecation_count(stderr).must_equal(2)
    become_at = stderr.index("Origin: #{playbook}:8:15\n")
    become_user_at = stderr.index("Origin: #{playbook}:9:20\n")
    become_at.wont_be_nil
    become_user_at.wont_be_nil
    assert become_at.not_nil! < become_user_at.not_nil!, stderr
  end
end

# Issue #2251, mrlesmithjr.etc-hosts: real reports the `Deprecated` tags one
# template render trips in first-access order, and a jinja2 frame resolves
# every name it loads at frame entry, in first-occurrence order. The order
# is not fixed: a root-frame fact read prints before `play_hosts`, while a
# root-frame `play_hosts` and a fact read that resolves later prints
# `play_hosts` first.
describe "INJECT_FACTS_AS_VARS and play_hosts block order" do
  it "follows the template's own read order" do
    play_hosts_text = "The `play_hosts` magic variable is deprecated."

    stdout, stderr, _dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: fact root load first
            ansible.builtin.template:
              src: fact_first.j2
              dest: "{{ playbook_dir }}/fact_first.out"
      PLAYBOOK
      "templates/fact_first.j2" => <<-J2,
      {% if ansible_domain == '' %}x{% endif %}
      {% for host in play_hosts %}{{ host }} {% endfor %}
      J2
    })

    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_TEXT)
    stderr.must_include(play_hosts_text)
    fact_at = stderr.index(FACT_DEPRECATION_TEXT)
    hosts_at = stderr.index(play_hosts_text)
    fact_at.wont_be_nil
    hosts_at.wont_be_nil
    assert fact_at.not_nil! < hosts_at.not_nil!, stderr

    stdout, stderr, _dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: play_hosts root load first
            ansible.builtin.template:
              src: hosts_first.j2
              dest: "{{ playbook_dir }}/hosts_first.out"
      PLAYBOOK
      "templates/hosts_first.j2" => <<-J2,
      {% for host in play_hosts %}{{ ansible_domain }}{% endfor %}
      J2
    })

    stdout.wont_include("FAILED")
    stderr.must_include(FACT_DEPRECATION_TEXT)
    stderr.must_include(play_hosts_text)
    fact_at = stderr.index(FACT_DEPRECATION_TEXT)
    hosts_at = stderr.index(play_hosts_text)
    fact_at.wont_be_nil
    hosts_at.wont_be_nil
    assert hosts_at.not_nil! < fact_at.not_nil!, stderr
  end
end

# Issue #2262: a role's filter_plugins import block prints at the first
# real filter compile, not at a task vars pre-render.
describe "INJECT_FACTS_AS_VARS deprecation from a role filter_plugins import" do
  it "prints its import block at the first real filter compile, not at a task vars pre-render" do
    _stdout, stderr, _dir = run_files({
      "play.yml" => <<-PLAYBOOK,
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - filter_import
      PLAYBOOK
      "roles/filter_import/filter_plugins/role.py" => <<-PYTHON,
      from ansible.module_utils.common._collections_compat import Mapping


      class FilterModule(object):
          def filters(self):
              return {}
      PYTHON
      "roles/filter_import/tasks/main.yml" => <<-YAML,
      - name: include for {{ ansible_system }}
        ansible.builtin.include_vars: "{{ lookup('first_found', params) }}"
        vars:
          params:
            paths:
              - "vars"
            files:
              - "{{ ansible_distribution | lower }}.yml"
              - default.yml
            skip: true
      YAML
      "roles/filter_import/vars/default.yml" => "---\nplaceholder: true\n",
    })

    # Real renders only the name at the banner, so its fact block comes
    # first; the `params` value is templated at the render that consumes it,
    # and that compile - the run's first filter-bearing one - imports the
    # role's plugin file, printing its `_collections_compat` block before the
    # `files` leaf's own fact block.
    compat = "The `ansible.module_utils.common._collections_compat` module is deprecated."
    stderr.must_include(FACT_DEPRECATION_TEXT)
    stderr.must_include(compat)
    name_at = stderr.index(FACT_DEPRECATION_TEXT)
    compat_at = stderr.index(compat)
    files_at = name_at.try { |offset| stderr.index(FACT_DEPRECATION_TEXT, offset + 1) }
    name_at.wont_be_nil
    compat_at.wont_be_nil
    files_at.wont_be_nil
    assert name_at.not_nil! < compat_at.not_nil!, stderr
    assert compat_at.not_nil! < files_at.not_nil!, stderr
  end
end

describe "INJECT_FACTS_AS_VARS deprecation from a template dict iteration" do
  it "attributes a dict.items() value's fact read to the default's declaration" do
    _stdout, stderr, dir = run_files(dict_iteration_files(
      "{% for key, value in role_task.data.items() -%}\n{{ key }} = {{ value }}\n{% endfor -%}\n"))

    stderr.must_include(FACT_DEPRECATION_TEXT)
    stderr.must_include("Origin: #{dir}/roles/r/defaults/main.yml:4:24\n")
    stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
  end

  it "stays silent for a dict.keys() iteration that reads no value" do
    stdout, stderr, _dir = run_files(dict_iteration_files(
      "{% for key in role_task.data.keys() -%}\n{{ key }}\n{% endfor -%}\n"))

    stdout.wont_include("FAILED")
    stderr.wont_include(FACT_DEPRECATION_TEXT)
  end
end
