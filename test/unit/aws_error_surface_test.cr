require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/aws_errors"
require "../../src/krikri/plugin_helpers/aws_module_args"
require "../../src/krikri/plugin_helpers/aws_module_specs"
require "../../src/krikri/plugin_helpers/ec2_api"
require "../../src/krikri/plugin_helpers/ec2_info"
require "../../src/krikri/plugin_helpers/ec2_instance"
require "../../src/krikri/plugin_helpers/ec2_key"
require "../../src/krikri/plugin_helpers/iam_api"
require "../../src/krikri/plugin_helpers/iam_user"

# The amazon.aws AnsibleAWSModule error layer, pinned at the shape level
# (issue #3118): the missing-region wording names the AS-WRITTEN module
# name, the missing-credentials failure wraps per operation the way
# AWSErrorHandler does (with ec2_key's swapped Ec2KeyFailure tail and
# ec2_vpc_net_info's truncation quirk on top), every fail_json_aws result
# carries the SDK version keys, and the shapes that are NOT fail_json_aws
# (the region error, the module-crash brief) carry none. The corpus case
# test/fixtures/divergence/3118-aws-error-surface pins the whole
# transcript; these specs pin the render primitives where the corpus
# cannot (the versions' VALUES are machine-local and transcript-masked,
# and the ami crash's traceback is non-deterministic).
#
# The failures are injected at the transport seam with the raw botocore
# texts real raises ("Unable to locate credentials" is NoCredentialsError's
# str()), so the wrapping above them is exactly what runs against AWS.
private def aws_run(name : String, params : Hash(String, String),
                    handler : Proc(String, String, String),
                    vars : Hash(String, JSON::Any)? = nil) : JSON::Any
  Krikri::PluginHelpers::Ec2Api.transport = handler
  Krikri::PluginHelpers::IamApi.transport = ->(body : String) { handler.call("us-east-1", body) }
  begin
    result = case name
             when "ec2_key"             then Krikri::PluginHelpers::Ec2Key.run(params, vars)
             when "ec2_vpc_net_info"    then Krikri::PluginHelpers::Ec2Info.run_vpcs(params, vars)
             when "ec2_vpc_subnet_info" then Krikri::PluginHelpers::Ec2Info.run_subnets(params, vars)
             when "ec2_instance"        then Krikri::PluginHelpers::Ec2Instance.run(params, vars)
             when "ec2_ami_info"        then Krikri::PluginHelpers::Ec2Info.run_images(params, vars)
             when "iam_user_info"       then Krikri::PluginHelpers::IamUser.run(params, vars)
             else                            raise "unknown module #{name}"
             end
    JSON.parse(result.to_json)
  ensure
    Krikri::PluginHelpers::Ec2Api.transport = nil
    Krikri::PluginHelpers::IamApi.transport = nil
  end
end

private def no_aws_env(&)
  names = ["AWS_ACCESS_KEY_ID", "AWS_ACCESS_KEY", "AWS_SECRET_ACCESS_KEY", "AWS_SECRET_KEY"]
  saved = names.to_h { |name| {name, ENV[name]?} }
  begin
    names.each { |name| ENV.delete(name) }
    yield
  ensure
    saved.each do |name, value|
      if value
        ENV[name] = value
      else
        ENV.delete(name)
      end
    end
  end
end

