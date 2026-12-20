require "json"
require "krikri-xml"
require "../base_plugin"
require "./aws_errors"
require "./ec2_api"

module Krikri
  module PluginHelpers
    # Read-only lookup logic for the amazon.aws EC2 Describe* info modules
    # (ec2_vpc_subnet_info, ec2_vpc_net_info, ec2_ami_info) through the
    # shared PluginHelpers::Ec2Api signed-request helper - see that
    # helper's comment for the credential/region resolution contract
    # (AWS_* env vars, region param fallback). No state/idempotency: each
    # run is one Describe call (plus, for VPCs and AMIs, the same
    # per-result attribute calls Ansible makes) with the result list
    # shaped the way the Ansible modules shape it.
    #
    # Result shaping parity: the Ansible modules pass the whole boto3 item
    # through camel_dict_to_snake_dict (so every CamelCase response key
    # becomes snake_case, nested sets included), add an `id` key for
    # backwards compatibility (subnets/VPCs), and overwrite `tags` with
    # a tag-key -> tag-value dict. The generic XML converter here
    # reproduces exactly that from the EC2 XML wire format: element
    # names are camel_to_snake'd, `<item>`-repeated sets become lists,
    # and tagSet becomes the tags dict.
    module Ec2Info
      # -- param parsing ---------------------------------------------------

      # The filters param arrives as a JSON dict string of AWS filter
      # name -> value or list of values (the same string-hash the plugin
      # binary receives), e.g. {"tag:Name": "web"} or
      # {"vpc-id": ["vpc-1", "vpc-2"]}.
      def self.parse_filters(raw : String?) : Array(Tuple(String, Array(String)))
        return [] of Tuple(String, Array(String)) if raw.nil? || raw.empty?
        parsed = JSON.parse(raw)
        return [] of Tuple(String, Array(String)) unless parsed.as_h?

        parsed.as_h.compact_map do |name, value|
          values = if list = value.as_a?
                     list.compact_map do |entry|
                       text = entry.as_s? || entry.to_s
                       text.empty? ? nil : text
                     end
                   else
                     text = value.as_s? || value.to_s
                     text.empty? ? [] of String : [text]
                   end
          next if name.empty? || values.empty?
          {name, values}
        end
      rescue
        [] of Tuple(String, Array(String))
      end

      # List params (subnet_ids, vpc_ids, image_ids, owners,
      # executable_users) arrive either as the engine's comma-joined wire
      # form for a YAML list (parse_module_params' generic list branch -
      # Ansible's own check_type_list splits a coerced string on commas
      # the same way) or as a JSON list string (the whole-value literal
      # form dict/nested members take, and the form the specs feed); a
      # bare scalar is one element either way (Ansible's list type
      # coerces one, and roles write `subnet_ids: subnet-00112233`).
      def self.string_list(raw : String?) : Array(String)
        return [] of String if raw.nil? || raw.empty?
        parsed = begin
          JSON.parse(raw)
        rescue
          return raw.split(',').reject(&.empty?)
        end
        if list = parsed.as_a?
          list.compact_map do |entry|
            text = entry.as_s? || entry.to_s
            text.empty? ? nil : text
          end
        else
          text = parsed.as_s? || parsed.to_s
          text.empty? ? [] of String : [text]
        end
      rescue
        [] of String
      end

      # -- generic Describe-result shaping ---------------------------------

      # ansible's camel_dict_to_snake_dict, applied to XML element names.
      # Handles the acronym runs boto responses contain (DnsSupport,
      # Ipv6CidrBlock, EnaSupport) the same way Ansible's regexes do.
      def self.camel_to_snake(name : String) : String
        name.gsub(/([A-Z]+)([A-Z][a-z])/) { "#{$1}_#{$2}" }
          .gsub(/([a-z\d])([A-Z])/) { "#{$1}_#{$2}" }
          .downcase
      end

      # One EC2 XML response element -> the JSON::Any boto3 would have
      # returned and camel_dict_to_snake_dict would have shaped: leaf
      # elements become strings, `<item>`-repeated sets become arrays,
      # tagSet becomes the tags dict, everything else becomes an object
      # with camel_to_snake'd keys.
      def self.jsonify(node : KXML::Element) : JSON::Any
        if node.local_name == "tagSet"
          tags = Hash(String, JSON::Any).new
          Ec2Api.children(node, "item").each do |item|
            key = Ec2Api.text(item, "key")
            next if key.nil? || key.empty?
            tags[key] = JSON::Any.new(Ec2Api.text(item, "value") || "")
          end
          return JSON::Any.new(tags)
        end

        elements = node.elements
        # Leaf elements: EC2 serializes booleans as lowercase true/false
        # and boto3 parses them into real bools before Ansible's
        # camel_dict_to_snake_dict ever sees them, so the same leaf-text
        # coercion happens here. Empty set/list elements (<fooSet/>) are
        # empty LISTS in boto3, never empty strings - boto3's list
        # shape defaults to [].
        if elements.empty?
          return JSON::Any.new([] of JSON::Any) if node.local_name.ends_with?("Set")
          content = node.text_content.strip
          return JSON::Any.new(true) if content == "true"
          return JSON::Any.new(false) if content == "false"
          return JSON::Any.new(content)
        end
        if elements.all? { |child| child.local_name == "item" }
          return JSON::Any.new(elements.map { |item| jsonify(item) })
        end

        object = Hash(String, JSON::Any).new
        elements.each do |child|
          # The XML wire names differ from the boto3 keys the real
          # modules' camel_dict_to_snake_dict output carries: tagSet is
          # Tags in boto3 (and the module overwrites it with the tag
          # dict), the image item's blockDeviceMapping is
          # BlockDeviceMappings, the image item's imageState/
          # imageOwnerId drop their image prefix in boto3 (State/
          # ImageOwnerId -> state/owner_id), and the instance item's
          # instanceState is State in boto3 (state, the code/name dict
          # ec2_instance returns).
          key = case child.name
                when "tagSet"             then "tags"
                when "blockDeviceMapping" then "block_device_mappings"
                when "imageState"         then "state"
                when "imageOwnerId"       then "owner_id"
                when "instanceState"      then "state"
                  # The XML wire name for the image item's public flag is
                  # isPublic, but boto3's response key is Public (the XML
                  # differs from the boto3 model here) - Ansible's
                  # camel_dict_to_snake_dict output carries `public`.
                when "isPublic" then "public"
                else                 camel_to_snake(child.name)
                end
          value = jsonify(child)
          # The same wire-vs-boto3 gap hits numeric fields: boto3 parses
          # these into real integers before Ansible's shaping ever runs,
          # so a string like "4091" diverges from Ansible module output.
          numeric = value.as_s? &&
                    INTEGER_FIELDS.includes?(child.name) &&
                    value.as_s.matches?(/\A-?\d+\z/)
          object[key] = numeric ? JSON::Any.new(value.as_s.to_i64) : value
        end
        JSON::Any.new(object)
      end

      # EC2 wire fields that are integers in boto3's parsed response
      # (everything else that looks numeric - OwnerId, UserId strings -
      # stays a string, exactly like boto3).
      private INTEGER_FIELDS = ["availableIpAddressCount", "volumeSize"]

      # -- shared run helpers -----------------------------------------------

      private def self.numbered_params(values : Array(String), prefix : String) : Array(Tuple(String, String))
        values.each_with_index.map { |value, index| {"#{prefix}.#{index + 1}", value} }.to_a
      end

      private def self.bool_param(raw : String?) : Bool
        raw == "true" || raw == "True" || raw == "yes"
      end

      # Ansible modules' success result carries only `changed` plus the list
      # key - no msg (that's fail_json-only per the module protocol).
      private def self.result(key : String, entries : Array(JSON::Any)) : Krikri::PluginResult
        built = Krikri::PluginResult.new(changed: false, failed: false)
        built.extra[key] = JSON::Any.new(entries)
        built
      end

      # The Ansible modules always set `tags` (a tag-key -> value dict, {}
      # when there are none) even when the describe response carries no
      # tagSet at all.
      private def self.with_tags(item : JSON::Any) : JSON::Any
        if object = item.as_h?
          object["tags"] = JSON::Any.new(Hash(String, JSON::Any).new) unless object["tags"]?
        end
        item
      end

      # -- ec2_vpc_subnet_info -----------------------------------------------

      # ec2_vpc_subnet_info has NO except block around its describe call:
      # an SDK failure escapes main() as the wrapped AnsibleEC2Error and
      # the module's top-level handler rebuilds the result from it - the
      # "Task failed: Module failed: <str>" crash brief, with no SDK
      # version keys on that shape.
      def self.run_subnets(params : Hash(String, String), vars : Hash(String, JSON::Any)? = nil) : Krikri::PluginResult
        region = Ec2Api.resolve_region(params["region"]?, params["_module_name"]? || "ec2_vpc_subnet_info")
        credentials = Ec2Api.resolve_credentials?(params)
        endpoint = params["endpoint_url"]? || params["aws_endpoint_url"]?

        wire = numbered_params(string_list(params["subnet_ids"]?), "SubnetId") +
               Ec2Api.filter_params(parse_filters(params["filters"]?))
        root = Ec2Api.op("describe subnets") do
          Ec2Api.call(region, "DescribeSubnets", Ec2Api.to_form_params(wire), credentials, endpoint)
        end

        subnets = Ec2Api.items(root, "subnetSet").map do |item|
          subnet = with_tags(jsonify(item))
          if object = subnet.as_h?
            object["id"] = object["subnet_id"] if object["subnet_id"]?
          end
          subnet
        end
        result("subnets", subnets)
      rescue ex : Ec2Api::RegionError
        AwsErrors.plain_fail(ex.message.to_s)
      rescue ex : Ec2Api::Error
        PluginResult.module_crash(ex.fail.str)
      end

      # -- ec2_vpc_net_info ---------------------------------------------------

      # ec2_vpc_net_info renders each failure through fail_json_aws with a
      # message of its own - and fail_json_aws renders only the WRAPPED
      # failure's `.message` as except_msg, dropping the botocore text
      # under it: "Unable to describe VPCs ['vpc-...']: Failed to describe
      # vpcs" (the DescribeVpcs wrap), and the attribute call's failure
      # formats the whole VPC dict into its own prefix.
      def self.run_vpcs(params : Hash(String, String), vars : Hash(String, JSON::Any)? = nil) : Krikri::PluginResult
        module_name = params["_module_name"]? || "ec2_vpc_net_info"
        region = Ec2Api.resolve_region(params["region"]?, module_name)
        credentials = Ec2Api.resolve_credentials?(params)
        endpoint = params["endpoint_url"]? || params["aws_endpoint_url"]?

        vpc_ids = string_list(params["vpc_ids"]?)
        wire = numbered_params(vpc_ids, "VpcId") +
               Ec2Api.filter_params(parse_filters(params["filters"]?))
        root = begin
          Ec2Api.op("describe vpcs") do
            Ec2Api.call(region, "DescribeVpcs", Ec2Api.to_form_params(wire), credentials, endpoint)
          end
        rescue ex : Ec2Api::Error
          return AwsErrors.fail_json_aws(ex.fail, "Unable to describe VPCs #{python_list_repr(vpc_ids)}", vars)
        end

        vpcs = Ec2Api.items(root, "vpcSet").map do |item|
          vpc = with_tags(jsonify(item))
          next vpc unless object = vpc.as_h?
          vpc_id = object["vpc_id"]?.try(&.as_s?) || ""

          # Ansible describes the two DNS attributes per VPC and
          # only sets the keys when the attribute call succeeded. Its
          # failure renders fail_json_aws with the WHOLE VPC dict in the
          # prefix (`error_message.format(attribute, vpc)` - the vpc dict,
          # not its id, unlike the warning path one line above it).
          ["enableDnsSupport", "enableDnsHostnames"].each do |attribute|
            attr_params = [{"VpcId.1", vpc_id}, {"Attribute", attribute}]
            attr_root = begin
              Ec2Api.op("describe vpc attribute") do
                Ec2Api.call(region, "DescribeVpcAttribute", Ec2Api.to_form_params(attr_params), credentials, endpoint)
              end
            rescue ex : Ec2Api::Error
              return AwsErrors.fail_json_aws(ex.fail,
                "Unable to describe VPC attribute #{attribute} on VPC #{python_repr(raw_boto_dict(item))}", vars)
            end
            if wrapper = Ec2Api.child(attr_root, attribute)
              if value = Ec2Api.text(wrapper, "value")
                object[camel_to_snake(attribute)] = JSON::Any.new(value == "true")
              end
            end
          end

          object["id"] = object["vpc_id"] if object["vpc_id"]?
          vpc
        end
        result("vpcs", vpcs)
      rescue ex : Ec2Api::RegionError
        AwsErrors.plain_fail(ex.message.to_s)
      end

      # -- ec2_ami_info ---------------------------------------------------------

      # ec2_ami_info wraps every SDK failure in its own AmiInfoFailure -
      # whose constructor passes ITSELF to super().__init__, so str() on
      # it recurses forever and the module dies BEFORE it can print JSON:
      # the controller reports the whole run as a module-deserialization
      # failure (upstream bug, present in every release through 11.5.1).
      # #module_crash_result models that shape; its module_stderr cannot
      # be byte-stable (the traceback embeds per-run random payload/tmp
      # paths and the payload zip blob - two real runs disagree), which
      # is why this surface has no corpus case, only shape unit tests.
      # ec2_ami_info's AmiInfoFailure, raised where the module raises it.
      class AmiInfoCrash < Exception
        getter fail : AwsErrors::AwsFail

        def initialize(@fail : AwsErrors::AwsFail)
          super(@fail.str)
        end
      end

      def self.run_images(params : Hash(String, String), vars : Hash(String, JSON::Any)? = nil) : Krikri::PluginResult
        module_name = params["_module_name"]? || "ec2_ami_info"
        region = Ec2Api.resolve_region(params["region"]?, module_name)
        credentials = Ec2Api.resolve_credentials?(params)
        endpoint = params["endpoint_url"]? || params["aws_endpoint_url"]?

        filters = parse_filters(params["filters"]?)
        wire = numbered_params(string_list(params["image_ids"]?), "ImageId") +
               numbered_params(string_list(params["executable_users"]?), "ExecutableUser")

        # Ansible module's owner optimization: numeric account IDs become an
        # owner-id filter (much faster than the Owners param), "self"
        # must stay an Owners param (not a valid owner-alias filter), and
        # anything else becomes an owner-alias filter.
        owner_n = 0
        owner_param_n = 0
        string_list(params["owners"]?).each do |owner|
          case
          when owner.matches?(/\A\d+\z/)
            key = "owner-id"
            if existing = filters.find { |(name, _)| name == key }
              existing[1] << owner
            else
              filters << {key, [owner]}
            end
          when owner == "self"
            owner_param_n += 1
            wire << {"Owner.#{owner_param_n}", owner}
          else
            key = "owner-alias"
            if existing = filters.find { |(name, _)| name == key }
              existing[1] << owner
            else
              filters << {key, [owner]}
            end
          end
          owner_n += 1
        end

        wire += Ec2Api.filter_params(filters)
        root = begin
          Ec2Api.op("describe images") do
            Ec2Api.call(region, "DescribeImages", Ec2Api.to_form_params(wire), credentials, endpoint)
          end
        rescue ex : Ec2Api::Error
          raise AmiInfoCrash.new(ex.fail)
        end

        images = Ec2Api.items(root, "imagesSet").map { |item| with_tags(jsonify(item)) }

        if bool_param(params["describe_image_attributes"]?)
          images = images.map do |image|
            describe_launch_permissions(region, credentials, endpoint, image)
          end
        end

        # Ansible module sorts by creation_date (possibly missing).
        images = images.sort_by { |image| image["creation_date"]?.try(&.as_s?) || "" }
        result("images", images)
      rescue ex : Ec2Api::RegionError
        AwsErrors.plain_fail(ex.message.to_s)
      rescue ex : AmiInfoCrash
        ami_info_crash_result(ex.fail)
      end

      # The controller's module-deserialization failure over the module's
      # uncaught (str()-less) AmiInfoFailure: same shape
      # async_status.cr's deserialization_result models, rc 1 and the
      # empty module_stdout of a module that printed nothing before it
      # died. module_stderr carries the counterfeited traceback (see the
      # run_images comment for why its content can never match).
      def self.ami_info_crash_result(fail : AwsErrors::AwsFail) : PluginResult
        result = PluginResult.new(changed: false, failed: true,
          msg: "Module result deserialization failed: No start of json char found")
        result.extra["module_stderr"] = JSON::Any.new(ami_info_crash_traceback(fail))
        result.extra["module_stdout"] = JSON::Any.new("")
        result.extra["rc"] = JSON::Any.new(1)
        result.extra["_ansible_action_level"] = JSON::Any.new(true)
        result.extra["_ansible_error_detail"] = JSON::Any.new("Action failed: Module result deserialization failed: No start of json char found")
        result.extra["_ansible_error_cause"] = JSON::Any.new("Module result deserialization failed: No start of json char found See stdout/stderr for the returned output.")
        result.key_order = %w[changed failed msg module_stdout module_stderr rc]
        result
      end

      # The traceback the runaway str() recursion prints: the AmiInfoFailure
      # chain, then the handler that could not stringify it. Frame texts
      # and line numbers are the pinned release's (the payload is that
      # source); the random payload/tmp path segments are spelled the one
      # capture's way - they move between two real runs, so no recording
      # can pin them (see run_images).
      private def self.ami_info_crash_traceback(fail : AwsErrors::AwsFail) : String
        payload = "/tmp/ansible_amazon.aws.ec2_ami_info_payload_7h3nd28x/ansible_amazon.aws.ec2_ami_info_payload.zip"
        staged = "/root/.ansible/tmp/ansible-tmp-1763640000.0-1-255327332724627/AnsiballZ_ec2_ami_info.py"
        <<-TB
          Traceback (most recent call last):
            File "#{payload}/ansible_collections/amazon/aws/plugins/modules/ec2_ami_info.py", line 262, in get_images
              images = describe_images(ec2_client, **request_args)
            File "#{payload}/ansible_collections/amazon/aws/plugins/module_utils/errors.py", line 71, in handler
              raise cls._CUSTOM_EXCEPTION(message=f"Failed to {description}", exception=e) from e
          ansible_collections.amazon.aws.plugins.module_utils.ec2.AnsibleEC2Error: #{fail.str}

          During handling of the above exception, another exception occurred:

          Traceback (most recent call last):
            File "#{payload}/ansible_collections/amazon/aws/plugins/modules/ec2_ami_info.py", line 264, in get_images
              raise AmiInfoFailure(e, "error describing images")
          AmiInfoFailure: <exception str() failed>

          During handling of the above exception, another exception occurred:

          Traceback (most recent call last):
            File "#{staged}", line 266, in <module>
              _ansiballz_main(
            File "#{payload}/ansible/module_utils/_internal/_errors.py", line 54, in _get_msg
              return str(exception).strip()
          RecursionError: maximum recursion depth exceeded while getting the str of an object
          TB
      end

      # launchPermission attribute call per image when
      # describe_image_attributes is set. Describing launch permissions
      # of images owned by others is not permitted and Ansible
      # treats that as non-fatal - any attribute-call failure here just
      # leaves the image without launch_permissions rather than failing
      # the whole read-only lookup.
      private def self.describe_launch_permissions(region : String, credentials : Ec2Api::Credentials?, endpoint : String?, image : JSON::Any) : JSON::Any
        image_id = image["image_id"]?.try(&.as_s?) || ""
        unless image_id.empty?
          params = [{"ImageId.1", image_id}, {"Attribute", "launchPermission"}]
          root = begin
            Ec2Api.call(region, "DescribeImageAttribute", Ec2Api.to_form_params(params), credentials, endpoint)
          rescue ex : Ec2Api::Error
            # Real swallows only AuthFailure here (images owned by others)
            # and raises AmiInfoFailure for anything else - which is the
            # same str()-less crash as the describe path.
            raise ex if api_error_code_of(ex) == "AuthFailure"
            raise AmiInfoCrash.new(ex.fail)
          end
          if object = image.as_h?
            if permission_set = Ec2Api.child(root, "launchPermissionSet")
              permissions = Ec2Api.children(permission_set, "item").map { |item| jsonify(item) }
              object["launch_permissions"] = JSON::Any.new(permissions)
            end
          end
        end
        image
      rescue Ec2Api::Error
        image
      end

      # The <Code> the wrapped API failure carried, when it was one.
      private def self.api_error_code_of(ex : Ec2Api::Error) : String
        text = ex.fail.inner.try(&.text) || ex.fail.text || ""
        text.includes?("An error occurred (") ? text.split("(", 2)[1].split(")", 2)[0] : ""
      end

      # -- rendering helpers for real's f-string/!r message prefixes -----

      # Python's list repr, the way `f"Unable to describe VPCs {vpc_ids}"`
      # renders the module param.
      def self.python_list_repr(values : Array(String)) : String
        "[#{values.map { |value| "'#{value}'" }.join(", ")}]"
      end

      # Python's repr() over a raw boto3 response dict - strings single-
      # quoted, True/False/None bare, dicts and lists nested - for the
      # `error_message.format(attribute, vpc)` prefix.
      def self.python_repr(value : JSON::Any) : String
        case raw = value.raw
        when Hash  then "{#{raw.map { |key, entry| "'#{key}': #{python_repr(entry)}" }.join(", ")}}"
        when Array then "[#{raw.map { |entry| python_repr(entry) }.join(", ")}]"
        when Bool  then raw ? "True" : "False"
        when Nil   then "None"
        else            value.as_s? ? "'#{value.as_s}'" : value.to_s
        end
      end

      # The raw boto3 response item (camelCase keys, Tags as the boto3
      # list-of-dicts) the attribute-failure message formats - jsonify'ss
      # snake-cased view is not what real prints there.
      private def self.raw_boto_dict(node : KXML::Element) : JSON::Any
        elements = node.elements
        if elements.empty?
          content = node.text_content.strip
          return JSON::Any.new(true) if content == "true"
          return JSON::Any.new(false) if content == "false"
          return JSON::Any.new(content)
        end
        if elements.all? { |child| child.local_name == "item" }
          return JSON::Any.new(elements.map { |item| raw_boto_dict(item) })
        end
        object = Hash(String, JSON::Any).new
        elements.each do |child|
          key = case child.name
                when "tagSet"             then "Tags"
                when "blockDeviceMapping" then "BlockDeviceMappings"
                when "imageState"         then "State"
                when "imageOwnerId"       then "ImageOwnerId"
                when "instanceState"      then "State"
                when "isPublic"           then "Public"
                else                           child.name
                end
          object[key] = raw_boto_dict(child)
        end
        JSON::Any.new(object)
      end
    end
  end
end
