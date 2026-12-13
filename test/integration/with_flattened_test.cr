require "../minitest_helper"

# Runs the compiled binary against a real playbook (not --check mode,
# real localhost connection) since this bug is specifically about
# TaskExecutor#resolve_loop_flattened, a private method not reachable
# from a unit spec without constructing a whole TaskExecutor.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("with-flattened-spec", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "with_community.general.flattened:" do
  it "keeps literal string sources, not just a templated {{ var }} source" do
    # Real bug found regression-testing geerlingguy... no, found running
    # dev-sec.os-hardening's own "find files with write-permissions for
    # group" task: `with_flattened: ['/usr/local/sbin', '/usr/local/bin',
    # ..., "{{ os_env_extra_user_paths }}"]` (os_env_extra_user_paths
    # defaults to `[]`). #resolve_loop_flattened's own #resolve_template_
    # value only understands a bare `{{ var }}` reference - for every
    # literal path string (not template-shaped at all) it returned nil,
    # and `next unless value` silently DROPPED the literal source
    # entirely instead of contributing it as one item. The whole loop
    # produced ZERO items instead of the literal paths, and the task
    # (which ansible-playbook runs against all 6 real directories)
    # failed outright with "find: 'undefined': No such file or
    # directory" - LoopResolver's own (dead, never-called) with_flattened
    # module method got this right, misleadingly making the bug look
    # already-fixed on a first read of the code.
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          extra_paths: []
        tasks:
          - name: flattened loop
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_community.general.flattened:
              - '/usr/local/sbin'
              - '/usr/local/bin'
              - "{{ extra_paths }}"
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 2
                - result.results[0].msg == "/usr/local/sbin"
                - result.results[1].msg == "/usr/local/bin"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "recognizes the with_flattened: short alias, not just the FQCN form" do
    # Real bug found on the SAME dev-sec.os-hardening task as the one
    # above - the role actually writes the short lookup-plugin-name
    # alias `with_flattened:`, not the FQCN `with_community.general.
    # flattened:` this spec file's other example uses. The parser only
    # ever recognized the FQCN spelling (in both the loop_flattened
    # extraction AND the special_keys allowlist that decides "is this a
    # loop keyword or the module name") - `with_flattened:` fell through
    # entirely unrecognized, so the task ran exactly ONCE, not looped at
    # all, with `item` completely unbound (`{{ item }}` rendered the
    # literal string "undefined").
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          extra_paths: []
        tasks:
          - name: flattened loop
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_flattened:
              - '/usr/local/sbin'
              - '/usr/local/bin'
              - "{{ extra_paths }}"
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 2
                - result.results[0].msg == "/usr/local/sbin"
                - result.results[1].msg == "/usr/local/bin"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "evaluates a filter-chain source, not just a bare {{ var }} reference" do
    # Real bug found on a SIBLING dev-sec.os-hardening task: "change
    # system accounts not on the user provided ignore-list" writes
    # `with_flattened: - '{{ sys_accs_cond | default([]) |
    # difference(os_ignore_users) | list }}'` - a filter chain, not a
    # bare variable. #resolve_template_value only understands a bare
    # `{{ var }}`/`{{ var.dotted }}` shape, so it returned nil, and
    # (even after the literal-source fix above) the whole filter-chain
    # TEXT got substituted and pushed as ONE STRING item instead of
    # being evaluated and flattened - `user: name={{ item }}` then
    # tried to useradd a single literal string containing every
    # username joined by commas inside brackets, which real useradd
    # rejects outright as an invalid username.
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          sys_accs_cond: ["a", "b", "c", "d"]
          os_ignore_users: ["b"]
        tasks:
          - name: filter-chain flattened source
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_flattened:
              - '{{ sys_accs_cond | default([]) | difference(os_ignore_users) | list }}'
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 3
                - result.results[0].msg == "a"
                - result.results[1].msg == "c"
                - result.results[2].msg == "d"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "splices an element that is itself a template resolving to an empty list" do
    # Real bug found benchmarking ypid.wine (issue #801): its
    # `wine__base_packages` default is a list whose first two elements are
    # whole-element templates (`'{{ [ "wine32" ] if (ansible_distribution
    # == "Debian") else [] }}'`) that resolve to EMPTY LISTS off Debian.
    # Ansible templates the resolved source list's elements to their
    # native types BEFORE the flattened lookup's one-level flatten, so the
    # empty lists splice away and only the real packages iterate. Splicing
    # the still-unrendered `{{ ... }}` strings instead handed back one
    # bogus `item=[]` iteration per empty element (cold phase:
    # ansible=[changed,changed,changed] vs krikri=[ok,ok,changed,...]).
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          ansible_distribution: "Ubuntu"
          wine__base_packages:
            - '{{ [ "wine32" ] if (ansible_distribution == "Debian") else [] }}'
            - '{{ [ "libwine-print:i386" ] if (ansible_distribution == "Debian") else [] }}'
            - 'winetricks'
            - 'cups-bsd'
        tasks:
          - name: flattened loop over templated-element list
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_flattened: '{{ wine__base_packages }}'
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 2
                - result.results[0].msg == "winetricks"
                - result.results[1].msg == "cups-bsd"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "still flattens a non-empty templated list source into the result (no regression)" do
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          extra_paths: ["/opt/a", "/opt/b"]
        tasks:
          - name: flattened loop
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_community.general.flattened:
              - '/usr/local/sbin'
              - "{{ extra_paths }}"
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 3
                - result.results[0].msg == "/usr/local/sbin"
                - result.results[1].msg == "/opt/a"
                - result.results[2].msg == "/opt/b"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "iterates the elements of a {%-led source rendering to a list" do
    # Real bug found benchmarking ypid.dm (issue #1991): "Ensure alternative
    # display managers are absent" writes its with_flattened: source as
    # `{% set list = [] %}...{{ list }}`. #resolve_template_value only
    # understands a bare `{{ name }}` reference and the complex-template
    # fallback only triggers on a source STARTING with `{{`, so this shape
    # fell to the literal-source branch, which pushed the rendered text
    # whole - real renders it to the native list and iterates `gdm3`
    # (observed: `ok: [host] => (item=gdm3)`), krikri bound the repr text
    # `['gdm3']` as one item.
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          dm__name: 'lightdm'
          dm__package_map:
            lightdm: 'lightdm'
            gdm: 'gdm3'
        tasks:
          - name: flattened loop over a {%-led source
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_flattened: '{% set list = [] %}{% for name in dm__package_map | reject("equalto", dm__name) | list %}{% set _ = list.append(dm__package_map[name]) %}{% endfor %}{{ list }}'
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 1
                - result.results[0].msg == "gdm3"
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end
end
