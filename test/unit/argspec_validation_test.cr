require "../minitest_helper"
require "../../src/krikri/argspec_validator"
require "../../src/krikri/run_options"
require "../../src/krikri/task_executor/output_routing"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/task_executor/result_display"

# Data-driven module argument validation (ArgspecValidator + the generated
# data/argspecs.json table). Every expected message below was captured from
# a ansible-playbook 2.19.11 run of the same typo'd task on this
# machine (non-tty, ANSIBLE_NOCOLOR=1) - see scripts/gen_print_names.py for
# the probing harness and the sample differential run in the round notes.
describe Krikri::ArgspecValidator do
  # Shorthand for the validator's failure record, unwrapped with `as`
  # rather than `not_nil!` so a wrong expectation (the validator
  # returned nil) fails naming the value it actually produced.
  alias Failure = Krikri::ArgspecValidator::Failure

  # A "vars context" with the service/pkg facts the fact-delegating
  # modules (service/package) resolve their spec target from.
  private def vars(facts = {} of String => JSON::Any)
    base = {"ansible_connection" => JSON::Any.new("local")} of String => JSON::Any
    facts.each { |k, v| base[k] = v }
    base
  end

  it "rejects an unknown option with Ansible's exact lineinfile wording (bare spelling)" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "bakcrefs" => "true"}, vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (lineinfile) module: bakcrefs. " \
      "Supported parameters include: attributes, backrefs, backup, create, encoding, firstmatch, " \
      "group, insertafter, insertbefore, line, mode, owner, path, regexp, search_string, " \
      "selevel, serole, setype, seuser, state, unsafe_writes, validate " \
      "(attr, dest, destfile, name, regex, value).")
    failure.as(Failure).action_level?.must_equal(false)
  end

  it "echoes the FQCN spelling the task used, not the resolved one" do
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "bakcrefs" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.builtin.lineinfile) module: bakcrefs. " \
      "Supported parameters include: attributes, backrefs, backup, create, encoding, firstmatch, " \
      "group, insertafter, insertbefore, line, mode, owner, path, regexp, search_string, " \
      "selevel, serole, setype, seuser, state, unsafe_writes, validate " \
      "(attr, dest, destfile, name, regex, value).")
  end

  it "rejects stat's typo'd parameter and advertises get_selinux_context" do
    # ansible-core 2.21 (krikri's parity target) has get_selinux_context in
    # stat's argspec again, so the supported-parameters list offers it;
    # message captured from a 2.21.6 ad-hoc stat run.
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.stat", "ansible.builtin.stat",
      {"path" => "/tmp/kpg-work/existing.txt", "follow" => "false",
       "get_attributes" => "true", "get_mime" => "true",
       "follow_bogus" => "false"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.builtin.stat) module: follow_bogus. " \
      "Supported parameters include: checksum_algorithm, follow, get_attributes, " \
      "get_checksum, get_mime, get_selinux_context, path (attr, attributes, checksum, checksum_algo, " \
      "dest, mime, mime-type, mime_type, name).")
  end

  it "validates template against copy's spec under Ansible's ansible.legacy.copy name" do
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"src" => "t.j2", "dest" => "/tmp/x", "mdoe" => "0644"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.copy) module: mdoe. " \
      "Supported parameters include: _original_basename, attributes, backup, checksum, " \
      "content, dest, directory_mode, follow, force, group, local_follow, mode, owner, " \
      "remote_src, selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).")
  end

  it "does not flag template's Jinja-rendering knobs (the action consumes them)" do
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"src" => "t.j2", "dest" => "/tmp/x", "newline_sequence" => "\\n", "trim_blocks" => "true",
       "output_encoding" => "utf-8"}, vars)
    failure.must_be_nil
  end

  it "names every unsupported key, sorted, for multiple offenders (real wording)" do
    failure = Krikri::ArgspecValidator.validate(
      "copy", "ansible.builtin.copy",
      {"content" => "hi", "dest" => "/tmp/x", "mdoe" => "0644", "vaildate" => "/bin/true %s"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.copy) module: mdoe, vaildate. " \
      "Supported parameters include: _original_basename, attributes, backup, checksum, " \
      "content, dest, directory_mode, follow, force, group, local_follow, mode, owner, " \
      "remote_src, selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).")
  end

  it "accepts every documented parameter including aliases" do
    failure = Krikri::ArgspecValidator.validate(
      "file", "ansible.builtin.file",
      {"path" => "/tmp/x", "state" => "touch", "attr" => "i", "name" => "/tmp/x"}, vars)
    failure.must_be_nil
  end

  it "ignores engine-internal markers on the remote-dispatch param wire" do
    failure = Krikri::ArgspecValidator.validate(
      "file", "ansible.builtin.file",
      {"path" => "/tmp/x", "state" => "touch", "__krikri_remote_tty" => "1",
       "__raw_pty_term" => "xterm", "_ansible_check_mode" => "false"}, vars)
    failure.must_be_nil
  end

  it "reports missing required arguments ahead of unsupported params (real priority)" do
    failure = Krikri::ArgspecValidator.validate(
      "file", "ansible.builtin.file", {"boguss" => "1"}, vars)
    failure.as(Failure).msg.must_equal("missing required arguments: path")
  end

  it "lists multiple missing required arguments sorted" do
    failure = Krikri::ArgspecValidator.validate(
      "dpkg_selections", "ansible.builtin.dpkg_selections", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal("missing required arguments: name, selection")
  end

  # A nested `options:` sub-spec is validated after every top-level check
  # but before the Unsupported-parameters error, so a suboption's own
  # required key wins over a typo'd top-level parameter (live-verified vs
  # 2.21.6 + community.docker 5.2.1, issue #1338).
  it "reports a dict sub-spec's missing required key ahead of unsupported top-level params" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_image", "community.docker.docker_image",
      {"name" => "busybox:latest", "source" => "pull", "build" => "{}",
       "client_cert_bogus" => "/tmp/x", "force_atg" => "true"}, vars)
    failure.as(Failure).msg.must_equal("missing required arguments: path found in build")
  end

  it "reports a list-of-dicts sub-spec's missing required key with the found-in suffix" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_container", "community.docker.docker_container",
      {"name" => "c1", "networks" => "[{}]"}, vars)
    failure.as(Failure).msg.must_equal("missing required arguments: name found in networks")
  end

  # Ansible's _validate_sub_spec also applies the PARENT option's own
  # mutually_exclusive/required_one_of groups to every element dict;
  # community.crypto.openssl_csr declares both on crl_distribution_points
  # itself, so an empty element is rejected during validation - before the
  # module body's privatekey_path check (live-verified vs 2.21.6, issue
  # #1832).
  it "reports a list-of-dicts sub-spec's required_one_of with the found-in suffix" do
    failure = Krikri::ArgspecValidator.validate(
      "community.crypto.openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "privatekey_content" => "yvluus",
       "crl_distribution_points" => "[{}]"}, vars)
    failure.as(Failure).msg.must_equal(
      "one of the following is required: full_name, relative_name, crl_issuer " \
      "found in crl_distribution_points")
  end

  it "reports a sub-spec's mutually_exclusive violation with the found-in suffix" do
    failure = Krikri::ArgspecValidator.validate(
      "community.crypto.openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "privatekey_content" => "yvluus",
       "crl_distribution_points" => "[{\"full_name\":[\"URI:http://x\"],\"relative_name\":[\"CN=a\"]}]"},
      vars)
    failure.as(Failure).msg.must_equal(
      "parameters are mutually exclusive: full_name|relative_name found in crl_distribution_points")
  end

  it "accepts a sub-spec element that satisfies the parent's groups" do
    failure = Krikri::ArgspecValidator.validate(
      "community.crypto.openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "privatekey_content" => "yvluus",
       "crl_distribution_points" => "[{\"crl_issuer\":[\"URI:http://x\"]}]"},
      vars)
    failure.must_be_nil
  end

  # The kpg-generated multi-task playbook (#1833) fills openssl_csr with a
  # dozen unrelated options plus crl_distribution_points: [{}], so this pins
  # that the parent option's required_one_of still wins over the module
  # body's own state/privatekey_path check - krikri used to fall through to
  # "state is present but all of the following are missing: privatekey_path"
  # while ansible reported the crl_distribution_points group.
  it "applies crl_distribution_points required_one_of with the issue's full option set" do
    failure = Krikri::ArgspecValidator.validate(
      "community.crypto.openssl_csr", "community.crypto.openssl_csr",
      {"authority_key_identifier" => "ipoijk", "basic_constraints_critical" => "false",
       "create_subject_key_identifier" => "false", "crl_distribution_points" => "[{}]",
       "extended_key_usage_critical" => "false", "force" => "false",
       "group" => "{{ kpg_group }}", "key_usage" => %(["kvofdb","oiqkvr"]),
       "mode" => "0400", "name_constraints_permitted" => %(["yxtswh","awojsl","diuqud"]),
       "ocsp_must_staple_critical" => "true", "organization_name" => "ruwsbd",
       "organizational_unit_name" => "cotywt", "owner" => "root",
       "path" => "/tmp/kpg-work/out3.cfg", "privatekey_content" => "yvluus",
       "privatekey_passphrase" => "igkdlu", "return_content" => "true",
       "state_or_province_name" => "jcridr", "subject" => "{}",
       "subject_alt_name_critical" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "one of the following is required: full_name, relative_name, crl_issuer " \
      "found in crl_distribution_points")
  end

  it "leaves a satisfied dict sub-spec to the top-level unsupported-params error" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_image", "community.docker.docker_image",
      {"name" => "busybox:latest", "source" => "build", "build" => "{\"path\":\"/tmp\"}",
       "bogus_thing" => "1"}, vars)
    failure.as(Failure).msg.starts_with?(
      "Unsupported parameters for (community.docker.docker_image) module: bogus_thing. ")
  end

  # Issue #2553: _handle_aliases runs before every check and a present
  # alias spelling OVERWRITES its canonical option's value, regardless of
  # where the two keys sit in the wire params - live-verified vs
  # ansible-core 2.21.6 (dnf5 `{expire-cache: true, update_cache: nope}`
  # passes the bool check; the reverse fails on 'nope').
  it "type-checks the last dotted alias spelling over its canonical option" do
    Krikri::ArgspecValidator.validate(
      "ansible.builtin.dnf5", "ansible.builtin.dnf5",
      {"expire-cache" => "true", "update_cache" => "nope",
       "_ansible_check_mode" => "false"}, vars).must_be_nil
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.dnf5", "ansible.builtin.dnf5",
      {"expire-cache" => "nope", "update_cache" => "true",
       "_ansible_check_mode" => "false"}, vars)
    failure.as(Failure).msg.starts_with?(
      "argument 'update_cache' is of type str and we were unable to convert to bool: ")
  end

  it "emits Ansible's exact bool-conversion failure wording" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "create" => "notabool"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'create' is of type str and we were unable to convert to bool: " \
      "The value 'notabool' is not a valid boolean. Valid booleans include: " \
      "'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
  end

  # Issue #2508: a wrong-typed bool outranks a bad choices value, because
  # ArgumentSpecValidator runs _validate_argument_types before
  # _validate_argument_values. docker_compose_v2_pull had no spec entry,
  # so its plugin-side choices check was the only gate and answered first
  # (live-verified vs ansible-core 2.21.6, which reports the bool).
  it "reports docker_compose_v2_pull's type error before its choices error" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_compose_v2_pull", "community.docker.docker_compose_v2_pull",
      {"project_src" => "/tmp", "check_files_existing" => "ubwley",
       "ignore_buildable" => "false", "include_deps" => "false",
       "policy" => "always_x", "ignore_buildable_bogus" => "false", "lts" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'check_files_existing' is of type str and we were unable to convert to bool: " \
      "The value 'ubwley' is not a valid boolean. Valid booleans include: " \
      "'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
  end

  # Issue #2519: composer had no spec entry either, so its plugin-side
  # checks were the only gate and the module body ran (and failed on the php
  # path) where real rejects no_dev's type at AnsibleModule setup. The
  # invented option's unsupported-params error is collected but appended
  # LAST, so it never shows (live-verified vs ansible-core 2.21.6 +
  # community.general 12.5.0).
  it "reports composer's type error before its unsupported option" do
    failure = Krikri::ArgspecValidator.validate(
      "composer", "community.general.composer",
      {"command" => "lnofpj", "global_command" => "true", "no_dev" => "xfudnw",
       "executable_bogus" => "/tmp/x"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'no_dev' is of type str and we were unable to convert to bool: " \
      "The value 'xfudnw' is not a valid boolean. Valid booleans include: " \
      "'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
  end

  it "names composer's supported parameters in the unsupported-option message" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.composer", "community.general.composer",
      {"command" => "lnofpj", "global_command" => "true", "executable_bogus" => "/tmp/x"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (community.general.composer) module: executable_bogus. " \
      "Supported parameters include: apcu_autoloader, arguments, classmap_authoritative, " \
      "command, composer_executable, executable, global_command, ignore_platform_reqs, " \
      "no_dev, no_plugins, no_scripts, optimize_autoloader, prefer_dist, prefer_source, " \
      "working_dir (php_path).")
  end

  # The bare and ansible.builtin spellings resolve to the redirect's own
  # table entry and print the spelling the task wrote - the bare name as
  # "(composer)", the builtin one in full (live-verified vs 2.21.6 + 12.5.0).
  it "validates composer's redirect spelling under the written name" do
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.composer", "ansible.builtin.composer",
      {"command" => "lnofpj", "global_command" => "true", "executable_bogus" => "/tmp/x"}, vars)
    failure.as(Failure).msg.starts_with?(
      "Unsupported parameters for (ansible.builtin.composer) module: executable_bogus. ")
  end

  it "emits Ansible's exact int-conversion failure wording" do
    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "lock_timeout" => "abc"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'lock_timeout' is of type str and we were unable to convert to int: " \
      "\"'abc'\" cannot be converted to an int")
  end

  it "accepts integer-looking strings and fractional zeros for int options" do
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt", {"name" => "x", "lock_timeout" => "60"}, vars
    ).must_be_nil
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt", {"name" => "x", "lock_timeout" => "1.0"}, vars
    ).must_be_nil
  end

  # check_type_int converts with decimal.Decimal, so a native float with no
  # significant decimal part converts (3306.0 -> 3306) and only a fractional
  # one fails (issue #1978). A YAML int past Int64 arrives marked, not
  # truncated, and is still a Python int to real's width-free conversion
  # (issue #1979).
  it "converts an integral native float and a marked bigint for int options" do
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "lock_timeout" => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(60.0).to_json}, vars
    ).must_be_nil
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "lock_timeout" => Krikri.bigint_sentinel("999999999999999999999999")}, vars
    ).must_be_nil

    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "lock_timeout" => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(1.5).to_json}, vars
    )
    failure.as(Failure).msg.must_equal(
      "argument 'lock_timeout' is of type float and we were unable to convert to int: " \
      "\"1.5\" cannot be converted to an int")
  end

  # A YAML int past Int64 is a native Python int to real, so every NON-int
  # type error names the class "int" and prints its bare digits instead of
  # the wire marker and "str" (issue #1980; live-verified vs 2.21.6 for
  # bool, str_no_conversion, choices and dict).
  it "names a marked bigint's class int and prints its digits in non-int messages" do
    bigint = Krikri.bigint_sentinel("999999999999999999999999")

    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "update_cache" => bigint}, vars)
    failure.as(Failure).msg.wont_include("bigint:")
    failure.as(Failure).msg.starts_with?(
      "argument 'update_cache' is of type int and we were unable to convert to bool: " \
      "The value '999999999999999999999999' is not a valid boolean. ").must_equal(true)

    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug", {"var" => bigint}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'var' is of type int and we were unable to convert to _check_type_str_no_conversion: " \
      "'999999999999999999999999' is not a string and conversion is not allowed")

    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "state" => bigint}, vars)
    failure.as(Failure).msg.must_equal(
      "value of state must be one of: absent, build-dep, fixed, latest, present, " \
      "got: 999999999999999999999999")

    failure = Krikri::ArgspecValidator.validate(
      "uri", "ansible.builtin.uri",
      {"url" => "http://127.0.0.1:1/", "headers" => bigint}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'headers' is of type int and we were unable to convert to dict: " \
      "<class 'int'> cannot be converted to a dict")
  end

  # The same native-int reading has to keep the types that DO accept a
  # Python int passing: int itself, and list (real's check_type_list wraps
  # an int as [str(int)], so apt's name list accepts it).
  it "accepts a marked bigint for int and list typed options" do
    bigint = Krikri.bigint_sentinel("999999999999999999999999")
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt", {"name" => bigint}, vars).must_be_nil
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt", {"name" => "x", "lock_timeout" => bigint}, vars).must_be_nil
  end

  # convert_bool's boolean() sees the Python number behind a native
  # int/float param: 0/1 (and 0.0/1.0) convert, anything else reports
  # its digits under its own class (live-verified vs 2.21.6 through
  # selinux's update_kernel_param, issue #2572).
  it "accepts native 0/1 ints and 0.0/1.0 floats for bool options, rejects 2" do
    native = ->(value : JSON::Any) { Krikri::NON_STRING_PARAM_PREFIX + value.to_json }
    Krikri::ArgspecValidator.validate(
      "ansible.posix.selinux", "ansible.posix.selinux",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => native.call(JSON::Any.new(0))}, vars
    ).must_be_nil
    Krikri::ArgspecValidator.validate(
      "ansible.posix.selinux", "ansible.posix.selinux",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => native.call(JSON::Any.new(1))}, vars
    ).must_be_nil
    Krikri::ArgspecValidator.validate(
      "ansible.posix.selinux", "ansible.posix.selinux",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => native.call(JSON::Any.new(1.0))}, vars
    ).must_be_nil

    failure = Krikri::ArgspecValidator.validate(
      "ansible.posix.selinux", "ansible.posix.selinux",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => native.call(JSON::Any.new(2))}, vars)
    failure.as(Failure).msg.starts_with?(
      "argument 'update_kernel_param' is of type int and we were unable to convert to bool: " \
      "The value '2' is not a valid boolean. ").must_equal(true)

    failure = Krikri::ArgspecValidator.validate(
      "ansible.posix.selinux", "ansible.posix.selinux",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => Krikri.bigint_sentinel("999999999999999999999999")}, vars)
    failure.as(Failure).msg.starts_with?(
      "argument 'update_kernel_param' is of type int and we were unable to convert to bool: ").must_equal(true)
  end

  it "emits Ansible's exact invalid-choices wording, in the spec's own order" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "state" => "bogus"}, vars)
    failure.as(Failure).msg.must_equal("value of state must be one of: absent, present, got: bogus")

    failure = Krikri::ArgspecValidator.validate(
      "async_status", "ansible.builtin.async_status",
      {"jid" => "123", "mode" => "bogus"}, vars)
    failure.as(Failure).msg.must_equal("value of mode must be one of: status, cleanup, got: bogus")
  end

  # async_status's action plugin validates its own reduced spec, so its
  # UnsupportedError names the resolved action plugin under the FQCN
  # spelling while the bare spelling keeps the short name - live-verified
  # vs 2.21.6 both ways (issue #942).
  it "prints async_status's resolved action-plugin path for the FQCN spelling only" do
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.async_status", "ansible.builtin.async_status",
      {"jid" => "19", "mode" => "status", "mode_bogus" => "status"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for " \
      "(ansible_collections.ansible.builtin.plugins.action.async_status) module: mode_bogus. " \
      "Supported parameters include: jid, mode.")

    Krikri::ArgspecValidator.validate(
      "async_status", "ansible.builtin.async_status",
      {"jid" => "19", "mode" => "status", "mode_bogus" => "status"}, vars)
      .as(Failure).msg.must_equal(
      "Unsupported parameters for (async_status) module: mode_bogus. " \
      "Supported parameters include: jid, mode.")
  end

  it "enforces mutually exclusive options with Ansible's pipe-joined wording" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "insertbefore" => "a", "insertafter" => "b", "line" => "x"}, vars)
    failure.as(Failure).msg.must_equal("parameters are mutually exclusive: insertbefore|insertafter")
  end

  # Regression: issue #2186 - the table's podman_image entry is the pinned
  # containers.podman 1.17.0 capture, which has no `platform` option and no
  # arch/platform exclusion (both arrived in 1.20.2). Real 1.17.0 therefore
  # rejects `platform` as unsupported, and only after any earlier failure such
  # as an invalid `state` choice, since unsupported parameters render last.
  it "rejects podman_image's platform as unsupported at the pinned release" do
    failure = Krikri::ArgspecValidator.validate(
      "containers.podman.podman_image", "containers.podman.podman_image",
      {"name" => "krikri/img", "arch" => "amd64", "platform" => "linux/amd64"}, vars)
    expect(failure.as(Failure).msg.starts_with?(
      "Unsupported parameters for (containers.podman.podman_image) module: platform. ")).must_equal(true)
  end

  it "enforces required_one_of with Ansible's wording" do
    failure = Krikri::ArgspecValidator.validate(
      "pip", "ansible.builtin.pip", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal("one of the following is required: name, requirements")
  end

  it "enforces required_if against spec defaults with Ansible's wording" do
    failure = Krikri::ArgspecValidator.validate(
      "iptables", "ansible.builtin.iptables", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal(
      "flush is False but all of the following are missing: chain")
  end

  # 2.21 added required_if=[['append', True, ['groups']]] to user - the
  # old 'append' without 'groups' deprecation warning became a hard
  # spec failure (live-verified vs 2.21.6).
  it "enforces user's 2.21 append-requires-groups required_if" do
    failure = Krikri::ArgspecValidator.validate(
      "user", "ansible.builtin.user",
      {"name" => "root", "state" => "present", "append" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "append is True but all of the following are missing: groups")
  end

  # A YAML-native `append: true` rides the wire as a marked non-string
  # literal demoting to Python str() text "True", and required_if's
  # trigger comparison must still fire on it - real compares the
  # TYPE-CONVERTED value (bool True == True), so every convert_bool
  # spelling matches, and the required_if beats a typo'd param
  # (issue #928: the Unsupported-parameters error won instead).
  it "matches a required_if bool trigger on the demoted native-bool wire text" do
    failure = Krikri::ArgspecValidator.validate(
      "user", "ansible.builtin.user",
      {"name" => "root", "state" => "present",
       "append" => Krikri::NON_STRING_PARAM_PREFIX + "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "append is True but all of the following are missing: groups")
  end

  it "treats an explicit null as present-but-skipped for optional options" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "line" => Krikri::NONE_SENTINEL}, vars)
    failure.must_be_nil
  end

  it "skips engine-internal wire keys entirely" do
    failure = Krikri::ArgspecValidator.validate(
      "lineinfile", "ansible.builtin.lineinfile",
      {"path" => "/tmp/x", "_environment" => "{}", "__original_src_basename" => "x",
       "_ansible_check_mode" => "false"}, vars)
    failure.must_be_nil
  end

  it "skips the copy scratch-cleanup markers the large-source staging injects" do
    # TaskExecutor#stage_large_copy_source / #stage_directory_copy_source
    # point src: at a remote scratch path and mark the copy plugin to
    # clean it up with these two wire keys; they are engine-internal
    # bookkeeping Ansible's copy module never sees as task args, so they
    # must not trip copy's Unsupported-parameters validation (found via
    # KAMI911.java_open_jdk11 / cloudalchemy.memcached_exporter /
    # ecgalaxy.aws_workspace_tweaks, round 1200xxx: every large
    # controller->remote copy: failed with "Unsupported parameters for
    # (ansible.legacy.copy) module: __cleanup_after_copy").
    failure = Krikri::ArgspecValidator.validate(
      "copy", "ansible.builtin.copy",
      {"src" => "/tmp/.krikri-playbook-copy-scratch", "dest" => "/tmp/x",
       "__cleanup_after_copy" => "true", "__cleanup_after_copy_dir" => "true"}, vars)
    failure.must_be_nil
  end

  it "skips the checksum-first precomputed-match markers the copy fast path injects" do
    # TaskExecutor#precomputed_copy_match proves the destination already
    # holds identical content and marks the copy plugin with these wire
    # keys instead of staging src at all - engine-internal bookkeeping
    # Ansible's copy module never sees as task args, so they must not
    # trip copy's Unsupported-parameters validation (found via
    # KAMI911.java_open_jdk11 / cloudalchemy.memcached_exporter /
    # ecgalaxy.aws_workspace_tweaks, round 1300010+: every IDEMPOTENT
    # re-run's already-identical copy failed with "Unsupported
    # parameters for (ansible.legacy.copy) module:
    # __precomputed_checksum, __precomputed_match").
    failure = Krikri::ArgspecValidator.validate(
      "copy", "ansible.builtin.copy",
      {"src" => "/tmp/some-local-file", "dest" => "/tmp/x",
       "__precomputed_match" => "true",
       "__precomputed_checksum" => "1f05d3cc1f208461cc132d0d20a909932d3a32f8",
       "__original_src_basename" => "some-local-file"}, vars)
    failure.must_be_nil
  end

  it "consumes package's use: instead of forwarding it to the backend module" do
    # Ansible's package action plugin deletes `use` from the args it
    # forwards (package.py:89-91) - it names the backend module, it is
    # not in apt's argument_spec, and brucellino.docker's
    # `package: {state: present, name: ..., use: auto}` tasks must run
    # through apt's spec cleanly (round 1200467: krikri failed
    # "Unsupported parameters for (ansible.legacy.apt) module: use"
    # while ansible-playbook ran on to its own later apt-cache failure).
    Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "curl", "state" => "present", "use" => "auto"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("apt")})).must_be_nil
    Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "curl", "state" => "present", "use" => "apt"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("apt")})).must_be_nil
  end

  it "still reports a typo'd package option under the backend's ansible.legacy name" do
    failure = Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "curl", "state" => "present", "use" => "auto", "gropu" => "x"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("apt")}))
    failure.as(Failure).msg.starts_with?(
      "Unsupported parameters for (ansible.legacy.apt) module: gropu.").must_equal(true)
  end

  it "fails an unknown package use: manager before the backend validates anything" do
    failure = Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "curl", "use" => "no-such-mgr"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("apt")}))
    failure.as(Failure).msg.must_equal(
      %(Could not find a matching action for the "no-such-mgr" package manager.))
  end

  it "validates an RPM host's package args against the delegated dnf spec" do
    # ipr-cnrs.arpwatch's `package: {name: ..., install_recommends: false}`
    # on rocky: ansible's package action forwards that option to the dnf
    # module ansible_pkg_mgr names, whose argspec rejects it - live-verified
    # vs 2.21.6 (`package: {use: dnf, install_recommends: false}` prints the
    # same message on any host). krikri ran the install instead and failed
    # with dnf's own "Failed to install some of the specified packages"
    # (issue #1642).
    failure = Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "arpwatch", "state" => "present", "install_recommends" => "false"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("dnf")}))
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.dnf) module: install_recommends. " \
      "Supported parameters include: allow_downgrade, allowerasing, autoremove, best, bugfix, " \
      "cacheonly, conf_file, disable_excludes, disable_gpg_check, disable_plugin, disablerepo, " \
      "download_dir, download_only, enable_plugin, enablerepo, exclude, install_weak_deps, " \
      "installroot, list, lock_timeout, name, nobest, releasever, security, skip_broken, " \
      "sslverify, state, update_cache, update_only, use_backend, validate_certs (expire-cache, pkg).")
  end

  it "picks the backend from an explicit package use: even when the fact disagrees" do
    # package.py resolves `use:` BEFORE the ansible_pkg_mgr fact, and the
    # fact only stands in for an unset/auto use. Validating the backend
    # after dropping `use` therefore reported the fact's spec instead:
    # issue #1642's `package: {use: dnf, install_recommends: false}` passed
    # on a Debian controller (the empty-fact fallback found apt-get) while
    # real ansible printed the dnf rejection.
    failure = Krikri::ArgspecValidator.validate(
      "package", "ansible.builtin.package",
      {"name" => "arpwatch", "state" => "present", "use" => "dnf", "install_recommends" => "false"},
      vars({"ansible_pkg_mgr" => JSON::Any.new("apt")}))
    failure.as(Failure).msg.starts_with?(
      "Unsupported parameters for (ansible.legacy.dnf) module: install_recommends.").must_equal(true)
  end

  it "validates action-only directives with Ansible's action-level wording" do
    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (debug) module: zz. " \
      "Supported parameters include: msg, var, verbosity.")
    failure.as(Failure).action_level?.must_equal(true)
    failure.as(Failure).omit_changed?.must_equal(true)
  end

  it "uses Ansible's Invalid-options wording for fail/group_by/wait_for_connection" do
    failure = Krikri::ArgspecValidator.validate(
      "fail", "ansible.builtin.fail", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal("Invalid options for fail: zz")
    failure.as(Failure).action_level?.must_equal(true)
  end

  it "accepts the options fail/group_by/wait_for_connection really take and lists only the unknown ones" do
    # verified vs ansible-core 2.19.11: valid names are never in the list
    Krikri::ArgspecValidator.validate(
      "fail", "ansible.builtin.fail", {"msg" => "x"}, vars).must_be_nil
    Krikri::ArgspecValidator.validate(
      "group_by", "ansible.builtin.group_by", {"key" => "x", "parents" => "y"}, vars).must_be_nil
    Krikri::ArgspecValidator.validate(
      "wait_for_connection", "ansible.builtin.wait_for_connection",
      {"connect_timeout" => "1", "delay" => "0", "sleep" => "1", "timeout" => "2"}, vars).must_be_nil

    failure = Krikri::ArgspecValidator.validate(
      "fail", "ansible.builtin.fail", {"msg" => "x", "bogus" => "1", "aaa" => "2"}, vars)
    failure.as(Failure).msg.must_equal("Invalid options for fail: aaa,bogus")
  end

  it "uses the same Invalid-options wording for set_stats' typo'd options (issue #897)" do
    # live-verified vs 2.19.11: a typo'd set_stats option is a MODULE-level
    # fatal (unlike fail/group_by, whose checks live in the action plugin),
    # but the observed chain is the same bare "Invalid options for <name>"
    # one - no "Module failed." middle segment - with the name spelled as
    # the task spelled it.
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.set_stats", "ansible.builtin.set_stats",
      {"aggregate" => "true", "data" => "{}", "per_hots" => "true"}, vars)
    failure.as(Failure).msg.must_equal("Invalid options for ansible.builtin.set_stats: per_hots")
    failure.as(Failure).action_level?.must_equal(true)
    Krikri::ArgspecValidator.validate(
      "set_stats", "ansible.builtin.set_stats",
      {"data" => "{}", "zz" => "1"}, vars).as(Failure).msg.must_equal("Invalid options for set_stats: zz")
    Krikri::ArgspecValidator.validate(
      "ansible.builtin.set_stats", "ansible.builtin.set_stats",
      {"aggregate" => "true", "data" => "{}", "per_host" => "true"}, vars).must_be_nil
  end

  it "runs script's action-plugin spec including its required_one_of" do
    failure = Krikri::ArgspecValidator.validate(
      "script", "ansible.builtin.script", {"zz" => "1"}, vars)
    failure.as(Failure).msg.must_equal("one of the following is required: _raw_params, cmd")
    failure.as(Failure).action_level?.must_equal(true)
  end

  it "runs sysvinit's required_one_of [state, enabled] (issue #900: the task is a module failure, not a skip)" do
    # sysvinit was an unavailable-module skip before its plugin existed,
    # where real runs the module and its AnsibleModule init fails on the
    # required_one_of check the moment a task passes only name: (the kpg
    # sysvinit chaos shape, seeds 1793890551 et al).
    failure = Krikri::ArgspecValidator.validate(
      "sysvinit", "ansible.builtin.sysvinit", {"name" => "cron"}, vars)
    failure.as(Failure).msg.must_equal("one of the following is required: state, enabled")
    failure.as(Failure).action_level?.must_equal(false)
    # Either option satisfies the check; the name: alias satisfies it too.
    Krikri::ArgspecValidator.validate(
      "sysvinit", "ansible.builtin.sysvinit", {"service" => "cron", "enabled" => "true"}, vars).must_be_nil
  end

  it "fails a typo'd sysvinit task on its required name, ahead of the typo (issue #902)" do
    # The exact #902 kpg shape (seed 1793890551): `naem: cron` plus
    # `state: started` - unsupported-params is collected LAST in
    # AnsibleModule's validation, so real reports the missing required
    # name ("missing required arguments: name"), never the typo.
    failure = Krikri::ArgspecValidator.validate(
      "sysvinit", "ansible.builtin.sysvinit",
      {"state" => "started", "naem" => "cron"}, vars)
    failure.as(Failure).msg.must_equal("missing required arguments: name")
    failure.as(Failure).action_level?.must_equal(false)
  end

  it "fails an invalid sysvinit state with the BadChoice wording (issue #901: module failure, not a skip)" do
    # The exact #901 kpg shape (seed 1793890551): `state: stopped_x` -
    # real's AnsibleModule fails the choices check ("value of state must
    # be one of: ..., got: stopped_x", live-probed vs 2.19.11 with a
    # local-connection repro), which the chaos playbook's ignore_errors
    # rescues (ok=1/ignored=1); the unavailable-module skip produced
    # skipped=1 and diverged. choices sits between the type checks and
    # required_one_of, so a present-but-invalid state still reports the
    # BadChoice, not the required_one_of.
    failure = Krikri::ArgspecValidator.validate(
      "sysvinit", "ansible.builtin.sysvinit",
      {"name" => "cron", "state" => "stopped_x"}, vars)
    failure.as(Failure).msg.must_equal(
      "value of state must be one of: started, stopped, restarted, reloaded, got: stopped_x")
    failure.as(Failure).action_level?.must_equal(false)
    # Every real choice passes.
    %w[started stopped restarted reloaded].each do |choice|
      Krikri::ArgspecValidator.validate(
        "sysvinit", "ansible.builtin.sysvinit",
        {"name" => "cron", "state" => choice, "enabled" => "true"}, vars).must_be_nil
    end
  end

  it "delegates service validation to the service_mgr module's spec" do
    failure = Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service",
      {"name" => "ssh", "state" => "reloaded", "zz" => "1"},
      vars({"ansible_service_mgr" => JSON::Any.new("systemd")}))
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.systemd) module: zz. " \
      "Supported parameters include: daemon_reexec, daemon_reload, enabled, force, " \
      "masked, name, no_block, scope, state (daemon-reexec, daemon-reload, service, unit).")
  end

  it "validates service against its own spec for a non-systemd manager (real gathers the fact on demand)" do
    failure = Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service", {"name" => "ssh", "state" => "started", "zz" => "1"},
      {"ansible_service_mgr" => JSON::Any.new("sysvinit")})
    failure.as(Failure).msg.starts_with?("Unsupported parameters for (ansible.legacy.service) module: zz.").must_equal(true)
  end

  it "strips service's action-consumed use: from the delegated manager spec" do
    Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service",
      {"use" => "systemd", "name" => "docker", "enabled" => "true"},
      vars({"ansible_service_mgr" => JSON::Any.new("systemd")})).must_be_nil
  end

  it "strips systemd's UNUSED_PARAMS from service args instead of failing" do
    Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service",
      {"name" => "ntp", "state" => "started", "pattern" => "ntpd*"},
      vars({"ansible_service_mgr" => JSON::Any.new("systemd")})).must_be_nil
  end

  it "validates an explicit use: service against the generic module, not the fact's systemd one" do
    # Ansible's service action plugin resolves `use` before the fact: an
    # explicit use: names the module whose spec validates the task, so a
    # `use: service` task on a systemd host is checked against the generic
    # service module's own argspec (live-verified vs 2.19.11: `force` is
    # rejected as a service option, `arguments` is accepted).
    failure = Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service",
      {"use" => "service", "name" => "systemd-journald", "state" => "started", "force" => "true"},
      vars({"ansible_service_mgr" => JSON::Any.new("systemd")}))
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.service) module: force. " \
      "Supported parameters include: arguments, enabled, name, pattern, runlevel, " \
      "sleep, state (args).")

    Krikri::ArgspecValidator.validate(
      "service", "ansible.builtin.service",
      {"use" => "service", "name" => "systemd-journald", "state" => "started",
       "arguments" => "--test-arg", "sleep" => "5", "pattern" => "journald"},
      vars({"ansible_service_mgr" => JSON::Any.new("systemd")})).must_be_nil
  end

  it "rewrites a bool value to a choices option's single boolean overlap (apt upgrade: true)" do
    Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"upgrade" => "true", "update_cache" => "true"},
      vars).must_be_nil
  end

  # Ansible accepts `pull: yes` on docker_container: its choices include
  # the native Python True/False, which are members of BOOLEANS_TRUE/
  # BOOLEANS_FALSE themselves, so the rewrite lands on the bool choice
  # rather than failing the single-overlap rule.
  it "rewrites a bool value to a native True/False choice (docker_container pull: yes)" do
    Krikri::ArgspecValidator.validate(
      "docker_container", "community.docker.docker_container",
      {"name" => "telegraf", "image" => "telegraf:latest", "pull" => "true"},
      vars).must_be_nil
    Krikri::ArgspecValidator.validate(
      "docker_container", "community.docker.docker_container",
      {"name" => "telegraf", "image" => "telegraf:latest", "pull" => "false"},
      vars).must_be_nil
  end

  # Ansible's check_mutually_exclusive collects every failing group into
  # one message, in spec order, and errors.msg reports that first error
  # only - verified live against 2.21.6 + community.docker 5.2.1, where
  # AnsibleModuleDockerClient prepends the docker_host|cli_context group
  # before the compose module_utils pairs. kpg's Ubuntu golden still runs
  # the distro collection (3.7.0) instead, which has no groups at all, so
  # its first error is required_together (#1319).
  it "reports all failing mutually-exclusive groups for docker_compose_v2 in spec order" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_compose_v2", "community.docker.docker_compose_v2",
      {"docker_host" => "cofxhf", "cli_context" => "lvuejy",
       "definition" => "/opt/kpg-fixtures/compose.yml",
       "project_name" => "ozqykd", "project_src" => "/opt/kpg-fixtures/dir",
       "files" => "[]", "client_cert" => "/tmp/kpg-work/out3.cfg"},
      vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal(
      "parameters are mutually exclusive: docker_host|cli_context, definition|project_src, definition|files")
  end

  # Issue #2676's executor half: docker_host's DOCKER_HOST env_fallback
  # (task environment: first, then the controller env - real's
  # set_fallbacks runs before ME, _set_defaults after it) counts as
  # docker_host present beside cli_context:, while a spec DEFAULT
  # never counts - git's separate_git_dir: passes beside bare's 'no'
  # default, live-verified vs 2.21.6 for both shapes.
  it "fails docker_compose_v2_pull cli_context with DOCKER_HOST in the task environment" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_compose_v2_pull", "community.docker.docker_compose_v2_pull",
      {"cli_context" => "default", "project_src" => "/tmp"},
      vars, {"DOCKER_HOST" => "unix:///run/user/1000/podman/podman.sock"})
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal(
      "parameters are mutually exclusive: docker_host|cli_context")
  end

  it "passes git separate_git_dir beside bare's default (defaults never count for ME)" do
    Krikri::ArgspecValidator.validate(
      "git", "ansible.builtin.git",
      {"repo" => "/tmp", "dest" => "/tmp/x", "separate_git_dir" => "/tmp/y"},
      vars).must_be_nil
  end

  it "passes debug var beside msg's default (defaults never count for ME)" do
    Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"var" => "somename"}, vars).must_be_nil
  end

  it "never validates the modules Ansible does not validate" do
    {"ansible.builtin.fetch"     => {"src" => "/etc/hostname", "dest" => "/tmp/x", "zz" => "1"},
     "ansible.builtin.set_fact"  => {"zz" => "1"},
     "ansible.builtin.reboot"    => {"zz" => "1"},
     "ansible.builtin.yum"       => {"name" => "x", "zz" => "1"},
     "ansible.builtin.dnf"       => {"name" => "x", "zz" => "1"},
     "ansible.builtin.py_module" => {"zz" => "1"},
    }.each do |module_name, params|
      Krikri::ArgspecValidator.validate(module_name, module_name, params, vars).must_be_nil
    end
  end

  it "returns nil for modules with no spec entry at all" do
    Krikri::ArgspecValidator.validate(
      "some_library_module", "some_library_module", {"zz" => "1"}, vars
    ).must_be_nil
  end

  # Ansible's ArgumentSpecValidator runs its no_log value walk
  # (_list_no_log_values) BEFORE every other check: a string element of
  # a dict-shaped option WITH suboptions that can't be parsed as a dict
  # raises check_type_dict's bare TypeError, and its text is the module
  # failure msg verbatim (no "argument 'x' is of type" wrapping).
  # Captured live from ansible-playbook 2.19.11 with
  # community.general.ini_file's section_has_values: ["fwtaiy"].
  it "fails a non-dict string element of a dict-elements option with check_type_dict's bare message" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.ini_file", "community.general.ini_file",
      {"path" => "/tmp/x", "section_has_values" => %(["fwtaiy"])}, vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal("dictionary requested, could not parse JSON or key=value")
    failure.as(Failure).action_level?.must_equal(false)
  end

  it "lets dict-shaped string elements of a dict-elements option through" do
    Krikri::ArgspecValidator.validate(
      "community.general.ini_file", "community.general.ini_file",
      {"path" => "/tmp/x", "section_has_values" => %([{"option": "AllowedIps", "value": "10.4.0.11/32"}])}, vars
    ).must_be_nil
    Krikri::ArgspecValidator.validate(
      "community.general.ini_file", "community.general.ini_file",
      {"path" => "/tmp/x", "section_has_values" => %(["option=AllowedIps"])}, vars
    ).must_be_nil
  end

  it "reports a non-string non-dict element with Ansible's own (format-swapped) wording" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.ini_file", "community.general.ini_file",
      {"path" => "/tmp/x", "section_has_values" => %([5])}, vars)
    failure.as(Failure).msg.must_equal(
      "Value '5' in the sub parameter field 'section_has_values' must be a list, not 'int'")
  end

  it "runs the no_log walk before every other check (bare dict error beats mutual exclusion)" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.ini_file", "community.general.ini_file",
      {"path" => "/tmp/x", "section_has_values" => %(["fwtaiy"]), "value" => "a", "values" => %(["b"])}, vars)
    failure.as(Failure).msg.must_equal("dictionary requested, could not parse JSON or key=value")
  end

  # Ansible's _validate_sub_spec tests membership on a dict-typed option's
  # value (`set_fallbacks`' `param not in parameters`) before it ever looks
  # at the value's shape, and a native scalar is not iterable: the
  # TypeError escapes ArgumentSpecValidator.validate with no handler, so
  # every collected spec error is discarded and the crash text becomes the
  # whole module failure. Live-verified vs 2.21.6 + community.docker 5.2.1:
  # drwahl.grafana_containerized's `docker_image: {pull: yes}` reports the
  # crash, never the no_log walk's "dictionary requested" text (issue
  # #2192). The params wire demotes a native literal back to its plain
  # text, so the type comes from the parser's own marker.
  it "crashes on a native bool given to a dict-typed option's sub-spec (docker_image pull:)" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_image", "community.docker.docker_image",
      {"name" => "grafana/grafana", "pull" => Krikri::NON_STRING_PARAM_PREFIX + "true"}, vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal("Task failed: Module failed: argument of type 'bool' is not iterable")
    failure.as(Failure).action_level?.must_equal(false)
    failure.as(Failure).module_crash?.must_equal(true)
  end

  # A dict-typed option's own conversion failure leaves its value alone, so
  # a list of natives still reaches the walk element by element and the
  # first non-dict element crashes (live-verified vs 2.21.6).
  it "crashes on a native element of a list given to a dict-typed option" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_image", "community.docker.docker_image",
      {"name" => "grafana/grafana", "pull" => Krikri::NON_STRING_MEMBER_PREFIX + "1"}, vars)
    failure.as(Failure).msg.must_equal("Task failed: Module failed: argument of type 'int' is not iterable")
  end

  # The walk recurses into a dict element's own dict-shaped sub-options, so
  # the crash can sit one level down (live-verified vs 2.21.6:
  # `docker_image: {build: {container_limits: true}}`).
  it "crashes on a nested dict option's native scalar (build container_limits)" do
    failure = Krikri::ArgspecValidator.validate(
      "docker_image", "community.docker.docker_image",
      {"name" => "grafana/grafana", "build" => %({"container_limits":true,"path":"/tmp"})}, vars)
    failure.as(Failure).msg.must_equal("Task failed: Module failed: argument of type 'bool' is not iterable")
  end

  # AnsibleModule.fail_json runs remove_values over the module result with
  # every PROVIDED no_log=True option's value, so a spec rejection never
  # echoes a secret. Because the swap is a plain substring replace it also
  # censors a different option's NAME when it contains one: mysql_user's
  # password_expire: interval turns password_expire_interval into
  # password_expire_******** (issue #1622). Both messages live-captured
  # from ansible-playbook 2.21.6.
  it "censors provided no_log option values in a spec failure message (mysql_user)" do
    failure = Krikri::ArgspecValidator.validate(
      "ansible.mysql.mysql_user", "ansible.mysql.mysql_user",
      {"name" => "ugmgey", "password" => "kpg-pass-1",
       "password_expire" => "interval", "password_expire_interval" => "bybgql"}, vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal(
      "argument 'password_expire_********' is of type str and we were unable to convert to int: " \
      "\"'********'\" cannot be converted to an int")

    Krikri::ArgspecValidator.validate(
      "ansible.mysql.mysql_user", "ansible.mysql.mysql_user",
      {"name" => "ugmgey", "password_expire_interval" => "bybgql"}, vars
    ).as(Failure).msg.must_equal(
      "argument 'password_expire_interval' is of type str and we were unable to convert to int: " \
      "\"'********'\" cannot be converted to an int")
  end

  # Options with elements=dict but NO suboptions (openssl_csr's
  # subject_ordered) escape the no_log walk and fail later, in the types
  # pass - wrapped as "Elements value for option ..." - which still beats
  # required_together (both are AnsibleModule init checks; live-diffed vs
  # 2.19.11: subject_ordered ["str", "str"] plus a half-filled
  # required_together pair fails with the Elements message).
  it "fails a suboption-less dict-elements option with the Elements wrapper (beats required_together)" do
    failure = Krikri::ArgspecValidator.validate(
      "openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "subject_ordered" => %(["kfscvy", "odrplk"]),
       "authority_cert_serial_number" => "24"}, vars)
    failure.wont_be_nil
    failure.as(Failure).msg.must_equal(
      "Elements value for option 'subject_ordered' is of type str and we were unable to convert to dict: " \
      "dictionary requested, could not parse JSON or key=value")
  end

  it "reports an int element of a dict-elements option with the class-converted wording" do
    failure = Krikri::ArgspecValidator.validate(
      "openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "subject_ordered" => %([24])}, vars)
    failure.as(Failure).msg.must_equal(
      "Elements value for option 'subject_ordered' is of type int and we were unable to convert to dict: " \
      "<class 'int'> cannot be converted to a dict")
  end

  it "lets key=value string elements of a suboption-less dict-elements option through" do
    failure = Krikri::ArgspecValidator.validate(
      "openssl_csr", "community.crypto.openssl_csr",
      {"path" => "/tmp/x", "subject_ordered" => %(["country_name=DE"]),
       "authority_cert_serial_number" => "24"}, vars)
    failure.as(Failure).msg.must_equal("parameters are required together: authority_cert_issuer, authority_cert_serial_number")
  end

  it "accepts a single-quoted Python dict literal like check_type_dict's literal_eval fallback" do
    # check_type_dict falls back to ast.literal_eval when the "{"-prefixed
    # string isn't JSON; a literal like `headers: "{'X-Custom': 'v'}"` is a
    # real dict to Ansible (2.19.11 live-verified: the task proceeds to the
    # request), so validation must accept it too instead of failing with
    # "unable to evaluate string as dictionary".
    failure = Krikri::ArgspecValidator.validate(
      "get_url", "ansible.builtin.get_url",
      {"url" => "http://x/", "dest" => "/tmp/x", "headers" => "{'X-Custom': 'v'}"}, vars)
    failure.must_be_nil
  end

  it "fails a key=value dict string with a field missing '='" do
    failure = Krikri::ArgspecValidator.validate(
      "get_url", "ansible.builtin.get_url",
      {"url" => "http://x/", "dest" => "/tmp/x", "headers" => "a=b, c"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'headers' is of type str and we were unable to convert to dict: " \
      "unable to evaluate string in the \"key=value\" format as dictionary")
  end

  it "fails assemble's missing src/dest at the action level, not the module spec" do
    # Ansible's assemble action plugin checks src/dest presence before the
    # remote_src staging and before the module validates anything
    # (live-verified vs 2.19.11: a typo'd src with remote_src: true
    # reports the action-level "src and dest are required", never the
    # module's "missing required arguments: src").
    failure = Krikri::ArgspecValidator.validate(
      "assemble", "ansible.builtin.assemble",
      {"dest" => "/tmp/x", "rsc" => "/tmp/src", "remote_src" => "true"}, vars)
    failure.as(Failure).msg.must_equal("src and dest are required")
    failure.as(Failure).action_level?.must_equal(true)

    failure = Krikri::ArgspecValidator.validate(
      "assemble", "ansible.builtin.assemble",
      {"src" => "/tmp/src", "edst" => "/tmp/x"}, vars)
    failure.as(Failure).msg.must_equal("src and dest are required")
    Krikri::ArgspecValidator.failure_kind?("ansible.builtin.assemble", "src and dest are required").must_equal(:action)
  end

  it "keeps template's post-action params out of the src/dest presence check" do
    # Once the template action has run, src is consumed into the rendered
    # content - the post-action spec pass must fall through to the
    # unsupported-params check (Ansible's copy module rejects the leftover
    # template-only params there, live-verified vs 2.19.11), while the
    # pre-action pass with the ORIGINAL params still enforces presence.
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"dest" => "/tmp/x", "content" => "rendered\n", "outupt_encoding" => "utf-8"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.copy) module: outupt_encoding. " \
      "Supported parameters include: _original_basename, attributes, backup, checksum, " \
      "content, dest, directory_mode, follow, force, group, local_follow, mode, owner, " \
      "remote_src, selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).")
    failure.as(Failure).action_level?.must_equal(false)

    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"dest" => "/tmp/x", "ownre" => "root", "src_bogus" => "t.j2", "trim_blocks_bogus" => "true"}, vars)
    failure.as(Failure).msg.must_equal("src and dest are required")
    failure.as(Failure).action_level?.must_equal(true)
  end

  it "rejects assert's natively-typed fail_msg before the unsupported-params error" do
    # Ansible's assert action validates types (its own str_or_list_of_str
    # callable) BEFORE the unsupported-params error is appended, so a
    # wrong-type fail_msg wins over a typo'd key (live-verified vs
    # 2.19.11 with fail_msg: 75 + that_bogus:). The wire carries the
    # parser's non-string-literal marker; the demoted "75" text would
    # wrongly pass as a str.
    marked = Krikri::NON_STRING_PARAM_PREFIX + "75"
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.assert", "ansible.builtin.assert",
      {"fail_msg" => marked, "quiet" => "true", "that" => "true", "that_bogus" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'fail_msg' is of type int and we were unable to convert to " \
      "str_or_list_of_str: a string or list of strings is required")
    failure.as(Failure).action_level?.must_equal(true)

    # Only the wrong type: same message shape, native bool this time.
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.assert", "ansible.builtin.assert",
      {"fail_msg" => Krikri::NON_STRING_PARAM_PREFIX + "true", "that" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'fail_msg' is of type bool and we were unable to convert to " \
      "str_or_list_of_str: a string or list of strings is required")

    # Only the unsupported param: the unsupported error still fires.
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.assert", "ansible.builtin.assert",
      {"fail_msg" => "boom", "that" => "true", "that_bogus" => "true"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible_collections.ansible.builtin.plugins.action.assert) " \
      "module: that_bogus. Supported parameters include: fail_msg, quiet, success_msg, that (msg).")

    # A JSON-encoded list of strings passes Ansible's callable.
    Krikri::ArgspecValidator.validate(
      "assert", "ansible.builtin.assert",
      {"fail_msg" => %(["a", "b"]), "that" => "true"}, vars
    ).must_be_nil
  end

  it "classifies failure chain shapes for ResultDisplay's error blocks" do
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.lineinfile",
      "Unsupported parameters for (lineinfile) module: x. Supported parameters include: path."
    ).must_equal(:module)
    # template's usual file-not-found handling chain must NOT swallow a
    # validation failure - Ansible prints the collapsed Module-failed chain.
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.template",
      "Unsupported parameters for (ansible.legacy.copy) module: mdoe. Supported parameters include: dest."
    ).must_equal(:module)
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.fail", "Invalid options for fail: zz"
    ).must_equal(:action)
    # uri's form-multipart body guard is the ACTION plugin's own
    # AnsibleActionFail (issue #763): real collapses the chain to the bare
    # "Task failed: <msg>" brief, with no "Module failed." middle segment.
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.uri", "body must be mapping, cannot be type _AnsibleTaggedStr"
    ).must_equal(:action)
    # The module's own copy of the same check (truthy remote_src) words it
    # differently and stays a module-level failure.
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.uri",
      "failed to parse body as form-multipart: Mapping is required, cannot be type _AnsibleTaggedStr"
    ).must_be_nil
    # Not one of our validation messages, or no table entry: no override.
    Krikri::ArgspecValidator.failure_kind?(
      "ansible.builtin.template", "Could not find or access 'x' on the Ansible Controller."
    ).must_be_nil
    Krikri::ArgspecValidator.failure_kind?(
      "some_library_module", "Unsupported parameters for (some_library_module) module: x."
    ).must_be_nil
  end

  it "renders uri's multipart body guard as the collapsed action-level chain" do
    chain = Krikri::ResultDisplay.task_error_chain(
      "ansible.builtin.uri", "body must be mapping, cannot be type _AnsibleTaggedStr", "Origin: /pb.yml:6")

    chain.msg.must_equal("Task failed.")
    cause = chain.chain.as(Krikri::ErrorBlock::Node)
    cause.msg.must_equal("body must be mapping, cannot be type _AnsibleTaggedStr")
    cause.chain.must_be_nil
    Krikri::ErrorBlock.brief_message(chain).must_equal(
      "Task failed: body must be mapping, cannot be type _AnsibleTaggedStr")
  end

  # The split crash is a bare AttributeError with no result contribution, so
  # real collapses the block to a single "Task failed: <msg>" segment at the
  # task's Origin - unlike copy's src miss, which keeps the
  # "Unexpected AnsibleActionFail error." middle segment.
  it "renders uri's non-string src: crash as the collapsed action-level chain" do
    chain = Krikri::ResultDisplay.task_error_chain(
      "ansible.builtin.uri", "Task failed: '_AnsibleTaggedInt' object has no attribute 'split'", "Origin: /pb.yml:6")

    chain.msg.must_equal("Task failed.")
    cause = chain.chain.as(Krikri::ErrorBlock::Node)
    cause.msg.must_equal("'_AnsibleTaggedInt' object has no attribute 'split'")
    cause.chain.must_be_nil
    Krikri::ErrorBlock.brief_message(chain).must_equal(
      "Task failed: '_AnsibleTaggedInt' object has no attribute 'split'")
  end

  it "reports type errors in the module's own argument_spec order, not alphabetically" do
    # Ansible's _validate_argument_types walks argument_spec.items() in
    # DECLARATION order and the module fails on errors[0] - live-verified
    # vs 2.19.11 with apt (which declares update_cache_retry_max_delay
    # 4th, force 11th, allow_downgrade 22nd, lock_timeout 24th): a
    # wrong-typed int/bool pair reports whichever fails FIRST in that
    # order, so an alphabetical walk picks the wrong argument.
    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "force" => "teoqdi", "update_cache_retry_max_delay" => "phxszz"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'update_cache_retry_max_delay' is of type str and we were unable to convert to int: " \
      "\"'phxszz'\" cannot be converted to an int")

    # Two wrong bools: spec order (force 11th) beats alphabetical order
    # (allow_downgrade sorts 2nd).
    failure = Krikri::ArgspecValidator.validate(
      "apt", "ansible.builtin.apt",
      {"name" => "x", "allow_downgrade" => "zz", "force" => "yy"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'force' is of type str and we were unable to convert to bool: " \
      "The value 'yy' is not a valid boolean. Valid booleans include: " \
      "'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
  end

  it "validates pause's int-callable seconds/minutes before unsupported params" do
    # Ansible's pause action validates its own spec (validate_argument_spec):
    # mutually exclusive, then types in declaration order, unsupported
    # params LAST - so a wrong-typed seconds beats a typo'd param
    # (live-verified vs 2.19.11 with seconds: lraeca + miuntes: mngkxw).
    failure = Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause",
      {"seconds" => "lraeca", "miuntes" => "mngkxw"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'seconds' is of type str and we were unable to convert to int: " \
      "invalid literal for int() with base 10: 'lraeca'")
    failure.as(Failure).action_level?.must_equal(true)

    # minutes/seconds are the int CALLABLE, not the 'int' string type: a
    # quoted float string goes through int(str) directly and fails with
    # int()'s raw ValueError (live-verified: seconds: '1.5'), while a
    # native float truncates (int(1.5) == 1) and a native bool passes.
    failure = Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause", {"seconds" => "1.5"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'seconds' is of type str and we were unable to convert to int: " \
      "invalid literal for int() with base 10: '1.5'")
    Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause",
      {"seconds" => Krikri::NON_STRING_PARAM_PREFIX + "1.5"}, vars).must_be_nil
    Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause",
      {"seconds" => Krikri::NON_STRING_PARAM_PREFIX + "true"}, vars).must_be_nil

    # mutually exclusive still beats the type errors (real appends it
    # first), in Ansible's own "a|b" join.
    failure = Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause",
      {"minutes" => "aa", "seconds" => "bb"}, vars)
    failure.as(Failure).msg.must_equal("parameters are mutually exclusive: minutes|seconds")

    # and the unsupported-params shape is unchanged
    failure = Krikri::ArgspecValidator.validate(
      "pause", "ansible.builtin.pause",
      {"prompt" => "uxpvfh", "prompt_bogus" => "uxpvfh"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible_collections.ansible.builtin.plugins.action.pause) " \
      "module: prompt_bogus. Supported parameters include: echo, minutes, prompt, seconds.")
  end

  # debug's own spec lives in its ACTION plugin (plugins/action/
  # debug.py:40), which runs the same shared ArgumentSpecValidator before
  # the task does anything else - so Ansible reports errors[0] out of
  # mutually_exclusive -> types in declaration order (msg, var,
  # verbosity) -> unsupported LAST. All live-verified vs 2.19.11.
  it "validates debug's own spec before its unsupported-parameter error" do
    # A wrong-typed verbosity beats a typo'd key (msg_bogus) ...
    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"msg" => "gddznp", "verbosity" => "epdfma", "msg_bogus" => "gddznp"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'verbosity' is of type str and we were unable to convert to int: " \
      "\"'epdfma'\" cannot be converted to an int")
    failure.as(Failure).action_level?.must_equal(true)
    # ... and debug's callback result dump carries only msg, no changed.
    failure.as(Failure).omit_changed?.must_equal(true)

    # ... while a msg+var pair beats both the type error and the typo.
    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"msg" => "hi", "var" => "ansible_hostname", "verbosity" => "zzz", "msg_bogus" => "x"}, vars)
    failure.as(Failure).msg.must_equal("parameters are mutually exclusive: msg|var")

    # A present-but-null msg is still "present" for that check.
    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"msg" => Krikri::NONE_SENTINEL, "var" => "ansible_hostname"}, vars)
    failure.as(Failure).msg.must_equal("parameters are mutually exclusive: msg|var")

    # The unsupported-params error is Ansible's LAST, unchanged in wording
    # (and real echoes the FQCN the task was spelled with - the resolved
    # action-plugin path only for the ansible.builtin.debug spelling).
    failure = Krikri::ArgspecValidator.validate(
      "ansible.builtin.debug", "ansible.builtin.debug",
      {"var" => "nosuchvar_zz", "zz_bogus" => "1"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible_collections.ansible.builtin.plugins.action.debug) " \
      "module: zz_bogus. Supported parameters include: msg, var, verbosity.")
    failure.as(Failure).omit_changed?.must_equal(true)
    Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"var" => "nosuchvar_zz", "zz_bogus" => "1"}, vars).as(Failure).msg.must_equal(
      "Unsupported parameters for (debug) module: zz_bogus. " \
      "Supported parameters include: msg, var, verbosity.")
  end

  it "reports debug's verbosity/var type errors in Ansible's per-type wording" do
    # verbosity is an int: every natively-typed value fails with its own
    # Python repr, a numeric string converts fine, a bool IS an int.
    {
      Krikri::NON_STRING_PARAM_PREFIX + "1.5"  => "argument 'verbosity' is of type float and we were unable to convert to int: \"1.5\" cannot be converted to an int",
      Krikri::NON_STRING_PARAM_PREFIX + "true" => nil,
      "3"                                      => nil,
      "-1"                                     => nil,
      "[1, 2]"                                 => "argument 'verbosity' is of type list and we were unable to convert to int: \"[1, 2]\" cannot be converted to an int",
      # ... and so is a whole-value marked container, the wire the parser
      # now produces for a list given to a scalar-typed option (`verbosity:
      # [1, 2]`, issue #2662): the native members keep their own types, so
      # the repr is Ansible's "[1, 2]" rather than the wire text's.
      Krikri::NON_STRING_PARAM_PREFIX + "[1, 2]"    => "argument 'verbosity' is of type list and we were unable to convert to int: \"[1, 2]\" cannot be converted to an int",
      Krikri::NON_STRING_PARAM_PREFIX + %(["a", 2]) => "argument 'verbosity' is of type list and we were unable to convert to int: \"['a', 2]\" cannot be converted to an int",
      "{\"a\": 1}"                                  => "argument 'verbosity' is of type dict and we were unable to convert to int: \"{'a': 1}\" cannot be converted to an int",
      Krikri::NONE_SENTINEL                         => "argument 'verbosity' is of type NoneType and we were unable to convert to int: \"None\" cannot be converted to an int",
    }.each do |value, expected|
      failure = Krikri::ArgspecValidator.validate(
        "debug", "ansible.builtin.debug", {"msg" => "hi", "verbosity" => value}, vars)
      if expected
        failure.as(Failure).msg.must_equal(expected)
      else
        failure.must_be_nil
      end
    end

    # var rides the _check_type_str_no_conversion CALLABLE: no coercion at
    # all, the checker's own repr in the "unable to convert to" slot.
    {
      Krikri::NON_STRING_PARAM_PREFIX + "5" => "argument 'var' is of type int and we were unable to convert to _check_type_str_no_conversion: " \
                                               "'5' is not a string and conversion is not allowed",
      Krikri::NON_STRING_PARAM_PREFIX + "true" => "argument 'var' is of type bool and we were unable to convert to _check_type_str_no_conversion: " \
                                                  "'True' is not a string and conversion is not allowed",
      "{\"a\": 1}" => "argument 'var' is of type dict and we were unable to convert to _check_type_str_no_conversion: " \
                      "'{'a': 1}' is not a string and conversion is not allowed",
      # a None value is skipped by the validator itself (neither required
      # nor defaulted) and Ansible then prints "Hello world!".
      Krikri::NONE_SENTINEL => nil,
      "playbook_dir"        => nil,
    }.each do |value, expected|
      failure = Krikri::ArgspecValidator.validate(
        "debug", "ansible.builtin.debug", {"var" => value}, vars)
      if expected
        failure.as(Failure).msg.must_equal(expected)
      else
        failure.must_be_nil
      end
    end

    # var is declared before verbosity, so its error wins when both fail.
    failure = Krikri::ArgspecValidator.validate(
      "debug", "ansible.builtin.debug",
      {"var" => Krikri::NON_STRING_PARAM_PREFIX + "5", "verbosity" => "qqq"}, vars)
    failure.as(Failure).msg.must_include("argument 'var' is of type int")
  end

  # copy's and template's ACTION plugins read `follow` through
  # boolean(strict=False) and hand the copy MODULE the coerced boolean, so
  # a spelling Ansible would reject never reaches that module's spec - except
  # on copy's remote_src branch, which passes the raw args (live-verified
  # vs 2.19.11).
  it "never type-checks copy/template's follow the way their action plugin reads it" do
    template = {"src" => "/tmp/s.j2", "dest" => "/tmp/d", "follow" => "hcsjhk"}
    # template: the bad follow is coerced to False by the action plugin, so
    # a typo'd key is the only thing left to fail on.
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template", template.merge({"gropu" => "root"}), vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.copy) module: gropu. " \
      "Supported parameters include: _original_basename, attributes, backup, checksum, content, " \
      "dest, directory_mode, follow, force, group, local_follow, mode, owner, remote_src, " \
      "selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).")
    # ... and a wrong-typed option alongside it is reported instead.
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template", template.merge({"backup" => "notabool"}), vars)
    failure.as(Failure).msg.must_equal(
      "argument 'backup' is of type str and we were unable to convert to bool: " \
      "The value 'notabool' is not a valid boolean. Valid booleans include: " \
      "#{Krikri::ArgspecValidator::BOOLEANS_REPR.join(", ")}")
    # copy: same on its controller-side path - which copy.py:422 picks with
    # the SAME boolean(strict=False), so 'no' and the string "false" are
    # falsy there too (live-verified vs 2.19.11).
    {"no", "false", Krikri::NON_STRING_PARAM_PREFIX + "false"}.each do |remote_src|
      failure = Krikri::ArgspecValidator.validate(
        "copy", "ansible.builtin.copy",
        template.merge({"gorup" => "root", "remote_src" => remote_src}), vars)
      failure.as(Failure).msg.must_include("module: gorup.")
      failure.as(Failure).msg.wont_include("argument 'follow'")
    end
    # ... but with a truthy remote_src the raw args go to the module, where
    # the strict spec does reject it - ahead of the typo'd key.
    {"true", "yes"}.each do |remote_src|
      failure = Krikri::ArgspecValidator.validate(
        "copy", "ansible.builtin.copy",
        template.merge({"gorup" => "root", "remote_src" => remote_src}), vars)
      failure.as(Failure).msg.must_include("argument 'follow' is of type str")
    end
  end

  it "keeps template's own action-level checks ahead of the copy spec" do
    # `state` is a None check in Ansible's action plugin, so a `state:` with no
    # value passes it and only the typo'd key is reported.
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"src" => "/tmp/s.j2", "dest" => "/tmp/d", "state" => "present", "gropu" => "root"}, vars)
    failure.as(Failure).msg.must_equal("'state' cannot be specified on a template")
    failure.as(Failure).action_level?.must_equal(true)
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"src" => "/tmp/s.j2", "dest" => "/tmp/d", "state" => Krikri::NONE_SENTINEL, "gropu" => "root"}, vars)
    failure.as(Failure).msg.must_include("Unsupported parameters for (ansible.legacy.copy) module: gropu")

    # `decrypt` is action-only: copy's action plugin drops it (and content)
    # from the module args, so it is never an unsupported parameter.
    failure = Krikri::ArgspecValidator.validate(
      "template", "ansible.builtin.template",
      {"src" => "/tmp/s.j2", "dest" => "/tmp/d", "decrypt" => "notabool", "gropu" => "root"}, vars)
    failure.as(Failure).msg.must_equal(
      "Unsupported parameters for (ansible.legacy.copy) module: gropu. " \
      "Supported parameters include: _original_basename, attributes, backup, checksum, content, " \
      "dest, directory_mode, follow, force, group, local_follow, mode, owner, remote_src, " \
      "selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).")
  end

  # Declaration-order selection: with SEVERAL invalid arguments real
  # reports the first failing option in argument_spec DECLARATION order,
  # not hash/alpha order - and every type conversion precedes every
  # choices check, and every spec check precedes the unsupported-params
  # report. (Live-verified vs 2.19.11, /tmp/kpg-x/probeK.)
  it "reports assert's first failing option in declaration order (success_msg before quiet)" do
    failure = Krikri::ArgspecValidator.validate(
      "assert", "ansible.builtin.assert",
      {"fail_msg" => "kpg failed", "quiet" => "desbfi",
       "success_msg" => Krikri::NON_STRING_PARAM_PREFIX + "14", "that" => "qbtoxp"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'success_msg' is of type int and we were unable to convert to str_or_list_of_str: " \
      "a string or list of strings is required")
    failure.as(Failure).action_level?.must_equal(true)
  end

  it "reports assert's quiet bool error when no earlier option fails" do
    failure = Krikri::ArgspecValidator.validate(
      "assert", "ansible.builtin.assert",
      {"quiet" => "desbfi", "that" => "qbtoxp"}, vars)
    failure.as(Failure).msg.must_equal(
      "argument 'quiet' is of type str and we were unable to convert to bool: " \
      "The value 'desbfi' is not a valid boolean. Valid booleans include: " \
      "#{Krikri::ArgspecValidator::BOOLEANS_REPR.join(", ")}")
  end

  it "reports uri's status_code element conversion ahead of a later option's type error and choices" do
    # status_code is declared AFTER creates/removes but BEFORE timeout;
    # follow_redirects' choices check never runs when any type conversion
    # fails, and a typo'd option never beats any spec check.
    elements = "Elements value for option 'status_code' is of type str and we were unable to convert to int"
    {
      {"status_code" => "zqkfkq", "timeout" => "notanint"}    => "#{elements}: \"'zqkfkq'\" cannot be converted to an int",
      {"status_code" => "zqkfkq", "follow_redirects" => "56"} => "#{elements}: \"'zqkfkq'\" cannot be converted to an int",
      {"status_code" => "zqkfkq", "bogus_param" => "1"}       => "#{elements}: \"'zqkfkq'\" cannot be converted to an int",
      {"status_code" => "200,abc", "timeout" => "notanint"}   => "#{elements}: \"'abc'\" cannot be converted to an int",
      {"timeout" => "notanint", "follow_redirects" => "56"}   => "argument 'timeout' is of type str and we were unable to convert to int: \"'notanint'\" cannot be converted to an int",
    }.each do |params, expected|
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri", params.merge({"url" => "jhbslx"}), vars)
      failure.as(Failure).msg.must_equal(expected)
    end
  end

  # uri's controller-side action plugin runs
  # BEFORE the module, so both of its checks surface as action-level
  # failures here - ahead of the module's own mutually_exclusive check.
  # Messages live-verified against ansible-core 2.19.11.
  describe "uri's controller-side action plugin" do
    it "fails a src: the controller cannot see, with _find_needle's own message" do
      missing = File.join(Dir.tempdir, "uri-action-src-#{Random::Secure.hex(4)}.txt")
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri", {"url" => "http://127.0.0.1:1/x", "src" => missing}, vars)
      failure.as(Failure).msg.must_equal(
        "Task failed: Could not find or access '#{missing}' on the Ansible Controller.\n" \
        "If you are using a module and expect the file to exist on the remote, see the remote_src option")
      failure.as(Failure).action_level?.must_equal(true)
    end

    it "reports the controller-side src: failure ahead of the module's mutual exclusion" do
      missing = File.join(Dir.tempdir, "uri-action-src-#{Random::Secure.hex(4)}.txt")
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "src" => missing, "body" => "hello"}, vars)
      failure.as(Failure).msg.must_include("on the Ansible Controller")
    end

    it "skips the controller-side src: check when remote_src is truthy" do
      missing = File.join(Dir.tempdir, "uri-action-src-#{Random::Secure.hex(4)}.txt")
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "src" => missing, "remote_src" => "true"}, vars)
      failure.must_be_nil
      # ... and a truthy native src: takes the same short-circuit.
      Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "src" => Krikri::NON_STRING_PARAM_PREFIX + "44",
         "remote_src" => "true"}, vars
      ).must_be_nil
    end

    # _find_needle's path_dwim_relative_stack starts with
    # `source.split('/')[0]`, so the natively-typed src: ansible's action
    # plugin hands it crashes with a bare AttributeError instead of ever
    # reaching the file-not-found branch (live-verified vs ansible-core
    # 2.21.6 for int/float/bool/list; issue #941).
    it "crashes a truthy non-string src: inside _find_needle like real's split AttributeError" do
      {
        Krikri::NON_STRING_PARAM_PREFIX + "44"                                           => "_AnsibleTaggedInt",
        Krikri::NON_STRING_PARAM_PREFIX + "1.5"                                          => "_AnsibleTaggedFloat",
        Krikri::NON_STRING_PARAM_PREFIX + "true"                                         => "bool",
        Krikri::NON_STRING_MEMBER_PREFIX + "1," + Krikri::NON_STRING_MEMBER_PREFIX + "2" => "_AnsibleTaggedList",
        Krikri::NON_STRING_PARAM_PREFIX + %([1, 2])                                      => "_AnsibleTaggedList",
      }.each do |src, class_name|
        failure = Krikri::ArgspecValidator.validate(
          "uri", "ansible.builtin.uri", {"url" => "http://127.0.0.1:1/x", "src" => src}, vars)
        failure.as(Failure).msg.must_equal(
          "Task failed: '#{class_name}' object has no attribute 'split'")
        failure.as(Failure).action_level?.must_equal(true)
      end
    end

    # A FALSY non-string src: is skipped by the action plugin's own
    # `if src:`, so it reaches the module and fails opening the file there
    # instead - and a form-multipart body then reaches the action's own
    # body guard (live-verified vs ansible-core 2.21.6).
    it "leaves a falsy non-string src: to the module instead of the split crash" do
      [Krikri::NON_STRING_PARAM_PREFIX + "0",
       Krikri::NON_STRING_PARAM_PREFIX + "0.0",
       Krikri::NON_STRING_PARAM_PREFIX + "false"].each do |src|
        Krikri::ArgspecValidator.validate(
          "uri", "ansible.builtin.uri", {"url" => "http://127.0.0.1:1/x", "src" => src}, vars
        ).must_be_nil
      end
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "src" => Krikri::NON_STRING_PARAM_PREFIX + "0",
         "body_format" => "form-multipart", "body" => "hello"}, vars)
      failure.as(Failure).msg.must_equal("body must be mapping, cannot be type _AnsibleTaggedStr")
    end

    # A whole-span `{{ }}` rendering to TEXT rides the wire behind the same
    # marker, but ansible sees a str and reports the ordinary not-found.
    it "keeps a str-typed marked src: on the controller-side existence check" do
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "src" => Krikri::NON_STRING_PARAM_PREFIX + "[]".to_json}, vars)
      failure.as(Failure).msg.must_include("Could not find or access '[]' on the Ansible Controller")
    end

    it "names the templated Python class of a non-mapping form-multipart body" do
      {
        "asgaub"                                => "_AnsibleTaggedStr",
        "true"                                  => "bool",
        Krikri::NON_STRING_PARAM_PREFIX + "5"   => "_AnsibleTaggedInt",
        Krikri::NON_STRING_PARAM_PREFIX + "1.5" => "_AnsibleTaggedFloat",
        %(["1", "2"])                           => "_AnsibleTaggedList",
      }.each do |body, class_name|
        failure = Krikri::ArgspecValidator.validate(
          "uri", "ansible.builtin.uri",
          {"url" => "http://127.0.0.1:1/x", "body_format" => "form-multipart", "body" => body}, vars)
        failure.as(Failure).msg.must_equal("body must be mapping, cannot be type #{class_name}")
        failure.as(Failure).action_level?.must_equal(true)
      end
    end

    it "reports a missing form-multipart body as NoneType" do
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "body_format" => "form-multipart"}, vars)
      failure.as(Failure).msg.must_equal("body must be mapping, cannot be type NoneType")
    end

    it "leaves a mapping body and a non-multipart body_format alone" do
      Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "body_format" => "form-multipart", "body" => %({"a":"b"})}, vars
      ).must_be_nil
      Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "body_format" => "form-urlencoded", "body" => "asgaub"}, vars
      ).must_be_nil
    end

    it "reports the body failure ahead of the module's method check" do
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri",
        {"url" => "http://127.0.0.1:1/x", "method" => "bad method",
         "body_format" => "form-multipart", "body" => "asgaub"}, vars)
      failure.as(Failure).msg.must_equal("body must be mapping, cannot be type _AnsibleTaggedStr")
    end
  end

  it "reports uri's element type conversions with Ansible's own classes and reprs" do
    {
      {"status_code" => Krikri::NON_STRING_MEMBER_PREFIX + "1.5"} => "float and we were unable to convert to int: \"1.5\"",
      {"status_code" => Krikri::NON_STRING_MEMBER_PREFIX + "null"} => "NoneType and we were unable to convert to int: \"None\"",
      {"status_code" => Krikri::NON_STRING_MEMBER_PREFIX + "[1]"} => "list and we were unable to convert to int: \"[1]\"",
      {"status_code" => "1.0"} => nil,
      {"status_code" => "200"} => nil,
    }.each do |params, expected|
      failure = Krikri::ArgspecValidator.validate(
        "uri", "ansible.builtin.uri", params.merge({"url" => "jhbslx"}), vars)
      if expected
        failure.as(Failure).msg.must_equal(
          "Elements value for option 'status_code' is of type #{expected} cannot be converted to an int")
      else
        failure.must_be_nil
      end
    end
  end
