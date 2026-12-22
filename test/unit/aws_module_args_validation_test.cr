require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/aws_module_args"
require "../../src/krikri/plugin_helpers/aws_module_specs"

# Regression for the podman-diff ec2_*/iam_user_info edge-case round:
# real amazon.aws modules wrap AnsibleModule in AnsibleAWSModule, so the
# argument-spec surface (unsupported params, mutually_exclusive,
# required_one_of/required_if/required_by, choices, type coercion, and
# the _list_no_log_values dict-conversion ordering) fires before any AWS
# API work. All wordings below were live-verified against amazon.aws
# 11.4.0 under ansible-core 2.14 via the podman-diff probe container.

def aws_validate(spec, params)
  Krikri::PluginHelpers::AwsModuleArgs.validate(spec, params).try(&.msg)
end

def aws_fail_msg(spec, params) : String
  aws_validate(spec, params) || raise "expected validation failure, got success"
end

describe "AwsModuleArgs: unsupported parameters" do
  it "rejects an out-of-spec top-level parameter with the sorted key/alias list" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY,
      {"name" => "deploy", "krikri_not_an_ec2_key_param" => "true"})
    msg.wont_be_nil
    msg.must_include("Unsupported parameters for (amazon.aws.ec2_key) module: krikri_not_an_ec2_key_param")
    msg.must_include("Supported parameters include:")
  end

  it "rejects an out-of-spec suboption key with the param.key form" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"image" => %({"id": "ami-123456", "krikri_bogus": 1})})
    msg.wont_be_nil
    msg.must_include("Unsupported parameters for (amazon.aws.ec2_instance) module: image.krikri_bogus")
    msg.must_include("Supported parameters include: id, kernel, ramdisk")
  end
end

describe "AwsModuleArgs: engine-internal params" do
  it "does not reject remote-dispatch, pty and executor bookkeeping keys" do
    msg = aws_validate(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"name" => "kpg-test", "state" => "stopped", "__krikri_remote_tty" => "1",
       "__raw_pty_merge" => "1", "__script_pty_term" => "1",
       "_ansible_check_mode" => "false", "_module_name" => "ec2_instance"})
    msg.must_be_nil
  end

  it "still rejects a user-supplied check_mode as an unknown module param" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"name" => "kpg-test", "state" => "stopped", "check_mode" => "true"})
    msg.must_include("Unsupported parameters for (amazon.aws.ec2_instance) module: check_mode")
  end

  it "filters the same engine-internal keys for the shared AnsibleArgValidation caller" do
    unsupported = Krikri::PluginHelpers::AnsibleArgValidation.unsupported_param_keys(
      {"name" => "x", "__krikri_remote_tty" => "1", "_ansible_action_name" => "x", "bogus" => "1"},
      {"name" => [] of String})
    unsupported.must_equal(["bogus"])
  end
end

describe "AwsModuleArgs: mutually_exclusive" do
  it "fails when two mutually exclusive params are both set" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY,
      {"name" => "deploy", "key_material" => "ssh-rsa AAA", "key_type" => "ed25519"})
    msg.wont_be_nil
    msg.must_include("parameters are mutually exclusive: key_material|key_type")
  end

  it "fires before missing-required (mutually_exclusive precedes required in the order)" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY,
      {"key_material" => "ssh-rsa AAA", "key_type" => "ed25519"})
    msg.wont_be_nil
    msg.must_include("parameters are mutually exclusive")
  end
end

describe "AwsModuleArgs: required params" do
  it "reports a missing required argument" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY, {"force" => "true"})
    msg.wont_be_nil
    msg.must_include("missing required arguments: name")
  end

  it "reports required_one_of" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_SECURITY_GROUP,
      {"description" => "web"})
    msg.wont_be_nil
    msg.must_include("one of the following is required: name, group_id")
  end

  it "reports required_if" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_SECURITY_GROUP,
      {"state" => "present", "name" => "web"})
    msg.wont_be_nil
    msg.must_include("state is present but all of the following are missing: description")
  end

  it "reports required_by inside a sub-spec" do
    rules = %([{"cidr_ip": "10.0.0.0/8", "icmp_code": 1}])
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_SECURITY_GROUP,
      {"name" => "web", "description" => "web", "rules" => rules})
    msg.wont_be_nil
    msg.must_include("missing parameter(s) required by 'icmp_code': icmp_type found in rules")
  end
end

