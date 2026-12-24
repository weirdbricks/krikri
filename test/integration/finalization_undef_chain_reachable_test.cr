require "../minitest_helper"
require "file_utils"

# issue #36: the fourth "<<< caused by >>>" stanza (the bare "'x' is
# undefined" message with its Origin at the DEFINITION whose own value
# failed) was suppressed when MORE THAN ONE var layer failed with the
# same message - real 2.19.11 only follows the vars actually reachable
# from the failing arg (msg -> jail_name -> jail_net_ip here), so an
# unrelated role var that also mentions jail_net_ip (and fails with the
# same message) doesn't make the origin ambiguous. The Origin must point
# at jail_name's role-defaults line, not at the unreachable var's file.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "task-arg undef-chain stanza with multiple failing vars" do
  it "emits the stanza through the vars reachable from the failing arg only" do
    tempdir = File.tempname("undef-chain-reach").tap { |dir| Dir.mkdir(dir) }
    role = File.join(tempdir, "roles", "chainrole")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "vars"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    playbook = File.join(tempdir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        roles:
          - chainrole
      YAML
    defaults_file = File.join(role, "defaults", "main.yml")
    File.write(defaults_file, <<-YAML)
      jail_domain: 'darkcity'
      jail_net_if: em0
      jail_name: '{{ jail_net_ip }}'
      YAML
    vars_file = File.join(role, "vars", "main.yml")
    File.write(vars_file, <<-YAML)
      ifconfig_net_if_line: 'x{{ jail_net_if }}{{ jail_net_ip }}'
      YAML
    tasks_file = File.join(role, "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      - debug: msg='Running tasks for jail {{ jail_name }}'
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    # Two var layers fail with "'jail_net_ip' is undefined" (jail_name in
    # defaults, ifconfig_net_if_line in role vars), but only jail_name is
    # reachable from the msg param - so the stanza appears exactly once,
    # pointing at jail_name's definition.
    stanza = "'jail_net_ip' is undefined\nOrigin: #{File.expand_path(defaults_file)}:3:12\n\n1 jail_domain: 'darkcity'\n2 jail_net_if: em0\n3 jail_name: '{{ jail_net_ip }}'\n             ^ column 12\n\n"
    text.scan(stanza).size.must_equal(1, text)
    # the unreachable sibling's definition must not be mistaken for the origin
    text.wont_include("Origin: #{File.expand_path(vars_file)}")
  ensure
    FileUtils.rm_rf(tempdir) if tempdir
  end

  # Issue #500 - the missing-name gate matched the name as a bare
  # SUBSTRING, so a candidate value that only names it inside a longer
  # identifier (`key`'s value names `a_domains` while `domains` is the
  # missing name) also counted as a defining site and made the origin
  # ambiguous - real still follows the chain to the stanza.
  it "emits the stanza when a sibling value only contains the missing name inside a longer identifier" do
    tempdir = File.tempname("undef-chain-substr").tap { |dir| Dir.mkdir(dir) }
    role = File.join(tempdir, "roles", "substrrole")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    playbook = File.join(tempdir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        roles:
          - substrrole
      YAML
    defaults_file = File.join(role, "defaults", "main.yml")
    File.write(defaults_file, <<-YAML)
      a_domains: '{{ domains }}'
      key: "{{ fallback | default(a_domains[0]) }}"
      YAML
    tasks_file = File.join(role, "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      - ansible.builtin.debug:
          msg: "{{ key }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    stanza = "'domains' is undefined\nOrigin: #{File.expand_path(defaults_file)}:1:12"
    text.must_include(stanza)
  ensure
    FileUtils.rm_rf(tempdir) if tempdir
  end

  # Issue #2995 - two candidates failed with the same message and only the
  # intermediate definition between them did NOT name the missing variable, so
  # the old direct-mention check kept both and dropped the fourth stanza.
  it "emits the stanza through an intermediate definition between two candidates" do
    tempdir = File.tempname("undef-chain-intermediate").tap { |dir| Dir.mkdir(dir) }
    role = File.join(tempdir, "roles", "envrole")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    playbook = File.join(tempdir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        roles:
          - envrole
      YAML
    defaults_file = File.join(role, "defaults", "main.yml")
    File.write(defaults_file, <<-YAML)
      project_home: "{{ andock_home }}/projects/{{ project_name }}"
      envs_path: "{{ project_home }}/envs"
      environment_path: "{{ envs_path }}/{{ project_name }}--{{ branch }}"
      andock_home: /tmp/andock
      branch: master
      YAML
    tasks_file = File.join(role, "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      - name: "Check if the environment already exists"
        stat:
          path: "{{ environment_path }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("Error while resolving value for 'path'.\nOrigin: #{File.expand_path(tasks_file)}:3:11")
    text.must_include("'project_name' is undefined\nOrigin: #{File.expand_path(defaults_file)}:1:15")
  ensure
    FileUtils.rm_rf(tempdir) if tempdir
  end

  # Issue #3290 - the reachability BFS used by the origin-candidate scan
  # did not strip quoted literals, so a sibling var named only inside a
  # quoted string/filter argument (here `select('search', 'sibling_var')`
  # and the list literal `['sibling_var']`) looked reachable; with both
  # candidates surviving, the exactly-one-match filter dropped the
  # innermost stanza real ansible prints.
  it "emits the stanza when a sibling var is named only inside a quoted literal in the failing arg" do
    tempdir = File.tempname("undef-chain-quoted").tap { |dir| Dir.mkdir(dir) }
    role = File.join(tempdir, "roles", "quotedrole")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    playbook = File.join(tempdir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        roles:
          - quotedrole
      YAML
    defaults_file = File.join(role, "defaults", "main.yml")
    File.write(defaults_file, <<-YAML)
      real_var: '{{ missing_3290 }}'
      sibling_var: '{{ missing_3290 }}'
      YAML
    tasks_file = File.join(role, "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      - debug:
          msg: "{{ real_var }} {{ ['sibling_var'] | select('search', 'sibling_var') | list | first }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    stanza = "'missing_3290' is undefined\nOrigin: #{File.expand_path(defaults_file)}:1:11"
    text.scan(stanza).size.must_equal(1, text)
  ensure
    FileUtils.rm_rf(tempdir) if tempdir
  end

  # Issue #3290 (regression leg) - the quoted-literal stripping must not
  # blank a seed whose OUTER quotes are YAML/keyword source quoting:
  # `become_user: "{{ routed_var }}"` reaches its seed as the raw source
  # line including the quotes, and `"{{ ... }}"` must still name
  # routed_var, while the unreachable sibling failing with the same
  # message stays filtered out (the three-link chain against real
  # ansible-playbook 2.21.6, same shape as ansible_ssh_user_alias_test).
  it "emits the three-link chain for a quoted keyword seed through a role default" do
    tempdir = File.tempname("undef-chain-keyword").tap { |dir| Dir.mkdir(dir) }
    role = File.join(tempdir, "roles", "kwrole")
    FileUtils.mkdir_p(File.join(role, "tasks"))
    FileUtils.mkdir_p(File.join(role, "defaults"))
    playbook = File.join(tempdir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - kwrole
      YAML
    defaults_file = File.join(role, "defaults", "main.yml")
    File.write(defaults_file, <<-YAML)
      routed_var: "{{ missing_3290 }}"
      sibling_var: "{{ missing_3290 }}"
      YAML
    tasks_file = File.join(role, "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      ---
      - name: routed
        ansible.builtin.command: /bin/true
        become: false
        become_user: "{{ routed_var }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("Error processing keyword 'become_user'.\nOrigin")
    stanza = "'missing_3290' is undefined\nOrigin: #{File.expand_path(defaults_file)}:1:13"
    text.scan(stanza).size.must_equal(1, text)
    text.wont_include("Origin: #{File.expand_path(defaults_file)}:2:")
  ensure
    FileUtils.rm_rf(tempdir) if tempdir
  end
end
