require "../minitest_helper"

# Regression spec for issue #613: a looped include_tasks whose no_log
# resolves true must censor the loop item on ansible's per-iteration
# lines - `included: <path> for localhost => (item=(censored due to
# no_log))` and the matching skipping: line - never print the raw item,
# which can itself be the secret. Real ansible-playbook (2.19) censors
# these lines; previously krikri printed the item verbatim.
#
# Drives the compiled binary (the display layer is puts-based), same
# harness style as no_log_delegate_display_test.cr.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_include_playbook(yaml : String)
  include_file = File.tempname("no-log-include-loop", ".yml")
  File.write(include_file, "- debug:\n    msg: included ok\n")
  playbook = File.tempname("no-log-include-loop", ".yml")
  File.write(playbook, yaml.gsub("{{ INCLUDE_PATH }}", include_file))
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(include_file) if include_file && File.exists?(include_file)
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "no_log censoring on looped include item labels" do
  it "censors the loop item on an included line for a no_log include_tasks" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: true
        tasks:
          - name: secret include
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(false) }}"
            loop:
              - very-secret-item
      YAML

    output.must_include("(item=(censored due to no_log))")
    output.wont_include("very-secret-item")
  end

  it "censors the loop item on the skipping line for a no_log include_tasks" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: true
        tasks:
          - name: secret include skip
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(false) }}"
            when: false
            loop:
              - very-secret-item
      YAML

    output.must_include("skipping: [localhost] => (item=(censored due to no_log))")
    output.wont_include("very-secret-item")
  end

  it "prints the raw loop item when no_log is a literal false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain include
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: false
            loop:
              - plain-item
      YAML

    output.must_include("(item=plain-item)")
  end

  it "censors the loop item on an included line for a templated no_log that resolves false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: false
        tasks:
          - name: templated-false include
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(false) }}"
            loop:
              - templated-false-item
      YAML

    output.must_include("(item=(censored due to no_log))")
    output.wont_include("templated-false-item")
  end

  it "censors the loop item on a skipping line for a templated no_log that resolves false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: false
        tasks:
          - name: templated-false include skip
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(false) }}"
            when: false
            loop:
              - skip-plain-item
      YAML

    # The skip is recorded before no_log is post-validated, so real still
    # censors the item result on the RAW templated value and its label
    # lookup falls through to None (issue #1088, live-verified vs 2.21.6).
    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("skip-plain-item")
    output.wont_include("censored due to no_log")
  end

  # A quoted "false" is a non-empty string to ansible, so the pre-
  # validation censoring treats it exactly like the templated spelling
  # (issue #1088, live-verified vs 2.21.6).
  it "censors the loop item on an included line for a quoted string no_log" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: quoted-false include
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "false"
            loop:
              - quoted-false-item
      YAML

    output.must_include("(item=(censored due to no_log))")
    output.wont_include("quoted-false-item")
  end
end

# Regression spec for issue #805 (Temelio.secrets): a NON-looped
# include_tasks with no_log prints `included: <path> for <host> =>
# (item=(censored due to no_log))` in real ansible - the callback's
# _get_item_label reads _ansible_no_log off the IncludedFile's special
# vars, which process_include_results sets for ANY no_log include, loop
# or not - so the censored label is truthy on its own even though no loop
# item exists. Krikri used to print the included: line bare.
describe "no_log include_tasks without a loop" do
  it "prints the censored item suffix on a non-looped no_log include" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: no_log include without loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: True
      YAML

    included_line = output.lines.find!(&.starts_with?("included: "))
    included_line.must_match(%r{^included: \S+ for localhost => \(item=\(censored due to no_log\)\)$})
  end

  it "prints the included line bare for a templated no_log resolving false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: false
        tasks:
          - name: templated-false include without loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(false) }}"
      YAML

    included_line = output.lines.find!(&.starts_with?("included: "))
    included_line.must_match(%r{^included: \S+ for localhost$})
    output.wont_include("censored due to no_log")
  end
end

