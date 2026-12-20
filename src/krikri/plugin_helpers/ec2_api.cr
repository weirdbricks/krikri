require "json"
require "http/client"
require "uri"
require "./tls_backend"
require "./aws_errors"
require "krikri-xml"
require "krikri-aws-signer"

module Krikri
  module PluginHelpers
    # Shared EC2 Query API client for the amazon.aws.* cloud plugins
    # (ec2_key, ec2_security_group, ec2_instance, the *_info lookups).
    #
    # Every module in the cluster is the same wire pattern the aws_ec2
    # inventory plugin (inventory_plugins.cr) already speaks: a SigV4-signed
    # POST of form-encoded `Action=<Name>&Version=2016-11-15&<params>` to
    # `ec2.<region>.amazonaws.com`, with the XML response body parsed on
    # the way back. This helper wraps exactly that so the six plugins
    # share one signing/POST/error path instead of six copies.
    #
    # Credentials resolve from the same environment variables the aws_ec2
    # inventory plugin reads (AWS_ACCESS_KEY_ID/AWS_ACCESS_KEY,
    # AWS_SECRET_ACCESS_KEY/AWS_SECRET_KEY, AWS_SESSION_TOKEN/
    # AWS_SECURITY_TOKEN); region comes from the module's own `region`
    # param first, then AWS_REGION/AWS_DEFAULT_REGION - the same fallback
    # chain the inventory plugin uses.
    #
    # The plugins run wherever krikri-playbook executes their task (the
    # target host, or locally for ansible_connection=local /
    # delegate_to: localhost), so the credentials must be present in that
    # process's environment - same contract Ansible's aws modules
    # have, just without the boto profile machinery.
    module Ec2Api
      EC2_API_VERSION = "2016-11-15"

      # A failure out of the wire layer, carrying the amazon.aws error
      # model (AwsErrors::AwsFail) so a module's catch can render it the
      # way fail_json_aws does. The exception's own message is the
      # AwsFail's full str(); the structured parts stay on #fail.
      class Error < Exception
        getter fail : AwsErrors::AwsFail

        def initialize(@fail : AwsErrors::AwsFail)
          super(@fail.str)
        end

        # A raw botocore-style failure ("Unable to locate credentials",
        # the endpoint connection texts, ...): no wrapper message.
        def self.raw(text : String) : Error
          new(AwsErrors::AwsFail.raw(text))
        end

        # The AWSErrorHandler wrap: one SDK call's failure surfaces as
        # `AnsibleAWSError("Failed to #{description}", exception)`.
        def self.wrap(description : String, inner : Error) : Error
          new(AwsErrors::AwsFail.wrap("Failed to #{description}", inner.fail))
        end
      end

      # The missing-region failure real raises at CLIENT CONSTRUCTION
      # (`boto3_conn`'s NoRegionError handler): a plain fail_json whose
      # message names the module AS THE TASK WROTE IT (module._name echoes
      # the invoked spelling - `ec2_key` vs `amazon.aws.ec2_key`), with no
      # SDK version keys.
      class RegionError < Exception
      end

      def self.region_error_message(module_name : String) : String
        "The #{module_name} module requires a region and none was found in configuration, " \
        "environment variables or module parameters"
      end

      record Credentials, access_key : String, secret_key : String, session_token : String?

      # Test seam: when set, every request is routed through this proc
      # (region, encoded form body) -> raw XML response body, instead of
      # a real signed HTTP round trip. Specs use it to feed canned XML
      # and assert on the exact form bodies the plugins send.
      @@transport : Proc(String, String, String)? = nil

      def self.transport=(proc : Proc(String, String, String)?) : Nil
        @@transport = proc
      end

      def self.transport? : Proc(String, String, String)?
        @@transport
      end

      # Region resolution, with real's missing-region wording: the
      # module's `region` param first, then AWS_REGION/AWS_DEFAULT_REGION
      # - the same fallback chain - and the failure is the NoRegionError
      # handler's message naming the task's own spelling of the module
      # name (see RegionError).
      def self.resolve_region(param : String?, module_name : String) : String
        region = if param && !param.empty?
                   param
                 else
                   ENV["AWS_REGION"]? || ENV["AWS_DEFAULT_REGION"]?
                 end
        if region.nil? || region.empty?
          raise RegionError.new(region_error_message(module_name))
        end
        region
      end

      # Credential resolution as botocore times it: NOTHING fails here,
      # because botocore only looks for credentials when a request is
      # signed. The module params' access_key/secret_key/session_token
      # (and their aliases) win over the environment, exactly like
      # get_aws_connection_info; nil when neither has them, and
      # #signed_post then raises the NoCredentialsError text at the call
      # whose except block wraps it.
      def self.resolve_credentials?(params : Hash(String, String) | Nil = nil) : Credentials?
        access_key = param_or_env(params, ["access_key", "aws_access_key_id", "aws_access_key"],
          ["AWS_ACCESS_KEY_ID", "AWS_ACCESS_KEY"])
        secret_key = param_or_env(params, ["secret_key", "aws_secret_access_key", "aws_secret_key"],
          ["AWS_SECRET_ACCESS_KEY", "AWS_SECRET_KEY"])
        return nil unless access_key && secret_key
        session_token = param_or_env(params, ["session_token", "aws_session_token"],
          ["AWS_SESSION_TOKEN", "AWS_SECURITY_TOKEN"])
        Credentials.new(access_key, secret_key, session_token)
      end

      private def self.param_or_env(params : Hash(String, String) | Nil, names : Array(String), envs : Array(String)) : String?
        if params
          names.each do |name|
            value = params[name]?
            return value if value && !value.empty?
          end
        end
        envs.each do |name|
          value = ENV[name]?
          return value if value && !value.empty?
        end
        nil
      end

      # One signed EC2 Query API call. *params* is the flat form body
      # (Action/Version added here unless already present); returns the
      # parsed XML document root. *credentials* nil means "neither the
      # module params nor the environment had any" - the request is not
      # signed and raises the NoCredentialsError text, exactly when
      # botocore would (at signing time, inside the call the module's own
      # except block wraps). *endpoint* is the module's endpoint_url when
      # one was given. Raises Error on transport/API failure.
      def self.call(region : String, action : String, params : URI::Params, credentials : Credentials?,
                    endpoint : String? = nil) : KXML::Element
        params.add("Action", action) unless params.has_key?("Action")
        params.add("Version", EC2_API_VERSION) unless params.has_key?("Version")

        body = signed_post(region, params.to_s, credentials, endpoint)
        root = KXML.parse(body).root
        raise Error.raw("EC2 #{action}: empty response") unless root
        root
      end

      # Convenience wrapper: resolve everything, one call, flat params.
      def self.call(region : String?, action : String, params : Hash(String, String) | Array(Tuple(String, String)),
                    module_name : String) : KXML::Element
        credentials = resolve_credentials?
        resolved_region = resolve_region(region, module_name)
        call(resolved_region, action, to_form_params(params), credentials)
      end

      # The AWSErrorHandler description real spells out per SDK function -
      # the API operation name in words ("DescribeKeyPairs" -> "describe
      # key pairs"), the text its "Failed to ..." wrap renders with. Call
      # sites whose module words it differently pass their own string to
      # #op instead (IAM's ListUserTags is "get user tags" upstream).
      def self.op_description(action : String) : String
        action.gsub(/([A-Z]+)([A-Z][a-z])/) { "#{$1} #{$2}" }
          .gsub(/([a-z\d])([A-Z])/) { "#{$1} #{$2}" }
          .downcase
      end

      # One SDK call through the AWSErrorHandler wrap: a raw failure out of
      # the call surfaces as `AnsibleAWSError("Failed to #{description}",
      # exception)`, the shape a module's own except block renders.
      def self.op(description : String, & : -> T) : T forall T
        yield
      rescue ex : Error
        raise Error.wrap(description, ex)
      end

      def self.to_form_params(params : Hash(String, String) | Array(Tuple(String, String))) : URI::Params
        built = URI::Params.new
        each_param(params) do |key, value|
          built.add(key, value)
        end
        built
      end

      private def self.each_param(params : Hash(String, String) | Array(Tuple(String, String)), & : String, String -> Nil) : Nil
        case params
        when Hash(String, String)         then params.each { |key, value| yield key, value }
        when Array(Tuple(String, String)) then params.each { |(key, value)| yield key, value }
        end
      end

      # Flat key/value pairs a mutating call should issue - one entry per
      # wire parameter, repeated keys allowed (SecurityGroupId.N,
      # Tag.N.Key/Value, ...). The decision helpers each module's logic
      # lives in produce these; the plugin binaries execute them in order.
      record Step, action : String, params : Array(Tuple(String, String))

      # -- XML navigation ------------------------------------------------

      # First direct child element with the given name (EC2 XML responses
      # are namespace-qualified, so elements are matched by local name -
      # the same plain-name comparison the aws_ec2 inventory plugin's
      # Python relies on).
      def self.child(node : KXML::Element, name : String) : KXML::Element?
        node.elements.find { |child| child.local_name == name }
      end

      # All direct child elements with the given name - for the repeated
      # <item> elements of response sets (reservationSet, ipPermissionsSet,
      # tagSet, ...).
      def self.children(node : KXML::Element, name : String) : Array(KXML::Element)
        node.elements.select { |child| child.local_name == name }
      end

      # child(...).content, nil when the element is missing; empty string
      # normalized to nil (EC2 omits optional elements rather than sending
      # empty ones, but belt-and-suspenders costs nothing).
      def self.text(node : KXML::Element, name : String) : String?
        child(node, name).try(&.text_content)
      end

      # A response set's <item> children - e.g. reservationSet/item,
      # ipPermissionsSet/item, tagSet/item.
      def self.items(node : KXML::Element, set_name : String) : Array(KXML::Element)
        set = child(node, set_name) || return [] of KXML::Element
        children(set, "item")
      end

      # tagSet items -> {"Name" => "web", ...}
      def self.parse_tags(node : KXML::Element) : Hash(String, String)
        tags = Hash(String, String).new
        items(node, "tagSet").each do |item|
          key = text(item, "key")
          next if key.nil? || key.empty?
          tags[key] = text(item, "value") || ""
        end
        tags
      end

      # -- request builders ----------------------------------------------

      # Filter.N.Name / Filter.N.Value.M pairs - one filter name with one
      # or more values, numbered from 1 in call order.
      def self.filter_params(filters : Array(Tuple(String, Array(String)))) : Array(Tuple(String, String))
        pairs = [] of Tuple(String, String)
        filters.each_with_index do |(name, values), index|
          n = index + 1
          pairs << {"Filter.#{n}.Name", name}
          values.each_with_index do |value, value_index|
            pairs << {"Filter.#{n}.Value.#{value_index + 1}", value}
          end
        end
        pairs
      end

      # Tag.N.Key / Tag.N.Value pairs (CreateTags/DeleteTags shape).
      def self.tag_params(tags : Hash(String, String)) : Array(Tuple(String, String))
        pairs = [] of Tuple(String, String)
        tags.each_with_index do |(key, value), index|
          n = index + 1
          pairs << {"Tag.#{n}.Key", key}
          pairs << {"Tag.#{n}.Value", value}
        end
        pairs
      end

      # -- transport -------------------------------------------------------

      # One signed POST. The endpoint is the module's endpoint_url when
      # given, else the regional EC2 host; a transport failure surfaces
      # with botocore's own texts (httpsession.py's error map):
      # connection refused / unreachable / DNS failure all become
      # EndpointConnectionError ('Could not connect to the endpoint URL:
      # "..."'), a connect timeout becomes ConnectTimeoutError ('Connect
      # timeout on endpoint URL: "..."') and a read timeout
      # ReadTimeoutError ('Read timeout on endpoint URL: "..."') - the URL
      # spelled the way botocore normalizes it (trailing slash on a bare
      # origin). A request with no credentials raises the
      # NoCredentialsError text at signing time, before any socket opens.
      private def self.signed_post(region : String, body : String, credentials : Credentials?,
                                   endpoint : String? = nil) : String
        if transport = @@transport
          return transport.call(region, body)
        end

        creds = credentials || raise Error.raw("Unable to locate credentials")

        target = endpoint_target(region, endpoint)
        request = HTTP::Request.new("POST", "/", HTTP::Headers{
          "Host"         => target[:host],
          "Content-Type" => "application/x-www-form-urlencoded",
        }, body)

        signer = KrikriAwsSigner::Signer.new("ec2", region, creds.access_key, creds.secret_key, creds.session_token)
        signer.sign(request)

        response = begin
          exec_request(target, request)
        rescue IO::TimeoutError
          raise Error.raw("Connect timeout on endpoint URL: \"#{target[:url]}\"")
        rescue Socket::Error | IO::Error
          raise Error.raw("Could not connect to the endpoint URL: \"#{target[:url]}\"")
        end
        unless response.status.success?
          message = response_message(response.body)
          raise Error.raw("An error occurred (#{api_error_code(response.body)}) when calling the #{request_action(body)} operation: #{message || response.body[0, 500]}")
        end

        response.body
      end

      # Where the request goes: the module's endpoint_url verbatim (with
      # botocore's trailing-slash normalization for the error texts), else
      # the regional EC2 host over TLS.
      private def self.endpoint_target(region : String, endpoint : String?) : NamedTuple(host: String, port: Int32, tls: Bool, url: String)
        if endpoint && !endpoint.empty?
          uri = URI.parse(endpoint)
          host = uri.host || endpoint
          port = uri.port || (uri.scheme == "http" ? 80 : 443)
          tls = uri.scheme != "http"
          normalized = endpoint.ends_with?("/") ? endpoint : "#{endpoint}/"
          {host: host, port: port, tls: tls, url: normalized}
        else
          host = "ec2.#{region}.amazonaws.com"
          {host: host, port: 443, tls: true, url: "https://#{host}/"}
        end
      end

      private def self.exec_request(target : NamedTuple(host: String, port: Int32, tls: Bool, url: String),
                                    request : HTTP::Request) : HTTP::Client::Response
        if target[:tls]
          TLSBackend.tls_client(target[:host]).exec(request)
        else
          client = HTTP::Client.new(target[:host], target[:port], tls: false)
          client.exec(request)
        end
      end

      # The Action= form field a request carried - botocore names the
      # operation in its ClientError text.
      private def self.request_action(body : String) : String
        URI::Params.parse(body)["Action"]? || ""
      end

      # Pull the human-readable <Message> out of an EC2 error response -
      # the API returns HTTP 4xx with an XML body like
      # <ErrorResponse><Errors><Error><Code>...</Code><Message>...</Message>.
      def self.response_message(body : String) : String?
        root = KXML.parse(body).root || return nil
        error = child(root, "Errors")
        error = root unless error
        item = child(error, "Error") || return nil
        message = text(item, "message") || text(item, "Message")
        message
      rescue
        nil
      end

      # The error code out of the same body, for the ClientError text.
      def self.api_error_code(body : String) : String
        root = KXML.parse(body).root || return ""
        error = child(root, "Errors")
        error = root unless error
        item = child(error, "Error") || return ""
        text(item, "code") || text(item, "Code") || ""
      rescue
        ""
      end
    end
  end
end
