require "json"
require "krikri-xml"
require "../base_plugin"
require "./aws_errors"
require "./ec2_api"
require "./iam_api"

module Krikri
  module PluginHelpers
    # User-shaping logic for the amazon.aws.iam_user_info plugin - the
    # same split the ec2_*_info modules use (thin plugin binary, logic in
    # a PluginHelpers module spec-testable through the IamApi transport
    # seam; see the plugin binary for the param semantics).
    #
    # Field-path note: the IAM Query API's XML uses the request-style
    # PascalCase names (UserName, Arn, CreateDate, UserId, Path,
    # PasswordLastUsed) - NOT the snake_case keys the Ansible module's
    # result carries. boto3 parses GetUser/ListUsers into those
    # snake_case dicts (its model maps UserName -> user_name etc. for
    # the IAM namespace), so normalization reads the PascalCase wire
    # element and emits the snake_case key.
    # Every SDK call carries the AWSErrorHandler wrap real attaches to it
    # ("Failed to get user" / "Failed to get group" / "Failed to list
    # users" / "Failed to get user tags" / "Failed to get login profile")
    # and main() renders a failure through fail_json_aws_error - the
    # wrapper's message plus the raw botocore text under it: "Failed to
    # list users: Unable to locate credentials" (no truncation here,
    # unlike ec2_vpc_net_info's fail_json_aws call sites).
    module IamUser
      def self.run(params : Hash(String, String), vars : Hash(String, JSON::Any)? = nil) : Krikri::PluginResult
        name = (params["name"]?.presence || params["user_name"]?.presence)
        group = (params["group"]?.presence || params["group_name"]?.presence)
        path = (params["path_prefix"]?.presence || params["path"]?.presence || params["prefix"]?.presence || "/")
        credentials = Ec2Api.resolve_credentials?(params)
        endpoint = params["endpoint_url"]? || params["aws_endpoint_url"]?

        users = list_users(name, group, path, credentials, endpoint)
        built = Krikri::PluginResult.new(changed: false, failed: false)
        built.extra["iam_users"] = JSON::Any.new(users.map { |user| JSON::Any.new(user) })
        built
      rescue ex : PluginHelpers::IamApi::Error
        AwsErrors.fail_json_aws_error(ex.fail, vars)
      rescue ex : PluginHelpers::Ec2Api::Error
        AwsErrors.fail_json_aws_error(ex.fail, vars)
      end

      # IAM is a global service: real's client construction needs no
      # region (botocore resolves iam.amazonaws.com without one), so a
      # missing region never fails an iam_* module here.

      private def self.list_users(name : String?, group : String?, path : String,
                                  credentials : Ec2Api::Credentials?, endpoint : String?) : Array(Hash(String, JSON::Any))
        iam_users = raw_users(name, group, path, credentials, endpoint)
        iam_users = iam_users.select { |user| PluginHelpers::IamApi.text(user, "UserName") == name } if name

        iam_users.map do |user_node|
          username = PluginHelpers::IamApi.text(user_node, "UserName") || ""
          normalized = normalize_user(user_node)
          normalized["tags"] = JSON::Any.new(user_tags(username, credentials, endpoint))
          normalized["login_profile"] = JSON::Any.new(login_profile(username, credentials, endpoint))
          normalized
        end
      end

      private def self.raw_users(name : String?, group : String?, path : String,
                                 credentials : Ec2Api::Credentials?, endpoint : String?) : Array(KXML::Element)
        # name but not path/group: the Ansible module goes straight to GetUser.
        return get_user(name, credentials, endpoint) if name && path == "/" && group.nil?
        return group_members(group, credentials, endpoint) if group
        list_users_by_path(path, credentials, endpoint)
      rescue ex : PluginHelpers::IamApi::Error
        # NoSuchEntity (missing user/group) is an empty result in the real
        # module, not a failure; anything else (auth, throttling, ...)
        # surfaces as a real failure.
        raise ex unless ex.message.to_s.includes?("NoSuchEntity")
        [] of KXML::Element
      end

      private def self.get_user(name : String, credentials : Ec2Api::Credentials?, endpoint : String?) : Array(KXML::Element)
        user = wrapped("get user") do
          PluginHelpers::IamApi.call("GetUser", {"UserName" => name}, credentials, endpoint)
        end
        user_node = PluginHelpers::IamApi.child(user, "GetUserResult").try { |result| PluginHelpers::IamApi.child(result, "User") }
        user_node ? [user_node] : [] of KXML::Element
      end

      private def self.group_members(group : String, credentials : Ec2Api::Credentials?, endpoint : String?) : Array(KXML::Element)
        group_node = wrapped("get group") do
          PluginHelpers::IamApi.call("GetGroup", {"GroupName" => group}, credentials, endpoint)
        end
        return [] of KXML::Element unless result = PluginHelpers::IamApi.child(group_node, "GetGroupResult")
        return [] of KXML::Element unless wrapper = PluginHelpers::IamApi.child(result, "Users")
        PluginHelpers::IamApi.children(wrapper, "member")
      end

      private def self.list_users_by_path(path : String, credentials : Ec2Api::Credentials?, endpoint : String?) : Array(KXML::Element)
        users = [] of KXML::Element
        wrapped("list users") do
          PluginHelpers::IamApi.each_page("ListUsers", ->(marker : String?) do
            params = [{"PathPrefix", path}] of Tuple(String, String)
            params << {"Marker", marker} if marker
            params
          end, credentials, endpoint) do |root|
            if list = PluginHelpers::IamApi.child(root, "ListUsersResult")
              if set = PluginHelpers::IamApi.child(list, "Users")
                users += PluginHelpers::IamApi.children(set, "member")
              end
            end
          end
        end
        users
      end

      private def self.user_tags(username : String, credentials : Ec2Api::Credentials?, endpoint : String?) : Hash(String, JSON::Any)
        tags = Hash(String, JSON::Any).new
        begin
          wrapped("get user tags") do
            PluginHelpers::IamApi.each_page("ListUserTags", ->(marker : String?) do
              params = [{"UserName", username}] of Tuple(String, String)
              params << {"Marker", marker} if marker
              params
            end, credentials, endpoint) do |root|
              if result = PluginHelpers::IamApi.child(root, "ListUserTagsResult")
                if tag_set = PluginHelpers::IamApi.child(result, "Tags")
                  PluginHelpers::IamApi.children(tag_set, "member").each do |member|
                    key = PluginHelpers::IamApi.text(member, "Key")
                    value = PluginHelpers::IamApi.text(member, "Value")
                    next if key.nil? || key.empty?
                    tags[key] = JSON::Any.new(value || "")
                  end
                end
              end
            end
          end
        rescue ex : PluginHelpers::IamApi::Error
          # Real swallows only the missing-tags case (list_error_handler's
          # default); anything else fails the task.
          raise ex unless ex.message.to_s.includes?("NoSuchEntity")
        end
        tags
      end

      private def self.login_profile(username : String, credentials : Ec2Api::Credentials?, endpoint : String?) : Hash(String, JSON::Any)
        profile = wrapped("get login profile") do
          PluginHelpers::IamApi.call("GetLoginProfile", {"UserName" => username}, credentials, endpoint)
        end
        result_node = PluginHelpers::IamApi.child(profile, "GetLoginProfileResult")
        login = result_node.try { |result| PluginHelpers::IamApi.child(result, "LoginProfile") }
        return {} of String => JSON::Any unless login

        result = {} of String => JSON::Any
        {"UserName" => "user_name", "CreateDate" => "create_date"}.each do |xml_name, key|
          if value = PluginHelpers::IamApi.text(login, xml_name)
            result[key] = JSON::Any.new(iso_datetime(value))
          end
        end
        if value = PluginHelpers::IamApi.text(login, "PasswordResetRequired")
          result["password_reset_required"] = JSON::Any.new(value == "true")
        end
        result
      rescue ex : PluginHelpers::IamApi::Error
        # NoSuchEntity - no console access, the Ansible module's {} shape
        raise ex unless ex.message.to_s.includes?("NoSuchEntity")
        {} of String => JSON::Any
      end

      # The IAMErrorHandler wrap around one SDK call.
      private def self.wrapped(description : String, & : -> T) : T forall T
        yield
      rescue ex : PluginHelpers::IamApi::Error
        raise PluginHelpers::IamApi::Error.wrap(description, ex)
      end

      # boto3 parses IAM's CreateDate/PasswordLastUsed into datetime
      # objects and the Ansible module's JSON encoding renders those with
      # isoformat() (+00:00), not the wire's trailing Z.
      private def self.iso_datetime(text : String) : String
        text.matches?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/) ? text.sub(/Z\z/, "+00:00") : text
      end

      private def self.normalize_user(node : KXML::Element) : Hash(String, JSON::Any)
        result = {} of String => JSON::Any
        {
          "Arn"              => "arn",
          "CreateDate"       => "create_date",
          "PasswordLastUsed" => "password_last_used",
          "Path"             => "path",
          "UserId"           => "user_id",
          "UserName"         => "user_name",
        }.each do |xml_name, key|
          if value = PluginHelpers::IamApi.text(node, xml_name)
            result[key] = JSON::Any.new(iso_datetime(value))
          end
        end
        result
      end
    end
  end
end
