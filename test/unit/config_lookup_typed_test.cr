require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/krikri_jinja_lookups"
require "../../src/krikri/krikri_jinja_filters"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook_binary(pb : String) : {Process::Status, String, String}
  playbook = File.tempname("config-lookup-typed", ".yml")
  File.write(playbook, pb)
  out_io = IO::Memory.new
  err_io = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: out_io, error: err_io)
  {status, out_io.to_s, err_io.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# Real divergences found benchmarking buluma.multi (round 29883644, GitHub
# issue #441): the config lookup returned ansible's option values as raw
# strings with no TYPE casting. `lookup('config', 'DEFAULT_ROLES_PATH')`
# handed back the colon-joined default ("~/.ansible/roles:/usr/share/...")
# where real ansible-core 2.19's config manager casts the pathspec-typed
# option to a real list of home-expanded paths (its debug msg renders
# Python list repr), and `q('config', 'remote_tmp',
# plugin_type='shell', plugin_name='sh')` came back as [""] because
# 'remote_tmp' only exists as a connection/shell PLUGIN option (default
# '~/.ansible/tmp'), not a global one.
describe "lookup('config', ...) typed values" do
  serial! # pins process-wide ENV for the boolean-typed options

  private def with_env(pairs : Hash(String, String?), &)
    previous = pairs.keys.to_h { |key| {key, ENV[key]?} }
    begin
      pairs.each do |key, value|
        value ? (ENV[key] = value) : ENV.delete(key)
      end
      yield
    ensure
      previous.each do |key, value|
        value ? (ENV[key] = value) : ENV.delete(key)
      end
    end
  end

  def expected_roles_path_entries : Array(String)
    home = ENV["HOME"]?
    first = home && !home.empty? ? File.join(home, ".ansible/roles") : "~/.ansible/roles"
    [first, "/usr/share/ansible/roles", "/etc/ansible/roles"]
  end

  it "resolves a pathspec option as a real list in the hand-rolled evaluator" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    rendered = evaluator.evaluate("lookup('config', 'DEFAULT_ROLES_PATH')")
    Krikri.parse_json_or_python_literal(rendered).as_a.map(&.as_s).must_equal(expected_roles_path_entries)
  end

  it "resolves a pathspec option as a real list in the krikri-jinja engine" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    rendered = renderer.render("{{ lookup('config', 'DEFAULT_ROLES_PATH') }}")
    Krikri.parse_json_or_python_literal(rendered).as_a.map(&.as_s).must_equal(expected_roles_path_entries)
  end

  it "renders an embedded pathspec lookup as Python list repr like ansible" do
    sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h1")
    expected = expected_roles_path_entries.map { |entry| "'#{entry}'" }.join(", ")
    # output: true - the task-param finalization route (what a debug msg:
    # goes through), where the list-forcing repr conversion lives.
    sub.substitute("These are the configured role paths: {{ lookup('config', 'DEFAULT_ROLES_PATH') }}", output: true)
      .must_equal("These are the configured role paths: [#{expected}]")
  end

  it "resolves the shell plugin's remote_tmp through its plugin kwargs" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    evaluator.evaluate("q('config', 'remote_tmp', plugin_type='shell', plugin_name='sh')")
      .must_equal("[\"~/.ansible/tmp\"]")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    rendered = renderer.render("{{ q('config', 'remote_tmp', plugin_type='shell', plugin_name='sh') }}")
    Krikri.parse_json_or_python_literal(rendered).as_a.map(&.as_s).must_equal(["~/.ansible/tmp"])
  end

  it "fails a config lookup for an option with no config definition like ansible" do
    # 'remote_tmp' is not a global ansible.cfg option and neither is a typo:
    # real's config manager raises AnsibleUndefinedConfigEntry for either,
    # reported as "The lookup plugin 'config' failed: No config definition
    # exists for '<name>'." (issue #2755). krikri used to answer "".
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'config' failed: No config definition exists for 'remote_tmp'.") do
      evaluator.evaluate("lookup('config', 'remote_tmp')")
    end
    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'config' failed: No config definition exists for 'NOPE_NOT_A_SETTING'.") do
      evaluator.evaluate("lookup('config', 'NOPE_NOT_A_SETTING')")
    end
  end

  it "keeps scalar config lookups plain strings" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    evaluator.evaluate("lookup('config', 'COLOR_OK')").must_equal("green")
    evaluator.evaluate("lookup('config', 'DEFAULT_FORKS')").must_equal("5")
    evaluator.evaluate("lookup('config', 'COLOR_OK', 'COLOR_CHANGED', wantlist=True)")
      .must_equal("['green', 'yellow']")
  end

  # Issue #1730 (gzm55.local_ssh_known_hosts, round29923826): the config
  # lookup handed back HOST_KEY_CHECKING as the STRING "False". A `when:`
  # clause then saw a truthy str (`inv_conn_native_ssh_host_key_cheking or
  # inv_conn_paramiko_ssh_host_key_cheking`, both built from that lookup)
  # and krikri failed the strict conditional check where real ansible
  # skipped the block with the option's real bool.
  it "casts a boolean-typed config option to a real Bool" do
    with_env({"ANSIBLE_HOST_KEY_CHECKING" => "False"}) do
      Krikri::LookupPlugins.ansible_config_typed_value("HOST_KEY_CHECKING").as_bool?.must_equal(false)
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      renderer.evaluate_value!("lookup('config', 'HOST_KEY_CHECKING')").try(&.raw).as?(Bool).must_equal(false)
    end
  end

  it "defaults an unset boolean-typed config option to ansible's own True" do
    with_env({"ANSIBLE_HOST_KEY_CHECKING" => nil}) do
      Krikri::LookupPlugins.ansible_config_typed_value("HOST_KEY_CHECKING").as_bool?.must_equal(true)
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      renderer.evaluate_value!("lookup('config', 'HOST_KEY_CHECKING')").try(&.raw).as?(Bool).must_equal(true)
    end
  end

  it "casts an integer-typed config option to a real number" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.evaluate_value!("lookup('config', 'DEFAULT_FORKS')").try(&.as_i64?).must_equal(5_i64)
    renderer.evaluate_value!("lookup('config', 'DEFAULT_TIMEOUT')").try(&.as_i64?).must_equal(10_i64)
  end

  it "prints the buluma.multi msgs byte-identically end to end" do
    expected_roles = expected_roles_path_entries.map { |entry| "'#{entry}'" }.join(", ")
    status, out, _err = run_playbook_binary(<<-YAML
      - name: repro
        hosts: localhost
        connection: local
        tasks:
          - name: Print out role paths
            ansible.builtin.debug:
              msg: "These are the configured role paths: {{ lookup('config', 'DEFAULT_ROLES_PATH') }}"
          - name: Show remote_tmp setting for shell (sh) plugin
            ansible.builtin.debug:
              msg: "{{ q('config', 'remote_tmp', plugin_type='shell', plugin_name='sh') }}"
      YAML
    )
    status.success?.must_equal(true)
    out.must_include("These are the configured role paths: [#{expected_roles}]")
    out.must_include("\"msg\": [\n        \"~/.ansible/tmp\"\n    ]")
  end

  # Issue #3525: an env-set option answered the NAME of its env var (the
  # hand-rolled `find` returned the matching name, not its value). Real's
  # config manager reads the env layer for every definition.
  it "answers an env-set option with the variable's value, not its name" do
    with_env({"ANSIBLE_FORKS" => "7", "ANSIBLE_EDITOR" => "ed", "EDITOR" => nil}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_FORKS").as_i64?.must_equal(7_i64)
      Krikri::LookupPlugins.ansible_config_typed_value("EDITOR").as_s?.must_equal("ed")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("lookup('config', 'DEFAULT_FORKS')").must_equal("7")
    end
  end

  # The env names of one option are a precedence list (config/manager.py's
  # _loop_entries keeps the LAST one that is set): EDITOR outranks
  # ANSIBLE_EDITOR, and an empty value still counts as set.
  it "lets the last set env name of an option win, even when it is empty" do
    with_env({"ANSIBLE_EDITOR" => "ed", "EDITOR" => "nano"}) do
      Krikri::LookupPlugins.ansible_config_typed_value("EDITOR").as_s?.must_equal("nano")
    end
    with_env({"ANSIBLE_EDITOR" => "ed", "EDITOR" => ""}) do
      Krikri::LookupPlugins.ansible_config_typed_value("EDITOR").as_s?.must_equal("")
    end
    with_env({"ANSIBLE_EDITOR" => "", "EDITOR" => nil}) do
      Krikri::LookupPlugins.ansible_config_typed_value("EDITOR").as_s?.must_equal("")
    end
  end

  # ensure_type raises for an empty integer or float, and the empty env value
  # then falls back to the option's default.
  it "falls back to the default for an empty integer or float env value" do
    with_env({"ANSIBLE_FORKS" => "", "ANSIBLE_GALAXY_COLLECTION_IMPORT_POLL_INTERVAL" => ""}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_FORKS").as_i64?.must_equal(5_i64)
      Krikri::LookupPlugins.ansible_config_typed_value("GALAXY_COLLECTION_IMPORT_POLL_INTERVAL").as_f?.must_equal(2.0)
    end
  end

  # int(Decimal(value)): whitespace, a sign, an exponent or a fraction are
  # fine while the value is a whole number.
  it "casts integer env values the way python's Decimal does" do
    {"7.0" => 7_i64, "1e1" => 10_i64, "+7" => 7_i64, " 9 " => 9_i64, "1_000" => 1000_i64}.each do |raw, expected|
      with_env({"ANSIBLE_GALAXY_SERVER_TIMEOUT" => raw}) do
        Krikri::LookupPlugins.ansible_config_typed_value("GALAXY_SERVER_TIMEOUT").as_i64?.must_equal(expected)
      end
    end
  end

  # A non-empty env value that does not cast is an error, not the raw string.
  it "refuses a non-empty env integer that is not a whole number" do
    ["abc", "7.5"].each do |raw|
      with_env({"ANSIBLE_GALAXY_SERVER_TIMEOUT" => raw}) do
        assert_raises_message(Krikri::PythonLookupRunner::LookupError,
          "The lookup plugin 'config' failed: Config 'GALAXY_SERVER_TIMEOUT' from 'env: ANSIBLE_GALAXY_SERVER_TIMEOUT' has an invalid value: Invalid value provided for 'int': '#{raw}'") do
          Krikri::LookupPlugins.ansible_config_typed_value("GALAXY_SERVER_TIMEOUT")
        end
      end
    end
  end

  # ensure_type's boolean is non-strict: any word outside the true list is
  # False, an empty value included.
  it "casts boolean env values non-strictly" do
    {"maybe" => false, "" => false, "Yes" => true, " on " => true}.each do |raw, expected|
      with_env({"ANSIBLE_DIFF_ALWAYS" => raw}) do
        Krikri::LookupPlugins.ansible_config_typed_value("DIFF_ALWAYS").as_bool?.must_equal(expected)
      end
    end
  end

  it "splits a list env value on commas and unquotes each item" do
    with_env({"ANSIBLE_COW_ACCEPTLIST" => %(a, 'b' ,"c d",e)}) do
      Krikri::LookupPlugins.ansible_config_typed_value("ANSIBLE_COW_ACCEPTLIST").as_a.map(&.as_s)
        .must_equal(["a", "b", "c d", "e"])
    end
    with_env({"ANSIBLE_COW_ACCEPTLIST" => ""}) do
      Krikri::LookupPlugins.ansible_config_typed_value("ANSIBLE_COW_ACCEPTLIST").as_a.map(&.as_s)
        .must_equal([""])
    end
  end

  # resolve_path: ~ and $VAR expand, a relative path is absolute against the
  # working directory, and the result is normalized. HOME is pinned so the
  # expectation does not depend on the machine running the suite.
  it "resolves path env values the way ansible's resolve_path does" do
    cwd = Dir.current
    with_env({"HOME" => "/srv/krikri-home", "KRIKRI_UNSET_3525" => nil}) do
      {
        "~/ah/rel"             => "/srv/krikri-home/ah/rel",
        "$HOME/x"              => "/srv/krikri-home/x",
        "${HOME}/y"            => "/srv/krikri-home/y",
        "rel/x"                => File.join(cwd, "rel/x"),
        "{{CWD}}/z"            => File.join(cwd, "z"),
        "/tmp/a/../b/"         => "/tmp/b",
        "$KRIKRI_UNSET_3525/x" => File.join(cwd, "$KRIKRI_UNSET_3525", "x"),
      }.each do |raw, expected|
        with_env({"ANSIBLE_HOME" => raw}) do
          Krikri::LookupPlugins.ansible_config_typed_value("ANSIBLE_HOME").as_s?.must_equal(expected)
        end
      end
    end
  end

  it "resolves each pathspec entry and keeps an empty entry as the working directory" do
    cwd = Dir.current
    with_env({"HOME" => "/srv/krikri-home", "ANSIBLE_ROLES_PATH" => "a::~/rr:/abs/x"}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_ROLES_PATH").as_a.map(&.as_s)
        .must_equal([File.join(cwd, "a"), cwd, "/srv/krikri-home/rr", "/abs/x"])
    end
    with_env({"ANSIBLE_ROLES_PATH" => ""}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_ROLES_PATH").as_a.map(&.as_s)
        .must_equal([cwd])
    end
  end

  it "resolves each pathlist entry after stripping it, quotes kept" do
    cwd = Dir.current
    with_env({"HOME" => "/srv/krikri-home", "ANSIBLE_INVENTORY" => %(inv1, ~/inv2 ,"q")}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_HOST_LIST").as_a.map(&.as_s)
        .must_equal([File.join(cwd, "inv1"), "/srv/krikri-home/inv2", File.join(cwd, %("q"))])
    end
  end

  # tempfile.mkdtemp's `ansible-local-<pid><8 random>` directory under the
  # resolved path; only that shape is checked, the random part never repeats.
  it "answers a temp-dir option with an ansible-local directory under its path" do
    with_env({"ANSIBLE_LOCAL_TEMP" => "/srv/krikri-tmp"}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_LOCAL_TMP").as_s
        .must_match(%r{\A/srv/krikri-tmp/ansible-local-\d+[a-z0-9_]{8}\z})
    end
    with_env({"HOME" => "/srv/krikri-home", "ANSIBLE_LOCAL_TEMP" => nil}) do
      Krikri::LookupPlugins.ansible_config_typed_value("DEFAULT_LOCAL_TMP").as_s
        .must_match(%r{\A/srv/krikri-home/\.ansible/tmp/ansible-local-\d+[a-z0-9_]{8}\z})
    end
  end

  it "keeps a string env value verbatim, quotes commas and tildes included" do
    raw = %(it's "q", ~/x, y)
    with_env({"ANSIBLE_SSH_AGENT_EXECUTABLE" => raw}) do
      Krikri::LookupPlugins.ansible_config_typed_value("SSH_AGENT_EXECUTABLE").as_s?.must_equal(raw)
    end
  end

  # Issue #3524: the baked EDITOR/PAGER defaults came from the generating
  # shell's own EDITOR=false and PAGER=cat. Real's config/base.yml says vi and
  # less, and the lookup must give those whenever the environment is unset.
  it "bakes ansible-core's own EDITOR and PAGER defaults" do
    Krikri::AnsibleConfigDefinitions::TABLE["EDITOR"]["default"].as_s.must_equal("vi")
    Krikri::AnsibleConfigDefinitions::TABLE["PAGER"]["default"].as_s.must_equal("less")
  end

  # Issue #3611: plugin-scoped config definitions beyond shell/remote_tmp and
  # connection/ssh/ssh_executable are baked from ansible-core 2.21.6 and
  # resolve with their declared type, env/vars/default layers and origin.
  it "bakes representative plugin-scoped config definitions" do
    to = Krikri::AnsiblePluginConfigDefinitions::TABLE
    to["become"]["sudo"]["become_user"]["default"].as_s.must_equal("root")
    to["connection"]["local"]["pipelining"]["default"].as_bool.must_equal(false)
    to["shell"]["sh"]["system_tmpdirs"]["default"].as_a.map(&.as_s).must_equal(["/var/tmp", "/tmp"])
    to["callback"]["default"]["display_skipped_hosts"]["default"].as_bool.must_equal(true)
    to["lookup"]["template"]["trim_blocks"]["default"].as_bool.must_equal(true)
  end

  it "resolves plugin-scoped options with types and origin on both engines" do
    with_env({"ANSIBLE_SUDO_CHDIR" => nil, "ANSIBLE_HOST_KEY_CHECKING" => nil}) do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("lookup('config', 'become_user', plugin_type='become', plugin_name='sudo')").must_equal("root")
      evaluator.evaluate("q('config', 'pipelining', plugin_type='connection', plugin_name='local')").must_equal("[false]")
      evaluator.evaluate("q('config', 'become_success_timeout', plugin_type='connection', plugin_name='local')").must_equal("[10]")
      Krikri.parse_json_or_python_literal(
        evaluator.evaluate("q('config', 'system_tmpdirs', plugin_type='shell', plugin_name='sh')")
      ).as_a.first.as_a.map(&.as_s).must_equal(["/var/tmp", "/tmp"])
      evaluator.evaluate("q('config', 'display_skipped_hosts', plugin_type='callback', plugin_name='default')").must_equal("[true]")

      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      renderer.evaluate_value!("lookup('config', 'pipelining', plugin_type='connection', plugin_name='local')").try(&.raw).as?(Bool).must_equal(false)
      renderer.evaluate_value!("lookup('config', 'become_success_timeout', plugin_type='connection', plugin_name='local')").try(&.as_i64?).must_equal(10_i64)
      renderer.evaluate_value!("lookup('config', 'system_tmpdirs', plugin_type='shell', plugin_name='sh')").try(&.raw).as?(Array).try(&.map(&.as_s)).must_equal(["/var/tmp", "/tmp"])
    end
  end

  it "resolves the env and var layers and reports real origin labels for plugin-scoped options" do
    with_env({"ANSIBLE_SUDO_CHDIR" => "/env/sudo", "ANSIBLE_BECOME_USER" => nil}) do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      JSON.parse(evaluator.evaluate("q('config', 'sudo_chdir', plugin_type='become', plugin_name='sudo', show_origin=True)"))
        .as_a.first.as_a.map(&.as_s).must_equal(["/env/sudo", "env: ANSIBLE_SUDO_CHDIR"])

      vars = {"ansible_become_user" => JSON::Any.new("deploy")}
      eval_vars = Krikri::VariableSubstitutor::ExpressionEvaluator.new(vars)
      JSON.parse(eval_vars.evaluate("q('config', 'become_user', plugin_type='become', plugin_name='sudo', show_origin=True)"))
        .as_a.first.as_a.map(&.as_s).must_equal(["deploy", "var: ansible_become_user"])

      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
      rendered = renderer.render("{{ q('config', 'become_user', plugin_type='become', plugin_name='sudo', show_origin=True) }}")
      rendered.must_include("deploy")
      rendered.must_include("var: ansible_become_user")
    end
  end

  it "fails a plugin-scoped option with no definition using real's plugin label" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'config' failed: No config definition exists for 'NOPE_3611' for 'sudo' become plugin.") do
      evaluator.evaluate("lookup('config', 'NOPE_3611', plugin_type='become', plugin_name='sudo')")
    end
  end

  it "defaults an unset EDITOR and PAGER to ansible's vi and less" do
    with_env({"EDITOR" => nil, "PAGER" => nil, "ANSIBLE_EDITOR" => nil, "ANSIBLE_PAGER" => nil}) do
      Krikri::LookupPlugins.ansible_config_typed_value("EDITOR").as_s?.must_equal("vi")
      Krikri::LookupPlugins.ansible_config_typed_value("PAGER").as_s?.must_equal("less")
    end
  end
end

describe "Krikri.parse_json_or_python_literal (3449 rescue regression)" do
  it "parses a JSON object" do
    Krikri.parse_json_or_python_literal(%({"a": 1})).as_h.must_equal({"a" => JSON::Any.new(1_i64)})
  end

  it "parses a JSON array" do
    Krikri.parse_json_or_python_literal("[1, 2]").as_a.map(&.as_i64).must_equal([1_i64, 2_i64])
  end

  it "parses a single-quoted Python dict literal" do
    Krikri.parse_json_or_python_literal("{'a': 1}").as_h.must_equal({"a" => JSON::Any.new(1_i64)})
  end

  it "parses Python True as bool true" do
    Krikri.parse_json_or_python_literal("True").as_bool.must_equal(true)
  end

  it "leaves plain text as a string" do
    Krikri.parse_json_or_python_literal("plain text").as_s.must_equal("plain text")
  end
end
