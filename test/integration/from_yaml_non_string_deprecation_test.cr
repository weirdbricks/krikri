require "../minitest_helper"

# ansible-core 2.21's from_yaml/from_yaml_all deprecation for a NON-STRING
# input (issue #2089, christiangda.awscli_configure: both role templates pipe
# an already-structured list through `| from_yaml`, and real printed
# "The from_yaml filter ignored non-string input of type 'list'" with the
# value's own defining position as Origin - `vars/main.yml:29:5`, the list
# node's first `-`, with the usual three-line excerpt and caret).
#
# Every expected shape below was verified against the locally-installed
# ansible-core 2.21.6 (live-verified: a value read straight out of a vars
# file reports that file's node; a template literal, or a value an operator
# derived, reports `Origin: <unknown>` and the value's Python repr).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_template_render(vars_text : String, template_text : String) : {String, String, String}
  dir = PluginSpecHelper.tmp_path("from-yaml-deprecation-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(File.join(dir, "vars"))
  File.write(File.join(dir, "vars", "main.yml"), vars_text)
  File.write(File.join(dir, "render.j2"), template_text)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, <<-PLAYBOOK)
    - hosts: localhost
      gather_facts: false
      connection: local
      vars_files:
        - vars/main.yml
      tasks:
        - name: render
          template:
            src: render.j2
            dest: "#{dir}/out.txt"
    PLAYBOOK
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s, File.read(File.join(dir, "out.txt"))}
end

describe "from_yaml deprecation for a non-string input" do
  it "origins the warning at the value's defining YAML node" do
    stdout, stderr, rendered = run_template_render(<<-VARS, %({{ mylist | from_yaml }}))
      # the value the filter receives
      mylist:
        - default:
            output: json
      VARS

    stdout.must_include("changed: [localhost]")
    rendered.must_equal("[{'default': {'output': 'json'}}]")
    stderr.must_include("[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.")
    stderr.must_include("[DEPRECATION WARNING]: The from_yaml filter ignored non-string input of type 'list'. This feature will be removed from ansible-core version 2.23.")
    # The list node's own start mark - the `-` at line 3, column 3 - with
    # the three-line excerpt and the positioned caret.
    stderr.must_include("Origin: ")
    stderr.must_include("/vars/main.yml:3:3\n")
    stderr.must_include("\n1 # the value the filter receives\n2 mylist:\n3   - default:\n    ^ column 3\n")
  end

  it "reports <unknown> plus the value's Python repr for an untagged literal" do
    _stdout, stderr, rendered = run_template_render("placeholder: {}\n", %({{ [1, {'a': 2}] | from_yaml }}))

    rendered.must_equal("[1, {'a': 2}]")
    stderr.must_include("[DEPRECATION WARNING]: The from_yaml filter ignored non-string input of type 'list'.")
    stderr.must_include("Origin: <unknown>\n\n[1, {'a': 2}]\n")
  end

  it "leaves a from_yaml_all non-string input untouched, like from_yaml" do
    _stdout, stderr, rendered = run_template_render(<<-VARS, %({{ mylist | from_yaml_all }}))
      mylist:
        - a: 1
      VARS

    rendered.must_equal("[{'a': 1}]")
    stderr.must_include("[DEPRECATION WARNING]: The from_yaml_all filter ignored non-string input of type 'list'. This feature will be removed from ansible-core version 2.23.")
  end
end
