#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ec2_api"
require "../src/krikri/plugin_helpers/aws_module_args"
require "../src/krikri/plugin_helpers/aws_module_specs"
require "../src/krikri/plugin_helpers/ec2_instance"

module Krikri
  # ec2_instance plugin (amazon.aws.ec2_instance) - manage EC2 instance
  # lifecycle (create/start/stop/restart/terminate) via the EC2 Query
  # API, through the shared signed-request helper PluginHelpers::Ec2Api.
  # See that helper's comment for the credential/region resolution
  # contract (AWS_* env vars, region param fallback).
  #
  # All decision/execution logic lives in PluginHelpers::Ec2Instance#run
  # (see that helper's comment); this binary only adapts the BasePlugin
  # plumbing to it.
  #
  # Parameters: name (Name tag) or instance_ids (JSON list), image_id,
  # instance_type, key_name, security_group/security_groups,
  # vpc_subnet_id, tags (JSON dict), state
  # (present/running/stopped/restarted/terminated/absent), count,
  # exact_count, filters (JSON dict), wait, wait_timeout, user_data,
  # purge_tags, region, check_mode.
  class Ec2InstancePlugin < BasePlugin
    def execute : PluginResult
      if result = PluginHelpers::AwsModuleArgs.validate(PluginHelpers::AwsModuleSpecs::EC2_INSTANCE, @params)
        return result
      end
      if result = PluginHelpers::AwsModuleArgs.boto3_gate(@params, @vars)
        return result
      end
      PluginHelpers::Ec2Instance.run(@params, @vars)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::Ec2InstancePlugin.new(config)
plugin.run