end

# End-to-end display shape: a validation failure flowing through
# ResultDisplay produces ansible-playbook's [ERROR] block (chain
# shape included) and the single-line fatal dump. Expectations captured
# from ansible-playbook 2.19.11 runs of the same tasks.
describe "argspec validation display shapes" do
  private def capture_output(&)
    io = IO::Memory.new
    Krikri::OutputRouting.redirect_current_fiber_to(io)
    begin
      yield
    ensure
      Krikri::OutputRouting.clear_current_fiber_redirect
    end
    io.to_s
  end

  private def playbook_source : String
    path = PluginSpecHelper.tmp_path("argspec_pb.yml")
    unless File.exists?(path)
      File.write(path, "---\n- hosts: localhost\n  gather_facts: false\n  tasks:\n  - lineinfile:\n      bakcrefs: true\n")
    end
    path
  end

  private def source_task(module_name : String) : Krikri::Task
    task = Krikri::Task.new("t", module_name)
    task.source_file = playbook_source
    task.source_line = 6
    task.source_col = 5
    task
  end

  # The [ERROR] block itself goes through ErrorBlock.emit's own stdout
  # channel (not OutputRouting), so these captures assert the fatal-dump
  # half; the chain shape is pinned by the failure_kind? specs above.
  it "renders template's validation failure with the collapsed Module-failed chain" do
    result = JSON.parse(<<-JSON)
      {"changed": false, "failed": true, "checksum": "04358ba4b61baf28347545d243f04382da4584a8",
       "msg": "Unsupported parameters for (ansible.legacy.copy) module: mdoe. Supported parameters include: _original_basename, attributes, backup, checksum, content, dest, directory_mode, follow, force, group, local_follow, mode, owner, remote_src, selevel, serole, setype, seuser, src, unsafe_writes, validate (attr)."}
      JSON
    out = capture_output do
      Krikri::ResultDisplay.display_result(Krikri::Host.new("localhost"), result, false,
        ignore_errors: true, module_name: "ansible.builtin.template",
        source_task: source_task("ansible.builtin.template"))
    end
    out.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"checksum\": \"04358ba4b61baf28347545d243f04382da4584a8\", \"msg\":")
  end

  it "renders an action-only directive's failure without a Module-failed segment" do
    result = JSON.parse(%({"failed": true, "msg": "Unsupported parameters for (debug) module: zz. Supported parameters include: msg, var, verbosity."}))
    out = capture_output do
      Krikri::ResultDisplay.display_result(Krikri::Host.new("localhost"), result, false,
        ignore_errors: true, module_name: "ansible.builtin.debug",
        source_task: source_task("ansible.builtin.debug"))
    end
    out.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Unsupported parameters for (debug) module: zz.")
    out.must_include("...ignoring")
  end
end