describe "amazon.aws error surface (issue #3118)" do
  serial! # mutates process-global state (ENV / transport seam)

  it "fails the missing region with real's NoRegionError wording naming the as-written name" do
    no_aws_env do
      result = aws_run("ec2_key", {"name" => "kpg", "state" => "absent", "_module_name" => "ec2_key"},
        ->(_region : String, _body : String) { "" })
      result["failed"].must_equal(true)
      result["msg"].must_equal("The ec2_key module requires a region and none was found in configuration, " \
                               "environment variables or module parameters")
      # plain fail_json shape: no SDK version keys on this one.
      result["boto3_version"]?.must_be_nil
      result["botocore_version"]?.must_be_nil
    end
  end

  it "echoes the FQCN spelling in the region message when the task wrote one" do
    no_aws_env do
      result = aws_run("ec2_key", {"name" => "kpg", "state" => "absent", "_module_name" => "amazon.aws.ec2_key"},
        ->(_region : String, _body : String) { "" })
      result["msg"].must_equal("The amazon.aws.ec2_key module requires a region and none was found in " \
                               "configuration, environment variables or module parameters")
    end
  end

  it "renders the unsupported-parameter message with the as-written name" do
    spec = Krikri::PluginHelpers::AwsModuleSpecs::EC2_KEY
    failure = Krikri::PluginHelpers::AwsModuleArgs.validate(spec,
      {"name" => "kpg", "zznope" => "1", "_module_name" => "ec2_key"})
    failure.nil?.must_equal(false)
    failure.try(&.msg).to_s.must_include("Unsupported parameters for (ec2_key) module: zznope.")
    failure = Krikri::PluginHelpers::AwsModuleArgs.validate(spec,
      {"name" => "kpg", "zznope" => "1", "_module_name" => "amazon.aws.ec2_key"})
    failure.nil?.must_equal(false)
    failure.try(&.msg).to_s.must_include("Unsupported parameters for (amazon.aws.ec2_key) module: zznope.")
  end

  it "wraps the credentials failure per operation with ec2_key's swapped tail and SDK versions" do
    no_aws_env do
      result = aws_run("ec2_key", {"name" => "kpg", "state" => "absent", "region" => "us-east-1", "_module_name" => "amazon.aws.ec2_key"},
        ->(_region : String, _body : String) { raise Krikri::PluginHelpers::Ec2Api::Error.raw("Unable to locate credentials") })
      result["failed"].must_equal(true)
      # main()'s fail_json_aws(e.original_e, e.message) with the swapped
      # constructor arguments: the wrapped failure's str() first, the
      # call-site tail second.
      result["msg"].must_equal("Failed to describe key pairs: Unable to locate credentials: error finding keypair")
      # fail_json_aws merges gather_sdk_versions() into every result.
      result["boto3_version"].as_s.empty?.must_equal(false)
      result["botocore_version"].as_s.empty?.must_equal(false)
    end
  end

  it "truncates the render at the wrapped failure's message in ec2_vpc_net_info" do
    result = aws_run("ec2_vpc_net_info",
      {"vpc_ids" => %(["vpc-0123456789abcdef0"]), "region" => "us-east-1", "_module_name" => "amazon.aws.ec2_vpc_net_info"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::Ec2Api::Error.raw("Unable to locate credentials") })
    result["failed"].must_equal(true)
    # fail_json_aws(e, msg=f"Unable to describe VPCs {vpc_ids}") renders
    # e.message only - the botocore text beneath it is dropped.
    result["msg"].must_equal("Unable to describe VPCs ['vpc-0123456789abcdef0']: Failed to describe vpcs")
    result["boto3_version"].as_s.empty?.must_equal(false)
  end

  it "renders iam_user_info's failures through fail_json_aws_error (message + raw text)" do
    result = aws_run("iam_user_info", {"region" => "us-east-1", "_module_name" => "amazon.aws.iam_user_info"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::IamApi::Error.raw("Unable to locate credentials") })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Failed to list users: Unable to locate credentials")
    result["boto3_version"].as_s.empty?.must_equal(false)
    result["botocore_version"].as_s.empty?.must_equal(false)

    result = aws_run("iam_user_info", {"name" => "kpg", "region" => "us-east-1"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::IamApi::Error.raw("Unable to locate credentials") })
    result["msg"].must_equal("Failed to get user: Unable to locate credentials")

    result = aws_run("iam_user_info", {"group" => "kpg", "region" => "us-east-1"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::IamApi::Error.raw("Unable to locate credentials") })
    result["msg"].must_equal("Failed to get group: Unable to locate credentials")
  end

  it "truncates the render at the wrapped failure's message in ec2_instance's default-VPC call" do
    result = aws_run("ec2_instance",
      {"name" => "web", "state" => "stopped", "region" => "us-east-1"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::Ec2Api::Error.raw("Unable to locate credentials") })
    result["failed"].must_equal(true)
    # get_default_vpc's fail_json_aws(e, msg="Could not describe default
    # VPC") stops the render at the wrapped failure's message - the
    # botocore text beneath it is dropped.
    result["msg"].must_equal("Could not describe default VPC: Failed to describe vpcs")
  end

  it "renders ec2_vpc_subnet_info's uncaught failure as the module-crash brief without version keys" do
    result = aws_run("ec2_vpc_subnet_info",
      {"subnet_ids" => %(["subnet-0123456789abcdef0"]), "region" => "us-east-1"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::Ec2Api::Error.raw("Unable to locate credentials") })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Task failed: Module failed: Failed to describe subnets: Unable to locate credentials")
    # The uncaught-exception result is rebuilt from {failed, exception}
    # alone - no SDK version keys on that shape.
    result["boto3_version"]?.must_be_nil
    result["botocore_version"]?.must_be_nil
  end

  it "reports ec2_ami_info's SDK failure as the module-deserialization crash real's str() bug produces" do
    result = aws_run("ec2_ami_info",
      {"image_ids" => %(["ami-0123456789abcdef0"]), "region" => "us-east-1"},
      ->(_region : String, _body : String) { raise Krikri::PluginHelpers::Ec2Api::Error.raw("Unable to locate credentials") })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Module result deserialization failed: No start of json char found")
    result["rc"].must_equal(1)
    result["module_stdout"].must_equal("")
    result["module_stderr"].as_s.must_include("AmiInfoFailure: <exception str() failed>")
    result["module_stderr"].as_s.must_include("RecursionError: maximum recursion depth exceeded while getting the str of an object")
  end
end