describe "AwsModuleArgs: choices" do
  it "rejects a value outside the allowed choices" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY,
      {"name" => "deploy", "state" => "running"})
    msg.wont_be_nil
    msg.must_include("value of state must be one of: present, absent, got: running")
  end

  it "rejects an out-of-choices suboption value with the found-in suffix" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"cpu_options" => %({"core_count": 2, "threads_per_core": 7})})
    msg.wont_be_nil
    msg.must_include("value of threads_per_core must be one of: 1, 2, got: 7 found in cpu_options")
  end
end

describe "AwsModuleArgs: type coercion" do
  it "rejects a non-boolean value for a bool-typed param" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"wait" => "sometimes"})
    msg.wont_be_nil
    msg.must_include("argument 'wait' is of type <class 'str'> and we were unable to convert to bool")
    msg.must_include("The value 'sometimes' is not a valid boolean")
  end

  it "accepts boolean-convertible strings for a bool-typed param" do
    msg = aws_validate(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"wait" => "yes", "purge_tags" => "0"})
    msg.must_be_nil
  end

  it "rejects a non-integer value for an int-typed param" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"wait_timeout" => "soon"})
    msg.wont_be_nil
    msg.must_include("argument 'wait_timeout' is of type <class 'str'> and we were unable to convert to int")
  end

  it "accepts numeric strings for an int-typed param" do
    msg = aws_validate(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"wait_timeout" => "300"})
    msg.must_be_nil
  end
end

describe "AwsModuleArgs: IN8 dict-with-sub-spec _list_no_log_values ordering" do
  it "gives the bare dict-parse error (no argument-prefix) for a dict param WITH an options= sub-spec" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"image" => "ami-123456"})
    msg.wont_be_nil
    msg.must_equal("dictionary requested, could not parse JSON or key=value")
  end

  it "keeps the 'argument X is of type' prefix for a plain dict param WITHOUT an options= sub-spec" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY,
      {"name" => "deploy", "tags" => "not-a-dict"})
    msg.wont_be_nil
    msg.must_include("argument 'tags' is of type <class 'str'> and we were unable to convert to dict: " \
                     "dictionary requested, could not parse JSON or key=value")
  end

  it "passes a k=v string through check_type_dict for a dict param with an options= sub-spec" do
    msg = aws_validate(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"image" => "id=ami-123456"})
    msg.must_be_nil
  end

  it "reports the Mapping-check wording (with Ansible's 'must by a' typo) for a non-string non-dict list element" do
    msg = aws_fail_msg(Krikri::PluginHelpers::AwsModuleSpecs::EC2_INSTANCE,
      {"image" => "[1]"})
    msg.wont_be_nil
    msg.must_include("Value '1' in the sub parameter field 'image' must by a dict, not 'int'")
  end
end

describe "AwsModuleArgs: boto3 gate interpreter" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  # Real runs an amazon.aws module under the interpreter its own discovery
  # picked (the versioned /usr/bin/python3.X), so the missing_required_lib
  # message names THAT interpreter's sys.executable. The gate probed a bare
  # `python3` instead and named the unversioned symlink - adyraj.kubernetes_
  # master's ec2_instance task printed "/usr/bin/python3" where real printed
  # "/usr/bin/python3.10" (issue #398).
  it "names the discovered interpreter's sys.executable, not a bare python3" do
    dir = PluginSpecHelper.tmp_path("aws-boto3-gate-interpreter")
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    interpreter = File.join(dir, Krikri::INTERPRETER_FALLBACK.first)
    File.write(interpreter, <<-SHIM)
      #!/bin/sh
      case "$*" in
        *"import botocore, boto3"*)
          echo "ModuleNotFoundError: No module named 'botocore'" >&2
          exit 1 ;;
        *"print(sys.executable)"*) echo "/opt/krikri-absent/bin/python3.13" ;;
        *) exit 0 ;;
      esac
      SHIM
    File.chmod(interpreter, 0o755)

    original_path = ENV["PATH"]?
    ENV["PATH"] = "#{dir}:#{original_path}"
    begin
      msg = Krikri::PluginHelpers::AwsModuleArgs.boto3_gate({} of String => String).try(&.msg) ||
            raise "expected the boto3 gate to fire"
      msg.must_equal(
        "Failed to import the required Python library (botocore and boto3) on #{System.hostname}'s Python " \
        "/opt/krikri-absent/bin/python3.13. Please read the module documentation and install it in the appropriate location. " \
        "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
        "please consult the documentation on ansible_python_interpreter")
    ensure
      ENV["PATH"] = original_path if original_path
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end
end
