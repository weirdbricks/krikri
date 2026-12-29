require "../minitest_helper"
require "file_utils"
require "../../src/krikri/argspec_validator"

private def scratch_dir : String
  dir = PluginSpecHelper.tmp_path("error-path-parity")
  FileUtils.mkdir_p(dir)
  dir
end

# Shorthand for the validator's failure record, unwrapped with `as`
# rather than `not_nil!` so a wrong expectation (the validator returned
# nil) fails naming the value it actually produced.
alias Failure = Krikri::ArgspecValidator::Failure

# Error-path shapes found by the differential fuzzer (krikri-playbook-generator)
# vs ansible-core 2.19.11: every expectation below was checked against
# Ansible's own module source / a live run, not guessed.
describe "error-path parity with Ansible (fuzzer findings)" do
  it "replace/blockinfile/lineinfile report a missing file with ' !' and rc 257" do
    missing = File.join(scratch_dir, "no-such-file-zzz")

    replace = PluginSpecHelper.run("replace", {"path" => missing, "regexp" => "a", "replace" => "b"})
    replace["failed"].as_bool.must_equal(true)
    replace["msg"].as_s.must_equal("Path #{missing} does not exist !")
    replace["rc"].as_i.must_equal(257)

    block = PluginSpecHelper.run("blockinfile", {"path" => missing, "block" => "x"})
    block["msg"].as_s.must_equal("Path #{missing} does not exist !")
    block["rc"].as_i.must_equal(257)

    line = PluginSpecHelper.run("lineinfile", {"path" => missing, "line" => "x"})
    line["msg"].as_s.must_equal("Destination #{missing} does not exist !")
    line["rc"].as_i.must_equal(257)
  end

  it "find failure dumps carry the offending age/size value" do
    age = PluginSpecHelper.run("find", {"paths" => scratch_dir, "age" => "banana"})
    age["msg"].as_s.must_equal("failed to process age")
    age["age"].as_s.must_equal("banana")

    size = PluginSpecHelper.run("find", {"paths" => scratch_dir, "size" => "banana"})
    size["msg"].as_s.must_equal("failed to process size")
    size["size"].as_s.must_equal("banana")
  end

  it "find turns a non-directory search path into Ansible's module warning" do
    file = File.join(scratch_dir, "a-file")
    File.write(file, "x")
    result = PluginSpecHelper.run("find", {"paths" => file})
    result["skipped_paths"][file].as_s.must_equal("'#{file}' is not a directory")
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Skipped '#{file}' path due to this access issue: '#{file}' is not a directory\n"])
  end

  it "hostname use: macosx fails like get_bin_path('scutil') does on Linux" do
    result = PluginSpecHelper.run("hostname", {"name" => "example", "use" => "macosx"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\AFailed to find required executable "scutil" in paths: /)
  end

  it "assemble with remote_src: false and a non-directory src is an action-level failure" do
    file = File.join(scratch_dir, "src-file")
    File.write(file, "x")
    result = PluginSpecHelper.run("assemble", {"src" => file, "dest" => File.join(scratch_dir, "out"), "remote_src" => "false"})
    result["msg"].as_s.must_equal("Source (#{file}) is not a directory")
    result["_ansible_action_level"].as_bool.must_equal(true)

    # default remote_src: the MODULE reports it (no action-level flag)
    module_level = PluginSpecHelper.run("assemble", {"src" => file, "dest" => File.join(scratch_dir, "out")})
    module_level["msg"].as_s.must_equal("Source (#{file}) is not a directory")
    module_level["_ansible_action_level"]?.must_be_nil
  end

  it "command: a bad chdir wins over a creates: that would skip the task" do
    missing = File.join(scratch_dir, "no-such-dir")
    result = PluginSpecHelper.run("command", {"cmd" => "true", "chdir" => missing, "creates" => "/"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to change directory before execution.")
  end

  it "fetch: a missing src fails with changed+msg only and the module text for the [ERROR] block" do
    missing = File.join(scratch_dir, "no-such-src")
    result = PluginSpecHelper.run("fetch", {"src" => missing, "dest" => File.join(scratch_dir, "d") + "/"})
    result["msg"].as_s.must_equal("the remote file does not exist, not transferring, ignored")
    result["file"]?.must_be_nil
    result["_ansible_error_detail"].as_s.must_equal(
      "File not found: #{missing}: [Errno 2] No such file or directory: '#{missing}'")
  end

  it "lineinfile: state=present without line uses Ansible's wording" do
    file = File.join(scratch_dir, "li-file")
    File.write(file, "x\n")
    result = PluginSpecHelper.run("lineinfile", {"path" => file, "state" => "present"})
    result["msg"].as_s.must_equal("line is required with state=present")
  end

  it "file: recurse on a non-directory carries add_path_info like Ansible's fail_json(path=...)" do
    file = File.join(scratch_dir, "recurse-file")
    File.write(file, "x\n")
    result = PluginSpecHelper.run("file", {"path" => file, "recurse" => "true"})
    result["msg"].as_s.must_equal("recurse option requires state to be 'directory'")
    result["path"].as_s.must_equal(file)
    result["state"].as_s.must_equal("file")
    result["size"].as_i.must_equal(2)
  end

  it "find: an unknown contains: encoding abandons the search path (skipped_paths + warning)" do
    dir = File.join(scratch_dir, "enc-dir")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "f.txt"), "tree\n")
    result = PluginSpecHelper.run("find", {"paths" => dir, "contains" => "tree", "encoding" => "podiis"})
    result["skipped_paths"][dir].as_s.must_equal("unknown encoding: podiis")
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Skipped '#{dir}' path due to this access issue: unknown encoding: podiis\n"])
  end

  it "template/copy required-argument checks are action-level and come first" do
    vars = Hash(String, JSON::Any).new
    template = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template", {"src" => "x"}, vars)
    template.as(Failure).msg.must_equal("src and dest are required")
    template.as(Failure).action_level?.must_equal(true)

    copy_dest = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"src" => "x"}, vars)
    copy_dest.as(Failure).msg.must_equal("dest is required")
    copy_src = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"dest" => "x"}, vars)
    copy_src.as(Failure).msg.must_equal("src (or content) is required")
  end

  it "template's truthiness check on a present dest follows the copy action it delegates to" do
    vars = Hash(String, JSON::Any).new

    # A dest that template's own None check lets through is then rejected by
    # the delegated copy action's truthiness check (live-verified vs
    # ansible-core 2.21.6: issue #2098's role renders the dest empty under
    # --check).
    empty = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template", {"src" => "x", "dest" => ""}, vars)
    empty.as(Failure).msg.must_equal("dest is required")
    empty.as(Failure).action_level?.must_equal(true)

    # template.py's own ensure_type(..., 'string') coercion stringifies a
    # non-string dest before the delegated copy action sees it, so `false`/
    # `0` stay truthy and are NOT rejected (live-verified vs 2.21.6).
    marked = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template",
      {"src" => "x", "dest" => Krikri::NON_STRING_PARAM_PREFIX + "false"}, vars)
    marked.must_be_nil

    # An explicitly null src:/dest: is None to template.py, so the pair check
    # reports its own wording - not a truthiness rejection or a deploy attempt.
    null_dest = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template",
      {"src" => "x", "dest" => Krikri::NONE_SENTINEL}, vars)
    null_dest.as(Failure).msg.must_equal("src and dest are required")
    null_src = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template",
      {"src" => Krikri::NONE_SENTINEL, "dest" => "/tmp/x"}, vars)
    null_src.as(Failure).msg.must_equal("src and dest are required")

    # state's own check comes first, exactly like template.py's elif chain.
    state_first = Krikri::ArgspecValidator.validate("template", "ansible.builtin.template",
      {"src" => "x", "dest" => "", "state" => "present"}, vars)
    state_first.as(Failure).msg.must_equal("'state' cannot be specified on a template")
  end

  it "cron: cron_file without user and the cron_file basename warning follow cron.py" do
    result = PluginSpecHelper.run("cron", {"name" => "x", "job" => "true", "cron_file" => File.join(scratch_dir, "bad.name")})
    result["msg"].as_s.must_equal("To use cron_file=... parameter you must specify user=... as well")
    result["warnings"].as_a.map(&.as_s).must_equal(
      [%(Filename portion of cron_file ("bad.name") should consist solely of upper- and lower-case letters, digits, underscores, and hyphens)])
  end

  it "wait_for: runtime checks fail with Ansible's wording and elapsed=0" do
    both = PluginSpecHelper.run("wait_for", {"port" => "80", "path" => "/tmp"})
    both["msg"].as_s.must_equal("port and path parameter can not both be passed to wait_for")
    both["elapsed"].as_i.must_equal(0)

    stopped = PluginSpecHelper.run("wait_for", {"path" => "/tmp", "state" => "stopped"})
    stopped["msg"].as_s.must_equal("state=stopped should only be used for checking a port in the wait_for module")

    bogus = PluginSpecHelper.run("wait_for", {"port" => "1", "active_connection_states" => "ESTABLISHED,BOGUS"})
    bogus["msg"].as_s.must_equal("unknown active_connection_state (BOGUS) defined")
  end

  it "unarchive: a dest that is not a directory is an action-level failure" do
    src = File.join(scratch_dir, "a.tar")
    File.write(src, "x")
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => File.join(scratch_dir, "no-such-dir"), "remote_src" => "true"})
    result["msg"].as_s.must_match(/\Adest '.*no-such-dir' must be an existing dir\z/)
    result["_ansible_action_level"].as_bool.must_equal(true)
  end

  it "validator: systemd required_by keeps spec order; service validates its own spec without a systemd fact" do
    vars = Hash(String, JSON::Any).new
    systemd = Krikri::ArgspecValidator.validate("systemd", "ansible.builtin.systemd", {"state" => "started", "enabled" => "true"}, vars)
    systemd.as(Failure).msg.must_equal("missing parameter(s) required by 'state': name")

    service_vars = {"ansible_service_mgr" => JSON::Any.new("service")}
    service = Krikri::ArgspecValidator.validate("service", "ansible.builtin.service", {"zz" => "1", "name" => "x", "state" => "started"}, service_vars)
    service.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.service) module: zz. " \
      "Supported parameters include: arguments, enabled, name, pattern, runlevel, sleep, state (args).")
    Krikri::ArgspecValidator.validate("service", "ansible.builtin.service", {"use" => "auto", "name" => "x", "state" => "started"}, service_vars).must_be_nil
  end

  it "validator: a natively-null name is absent for required_by, like ansible's None" do
    # An explicit YAML null and a whole-span null template both ride the
    # wire as NONE_SENTINEL. required_by is the one argument-spec check
    # that reads None as absent, so chameleon.docker_service's
    # `name: "{{ service_name }}"` over a null default fails the task
    # "missing parameter(s) required by 'state': name" (issue #2437).
    vars = Hash(String, JSON::Any).new
    systemd = Krikri::ArgspecValidator.validate("systemd", "ansible.builtin.systemd",
      {"name" => Krikri::NONE_SENTINEL, "state" => "started"}, vars)
    systemd.as(Failure).msg.must_equal("missing parameter(s) required by 'state': name")
    # An empty string IS given: the other side of the same rule.
    Krikri::ArgspecValidator.validate("systemd", "ansible.builtin.systemd",
      {"name" => "", "enabled" => "true"}, vars).must_be_nil
  end

  it "cron: state=present without job uses cron.py's wording" do
    result = PluginSpecHelper.run("cron", {"name" => "x", "user" => "root", "cron_file" => File.join(scratch_dir, "kpgcron")})
    result["msg"].as_s.must_equal("You must specify 'job' to install a new cron job or variable")
  end

  it "unarchive: the action plugin's own checks come first, in order, and the module prints as ansible.legacy" do
    vars = Hash(String, JSON::Any).new
    both = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => "a.tar", "dest" => "/tmp", "copy" => "false", "remote_src" => "true"}, vars)
    both.as(Failure).msg.must_equal("parameters are mutually exclusive: ('copy', 'remote_src')")
    both.as(Failure).action_level?.must_equal(true)
    Krikri::ArgspecValidator.failure_kind?("ansible.builtin.unarchive", both.as(Failure).msg).must_equal(:action)

    missing = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive", {"dest" => "/tmp"}, vars)
    missing.as(Failure).msg.must_equal("src (or content) and dest are required")

    typo = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => "a.tar", "dest" => "/tmp", "remote_src" => "true", "zz" => "1"}, vars)
    typo.as(Failure).msg.must_match(/\AUnsupported parameters for \(ansible\.legacy\.unarchive\) module: zz\./)
  end

  it "unarchive: a null src is absent to the action plugin, not a transfer failure (issue #2423)" do
    vars = Hash(String, JSON::Any).new
    # cloudtooling.springboot's own `springboot_dist_file:` default is YAML
    # null, so the whole-span template is Python None - `source is None` in
    # unarchive.py's action plugin, which fails the task there, before the
    # module (and its "Source '' failed to transfer" wording) is reached.
    null_src = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => Krikri::NONE_SENTINEL, "dest" => "/tmp"}, vars)
    null_src.as(Failure).msg.must_equal("src (or content) and dest are required")
    null_src.as(Failure).action_level?.must_equal(true)
    Krikri::ArgspecValidator.failure_kind?("ansible.builtin.unarchive", null_src.as(Failure).msg).must_equal(:action)

    null_dest = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => "a.tar", "dest" => Krikri::NONE_SENTINEL}, vars)
    null_dest.as(Failure).msg.must_equal("src (or content) and dest are required")
  end

  it "the action plugins' required src/dest wording is one shared decision" do
    # copy's check is Python truthiness and reports its src half first;
    # every other plugin's is `source is None or dest is None`, template
    # included (it never reads content) (live-verified vs ansible-core
    # 2.21.6).
    Krikri.action_required_src_dest_message("ansible.builtin.copy", false, false)
      .must_equal("src (or content) is required")
    Krikri.action_required_src_dest_message("ansible.builtin.copy", true, false)
      .must_equal("dest is required")
    Krikri.action_required_src_dest_message("ansible.builtin.copy", false, false, content_present: true)
      .must_equal("dest is required")
    Krikri.action_required_src_dest_message("ansible.builtin.copy", true, true).must_be_nil
    Krikri.action_required_src_dest_message("ansible.builtin.assemble", true, false)
      .must_equal("src and dest are required")
    Krikri.action_required_src_dest_message("ansible.builtin.fetch", false, true)
      .must_equal("src and dest are required")
    Krikri.action_required_src_dest_message("ansible.builtin.fetch", true, true).must_be_nil
    Krikri.action_required_src_dest_message("ansible.builtin.template", false, false)
      .must_equal("src and dest are required")
    Krikri.action_required_src_dest_message("ansible.builtin.template", false, false, content_present: true)
      .must_equal("src and dest are required")
    Krikri.action_required_src_dest_message("ansible.builtin.template", true, true, content_present: true)
      .must_be_nil
    Krikri.action_required_src_dest_message("ansible.builtin.unarchive", true, false)
      .must_equal("src (or content) and dest are required")
    Krikri.action_required_src_dest_message("ansible.builtin.unarchive", true, true).must_be_nil

    # The presence answer they all feed is Ansible's None check: a null wire
    # param (NONE_SENTINEL) is absent, an empty string is not.
    Krikri.action_arg_given?({"src" => Krikri::NONE_SENTINEL}, "src").must_equal(false)
    Krikri.action_arg_given?({"src" => ""}, "src").must_equal(true)
    Krikri.action_arg_given?({} of String => String, "src").must_equal(false)
  end

  it "required_by is one shared decision and one shared wording" do
    # validation.py's check_required_by: a None trigger is skipped, a None
    # required parameter is missing, and the first violating key in spec
    # order owns the message - every module's required_by routes here.
    wire = {"state" => "started", "name" => Krikri::NONE_SENTINEL}
    Krikri.required_by_error({"state" => ["name"], "enabled" => ["name"]},
      ->(name : String) { Krikri.action_arg_given?(wire, name) })
      .must_equal("missing parameter(s) required by 'state': name")
    # A null trigger does not fire its own requirement.
    Krikri.required_by_error({"state" => ["name"]},
      ->(name : String) { Krikri.action_arg_given?({"state" => Krikri::NONE_SENTINEL}, name) })
      .must_be_nil
    # The sub-spec suffix lives in the shared wording too.
    Krikri.required_by_message("icmp_code", ["icmp_type"], "rules")
      .must_equal("missing parameter(s) required by 'icmp_code': icmp_type found in rules")
  end

  it "unarchive's missing-source wording is one shared decision" do
    # unarchive.py:1090-1097 picks between the two messages on remote_src;
    # the staged-download failure reuses the "failed to transfer" half with
    # its own reason appended (live-verified vs 2.19.11 and 2.21.6).
    Krikri.unarchive_source_failure_message("a.tar", remote_src: false)
      .must_equal("Source 'a.tar' failed to transfer")
    Krikri.unarchive_source_failure_message("a.tar", remote_src: true)
      .must_equal("Source 'a.tar' does not exist")
    Krikri.unarchive_source_failure_message("http://example/a.tar", remote_src: false, detail: "unable to create a temporary file")
      .must_equal("Source 'http://example/a.tar' failed to transfer: unable to create a temporary file")
  end

  it "wait_for: a successful result echoes state/port/search_regex and the path's add_path_info fields" do
    file = File.join(scratch_dir, "wf-file")
    File.write(file, "hello\n")
    result = PluginSpecHelper.run("wait_for", {"path" => file, "timeout" => "2", "search_regex" => "hello"})
    result["port"].raw.must_be_nil
    result["search_regex"].as_s.must_equal("hello")
    result["state"].as_s.must_equal("file") # add_path_info overrides the wait state
    result["size"].as_i.must_equal(6)
    result["path"].as_s.must_equal(file)
  end

  it "assert: unsupported parameters name the action plugin's module path like real" do
    vars = Hash(String, JSON::Any).new
    failure = Krikri::ArgspecValidator.validate("ansible.builtin.assert", "ansible.builtin.assert", {"that" => "true", "that_bogus" => "1"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible_collections.ansible.builtin.plugins.action.assert) module: that_bogus. " \
      "Supported parameters include: fail_msg, quiet, success_msg, that (msg).")
  end

  it "package: an unknown use: is an action-level failure; the delegate module validates the rest" do
    vars = Hash(String, JSON::Any).new
    use = Krikri::ArgspecValidator.validate("ansible.builtin.package", "ansible.builtin.package", {"name" => "x", "use" => "dqjdfl"}, vars)
    use.as(Failure).msg.must_equal(%(Could not find a matching action for the "dqjdfl" package manager.))
    use.as(Failure).action_level?.must_equal(true)

    if File.exists?("/usr/bin/apt-get")
      state = Krikri::ArgspecValidator.validate("ansible.builtin.package", "ansible.builtin.package", {"name" => "x", "state" => "bogus"}, vars)
      state.as(Failure).msg.must_equal("value of state must be one of: absent, build-dep, fixed, latest, present, got: bogus")
    end
  end

  it "get_url/uri: checksum format, scheme-less URLs and Ansible's failure keys" do
    dest = File.join(scratch_dir, "gu-dest")
    checksum = PluginSpecHelper.run("get_url", {"url" => "http://example.invalid/x", "dest" => dest, "checksum" => "nocolon"})
    checksum["msg"].as_s.must_equal("The checksum parameter has to be in format <algorithm>:<checksum>")
    checksum["checksum_dest"].raw.must_be_nil
    checksum["url"].as_s.must_equal("http://example.invalid/x")

    scheme = PluginSpecHelper.run("get_url", {"url" => "wezwmn", "dest" => dest})
    scheme["msg"].as_s.must_equal("unknown url type: 'wezwmn'")
    scheme["status"].as_i.must_equal(-1)
    scheme["dest"]?.must_be_nil

    uri = PluginSpecHelper.run("uri", {"url" => "wezwmn"})
    uri["msg"].as_s.must_equal("unknown url type: 'wezwmn'")
    uri["status"].as_i.must_equal(-1)
    uri["content"]?.must_be_nil
  end

  it "rpm_key/subversion/git: Ansible's missing-executable and details keys" do
    if Process.find_executable("rpm").nil?
      PluginSpecHelper.run("rpm_key", {"key" => "x"})["msg"].as_s.must_match(/\AFailed to find required executable "rpm" in paths: /)
    end
    if Process.find_executable("svn").nil?
      PluginSpecHelper.run("subversion", {"repo" => "svn://x", "dest" => File.join(scratch_dir, "svn")})["msg"].as_s.must_match(/\AFailed to find required executable "svn" in paths: /)
    end
    git = PluginSpecHelper.run("git", {"repo" => "x", "dest" => File.join(scratch_dir, "g"), "umask" => "zz9"})
    git["msg"].as_s.must_equal("umask must be an octal integer")
    git["details"].as_s.must_equal("invalid literal for int() with base 8: 'zz9'")
  end

  # get_bin_path reads the PATH of the MODULE process it runs in, and a task's
  # `environment:` overrides it there - so the searched directories a failure
  # names are the task's PATH plus the sbin dirs get_bin_path appends, never the
  # plugin runner's own (live-verified vs ansible-core 2.21.6, issue #1992:
  # a cron task whose environment hides crontab reports exactly this list).
  it "cron's get_bin_path failure names the task environment's PATH" do
    shim = File.join(scratch_dir, "empty-bin")
    result = PluginSpecHelper.run("cron", {
      "name"         => "spec-cron",
      "minute"       => "0",
      "job"          => "/bin/true",
      "_environment" => {"PATH" => shim}.to_json,
    })

    searched = ([shim] + %w[/sbin /usr/sbin /usr/local/sbin].select { |dir| Dir.exists?(dir) }).join(':')
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Failed to find required executable "crontab" in paths: #{searched}))
  end
end
