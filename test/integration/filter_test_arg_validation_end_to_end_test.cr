require "../minitest_helper"

private FILTER_ARG_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private FILTER_ARG_BINARY       = File.join(FILTER_ARG_PROJECT_ROOT, "bin", "krikri-playbook")
private FILTER_ARG_INVENTORY    = File.join(FILTER_ARG_PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_filter_arg_playbook(playbook : String) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(FILTER_ARG_BINARY, ["-i", FILTER_ARG_INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

describe "filter and test argument validation errors end to end" do
  it "surfaces plugin-wrapper failures for task args, when: and dict integer subscripts" do
    playbook = PluginSpecHelper.tmp_path("filter-arg-validation.yml")
    FileUtils.mkdir_p(File.dirname(playbook))
    File.write(playbook, <<-YAML)
      - name: filter arg validation
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: bad join keyword
            ansible.builtin.debug:
              msg: "{{ ['a', 'b'] | join(sep=',') }}"
            ignore_errors: true
          - name: bad replace count
            ansible.builtin.debug:
              msg: "{{ 'abc' | replace('a', 'x', 'y') }}"
            ignore_errors: true
          - name: bad default arity
            ansible.builtin.debug:
              msg: "{{ 'x' | default('d', true, 'extra') }}"
            ignore_errors: true
          - name: bad odd argument
            ansible.builtin.debug:
              msg: "{{ 1 is odd(5) }}"
            ignore_errors: true
          - name: bad first argument
            ansible.builtin.debug:
              msg: "{{ [1, 2] | first(2) }}"
            ignore_errors: true
          - name: bad join in when
            ansible.builtin.debug:
              msg: ok
            when: "['a', 'b'] | join(sep=',') == 'ab'"
            ignore_errors: true
          - name: integer subscript on string key
            ansible.builtin.debug:
              msg: "{{ {'1': 'str-key'}[1] }}"
            ignore_errors: true
      YAML

    status, text = run_filter_arg_playbook(playbook)

    status.success?.must_equal(true)
    text.must_include("The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    text.must_include("The filter plugin 'ansible.builtin.replace' failed: 'str' object cannot be interpreted as an integer")
    text.must_include("The filter plugin 'ansible.builtin.default' failed: ansible_default() takes from 1 to 3 positional arguments but 4 were given")
    text.must_include("The test plugin 'ansible.builtin.odd' failed: test_odd() takes 1 positional argument but 2 were given")
    text.must_include("The filter plugin 'ansible.builtin.first' failed: sync_do_first() takes 2 positional arguments but 3 were given")
    text.must_include("A 'when' expression failed: The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    text.must_include("object of type 'dict' has no attribute 1")
    # The pre-fix silent fallback answers must not appear.
    text.wont_include(%("msg": "ab"))
    text.wont_include(%("msg": "xbc"))
    text.wont_include(%("msg": "str-key"))
    text.wont_include(%("msg": true))
  end

  it "surfaces plugin-wrapper failures from a .j2 template with the template file origin" do
    template = PluginSpecHelper.tmp_path("bad-filter.j2")
    dest = PluginSpecHelper.tmp_path("bad-filter.out")
    playbook = PluginSpecHelper.tmp_path("filter-arg-template.yml")
    FileUtils.mkdir_p(File.dirname(template))
    File.write(template, "{{ ['a', 'b'] | join(sep=',') }}\n")
    File.write(playbook, <<-YAML)
      - name: template filter arg validation
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: render bad join template
            ansible.builtin.template:
              src: #{template}
              dest: #{dest}
            ignore_errors: true
      YAML

    status, text = run_filter_arg_playbook(playbook)

    status.success?.must_equal(true)
    text.must_include("The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    text.must_include("Origin: #{template}")
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  end
end
