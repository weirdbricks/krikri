require "json"
require "../base_plugin"
require "./python_lib_gate"

module Krikri
  module PluginHelpers
    # amazon.aws's AnsibleAWSModule error layer, mirrored for the native
    # EC2/IAM plugins: the failure model (`AnsibleAWSError`), the two ways
    # a module turns a failure into a result (`fail_json_aws`,
    # `fail_json_aws_error`) and the `boto3_version`/`botocore_version`
    # result keys every one of those carries (`gather_sdk_versions`).
    #
    # Real's layering (amazon.aws 10.1.1's module_utils, live-verified
    # against ansible-core 2.21.6 - the wording is unchanged through
    # 11.5.1):
    #
    # * A botocore exception is only ever seen as its str() - "Unable to
    #   locate credentials", "Failed to connect to proxy URL: \"...\"",
    #   'Could not connect to the endpoint URL: "..."'.
    # * `AWSErrorHandler.common_error_handler(description)` wraps one SDK
    #   call as `AnsibleAWSError(message="Failed to #{description}",
    #   exception=e)`; the module's own `except` block then renders it.
    #   `AnsibleAWSError.__str__` is "message: <exception str>".
    # * `fail_json_aws(exception, msg)` builds `f"{msg}: {except_msg}"`
    #   where `except_msg` is `to_native(exception.message)` WHEN THE
    #   EXCEPTION CARRIES A `.message` ATTRIBUTE (an AnsibleAWSError) and
    #   `to_native(exception)` otherwise (a raw botocore error, or the
    #   plain string ec2_key's swapped-argument Ec2KeyFailure passes).
    #   That distinction is why `amazon.aws.ec2_vpc_net_info` reports
    #   "Unable to describe VPCs [...]: Failed to describe vpcs" - the
    #   render stops at the wrapper's `.message` and drops the botocore
    #   text below it. The result merges `gather_sdk_versions()` (the
    #   target interpreter's boto3/botocore versions) plus a traceback
    #   under `exception`.
    # * `fail_json_aws_error(aws_error)` is the `AnsibleAWSError`-typed
    #   catch: it calls `fail_json_aws(aws_error.exception,
    #   msg=aws_error.message)` - so the message is the WRAPPER's and the
    #   except_msg is the raw botocore text ("Failed to list users:
    #   Unable to locate credentials").
    # * `ec2_key`'s `Ec2KeyFailure(e, "error finding keypair")` passes its
    #   arguments in the opposite order its constructor declares them, so
    #   its `fail_json_aws(e.original_e, e.message)` renders the wrapped
    #   failure's FULL str() first and the tail string second: "Failed to
    #   describe key pairs: Unable to locate credentials: error finding
    #   keypair". #swapped_failure models that one quirk where it happens
    #   (the plugin passes the tail), never as a generic rule.
    module AwsErrors
      # One failure the way the error layer sees it: `message` is the
      # AnsibleAWSError-style wrapper message (nil for a raw botocore
      # error or a plain string), `inner` what it wrapped, `text` a bare
      # string failure (botocore's str(), or ec2_key's tail).
      class AwsFail
        getter message : String?
        getter inner : AwsFail?
        getter text : String?

        def self.raw(text : String) : AwsFail
          new(text: text)
        end

        def self.wrap(message : String, inner : AwsFail) : AwsFail
          new(message: message, inner: inner)
        end

        def initialize(@message : String? = nil, @inner : AwsFail? = nil, @text : String? = nil)
        end

        # str() of the exception this models: "message: <inner str>" for a
        # wrapper, the bare text for a raw one.
        def str : String
          if message = @message
            inner = @inner
            inner ? "#{message}: #{inner.str}" : message
          else
            @text.to_s
          end
        end

        # `to_native(exception.message)` where the exception carries one,
        # `to_native(exception)` where it does not - the exact branch
        # fail_json_aws takes when it renders `except_msg`.
        def except_msg : String
          @message || str
        end
      end

      # The SDK versions real merges into every fail_json_aws result -
      # `gather_sdk_versions()` reads them off the interpreter the MODULE
      # runs under, so krikri asks the same interpreter (the task's
      # ansible_python_interpreter pin when one exists, else Ansible's
      # discovery) and reports the versions it finds. Empty when that
      # interpreter cannot import them - which is the gate's failure
      # branch, so a normal run always has both.
      def self.sdk_versions(vars : Hash(String, JSON::Any)?) : Hash(String, JSON::Any)
        versions = Hash(String, JSON::Any).new
        python = Krikri.interpreter_from_vars(vars) || Krikri.discovered_target_python
        return versions unless python

        output = IO::Memory.new
        status = Process.run(python,
          {"-c", "import boto3, botocore, json; print(json.dumps([boto3.__version__, botocore.__version__]))"},
          output: output, error: Process::Redirect::Close)
        return versions unless status.success?

        parsed = begin
          JSON.parse(output.to_s)
        rescue
          return versions
        end
        list = parsed.as_a?
        return versions unless list && list.size == 2
        versions["boto3_version"] = list[0]
        versions["botocore_version"] = list[1]
        versions
      end

      # fail_json_aws(exception, msg): the failure text `f"{msg}:
      # {except_msg}"` with the SDK version keys merged in. `exception` is
      # the caught thing (an AwsFail or the plain string ec2_key passes),
      # `msg` what the call site wrapped it with (another AwsFail, a
      # string, or nil - nil renders the except_msg alone).
      def self.fail_json_aws(exception : AwsFail | String, msg : AwsFail | String | Nil,
                             vars : Hash(String, JSON::Any)?) : PluginResult
        except_msg = exception.is_a?(AwsFail) ? exception.except_msg : exception
        message = case msg
                  when AwsFail then "#{msg.str}: #{except_msg}"
                  when String  then "#{msg}: #{except_msg}"
                  else              except_msg
                  end
        with_versions(message, vars)
      end

      # fail_json_aws_error(aws_error) - the catch that receives a fully
      # wrapped failure and unwraps it: the wrapper's message plus the raw
      # botocore text beneath it, never the wrapper's own full str() twice.
      # A failure with nothing under it is `fail_json(msg=...)` - a plain
      # failure with no SDK version keys.
      def self.fail_json_aws_error(failure : AwsFail, vars : Hash(String, JSON::Any)?) : PluginResult
        if inner = failure.inner
          fail_json_aws(inner, failure.message, vars)
        else
          plain_fail(failure.str)
        end
      end

      # The plain fail_json a non-SDK failure gets: no version keys (the
      # region error and the argument-spec failures are the shapes that
      # take this path in real's layer).
      def self.plain_fail(msg : String) : PluginResult
        PluginResult.new(changed: false, failed: true, msg: msg)
      end

      # `except Ec2KeyFailure as e: module.fail_json_aws(e.original_e,
      # e.message)` with the swapped constructor arguments: the rendered
      # failure is `f"{e.message}: {e.original_e}"` where e.message is the
      # WRAPPED AWS FAILURE (rendered through str()) and e.original_e the
      # tail string ("error finding keypair", ...).
      def self.swapped_failure(failure : AwsFail, tail : String, vars : Hash(String, JSON::Any)?) : PluginResult
        with_versions("#{failure.str}: #{tail}", vars)
      end

      def self.with_versions(msg : String, vars : Hash(String, JSON::Any)?) : PluginResult
        result = PluginResult.new(changed: false, failed: true, msg: msg)
        sdk_versions(vars).each { |key, value| result.extra[key] = value }
        result
      end
    end
  end
end
