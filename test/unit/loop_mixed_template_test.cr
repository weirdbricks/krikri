require "../minitest_helper"

# Issue #573 - a with_items: source that is MIXED literal text plus one
# {{ }} expression ("{{ os | lower }}.yml") used to hit the bare-
# expression evaluator with the whole mixed text, which produced the
# "undefined" sentinel and a spurious "'{{ os | lower }}' is undefined"
# failure. Real ansible-playbook templates the whole loop-source string
# and with_items scalar-wraps the rendered result (live-verified vs
# ansible-playbook 2.19: item=debian.yml). A whole-string single
# expression and a list-wrapped element already worked; this covers the
# mixed shape. An undefined name inside the mixed text must still fail
# strictly (strict: true), not silently iterate.
#
# Issue #2493 - whitespace BESIDE a single {{ }} entry is literal text too,
# so real never resolves that entry natively: `with_items: - "{{
# fd_directories }} "` over an empty list iterates the str "[] " (hspaans.fd),
# which then fails on `item.path` instead of skipping. Covered for both call
# sites that used to strip the entry - `find_loop_template`'s array-wrapped
# branch and `deep_render_item`'s bare-reference branch - and for loop:.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "loop mixed literal-plus-expression source" do
  it "iterates a filter-chain list source once per element" do
    src_dir = PluginSpecHelper.tmp_path("loop-mixed-template", "filter-chain-list")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          docker_users: ['docker']
        tasks:
          - name: Show rendered item
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: "{{ docker_users or [] }}"
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    # Ansible converts the template-resolved Python list repr back into a
    # real list and iterates its elements; the whole repr text as ONE item
    # was issue #464.
    text.must_include("\"msg\": \"docker\"")
    text.must_include("failed=0")
  end

  it "renders mixed with_items text and iterates the scalar once" do
    src_dir = PluginSpecHelper.tmp_path("loop-mixed-template", "ok")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          os: Debian
        tasks:
          - name: Show rendered item
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: "{{ os | lower }}.yml"
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    text.must_include("item=debian.yml")
    text.must_include("\"msg\": \"debian.yml\"")
    text.must_include("failed=0")
  end

  it "fails strictly for an undefined name inside mixed with_items text" do
    src_dir = PluginSpecHelper.tmp_path("loop-mixed-template", "undefined")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Show undefined item
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: "{{ nope_undefined }}.yml"
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    text.must_include("'nope_undefined' is undefined")
    text.must_include("failed=1")
  end

  it "iterates a with_items entry carrying a trailing space as one string item" do
    src_dir = PluginSpecHelper.tmp_path("loop-mixed-template", "trailing-space-item")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          fd_directories: []
        tasks:
          - name: Setting up directories
            ansible.builtin.file:
              path: "{{ item.path }}"
              state: directory
            with_items:
              - "{{ fd_directories }} "
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    # The trailing space is literal text, so the one item is the rendered
    # "[] " string and the module's `path` fails on it - never a skip.
    text.must_include("(item=[] )")
    text.must_include("object of type 'str' has no attribute 'path'")
    text.must_include("skipped=0")
    text.must_include("failed=1")
  end

  it "iterates a loop entry with a trailing space as one string item" do
    src_dir = PluginSpecHelper.tmp_path("loop-mixed-template", "loop-trailing-space")
    Dir.mkdir_p(src_dir)
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          one: ['/a']
        tasks:
          - name: Show item
            ansible.builtin.debug:
              msg: "item=[{{ item }}] type={{ item | type_debug }}"
            loop:
              - "{{ one }} "
      YAML

    stdout = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: stdout, error: Process::Redirect::Inherit)
    text = stdout.to_s

    # The list's rendered text, not the list: loop: keeps the source entry
    # whole and the space stops it resolving to the native value.
    text.must_include("type=str")
    text.must_include("ok=1")
  end
end
