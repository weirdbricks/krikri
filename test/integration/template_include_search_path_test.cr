require "../minitest_helper"
require "file_utils"

# Runs the compiled binary against a real playbook - the bug is in
# TemplateActionPlugin's the Jinja engine loader setup, which needs a real nested
# templates/ directory and {% include %} to exercise cleanly.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "template:'s {% include %} resolves against the role's templates/ root, not just the CWD" do
  it "finds a bare-filename {% include %} target that lives beside the including template, several directories under templates/" do
    # Real bug found benchmarking Oefenweb.haproxy (round 196): its
    # haproxy.cfg.j2 (at templates/etc/haproxy/haproxy.cfg.j2) does
    # `{% include 'global.cfg.j2' %}` - a bare filename, resolved by
    # Ansible's own Jinja2 FileSystemLoader against the role's
    # templates/ directory (and everything under it), so a sibling file
    # in the SAME subdirectory as the including template resolves fine
    # regardless of how deep it is. the engine's default loader only
    # searches the process CWD (the work dir), so this failed with
    # "template global.cfg.j2 could not be found by
    # FileSystemLoader(<work dir>)" while ansible-playbook
    # rc=0'd. Fixed in template_action_plugin.cr by rooting the Jinja engine
    # loader's searchpath at the including template's own directory,
    # walking up to and including the role's templates/ root.
    src_dir = File.tempname("template-include-search-path-role")
    Dir.mkdir_p(File.join(src_dir, "roles", "myrole", "templates", "etc", "haproxy"))
    Dir.mkdir_p(File.join(src_dir, "roles", "myrole", "tasks"))
    File.write(File.join(src_dir, "roles", "myrole", "templates", "etc", "haproxy", "haproxy.cfg.j2"), <<-J2)
      top
      {% include 'global.cfg.j2' %}
      bottom
      J2
    File.write(File.join(src_dir, "roles", "myrole", "templates", "etc", "haproxy", "global.cfg.j2"), "middle\n")
    File.write(File.join(src_dir, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render
        template:
          src: etc/haproxy/haproxy.cfg.j2
          dest: #{File.join(src_dir, "out.cfg")}
      YAML

    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)

    status.success?.must_equal(true)
    output.to_s.wont_include("could not be found")
    # The <<- heredoc written to haproxy.cfg.j2 has no final newline, and
    # Ansible writes only the trailing newlines the template source had.
    File.read(File.join(src_dir, "out.cfg")).must_equal("top\nmiddlebottom")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "finds a {% include %} target given as a path relative to the role root (e.g. 'templates/other.j2')" do
    # Real bug found via smlloyd.authselect (RHEL-family round 60487):
    # a template living directly in templates/ (not a subdirectory) does
    # `{% include 'templates/base-user-nsswitch.conf.j2' %}` - a path
    # relative to the ROLE ROOT, resolved fine by Ansible's own
    # Jinja2 FileSystemLoader (whose searchpath includes the role root
    # itself), but the engine's loader here only ever searched the templates/
    # directory and never found the "templates/..."-prefixed name inside
    # it. Fixed by also adding the role root (templates/'s own parent) to
    # the loader's searchpath.
    src_dir = File.tempname("template-include-role-root-path")
    Dir.mkdir_p(File.join(src_dir, "roles", "myrole", "templates"))
    Dir.mkdir_p(File.join(src_dir, "roles", "myrole", "tasks"))
    File.write(File.join(src_dir, "roles", "myrole", "templates", "nsswitch.conf.j2"), <<-J2)
      top
      {% include 'templates/base.j2' %}
      bottom
      J2
    File.write(File.join(src_dir, "roles", "myrole", "templates", "base.j2"), "middle\n")
    File.write(File.join(src_dir, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: render
        template:
          src: nsswitch.conf.j2
          dest: #{File.join(src_dir, "out.conf")}
      YAML

    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)

    status.success?.must_equal(true, output.to_s)
    output.to_s.wont_include("could not be found")
    # The <<- heredoc written to nsswitch.conf.j2 has no final newline, and
    # Ansible writes only the trailing newlines the template source had.
    File.read(File.join(src_dir, "out.conf")).must_equal("top\nmiddlebottom")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "exposes the appended basedir and template directory in the template's ansible_search_path" do
    # Real's template action extends task_vars['ansible_search_path'] in
    # place with the loader basedir and the resolved template's directory
    # before copying task_vars for the render, so the template itself sees
    # both appended entries (and the duplicates a play task already has).
    src_dir = File.tempname("template-search-path-vars")
    Dir.mkdir_p(File.join(src_dir, "templates"))
    File.write(File.join(src_dir, "templates", "m.j2"), "{{ ansible_search_path | join(\",\") }}")
    playbook = File.join(src_dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: template search path
            ansible.builtin.template:
              src: m.j2
              dest: #{File.join(src_dir, "out.txt")}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)

    status.success?.must_equal(true, output.to_s)
    expected = [src_dir, src_dir, File.join(src_dir, "templates")].join(",")
    File.read(File.join(src_dir, "out.txt")).must_equal(expected)
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end