# Issue #2378: a `no_log: "{{ x | default(omit) }}"` renders to the omit
# sentinel, and real's default callback raises exporting such a skip
# result - so no skipping: line reaches the console, only the
# dispatch-failure warning, which real prints once per callback hook.
# stylers.ansible-gitlab-runner's looped "(Unix) Register GitLab Runner"
# include_tasks: is skipped by its when: under exactly that no_log and
# real's transcript carries the banner with no result line at all.
private def run_include_role_playbook(yaml : String)
  dir = PluginSpecHelper.tmp_path("no-log-include-role-#{Random::Secure.hex(4)}")
  role_tasks = File.join(dir, "roles", "no_log_stub", "tasks")
  FileUtils.mkdir_p(role_tasks)
  File.write(File.join(role_tasks, "main.yml"), "- debug:\n    msg: role ran\n")
  playbook = File.join(dir, "playbook.yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

describe "include skips under a no_log that renders to omit" do
  it "prints no item or aggregate skip line for a looped include_tasks" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: omitted no_log include loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(omit) }}"
            when: false
            loop:
              - very-secret-item
      YAML

    output.wont_include("skipping:")
    output.must_include("Callback dispatch 'v2_runner_item_on_skipped' failed")
    output.must_include("Callback dispatch 'v2_runner_on_skipped' failed")
    output.must_include("skipped=1")
  end

  it "prints no skip line for a non-looped include_tasks" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: omitted no_log include
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(omit) }}"
            when: false
      YAML

    output.wont_include("skipping:")
    output.must_include("Callback dispatch 'v2_runner_on_skipped' failed")
    output.must_include("skipped=1")
  end

  it "prints no skip line for a looped include_role" do
    _status, output = run_include_role_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: omitted no_log include role loop
            include_role:
              name: no_log_stub
            no_log: "{{ secret_flag | default(omit) }}"
            when: false
            loop:
              - very-secret-item
      YAML

    output.wont_include("skipping:")
    output.must_include("Callback dispatch 'v2_runner_item_on_skipped' failed")
    output.must_include("skipped=1")
  end

  it "keeps the skip lines when the same no_log resolves false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: false
        tasks:
          - name: defined-false no_log include loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag }}"
            when: false
            loop:
              - very-secret-item
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.must_include("skipping: [localhost]")
    output.wont_include("Callback dispatch")
  end
end

# Issue #2384: the loop item's LABEL rides the same display the crashing
# export kills. Real resolves it from the "skipping:" line it never renders,
# so an item carrying a deprecated-fact value does not trip the loop_var
# INJECT_FACTS_AS_VARS block either - stylers.ansible-gitlab-runner's looped
# include iterates a role default whose runner name is `{{ ansible_hostname }}`
# under a `no_log: "{{ x | default(omit) }}"`.
describe "include skip labels under a no_log that renders to omit" do
  it "prints no loop_var block for a fact-bearing item's skipped looped include" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          runners:
            - name: "{{ ansible_hostname }}"
        tasks:
          - name: omitted no_log include loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag | default(omit) }}"
            when: false
            loop: "{{ runners }}"
            loop_control:
              loop_var: runner
      YAML

    # Only the loop source's own render warns.
    output.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(1)
    output.wont_include("loop_var: runner")
    output.must_include("Callback dispatch 'v2_runner_item_on_skipped' failed")
    output.must_include("Callback dispatch 'v2_runner_on_skipped' failed")
  end

  it "keeps the loop_var block when the same no_log resolves false" do
    _status, output = run_include_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          secret_flag: false
          runners:
            - name: "{{ ansible_hostname }}"
        tasks:
          - name: defined-false no_log include loop
            include_tasks: "{{ INCLUDE_PATH }}"
            no_log: "{{ secret_flag }}"
            when: false
            loop: "{{ runners }}"
            loop_control:
              loop_var: runner
      YAML

    output.scan(/INJECT_FACTS_AS_VARS default to `True`/).size.must_equal(2)
    output.must_include("loop_var: runner")
    output.must_include("skipping:")
    output.wont_include("Callback dispatch")
  end
end

# Issue #2923: real renders an include_role's included: line through the
# same v2_playbook_on_include callback as include_tasks, reading the label
# off IncludedFile's special vars - which process_include_results fills
# from original_task.no_log for ANY include, loop or not. So a non-looped
# no_log include_role prints ` => (item=(censored due to no_log))` too;
# krikri printed the line bare because this path only ever had a loop
# item to show.
describe "no_log include_role included line" do
  it "prints the censored item suffix on a non-looped no_log include_role" do
    _status, output = run_include_role_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: no_log include role without loop
            include_role:
              name: no_log_stub
            no_log: True
      YAML

    included_line = output.lines.find!(&.starts_with?("included: "))
    included_line.must_match(%r{^included: no_log_stub for localhost => \(item=\(censored due to no_log\)\)$})
  end

  it "prints the included line bare for a templated no_log resolving false" do
    _status, output = run_include_role_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          secret_flag: false
        tasks:
          - name: templated-false include role without loop
            include_role:
              name: no_log_stub
            no_log: "{{ secret_flag }}"
      YAML

    included_line = output.lines.find!(&.starts_with?("included: "))
    included_line.must_match(%r{^included: no_log_stub for localhost$})
    output.wont_include("censored due to no_log")
  end

  # A loop item that is falsy in Python ({}) cannot hide the censored
  # label: real's _get_item_label returns the no_log string before it
  # ever looks at the item, so the suffix prints.
  it "censors the label for a falsy loop item under a no_log include_role" do
    _status, output = run_include_role_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: falsy item no_log include role
            include_role:
              name: no_log_stub
            no_log: True
            loop:
              - {}
      YAML

    included_line = output.lines.find!(&.starts_with?("included: "))
    included_line.must_match(%r{^included: no_log_stub for localhost => \(item=\(censored due to no_log\)\)$})
  end
end
