require "yaml"
require "json"
require "krikri-xml"
require "http/client"
require "uri"
require "./plugin_helpers/tls_backend"
require "krikri-aws-signer"
require "./vault"
require "./host"
require "./conditional_evaluator"
require "./variable_substitutor/expression_evaluator"
require "./python_inventory_runner"
require "./yaml_source_map"
require "./task_executor/error_block"
require "./task_executor/result_display"

module Krikri
  # YAML-defined inventory plugins (`plugin: <name>` at the top level of an
  # inventory YAML file), the format Ansible uses for both its built-in
  # sources (`host_list`, `constructed`, `ini`, `yaml`) and collection
  # plugins (`amazon.aws.aws_ec2`).
  #
  # Detection is by the top-level `plugin` key, same as Ansible. The
  # collection prefix is stripped ("amazon.aws.aws_ec2" dispatches on
  # "aws_ec2"), so a plugin from any collection whose final segment matches
  # a supported name is handled here.
  #
  # aws_ec2 talks to the real EC2 API with SigV4-signed HTTP (via
  # krikri-aws-signer) rather than shelling out to the `aws` CLI: Ansible
  # only needs boto3 on the controller, and this needs nothing but the two
  # credential environment variables. The DescribeInstances response is
  # parsed from XML and mapped to hosts, then run through the same
  # constructed-style option machinery (compose/keyed_groups/groups/filters)
  # that the aws_ec2 plugin is itself built on in Ansible - which is
  # also what the standalone `constructed` plugin uses.
  class InventoryPlugins
    # The plugin name a YAML inventory document dispatches on, with any
    # collection prefix stripped; nil when the document is not a plugin
    # source (no top-level `plugin` key).
    def self.plugin_name(doc : YAML::Any) : String?
      hash = doc.as_h? || return nil
      plugin = hash["plugin"]?.try(&.as_s?) || return nil
      plugin.split(".").last
    end

    def self.parse_plugin(path : String, doc : YAML::Any, name : String, existing : Inventory? = nil, playbook_dir : String? = nil) : Inventory
      case name
      when "host_list"
        parse_host_list_plugin(doc, path)
      when "ini"
        InventoryParser.parse_ini(path)
      when "yaml"
        # Reached only through `plugin: yaml`, which real's yaml plugin
        # rejects as plugin configuration - the parse below raises that.
        InventoryParser.parse_yaml(path)
      when "script"
        InventoryParser.parse_dynamic(path)
      when "constructed"
        apply_constructed_options(existing || Inventory.new, doc, path)
      when "aws_ec2"
        parse_aws_ec2(path, doc)
      else
        # Anything else is a CUSTOM plugin: Ansible's `auto` plugin hands
        # the source to whatever plugin file declares that name, so a
        # real `inventory_plugins/<name>.py` must run rather than the
        # whole source being rejected.
        #
        # Unavailable (no plugin file declares the name) is left for the
        # caller to word: real's auto plugin reports that as `inventory
        # config '<source>' specifies unknown plugin '<name>'`, so a
        # krikri-only "not supported" list here would diverge (issue
        # #2802).
        PythonInventoryRunner.parse(name, path, playbook_dir)
      end
    end

    # `plugin: host_list` - a literal list of hosts, comma-separated string
    # or YAML array. No entry is range-expanded: real's host_list plugin
    # parses each one with allow_ranges=False and keeps a bracketed entry
    # as a literal host name (issue #2718).
    private def self.parse_host_list_plugin(doc : YAML::Any, path : String) : Inventory
      inventory = Inventory.new

      entries = if raw = doc["hosts"]?
                  if str = raw.as_s?
                    str.split(',')
                  elsif arr = raw.as_a?
                    arr.compact_map(&.as_s?)
                  else
                    [] of String
                  end
                else
                  [] of String
                end

      entries.each do |entry|
        entry = entry.strip
        next if entry.empty?

        host = Host.new(entry)
        # The hosts came from the YAML source file, not from a host-list
        # string, so real stamps that file as their inventory_file
        # (issue #2792).
        host.inventory_source = File.expand_path(path)
        inventory.add_host(host)
        inventory.get_or_create_group("all").add_host(host)
        inventory.get_or_create_group("ungrouped").add_host(host)
      end

      inventory
    end

    # `plugin: aws_ec2` - query the EC2 API for instances and turn each
    # into an inventory host. Credentials and region come from the plugin
    # options or the standard AWS environment variables.
    private def self.parse_aws_ec2(path : String, doc : YAML::Any) : Inventory
      regions = ec2_regions(doc)
      access_key = ENV["AWS_ACCESS_KEY_ID"]? || ENV["AWS_ACCESS_KEY"]?
      secret_key = ENV["AWS_SECRET_ACCESS_KEY"]? || ENV["AWS_SECRET_KEY"]?
      unless access_key && secret_key
        raise "aws_ec2 inventory '#{path}': AWS credentials not found (set AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY)"
      end
      session_token = ENV["AWS_SESSION_TOKEN"]? || ENV["AWS_SECURITY_TOKEN"]?

      inventory = Inventory.new
      regions.each do |region|
        xml = ec2_describe_instances(region, doc, access_key, secret_key, session_token)
        build_aws_ec2_hosts(inventory, xml, doc, region, path)
      end

      apply_constructed_options(inventory, doc, path)
      inventory
    end

    private def self.ec2_regions(doc : YAML::Any) : Array(String)
      if raw = doc["regions"]?
        regions = raw.as_a?.try(&.map(&.as_s)) || [raw.as_s]
        return regions.reject(&.empty?)
      end

      region = ENV["AWS_REGION"]? || ENV["AWS_DEFAULT_REGION"]?
      raise "aws_ec2 inventory: no region specified (set the regions: option, AWS_REGION, or AWS_DEFAULT_REGION)" unless region
      [region]
    end

    # One signed DescribeInstances call per region. Filters from the
    # plugin options are passed through in boto3 form ("tag:Name=web")
    # as Filter.N.Name/Filter.N.Value.M query parameters.
    private def self.ec2_describe_instances(region : String, doc : YAML::Any, access_key : String, secret_key : String, session_token : String?) : String
      params = URI::Params.build do |form|
        form.add("Action", "DescribeInstances")
        form.add("Version", "2016-11-15")
        if filters = doc["filters"]?.try(&.as_a?)
          filter_number = 0
          filters.each do |filter|
            next unless expression = filter.as_s?
            name, _, values = expression.partition('=')
            filter_number += 1
            form.add("Filter.#{filter_number}.Name", name)
            values.split(',').each_with_index do |value, value_number|
              form.add("Filter.#{filter_number}.Value.#{value_number + 1}", value.strip)
            end
          end
        end
      end

      host = "ec2.#{region}.amazonaws.com"
      request = HTTP::Request.new("POST", "/", HTTP::Headers{
        "Host"         => host,
        "Content-Type" => "application/x-www-form-urlencoded",
      }, params.to_s)

      signer = KrikriAwsSigner::Signer.new("ec2", region, access_key, secret_key, session_token)
      signer.sign(request)

      response = TLSBackend.tls_client(host).exec(request)
      unless response.status.success?
        raise "aws_ec2 inventory: DescribeInstances in #{region} failed: HTTP #{response.status.code}: #{response.body[0, 500]}"
      end

      response.body
    end

    # Build hosts from a DescribeInstances XML response. Split out from
    # parse_aws_ec2 so specs can exercise the mapping without network.
    def self.build_aws_ec2_hosts(inventory : Inventory, xml : String, options : YAML::Any, region : String, source : String? = nil) : Nil
      root = KXML.parse(xml).root
      return unless root

      hostnames = if raw = options["hostnames"]?
                    raw.as_a?.try(&.map(&.as_s)) || [raw.as_s]
                  else
                    ["ip-address", "private-ip-address", "instance-id"]
                  end

      each_instance(root) do |instance, instance_region|
        next if terminated?(instance)

        fields, tags = instance_fields(instance, instance_region)
        next unless hostname = resolve_hostname(fields, tags, hostnames)

        host = Host.new(hostname)
        # Real stamps the plugin's YAML source file, not the generated
        # hosts, as inventory_file (issue #2792).
        host.inventory_source = File.expand_path(source) if source
        host.vars["ansible_host"] = JSON::Any.new(hostname)
        tags.each do |tag_key, tag_value|
          # Both flat spellings real roles reach for, plus the tags dict.
          host.vars["tag.#{tag_key}"] = JSON::Any.new(tag_value)
          host.vars["tag:#{tag_key}"] = JSON::Any.new(tag_value)
        end
        host.vars["tags"] = JSON::Any.new(tags.map { |k, v| {k, JSON::Any.new(v)} }.to_h)
        fields.each do |key, value|
          host.vars[key] = JSON::Any.new(value)
        end

        inventory.add_host(host)
        inventory.get_or_create_group("all").add_host(host)
      end
    end

    private def self.terminated?(instance : KXML::Element) : Bool
      state = child(instance, "instanceState").try { |state_node| child(state_node, "name").try(&.text_content) }
      state == "terminated" || state == "shutting-down"
    end

    private def self.each_instance(root : KXML::Element, & : KXML::Element, String -> Nil) : Nil
      reservations = child(root, "reservationSet") || return
      reservations.elements.select { |node| node.local_name == "item" }.each do |reservation|
        instances = child(reservation, "instancesSet") || next
        instances.elements.select { |node| node.local_name == "item" }.each do |instance|
          zone = child(instance, "placement").try { |placement| child(placement, "availabilityZone").try(&.text_content) }
          instance_region = zone ? zone.rchop : ""
          yield instance, instance_region
        end
      end
    end

    # The flat host-var subset real aws_ec2 sets, derived from one
    # <item> instance element: scalar fields plus the instance's tags.
    private def self.instance_fields(instance : KXML::Element, region : String) : Tuple(Hash(String, String), Hash(String, String))
      fields = Hash(String, String).new

      scalars = {
        "instance_id"        => "instanceId",
        "instance_type"      => "instanceType",
        "public_ip_address"  => "ipAddress",
        "private_ip_address" => "privateIpAddress",
        "public_dns_name"    => "dnsName",
        "private_dns_name"   => "privateDnsName",
        "architecture"       => "architecture",
        "subnet_id"          => "subnetId",
        "vpc_id"             => "vpcId",
      }
      scalars.each do |var_name, xml_name|
        value = child(instance, xml_name).try(&.text_content)
        next if value.nil? || value.empty?
        fields[var_name] = value
      end

      state = child(instance, "instanceState").try { |state_node| child(state_node, "name").try(&.text_content) }
      fields["state"] = state if state

      fields["region"] = region unless region.empty?

      tags = Hash(String, String).new
      if tag_set = child(instance, "tagSet")
        tag_set.elements.select { |node| node.local_name == "item" }.each do |item|
          key = child(item, "key").try(&.text_content)
          value = child(item, "value").try(&.text_content)
          next if key.nil? || key.empty?
          tags[key] = value || ""
        end
      end

      {fields, tags}
    end

    # Resolve the host name from the `hostnames` option list: the first
    # entry that produces a value wins. Types: dns-name, private-dns-name,
    # ip-address, private-ip-address, instance-id, tag:<Key> (or tag.<Key>).
    private def self.resolve_hostname(fields : Hash(String, String), tags : Hash(String, String), hostnames : Array(String)) : String?
      hostnames.each do |entry|
        value = case entry
                when "dns-name"           then fields["public_dns_name"]?
                when "private-dns-name"   then fields["private_dns_name"]?
                when "ip-address"         then fields["public_ip_address"]?
                when "private-ip-address" then fields["private_ip_address"]?
                when "instance-id"        then fields["instance_id"]?
                else
                  tag_key = entry.lchop("tag:").lchop("tag.")
                  tags[tag_key]?
                end
        next if value.nil? || (value.is_a?(String) && value.empty?)
        return value
      end
      nil
    end

    # Raised where real's Constructable raises: a compose/groups/
    # keyed_groups expression that could not be evaluated (which `strict`
    # turns into a source failure) and the always-fatal entry-shape errors.
    class ConstructedError < Exception
    end

    # real's constructed.parse wraps EVERY failure - its own strict errors
    # included - in AnsibleParserError("Failed to parse <path>.") with the
    # original exception as its cause (plugins/inventory/constructed.py),
    # which is why the per-plugin warning block for such a source carries
    # a second "<<< caused by >>>" level naming the expression error.
    class ConstructedParseError < Exception
      getter cause_message : String

      def initialize(source : String, @cause_message : String)
        super("Failed to parse '#{source}'.")
      end
    end

    # The constructed-style option machinery shared by the `constructed`
    # plugin and aws_ec2: compose, groups, keyed_groups (gated by filters),
    # applied to every host already in *inventory*.
    #
    # The order is real Constructable's own (constructed.parse): compose
    # first, re-read host vars, then groups, then keyed_groups. Compose
    # used to run last, so every compose: result was invisible to the
    # groups/keyed_groups that reference it - a documented pattern.
    #
    # `strict: false` (the default) skips the var/host an expression
    # failed on; `strict: true` must fail the whole source instead, which
    # is why every failure path below raises rather than swallowing.
    #
    # *path* is the source file, used only to label the delimiters
    # deprecation a templated `groups:` clause raises (its Origin is the
    # clause's own YAML value token, like real's).
    def self.apply_constructed_options(inventory : Inventory, doc : YAML::Any, path : String? = nil) : Inventory
      options = doc.as_h?
      return inventory unless options

      strict = constructed_strict?(options["strict"]?)

      kept = constructed_filters(inventory, options["filters"]?)

      options["compose"]?.try do |compose|
        apply_compose(inventory, kept, compose, strict)
      end

      # real hands `groups:` and `keyed_groups:` one hostvars snapshot per
      # host, taken after compose and never refetched (constructed.parse
      # passes fetch_hostvars=False), so neither block sees a group the
      # other creates for the host - not even through `group_names`. Taking
      # the one snapshot here keeps that: krikri's loops are group-major,
      # where real's are host-major.
      views = if options["groups"]? || options["keyed_groups"]?
                kept.to_h { |host| {host, constructed_expression_vars(inventory, host)} }
              else
                {} of Host => Hash(String, JSON::Any)
              end

      options["groups"]?.try do |groups|
        apply_constructed_groups(inventory, kept, groups, strict, path, views)
      end

      options["keyed_groups"]?.try do |keyed_groups|
        leading = options["leading_separator"]?
        leading_value = leading.try(&.as_s?) || leading.try(&.as_bool?)
        apply_keyed_groups(inventory, kept, keyed_groups, leading_value != false, strict, views)
      end

      inventory
    end

    # The variables one constructed expression is evaluated against: real's
    # Constructable.get_all_host_vars ends in Host#get_vars, which 2.21.6
    # defines as `combine_vars(self.vars, self.get_magic_vars())`. So
    # `compose: {me: inventory_hostname}` works, and the three magic keys
    # outrank an inventory var of the same name - an inventory line setting
    # `inventory_hostname=override` still makes the expression see the
    # host's real name (live-verified vs 2.21.6, issue #2825).
    #
    # Nothing else magic exists at constructed time: `groups`,
    # `playbook_dir` and a synthesised `ansible_host` are undefined there,
    # so those must not be invented. inventory_file/inventory_dir are the
    # exception - add_host (inventory/data.py) writes them onto every host
    # it creates, from the FIRST source that declared it, so they behave
    # like ordinary host vars and lose to an inventory var of the same
    # name.
    private def self.constructed_expression_vars(inventory : Inventory, host : Host) : Hash(String, JSON::Any)
      view = host.vars.dup
      view["inventory_hostname"] = JSON::Any.new(host.name)
      view["inventory_hostname_short"] = JSON::Any.new(host.name.split('.').first)
      view["group_names"] = JSON::Any.new(inventory.groups_for(host.name).map { |name| JSON::Any.new(name) })
      source = host.inventory_source
      # ansible's basedir(): a file source yields its parent, a source that
      # is no file at all (a host-list string) has none, which
      # to_text(None) turns into the literal string "None", and a host
      # whose source was never recorded carries None itself.
      directory = if source.nil?
                    nil
                  elsif File.directory?(source)
                    source
                  elsif File.file?(source)
                    File.dirname(source)
                  else
                    "None"
                  end
      unless view.has_key?("inventory_file")
        view["inventory_file"] = source ? JSON::Any.new(source) : JSON::Any.new(nil)
      end
      unless view.has_key?("inventory_dir")
        view["inventory_dir"] = directory ? JSON::Any.new(directory) : JSON::Any.new(nil)
      end
      view
    end

    # `strict` defaults to false: real assumes a failed expression only
    # means the vars were missing, and skips that host/var.
    private def self.constructed_strict?(raw : YAML::Any?) : Bool
      constructed_bool?(raw)
    end

    # Real's convert_bool.boolean(strict=False): YAML bools, 0/1 integers
    # and floats, and the full string word list; unknown values are false.
    # An unset option is false, `use_vars_plugins`'s documented default.
    private def self.constructed_bool?(raw : YAML::Any?) : Bool
      return false unless raw
      case value = raw.raw
      when Bool    then value
      when Int64   then value == 1
      when Float64 then value == 1.0
      when String  then %w[y yes on 1 true t].includes?(value.strip.downcase)
      else              false
      end
    end

    # `use_vars_plugins: true` makes real's constructed plugin re-run the
    # enabled vars plugins (host_group_vars reads host_vars/ and
    # group_vars/) against every inventory source processed before the
    # constructed file, so compose/groups/keyed_groups can read those files
    # (issue #2811). The default false deliberately does not, which is why
    # the constructed expression view gets those files only here and never
    # from the parse-time group_vars/host_vars pass.
    def self.constructed_use_vars_plugins?(doc : YAML::Any) : Bool
      constructed_bool?(doc["use_vars_plugins"]?)
    end

    # `filters`: every entry ("key=value", bare "key" existence check,
    # "*" always-match, "!..." negation) must pass (AND). Non-matching
    # hosts stay in the inventory but get no keyed_groups/compose/groups
    # applied - matches real constructed, whose filters only gate its own
    # transformations.
    private def self.constructed_filters(inventory : Inventory, filters : YAML::Any?) : Array(Host)
      hosts = inventory.hosts.values
      return hosts unless filters

      entries = filters.as_a?.try(&.map(&.as_s)) || [filters.as_s]
      hosts.select do |host|
        entries.all? do |entry|
          entry = entry.strip
          negated = entry.starts_with?('!')
          entry = entry[1..].strip if negated

          matched = if entry == "*"
                      true
                    else
                      name, _, value = entry.partition('=')
                      if name.empty?
                        true
                      elsif value.empty?
                        !resolve_var_path(host.vars, name).nil?
                      else
                        resolve_var_path(host.vars, name).try(&.as_s?) == value
                      end
                    end
          negated ? !matched : matched
        end
      end
    end

    # `groups`: map of group name to a condition. Real's
    # _add_host_to_composed_groups hands the entry to evaluate_conditional
    # unchanged, so a bare YAML boolean IS the condition's result and
    # anything else goes through the conditional rules below; a condition
    # referencing an undefined variable is false under the default
    # strict: false and fails the source under strict: true.
    #
    # *views* holds the per-host expression view (magic variables included,
    # issue #2825); a host absent from it gets the same view built on demand.
    private def self.apply_constructed_groups(inventory : Inventory, hosts : Array(Host), groups : YAML::Any, strict : Bool, path : String?,
                                              views : Hash(Host, Hash(String, JSON::Any))) : Nil
      return unless group_hash = groups.as_h?
      # Only needed to Origin the delimiters deprecation of a templated
      # clause; a source that cannot be scanned prints no block rather than
      # guessing a position.
      source_map = path.try do |file|
        begin
          YamlSourceMap.scan(File.read(file))
        rescue
          nil
        end
      end
      group_hash.each do |group_name, conditional|
        group_name = group_name.to_s

        hosts.each do |host|
          vars = views.fetch(host) { constructed_expression_vars(inventory, host) }
          matched = begin
            constructed_group_condition(conditional, vars, strict, path, source_map, group_name)
          rescue ex : ConstructedError
            # real's own message is the conditional rejection itself; its
            # "Error while evaluating conditional" wrapper only covers a
            # template that failed to render.
            raise ConstructedError.new("Could not add host #{host.name} to group #{group_name}: #{ex.message}") if strict
            false
          rescue ex
            if strict
              detail = ConditionalEvaluator.conditional_failure_detail(ex, conditional.as_s? || "")
              raise ConstructedError.new(
                "Could not add host #{host.name} to group #{group_name}: #{detail}")
            end
            false
          end
          inventory.get_or_create_group(group_name).add_host(host) if matched
        end
      end
    end

    # One `groups` entry through real's evaluate_conditional. The entry is
    # NOT normalized first (issue #2823): ansible-core 2.21.6 returns a
    # bare YAML boolean as the condition's own result, rejects null as an
    # empty conditional, and refuses every other non-string with
    # "Conditional expressions must be strings." - a LIST is refused too,
    # where older ansible expanded one per item (live-verified vs 2.21.6:
    # `groups: {made: [true]}` and a list holding a condition string both
    # fail the source under strict: true and group nobody under
    # strict: false).
    #
    # A string goes through the shapes this plugin must never render away
    # (issue #2807): an empty clause, a condition whose delimiters span the
    # WHOLE value (real renders it, then refuses the untrusted rendered
    # string as an expression), and delimiters anywhere else (real compiles
    # the raw text as a Jinja expression, so it is a syntax error). A
    # one-span `{{ ... }}` clause is templated first (issue #2812), so a
    # rendered STRING is re-evaluated as an expression while a native value
    # is the verdict itself (and deprecates the delimiters). The expression
    # runs against *vars*, the host's view with the magic variables
    # (issue #2825).
    private def self.constructed_group_condition(conditional : YAML::Any, vars : Hash(String, JSON::Any),
                                                 strict : Bool, path : String?, source_map : YamlSourceMap?,
                                                 group_name : String) : Bool
      raw = conditional.raw
      return raw if raw.is_a?(Bool)
      # nil is real's empty-conditional case; a list, dict, number or
      # datetime is the non-string one.
      unless condition = raw.as?(String)
        message = raw.nil? ? ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE : ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE
        raise ConstructedError.new(message)
      end
      if ConditionalEvaluator.empty_conditional?(condition)
        raise ConstructedError.new(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE)
      end
      if ConditionalEvaluator.all_template_conditional?(condition.strip)
        return ConditionalEvaluator.evaluate_all_template(condition, vars, raise_undefined: strict) do
          emit_constructed_group_delimiters_deprecation(path, source_map, group_name)
        end
      end
      # Shapes real refuses without rendering anything (issue #2807): the
      # delimiters span the whole value (the rendered string is then an
      # untrusted expression) or sit anywhere else (a raw-text compile).
      if ConditionalEvaluator.multi_span_template_conditional?(condition)
        raise ConstructedError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
      end
      if message = ConditionalEvaluator.template_delimiter_error(condition)
        raise ConstructedError.new(message)
      end
      ConditionalEvaluator.evaluate(condition, vars, raise_undefined: strict)
    end

    # ansible-core's conditional-as-template deprecation for a `groups:`
    # clause rendered to a NON-string value (a string result is the
    # `{{ cexpr }}` indirection and warns for nothing), Origin'd at the
    # clause's own YAML value token. `groups/<key>` is the source map's path
    # for that token, so the label matches real's `file:line:column` and the
    # excerpt beneath it. Deduped by full block text, like every other
    # Display deprecation: a clause evaluated per host prints once, while
    # two sources naming the same clause each print their own.
    @@constructed_group_delimiters_deprecations = Set(String).new

    private def self.emit_constructed_group_delimiters_deprecation(path : String?, source_map : YamlSourceMap?, group_name : String) : Nil
      return unless path
      return unless pos = source_map.try(&.at?("groups/#{group_name}"))
      origin = ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])
      # The caret line's own newline plus the footer this deprecation ends
      # with: both survive the chomp/split below as the one blank line real
      # prints after the block.
      text = ConditionalEvaluator::DELIMITERS_DEPRECATION_HEADER + origin + "\n\n"
      ResultDisplay.emit_or_defer_deprecation(
        @@constructed_group_delimiters_deprecations, text, text.chomp.split('\n'))
    end

    # One `keyed_groups` entry with its options already defaulted.
    record KeyedGroupSpec,
      key_expr : String?,
      prefix : String,
      separator : String,
      default_value : String?,
      trailing_separator : Bool?,
      parent_raw : String?

    # `keyed_groups`: one group per distinct rendered key value, named
    # "<prefix><separator><value>" (dashes etc. sanitized to underscores).
    # The shapes are real Constructable's own: a scalar is used verbatim, a
    # list makes one group per element, and a MAPPING makes one group per
    # "<name><separator><value>" pair - naming groups after the keys alone
    # collapses two different values of the same key into one group.
    #
    # An empty value ('' or None) takes `default_value` when the entry
    # sets one, or drops the separator under `trailing_separator: false`,
    # and `parent_group` becomes the parent of every group the entry
    # creates.
    private def self.apply_keyed_groups(inventory : Inventory, hosts : Array(Host), keyed_groups : YAML::Any, leading_separator : Bool, strict : Bool,
                                        views : Hash(Host, Hash(String, JSON::Any))) : Nil
      return unless list = keyed_groups.as_a?

      list.each do |entry|
        config = entry.as_h?
        raise ConstructedError.new("Invalid keyed group entry, it must be a dictionary: #{entry} ") unless config

        spec = KeyedGroupSpec.new(
          key_expr: config["key"]?.try(&.as_s?),
          prefix: config["prefix"]?.try(&.as_s?) || "",
          separator: config["separator"]?.try(&.as_s?) || "_",
          default_value: config["default_value"]?.try { |raw| constructed_option_text(raw) },
          trailing_separator: config["trailing_separator"]?.try(&.as_bool?),
          parent_raw: config["parent_group"]?.try { |raw| raw.as_s? || raw.to_s },
        )
        hosts.each do |host|
          apply_keyed_group(inventory, host, views.fetch(host) { constructed_expression_vars(inventory, host) }, spec, leading_separator, strict)
        end
      end
    end

    # One `keyed_groups` entry against one host. A failing key fails the
    # source under strict: true and skips the host otherwise; the
    # default_value/trailing_separator conflict is fatal either way.
    private def self.apply_keyed_group(inventory : Inventory, host : Host, vars : Hash(String, JSON::Any), spec : KeyedGroupSpec, leading_separator : Bool, strict : Bool) : Nil
      resolved = keyed_group_host_key(host, vars, spec, strict)
      return unless resolved

      applied, parent_name = keyed_group_parent_for(host, vars, resolved[:key], spec, strict)
      return unless applied

      add_keyed_group_members(inventory, host, resolved[:key], spec, leading_separator, resolved[:use_default], parent_name)
    end

    # The key one entry yields for *host*, or nil when the host must be
    # skipped: real's `if key or use_default`, plus the strict-only "no key
    # or key resulted empty" failure.
    private def self.keyed_group_host_key(host : Host, vars : Hash(String, JSON::Any), spec : KeyedGroupSpec, strict : Bool) : {key: JSON::Any?, use_default: Bool}?
      key = begin
        keyed_group_key(vars, spec.key_expr)
      rescue ex : ConstructedError
        if strict
          raise ConstructedError.new("Could not generate group for host #{host.name} from #{spec.key_expr} entry: #{ex.message}")
        end
        return nil
      end

      if !spec.trailing_separator.nil? && !spec.default_value.nil?
        raise ConstructedError.new("parameters are mutually exclusive for keyed groups: default_value|trailing_separator")
      end

      use_default = !spec.default_value.nil? && keyed_group_default_key?(key)
      return {key: key, use_default: use_default} if key_truthy?(key) || use_default

      # An empty list or mapping is a valid construction that simply
      # yields no groups; any other empty key is an error under strict.
      if strict && !empty_keyed_group_container?(key)
        raise ConstructedError.new("No key or key resulted empty for #{spec.key_expr} in host #{host.name}, invalid entry")
      end
      nil
    end

    # The entry's parent group for *host*, or false when a failed template
    # means the host is skipped under strict: false.
    private def self.keyed_group_parent_for(host : Host, vars : Hash(String, JSON::Any), key : JSON::Any?, spec : KeyedGroupSpec, strict : Bool) : {Bool, String?}
      {true, keyed_group_parent_name(vars, spec.parent_raw)}
    rescue ex : ConstructedError
      if strict
        raise ConstructedError.new(
          "Could not generate parent group '#{spec.parent_raw}' for group '#{constructed_key_text(key)}': #{ex.message}")
      end
      {false, nil}
    end

    private def self.add_keyed_group_members(inventory : Inventory, host : Host, key : JSON::Any?, spec : KeyedGroupSpec, leading_separator : Bool, use_default : Bool, parent_name : String?) : Nil
      group_separator = !leading_separator && spec.prefix.empty? ? "" : spec.separator
      keyed_group_names(key, spec, use_default).each do |bare_name|
        group_name = sanitize_group_name("#{spec.prefix}#{group_separator}#{bare_name}")
        inventory.get_or_create_group(group_name).add_host(host)
        inventory.get_or_create_group(sanitize_group_name(parent_name)).add_child(group_name) if parent_name
      end
    end

    # The raw value one keyed_group `key` yields for *host*. Real templates
    # the expression with native types, so a reference to a dict stays a
    # dict. A failed or undefined expression raises (real's Jinja raises
    # there too); `strict` decides whether the source fails or the entry is
    # skipped for that host.
    private def self.keyed_group_key(vars : Hash(String, JSON::Any), key_expr : String?) : JSON::Any?
      return nil unless key_expr
      # Real evaluates the key as a bare Jinja expression (_compose), so a
      # `{{ ... }}` wrapper is the delimiter syntax error, never a template
      # to render (issue #2807).
      if message = ConditionalEvaluator.expression_template_delimiter_error(key_expr)
        raise ConstructedError.new(message)
      end
      if found = resolve_var_path(vars, key_expr)
        return found
      end

      rendered = begin
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_or_undefined(key_expr)
      rescue
        raise ConstructedError.new(undefined_expression_message(key_expr))
      end
      # The String-returning #evaluate collapses an undefined reference to
      # its "undefined" sentinel; #evaluate_or_undefined keeps a genuine
      # "undefined"-string value distinct from a miss.
      raise ConstructedError.new(undefined_expression_message(key_expr)) if rendered.is_a?(VariableSubstitutor::Undefined)
      JSON::Any.new(rendered)
    end

    # The bare group names one evaluated key yields, in real's expansion
    # order: scalar -> itself, list -> one per element, mapping ->
    # "<name><separator><value>" per pair.
    private def self.keyed_group_names(key : JSON::Any?, spec : KeyedGroupSpec, use_default : Bool) : Array(String)
      if use_default && (default_name = spec.default_value)
        return [default_name]
      end

      raw_key = key.try(&.raw)
      if raw_key.is_a?(String)
        [raw_key]
      elsif raw_key.is_a?(Array(JSON::Any))
        raw_key.map { |item| constructed_value_text(item, spec.default_value) }
      elsif raw_key.is_a?(Hash(String, JSON::Any))
        raw_key.map do |name, value|
          if (value.raw.nil? || value.as_s? == "") && spec.default_value
            "#{name}#{spec.separator}#{spec.default_value}"
          elsif (value.raw.nil? || value.as_s? == "") && spec.trailing_separator == false
            name
          else
            "#{name}#{spec.separator}#{constructed_value_text(value, nil)}"
          end
        end
      else
        raise ConstructedError.new(
          "Invalid group name format, expected a string or a list of them or dictionary, got: #{python_type_name(raw_key)}")
      end
    end

    # Python truthiness of a rendered key: real's `if key or use_default`.
    private def self.key_truthy?(key : JSON::Any?) : Bool
      return false if key.nil?
      case raw = key.raw
      when Nil                     then false
      when Bool                    then raw
      when Int64                   then raw != 0
      when Float64                 then raw != 0.0
      when String                  then !raw.empty?
      when Array(JSON::Any)        then !raw.empty?
      when Hash(String, JSON::Any) then !raw.empty?
      else                              true
      end
    end

    # real's `key in (None, '')`: only those two values fall back to
    # default_value (an explicit YAML null is a None, not a missing key).
    private def self.keyed_group_default_key?(key : JSON::Any?) : Bool
      return true if key.nil?
      raw = key.raw
      return true if raw.nil?
      raw.is_a?(String) && raw.empty?
    end

    private def self.empty_keyed_group_container?(key : JSON::Any?) : Bool
      case raw = key.try(&.raw)
      when Array(JSON::Any)        then raw.empty?
      when Hash(String, JSON::Any) then raw.empty?
      else                              false
      end
    end

    # Python's str() of a YAML scalar option: real interpolates with '%s',
    # so a boolean default_value reads "True".
    private def self.constructed_option_text(value : YAML::Any) : String?
      case raw = value.raw
      when Nil    then nil
      when Bool   then raw ? "True" : "False"
      when String then raw
      else             raw.to_s
      end
    end

    # Python's str() of one list element or mapping value, with real's
    # default_value fallback for the empty ones; '%s' renders a None as
    # "None" when no default_value is set.
    private def self.constructed_value_text(value : JSON::Any, default_value_name : String?) : String
      case raw = value.raw
      when Nil    then default_value_name || "None"
      when String then raw.empty? ? (default_value_name || raw) : raw
      when Bool   then raw ? "True" : "False"
      else             raw.to_s
      end
    end

    # A key's text for a failure message ('%s' formatting, like the group
    # names themselves).
    private def self.constructed_key_text(key : JSON::Any?) : String
      case raw = key.try(&.raw)
      when Nil    then "None"
      when String then raw
      else             raw.to_s
      end
    end

    # Best-effort Python type name for real's "Invalid group name format"
    # error, which reports its AnsibleTaggedInt/etc. wrapper class; this
    # does not model the tag wrappers.
    private def self.python_type_name(raw : JSON::Any::Type?) : String
      case raw
      when Bool    then "<class 'bool'>"
      when Int64   then "<class 'int'>"
      when Float64 then "<class 'float'>"
      when String  then Krikri.bigint_digits(raw) ? "<class 'int'>" : "<class 'str'>"
      else              "<class 'object'>"
      end
    end

    # Ansible's UndefinedError text: the bare reference it names, or the
    # expression itself for a shape that reads one (`missing + 1` still
    # reports "'missing' is undefined").
    private def self.undefined_expression_message(expression : String?) : String
      text = expression || ""
      name = text.match(/\A\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || text
      "'#{name}' is undefined"
    end

    # `parent_group`, templated per host like real's Templar call (a plain
    # name passes through untouched); a template that cannot resolve fails
    # the source under strict: true.
    private def self.keyed_group_parent_name(vars : Hash(String, JSON::Any), parent_raw : String?) : String?
      return nil if parent_raw.nil? || parent_raw.empty?
      return parent_raw unless parent_raw.includes?("{{") || parent_raw.includes?("{%")
      rendered = VariableSubstitutor::JinjaRenderer.new(vars).render!(parent_raw)
      rendered.empty? ? nil : rendered
    rescue ex
      raise ConstructedError.new(ex.message || ex.class.name)
    end

    # `compose`: map of host var name to a Jinja-like expression (string,
    # or list - rendered element-wise). A failing expression skips the var
    # under the default strict: false and fails the source under
    # strict: true, which is what real's _set_composite_vars does; an
    # expression wrapped in template delimiters is one of those failures.
    private def self.apply_compose(inventory : Inventory, hosts : Array(Host), compose : YAML::Any, strict : Bool) : Nil
      return unless compose_hash = compose.as_h?

      hosts.each do |host|
        compose_hash.each do |var_name, expression|
          expressions = if list = expression.as_a?
                          list.map(&.as_s?)
                        else
                          [expression.as_s?]
                        end
          # Real's _compose hands the value to Templar.evaluate_expression,
          # which parses a bare Jinja expression: a `{{ ... }}` wrapper is a
          # syntax error there, never a template to render, so the var is
          # skipped (strict: false) or the source fails (issue #2807).
          if rejected = expressions.compact_map { |item| item.try { |text| ConditionalEvaluator.expression_template_delimiter_error(text) } }.first?
            raise ConstructedError.new("Could not set #{var_name} for host #{host.name}: #{rejected}") if strict
            next
          end
          rendered_values = expressions.map { |item| render_compose_value(constructed_expression_vars(inventory, host), item) }
          if strict && (failed = rendered_values.index(&.nil?))
            raise ConstructedError.new(
              "Could not set #{var_name} for host #{host.name}: " \
              "#{undefined_expression_message(expressions[failed])}")
          end

          values = rendered_values.compact
          next if values.empty?

          rendered = values.size == 1 ? values.first : JSON::Any.new(values)
          host.vars[var_name.to_s] = rendered
          apply_composed_connection_var(host, var_name.to_s, values.first)
        end
      end
    end

    # A composed `ansible_user`/`ansible_port` also updates the Host object's
    # own connection settings, the way real's ansible-core reads them off
    # the host's vars.
    private def self.apply_composed_connection_var(host : Host, var_name : String, value : JSON::Any) : Nil
      case var_name
      when "ansible_user"
        host.user = value.as_s? || value.to_s
      when "ansible_port"
        host.port = value.as_i?.try(&.to_i32) || value.as_s?.try(&.to_i?) || host.port
      end
    end

    # One `compose:` expression against *vars*, in real's native typing:
    # _compose hands the value to Templar.evaluate_expression, so
    # `compose: {grp: group_names}` stores the LIST, `1 + 2` the number 3
    # and `'x'` the string, never their rendered text (issue #2825 - the
    # stringifying path had turned a magic list into its own repr). A nil
    # answer is the failed/undefined expression real skips under the
    # default strict: false.
    private def self.render_compose_value(vars : Hash(String, JSON::Any), expression : String?) : JSON::Any?
      return nil unless expression
      # A bare (possibly dotted) reference is answered from the view
      # directly, like keyed_groups' key: going through the templar would
      # re-render a stored value's own `{{ }}` text instead of handing
      # back its structure.
      if found = resolve_var_path(vars, expression)
        return found
      end
      begin
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(expression)
      rescue
        nil
      end
    end

    # Resolve a (possibly dotted) variable path against host vars: nested
    # dicts first ("tags.Environment"), falling back to the literal
    # flat key ("tag.Name" is a real flat var name in aws_ec2 output).
    private def self.resolve_var_path(vars : Hash(String, JSON::Any), path : String) : JSON::Any?
      segments = path.split('.')
      return nil if segments.empty?

      if segments.size == 1
        return vars[segments.first]?
      end

      current = vars[segments.first]?
      segments[1..].each do |segment|
        return nil unless current
        current = current.as_h?.try(&.[segment]?)
      end
      current
    end

    private def self.sanitize_group_name(name : String) : String
      name.gsub(/[^A-Za-z0-9_]/, "_")
    end

    private def self.child(node : KXML::Element, name : String) : KXML::Element?
      node.elements.find { |candidate| candidate.local_name == name }
    end
  end
end
