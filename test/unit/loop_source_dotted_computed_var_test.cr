require "../minitest_helper"

# Issue #2333 - a loop source that is a DOTTED reference into a computed
# var (`loop: "{{ time_backend.templates }}"` where
# `time_backend: "{{ time_backends[time_backend_name] }}"`) resolved to
# nil in resolve_template_value's flat walk, because rendering a dotted
# path segment by segment (ansible's own lazy read) was only ever done for
# a plain single-name source. The nil source then raised "undefined",
# which resolve_loop_items_or_raise's when:-False leniency turns into one
# bare `skipping:` - so real's `skipping: [host] => (item=...)` line for
# the loop's item vanished (gwerlas.system's "Time - Configuration file",
# tasks/time.yml:28).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "loop source dotted reference into a computed var" do
  it "prints the per-item skipping line when the source is a dotted computed role var" do
    src_dir = PluginSpecHelper.tmp_path("loop-source-dotted", "role")
    Dir.mkdir_p(File.join(src_dir, "roles", "dotted", "defaults"))
    Dir.mkdir_p(File.join(src_dir, "roles", "dotted", "vars"))
    Dir.mkdir_p(File.join(src_dir, "roles", "dotted", "tasks"))
    File.write(File.join(src_dir, "roles", "dotted", "defaults", "main.yml"), <<-YAML)
      ---
      servers: []
      YAML
    File.write(File.join(src_dir, "roles", "dotted", "vars", "main.yml"), <<-YAML)
      ---
      backend_name: "{{ forced_backend | default(default_backend | default('')) }}"
      backend: "{{ backends[backend_name] }}"
      backends: "{{ default_backends }}"
      default_backends:
        timesyncd:
          templates:
            - src: systemd/timesyncd.conf
              dest: systemd/timesyncd.conf
      YAML
    File.write(File.join(src_dir, "roles", "dotted", "tasks", "main.yml"), <<-YAML)
      ---
      - name: Configuration file
        when: servers | length > 0
        ansible.builtin.template:
          src: "{{ template.src }}.j2"
          dest: "/etc/{{ template.dest }}"
        loop: "{{ backend.templates }}"
        loop_control:
          loop_var: template
      YAML
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          forced_backend: timesyncd
        roles:
          - dotted
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    text.must_include("skipping: [localhost] => (item={'src': 'systemd/timesyncd.conf', 'dest': 'systemd/timesyncd.conf'})")
    text.must_include("skipped=1")
    text.must_include("failed=0")
  end

  it "iterates a dotted reference into a var whose own value is a template" do
    src_dir = PluginSpecHelper.tmp_path("loop-source-dotted", "play-vars")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          inner:
            entries:
              - one
              - two
          outer: "{{ inner }}"
        tasks:
          - name: Show item
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ outer.entries }}"
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    text.must_include("\"msg\": \"one\"")
    text.must_include("\"msg\": \"two\"")
    text.must_include("ok=1")
    text.must_include("failed=0")
  end
end
