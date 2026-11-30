require "../minitest_helper"

# ansible-core 2.21's Jinja2Loader deprecates being instantiated with an
# alias mapping, and the templating engine's own deepcopy re-instantiates
# BOTH the filter and test loaders that way. An ansible.utils filter triggers
# that copy by handing its parameters to AnsibleArgSpecValidator, whose
# ValidationResult deep-copies them: a list/dict argument is ansible's lazy
# container wrapper, and its __deepcopy__ copies the templar carrying the
# loaders. krikri runs those filters natively, so the pair went missing
# (issue #2121, r_pufky.pihole's setupVars.conf template reading
# `ansible_dns.nameservers | ansible.utils.ipv4()`).
#
# Live-verified against ansible-core 2.21.6 with the pinned ansible.utils
# 6.0.0: the pair prints once per run (Display dedupes identical deprecation
# text), in the template's body walk, so it precedes the fact-read block that
# ansible finalizes after the walk; a str/int argument never prints it.
private ALIAS_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private ALIAS_BINARY       = File.join(ALIAS_PROJECT_ROOT, "bin", "krikri-playbook")
private ALIAS_FILTER_TEXT  = "Instantiating filter PluginLoader with aliases is deprecated. Aliases should be defined in the collection's meta/runtime.yml file, by using symlinks, or the caller should query the plugin loader for each identifier. Set the DISPLAY_TRACEBACK configuration to 'deprecated' to see details. This feature will be removed from ansible-core version 2.25."
private ALIAS_TEST_TEXT    = "Instantiating test PluginLoader with aliases is deprecated. Aliases should be defined in the collection's meta/runtime.yml file, by using symlinks, or the caller should query the plugin loader for each identifier. Set the DISPLAY_TRACEBACK configuration to 'deprecated' to see details. This feature will be removed from ansible-core version 2.25."
private ALIAS_FACT_TEXT    = "INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change. This feature will be removed from ansible-core version 2.24."

private def run_alias_filter_case(files : Hash(String, String)) : {String, String}
  dir = PluginSpecHelper.tmp_path("filter-loader-alias-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  files.each do |relative, content|
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(ALIAS_BINARY, ["-i", "localhost,", File.join(dir, "play.yml")],
    output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s}
end

describe "collection filter plugin-loader alias deprecation" do
  it "prints ansible's filter and test loader pair for a list argument, before the fact block" do
    _stdout, stderr = run_alias_filter_case({
      "roles/aliasfilter/defaults/main.yml" => <<-YAML,
        ---
        dns_server: "{{ ansible_dns.nameservers | ansible.utils.ipv4() | first | default('1.1.1.1') }}#53"
        YAML
      "roles/aliasfilter/tasks/main.yml" => <<-YAML,
        ---
        - name: render setup vars
          ansible.builtin.template:
            src: setup.conf.j2
            dest: "{{ playbook_dir }}/setup.conf"
        YAML
      "roles/aliasfilter/templates/setup.conf.j2" => "DNS={{ dns_server }}\n",
      "play.yml"                                  => <<-YAML,
      ---
      - hosts: localhost
        connection: local
        gather_facts: true
        roles:
          - aliasfilter
      YAML
    })

    stderr.scan("Instantiating filter PluginLoader").size.must_equal(1)
    stderr.scan("Instantiating test PluginLoader").size.must_equal(1)
    filter_at = stderr.index!(ALIAS_FILTER_TEXT)
    test_at = stderr.index!(ALIAS_TEST_TEXT)
    (test_at > filter_at).must_equal(true)
    # The import-time deprecations come from compiling the template, so the
    # loader pair lands after them; the fact read is finalized after the
    # template's body walk, so it follows the pair.
    import_at = stderr.index!("Importing 'to_native' from 'ansible.module_utils._text'")
    (import_at < filter_at).must_equal(true)
    if fact_at = stderr.index(ALIAS_FACT_TEXT)
      (fact_at > test_at).must_equal(true)
    end
  end

  it "stays silent for a string argument" do
    _stdout, stderr = run_alias_filter_case({
      "play.yml" => <<-YAML,
        ---
        - hosts: localhost
          connection: local
          gather_facts: true
          tasks:
            - name: string argument
              ansible.builtin.debug:
                msg: "{{ ansible_default_ipv4.address | ansible.utils.ipaddr('network/prefix') }}"
        YAML
    })

    stderr.includes?("Instantiating filter PluginLoader").must_equal(false)
    stderr.includes?("Instantiating test PluginLoader").must_equal(false)
  end

  it "prints the pair once for repeated container-argument calls" do
    _stdout, stderr = run_alias_filter_case({
      "play.yml" => <<-YAML,
        ---
        - hosts: localhost
          connection: local
          gather_facts: false
          vars:
            hosts_list:
              - 10.1.1.1
          tasks:
            - name: first call
              ansible.builtin.debug:
                msg: "{{ hosts_list | ansible.utils.ipv4() | first }}"
            - name: second call
              ansible.builtin.debug:
                msg: "{{ hosts_list | ansible.utils.ipv4() | first }}"
        YAML
    })

    stderr.scan("Instantiating filter PluginLoader").size.must_equal(1)
    stderr.scan("Instantiating test PluginLoader").size.must_equal(1)
  end
end
