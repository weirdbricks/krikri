require "json"
require "http/client"
require "uri"
require "krikri-xml"
require "krikri-aws-signer"
require "./aws_errors"
require "./ec2_api"
require "./tls_backend"

module Krikri
  module PluginHelpers
    # Shared IAM Query API client for the amazon.aws.iam_* plugins.
    #
    # IAM is not EC2: it's a global service (endpoint iam.amazonaws.com,
    # region us-east-1 for signing), its own API version, and its own XML
    # shapes - but the wire pattern is the same SigV4-signed POST of
    # form-encoded `Action=<Name>&Version=2010-05-08&<params>` the Ec2Api
    # helper already speaks for ec2.<region>.amazonaws.com. This helper
    # mirrors that one's shape (including the transport test seam) so the
    # iam_* plugins share one signing/POST/error path. Credentials come
    # from Ec2Api.resolve_credentials - the same environment-variable
    # contract as every other amazon.aws plugin here.
    module IamApi
      IAM_API_VERSION = "2010-05-08"
      IAM_ENDPOINT    = "iam.amazonaws.com"
      SIGNING_REGION  = "us-east-1"

      class Error < Exception
        getter fail : AwsErrors::AwsFail

        def initialize(@fail : AwsErrors::AwsFail)
          super(@fail.str)
        end

        def self.raw(text : String) : Error
          new(AwsErrors::AwsFail.raw(text))
        end

        # The IAMErrorHandler wrap: one SDK call's failure surfaces as
        # `AnsibleIAMError("Failed to #{description}", exception)`.
        def self.wrap(description : String, inner : Error) : Error
          new(AwsErrors::AwsFail.wrap("Failed to #{description}", inner.fail))
        end
      end

      # Same test seam as Ec2Api: (encoded form body) -> raw XML response
      # body, instead of a real signed HTTP round trip.
      @@transport : Proc(String, String)? = nil

      def self.transport=(proc : Proc(String, String)?) : Nil
        @@transport = proc
      end

      def self.transport? : Proc(String, String)?
        @@transport
      end

      # One IAM Query API call. *credentials* nil means "neither the
      # module params nor the environment had any" - the NoCredentialsError
      # text is raised at signing time, inside the call whose wrap the
      # module's except block renders (botocore's own timing).
      def self.call(action : String, params : Hash(String, String) | Array(Tuple(String, String)) = {} of String => String,
                    credentials : Ec2Api::Credentials? = nil, endpoint : String? = nil) : KXML::Element
        built = URI::Params.new
        built.add("Action", action)
        built.add("Version", IAM_API_VERSION)
        params.each { |key, value| built.add(key, value) }

        # The transport seam short-circuits credential resolution too -
        # specs have no AWS environment to resolve from.
        if transport = @@transport
          body = transport.call(built.to_s)
        else
          body = signed_post(built.to_s, credentials, endpoint)
        end
        root = KXML.parse(body).root
        raise Error.raw("IAM #{action}: empty response") unless root

        error = root.elements.find { |child| child.local_name == "Error" }
        if error
          code = error.elements.find { |child| child.local_name == "Code" }.try(&.text_content) || ""
          message = error.elements.find { |child| child.local_name == "Message" }.try(&.text_content) || ""
          raise Error.raw("An error occurred (#{code}) when calling the #{action} operation: #{message}")
        end
        root
      end

      # A List* action's paginated walk: yields each response root until
      # IsTruncated is false, following Marker. IsTruncated/Marker sit
      # under the action's Result element (not directly under the root),
      # so the search is a descendant walk.
      def self.each_page(action : String, build_params : Proc(String?, Array(Tuple(String, String))),
                         credentials : Ec2Api::Credentials? = nil, endpoint : String? = nil, &) : Nil
        marker = nil
        loop do
          root = call(action, build_params.call(marker), credentials, endpoint)
          yield root
          truncated = descendant(root, "IsTruncated").try(&.text_content) == "true"
          break unless truncated
          marker = descendant(root, "Marker").try(&.text_content)
          break unless marker
        end
      end

      # Depth-first search for the first element with the given name.
      def self.descendant(node : KXML::Element, name : String) : KXML::Element?
        node.elements.each do |child|
          return child if child.local_name == name
          if found = descendant(child, name)
            return found
          end
        end
        nil
      end

      def self.child(node : KXML::Element, name : String) : KXML::Element?
        node.elements.find { |child| child.local_name == name }
      end

      def self.children(node : KXML::Element, name : String) : Array(KXML::Element)
        node.elements.select { |child| child.local_name == name }
      end

      def self.text(node : KXML::Element, name : String) : String?
        child(node, name).try(&.text_content)
      end

      private def self.signed_post(body : String, credentials : Ec2Api::Credentials?, endpoint : String? = nil) : String
        if transport = @@transport
          return transport.call(body)
        end

        creds = credentials || raise Error.raw("Unable to locate credentials")

        request = HTTP::Request.new("POST", "/", HTTP::Headers{
          "Host"         => endpoint_host(endpoint) || IAM_ENDPOINT,
          "Content-Type" => "application/x-www-form-urlencoded",
        }, body)

        signer = KrikriAwsSigner::Signer.new("iam", SIGNING_REGION, creds.access_key, creds.secret_key, creds.session_token)
        signer.sign(request)

        response = begin
          if host = endpoint_host(endpoint)
            uri = URI.parse(endpoint.to_s)
            port = uri.port || (uri.scheme == "http" ? 80 : 443)
            if uri.scheme == "http"
              HTTP::Client.new(host, port, tls: false).exec(request)
            else
              TLSBackend.tls_client(host).exec(request)
            end
          else
            TLSBackend.post("https://#{IAM_ENDPOINT}/", headers: request.headers, body: body)
          end
        rescue IO::TimeoutError
          raise Error.raw("Connect timeout on endpoint URL: \"#{normalized_endpoint(endpoint)}\"")
        rescue Socket::Error | IO::Error
          raise Error.raw("Could not connect to the endpoint URL: \"#{normalized_endpoint(endpoint)}\"")
        end
        response.body
      end

      private def self.endpoint_host(endpoint : String?) : String?
        return nil unless endpoint && !endpoint.empty?
        URI.parse(endpoint).host
      end

      # The endpoint URL as botocore spells it in its connection-error
      # texts (trailing slash on a bare origin).
      private def self.normalized_endpoint(endpoint : String?) : String
        url = (endpoint && !endpoint.empty?) ? endpoint : "https://#{IAM_ENDPOINT}"
        url.ends_with?("/") ? url : "#{url}/"
      end
    end
  end
end
