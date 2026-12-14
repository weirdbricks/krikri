require "../minitest_helper"
require "file_utils"
require "../../src/krikri/inventory_parser"

private def root : String
  PluginSpecHelper.tmp_path("inventory_plugins_spec")
end

private def write(path : String, content : String)
  Dir.mkdir_p(File.dirname(path))
  File.write(path, content)
end

private def yaml_doc(content : String)
  YAML.parse(content)
end

# A custom inventory plugin file imports BaseInventoryPlugin at its top
# level, so dispatching one needs a controller python3 with the ansible
# package; the dispatch specs below skip themselves where it is absent.
# (The unknown-plugin wording spec above needs no python at all: no
# plugin file declares the name, so the auto plugin rejects it before any
# python is involved.)
private def custom_inventory_plugin_importable : Bool
  python = Krikri::PythonInventoryRunner.python_executable
  return false unless python
  Process.run(python, ["-c", "from ansible.plugins.inventory import BaseInventoryPlugin"],
    output: Process::Redirect::Close, error: Process::Redirect::Close).success?
end

private def sample_ec2_xml(instances : Array(String)) : String
  <<-XML
  <?xml version="1.0" encoding="UTF-8"?>
  <DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
    <reservationSet>
      <item>
        <ownerId>0123456789</ownerId>
        <instancesSet>
        #{instances.join("\n")}
        </instancesSet>
      </item>
    </reservationSet>
  </DescribeInstancesResponse>
  XML
end

private def ec2_instance_xml(
  instance_id : String,
  public_ip : String? = nil,
  private_ip : String? = nil,
  state : String = "running",
  tags : Hash(String, String) = {} of String => String,
)
  <<-XML
    <item>
      <instanceId>#{instance_id}</instanceId>
      <instanceType>t3.micro</instanceType>
      #{public_ip ? "<ipAddress>#{public_ip}</ipAddress>" : ""}
      #{private_ip ? "<privateIpAddress>#{private_ip}</privateIpAddress>" : ""}
      <privateDnsName>#{instance_id}.internal</privateDnsName>
      <instanceState><code>16</code><name>#{state}</name></instanceState>
      <placement><availabilityZone>us-east-1a</availabilityZone></placement>
      <tagSet>
        #{tags.map { |k, v| "<item><key>#{k}</key><value>#{v}</value></item>" }.join("\n")}
      </tagSet>
    </item>
  XML
end

private def inventory_with_host
  inventory = Krikri::Inventory.new
  host = Krikri::Host.new("web1")
  host.vars["ansible_host"] = JSON::Any.new("1.2.3.4")
  host.vars["instance_type"] = JSON::Any.new("t3.micro")
  host.vars["tags"] = JSON.parse({"Environment" => "prod", "Role" => "web"}.to_json)
  inventory.add_host(host)
  inventory.get_or_create_group("all").add_host(host)
  inventory
end

describe Krikri::InventoryPlugins do
  before_each do
    FileUtils.rm_rf(root) if Dir.exists?(root)
    Dir.mkdir_p(root)
  end

  after_each do
    FileUtils.rm_rf(root) if Dir.exists?(root)
  end

  describe "plugin name detection" do
    it "detects plugin sources by the top-level plugin key" do
      doc = yaml_doc("plugin: amazon.aws.aws_ec2\nregions:\n  - us-east-1\n")
      Krikri::InventoryPlugins.plugin_name(doc).must_equal("aws_ec2")
    end

    it "strips the collection prefix" do
      doc = yaml_doc("plugin: ansible.builtin.host_list\nhosts: web1,web2\n")
      Krikri::InventoryPlugins.plugin_name(doc).must_equal("host_list")
    end

    it "returns nil for a normal YAML inventory" do
      doc = yaml_doc("all:\n  hosts:\n    web1: {}\n")
      Krikri::InventoryPlugins.plugin_name(doc).must_be_nil
    end
  end

  describe "host_list plugin" do
    it "keeps a bracketed entry literal, without range expansion" do
      doc = yaml_doc("plugin: host_list\nhosts: web1,web[01:03]\n")
      inventory = Krikri::InventoryPlugins.parse_plugin("fake.yml", doc, "host_list")
      inventory.hosts.keys.sort!.must_equal(["web1", "web[01:03]"])
    end

    it "parses a YAML list of hosts" do
      doc = yaml_doc("plugin: host_list\nhosts:\n  - alpha\n  - beta\n")
      inventory = Krikri::InventoryPlugins.parse_plugin("fake.yml", doc, "host_list")
      inventory.hosts.keys.sort!.must_equal(%w[alpha beta])
    end
  end

  describe "unknown plugin" do
    # real's auto plugin reports a plugin name no installed plugin
    # provides as `inventory config '<source>' specifies unknown plugin
    # '<name>'`; krikri used to raise its own "not supported (supported:
    # ...)" list here (issue #2802).
    it "is worded the way the auto plugin words it" do
      path = File.join(root, "inv.yml")
      write(path, "plugin: azure.rm.azure_rm_compute\n")
      error = assert_raises(Krikri::InventoryParser::InventorySourceError) do
        Krikri::InventoryParser.parse(path)
      end
      error.message.to_s.must_include("inventory config '#{path}' specifies unknown plugin 'azure.rm.azure_rm_compute'")
    end
  end

  # A `plugin: <name>` source whose plugin is a CUSTOM Python file, not
  # one of krikri's own built-ins: ansible-playbook's `auto` inventory
  # plugin loads it and runs it on the controller, so krikri hands the
  # source to PythonInventoryRunner instead of rejecting it (issue
  # #1475 - before this, the source warned "Inventory plugin 'myinv' is
  # not supported" and the play ran against no hosts at all).
  describe "custom python inventory plugins" do
    it "finds a playbook-adjacent inventory_plugins/<name>.py" do
      dir = PluginSpecHelper.tmp_path("custom-inventory-plugin")
      plugin_dir = File.join(dir, "inventory_plugins")
      Dir.mkdir_p(plugin_dir)
      path = File.join(plugin_dir, "myinv.py")
      File.write(path, "# test plugin")

      Krikri::PythonInventoryRunner.find_source("myinv", dir).must_equal(path)
      Krikri::PythonInventoryRunner.find_source("no_such_inventory_xyz", dir).must_be_nil
    end

    it "parses the source with the plugin instead of calling it unsupported" do
      return unless custom_inventory_plugin_importable

      dir = PluginSpecHelper.tmp_path("custom-inventory-plugin")
      plugin_dir = File.join(dir, "inventory_plugins")
      Dir.mkdir_p(plugin_dir)
      File.write(File.join(plugin_dir, "myinv.py"), <<-PYTHON)
        from ansible.plugins.inventory import BaseInventoryPlugin

        DOCUMENTATION = """
            name: myinv
            options:
              plugin:
                description: token
                required: true
        """

        class InventoryModule(BaseInventoryPlugin):
            NAME = "myinv"

            def verify_file(self, path):
                return path.endswith("myinv.yml")

            def parse(self, inventory, loader, path, cache=True):
                super().parse(inventory, loader, path, cache)
                inventory.add_host("host1")
                inventory.set_variable("host1", "ansible_connection", "local")
        PYTHON
      source = File.join(dir, "myinv.yml")
      File.write(source, "plugin: myinv\n")

      inventory = Krikri::InventoryParser.parse(source, dir)

      inventory.hosts.keys.must_equal(["host1"])
      inventory.hosts["host1"].vars["ansible_connection"].as_s.must_equal("local")
      inventory.hosts["host1"].vars["inventory_file"].as_s.must_equal(source)
    end

    it "keeps the plugin's groups, their children and their vars" do
      return unless custom_inventory_plugin_importable

      dir = PluginSpecHelper.tmp_path("custom-inventory-plugin")
      plugin_dir = File.join(dir, "inventory_plugins")
      Dir.mkdir_p(plugin_dir)
      File.write(File.join(plugin_dir, "grp.py"), <<-PYTHON)
        from ansible.plugins.inventory import BaseInventoryPlugin

        DOCUMENTATION = """
            name: grp
            options:
              plugin:
                description: token
                required: true
        """

        class InventoryModule(BaseInventoryPlugin):
            NAME = "grp"

            def verify_file(self, path):
                return path.endswith("grp.yml")

            def parse(self, inventory, loader, path, cache=True):
                super().parse(inventory, loader, path, cache)
                inventory.add_group("web")
                inventory.add_group("prod")
                inventory.add_child("prod", "web")
                inventory.add_host("web1", group="web")
                inventory.set_variable("web", "web_var", "from-web")
                inventory.set_variable("all", "all_var", "from-all")
                inventory.add_host("lonely")
        PYTHON
      source = File.join(dir, "grp.yml")
      File.write(source, "plugin: grp\n")

      inventory = Krikri::InventoryParser.parse(source, dir)

      inventory.groups["prod"].children.must_equal(["web"])
      inventory.groups["web"].hosts.keys.must_equal(["web1"])
      # `all` is implicit in krikri's model, so a plugin's own `all`
      # membership must not turn it into a literal host list.
      inventory.groups["all"].hosts.must_be_empty
      # Group vars reach the member hosts (`all`'s reach every host), the
      # same parse-time merge every other inventory format gets.
      inventory.hosts["web1"].vars["all_var"].as_s.must_equal("from-all")
      inventory.hosts["lonely"].vars["all_var"].as_s.must_equal("from-all")
      inventory.hosts["lonely"].vars.has_key?("web_var").must_equal(false)
    end

    it "reports a plugin that refuses the source instead of running it" do
      return unless custom_inventory_plugin_importable

      dir = PluginSpecHelper.tmp_path("custom-inventory-plugin")
      plugin_dir = File.join(dir, "inventory_plugins")
      Dir.mkdir_p(plugin_dir)
      File.write(File.join(plugin_dir, "pick.py"), <<-PYTHON)
        from ansible.plugins.inventory import BaseInventoryPlugin

        DOCUMENTATION = """
            name: pick
            options:
              plugin:
                description: token
                required: true
        """

        class InventoryModule(BaseInventoryPlugin):
            NAME = "pick"

            def verify_file(self, path):
                return path.endswith("elsewhere.yml")
        PYTHON
      source = File.join(dir, "pick.yml")
      File.write(source, "plugin: pick\n")

      assert_raises_message(Krikri::PythonInventoryRunner::PluginError,
        /could not be verified by inventory plugin 'pick'/) do
        Krikri::InventoryPlugins.parse_plugin(source, yaml_doc("plugin: pick\n"), "pick", playbook_dir: dir)
      end
    end
  end

  describe "aws_ec2 host building" do
    private def options
      YAML.parse("plugin: aws_ec2\n")
    end

    it "names hosts by public IP by default and sets ansible_host" do
      xml = sample_ec2_xml([ec2_instance_xml("i-123", public_ip: "1.2.3.4", private_ip: "10.0.0.5")])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, options, "us-east-1")

      inventory.hosts.size.must_equal(1)
      host = inventory.hosts["1.2.3.4"]
      host.vars["ansible_host"].as_s.must_equal("1.2.3.4")
    end

    it "falls back to private IP, then instance-id" do
      xml = sample_ec2_xml([
        ec2_instance_xml("i-a", private_ip: "10.0.0.1"),
        ec2_instance_xml("i-b"),
      ])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, options, "us-east-1")

      inventory.hosts.keys.must_include("10.0.0.1")
      inventory.hosts.keys.must_include("i-b")
    end

    it "skips terminated instances" do
      xml = sample_ec2_xml([
        ec2_instance_xml("i-live", public_ip: "1.2.3.4"),
        ec2_instance_xml("i-dead", public_ip: "1.2.3.5", state: "terminated"),
      ])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, options, "us-east-1")

      inventory.hosts.keys.must_equal(["1.2.3.4"])
    end

    it "honors the hostnames option including tag types" do
      tag_options = YAML.parse("plugin: aws_ec2\nhostnames:\n  - instance-id\n")
      xml = sample_ec2_xml([ec2_instance_xml("i-abc", public_ip: "1.2.3.4")])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, tag_options, "us-east-1")
      inventory.hosts.keys.must_equal(["i-abc"])

      tag_name_options = YAML.parse("plugin: aws_ec2\nhostnames:\n  - tag:Name\n")
      tagged_xml = sample_ec2_xml([ec2_instance_xml("i-abc", public_ip: "1.2.3.4", tags: {"Name" => "web-1"})])
      tagged_inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(tagged_inventory, tagged_xml, tag_name_options, "us-east-1")
      tagged_inventory.hosts.keys.must_equal(["web-1"])
    end

    it "exposes instance fields and tag vars" do
      xml = sample_ec2_xml([ec2_instance_xml("i-123", public_ip: "1.2.3.4", tags: {"Env" => "prod"})])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, options, "us-east-1")

      host = inventory.hosts["1.2.3.4"]
      host.vars["instance_id"].as_s.must_equal("i-123")
      host.vars["instance_type"].as_s.must_equal("t3.micro")
      host.vars["region"].as_s.must_equal("us-east-1")
      host.vars["tag.Env"].as_s.must_equal("prod")
      host.vars["tag:Env"].as_s.must_equal("prod")
      host.vars["tags"]["Env"].as_s.must_equal("prod")
    end

    it "derives region from the availability zone" do
      xml = sample_ec2_xml([ec2_instance_xml("i-123", public_ip: "1.2.3.4")])
      inventory = Krikri::Inventory.new
      Krikri::InventoryPlugins.build_aws_ec2_hosts(inventory, xml, options, "us-east-1")
      # availabilityZone us-east-1a with region us-east-1 passed in
      inventory.hosts["1.2.3.4"].vars["region"].as_s.must_equal("us-east-1")
    end
  end

  describe "constructed options" do
    it "creates keyed groups from a scalar key" do
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: instance_type\n    prefix: aws\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_include("aws_t3_micro")
      inventory.hosts_in_group("aws_t3_micro").map(&.name).must_equal(["web1"])
    end

    it "creates one group per element for a list key" do
      inventory = inventory_with_host
      inventory.hosts["web1"].vars["ips"] = JSON.parse(["10.0.0.1", "10.0.0.2"].to_json)
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: ips\n    prefix: ip\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.groups.keys.must_include("ip_10_0_0_1")
      inventory.groups.keys.must_include("ip_10_0_0_2")
    end

    it "names a dict key's groups after both the key and its value" do
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: tags\n    prefix: tag\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      # real builds '%s%s%s' % (gname, sep, gval): the key alone would
      # merge two different values of the same key into one group.
      inventory.groups.keys.must_include("tag_Environment_prod")
      inventory.groups.keys.must_include("tag_Role_web")
      inventory.groups.keys.wont_include("tag_Environment")
    end

    it "uses default_value when a key evaluates to None or an empty string" do
      inventory = inventory_with_host
      host = inventory.hosts["web1"]
      host.vars["emptyvar"] = JSON::Any.new("")
      host.vars["nullvar"] = JSON::Any.new(nil)
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        keyed_groups:
          - key: emptyvar
            prefix: e
            default_value: fallback
          - key: nullvar
            prefix: n
            default_value: fallback
        YAML
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.groups.keys.must_include("e_fallback")
      inventory.groups.keys.must_include("n_fallback")
    end

    it "uses default_value for an empty list element or dict value" do
      inventory = inventory_with_host
      host = inventory.hosts["web1"]
      host.vars["items"] = JSON.parse(["", "a"].to_json)
      host.vars["mapping"] = JSON.parse({"k" => ""}.to_json)
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        keyed_groups:
          - key: items
            prefix: i
            default_value: fallback
          - key: mapping
            prefix: m
            default_value: fallback
        YAML
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.groups.keys.must_include("i_fallback")
      inventory.groups.keys.must_include("i_a")
      inventory.groups.keys.must_include("m_k_fallback")
    end

    it "drops the separator for an empty dict value with trailing_separator false" do
      inventory = inventory_with_host
      inventory.hosts["web1"].vars["mapping"] = JSON.parse({"k" => ""}.to_json)
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: mapping\n    prefix: m\n    trailing_separator: false\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.groups.keys.must_include("m_k")
      inventory.groups.keys.wont_include("m_k_")
    end

    it "refuses default_value with trailing_separator" do
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        keyed_groups:
          - key: instance_type
            prefix: aws
            default_value: fallback
            trailing_separator: false
        YAML
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError, "parameters are mutually exclusive for keyed groups") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "makes parent_group the parent of every generated group" do
      inventory = inventory_with_host
      inventory.hosts["web1"].vars["tags"] = JSON.parse({"zone" => "us1"}.to_json)
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: tags\n    prefix: t\n    parent_group: allzones\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.groups.keys.must_include("allzones")
      inventory.groups["allzones"].children.must_equal(["t_zone_us1"])
    end

    it "skips a failed keyed_group key under the default strict: false" do
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: missing\n    prefix: d\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.wont_include("d_undefined")
    end

    it "fails a keyed_group entry under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\nkeyed_groups:\n  - key: missing\n    prefix: d\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError, "Could not generate group for host web1 from missing entry") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a compose entry under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ncompose:\n  boom: missing + 1\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError, "Could not set boom for host web1") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a groups condition under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: missing == 1\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError, "Could not add host web1 to group g1") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "skips a compose value wrapped in template delimiters under strict: false" do
      doc = yaml_doc("plugin: constructed\ncompose:\n  made: '{{ instance_type }}'\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.hosts["web1"].vars.has_key?("made").must_equal(false)
    end

    it "fails a compose value wrapped in template delimiters under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ncompose:\n  made: '{{ instance_type }}'\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not set made for host web1: Syntax error in expression. Template delimiters are not supported in expressions") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "skips a keyed_group key wrapped in template delimiters under strict: false" do
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: '{{ instance_type }}'\n    prefix: k\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_equal(["all", "ungrouped"])
    end

    it "fails a keyed_group key wrapped in template delimiters under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\nkeyed_groups:\n  - key: '{{ instance_type }}'\n    prefix: k\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not generate group for host web1 from {{ instance_type }} entry: " \
        "Syntax error in expression. Template delimiters are not supported in expressions") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "skips a whole-template groups condition under strict: false" do
      doc = yaml_doc("plugin: constructed\ngroups:\n  g1: '{{ instance_type }}'\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_equal(["all", "ungrouped"])
    end

    it "skips a groups condition mixing delimiters with a bare expression" do
      doc = yaml_doc("plugin: constructed\ngroups:\n  g1: \"{{ instance_type }} == 't3.micro'\"\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_equal(["all", "ungrouped"])
    end

    it "fails a groups condition mixing delimiters with a bare expression under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: \"{{ instance_type }} == 't3.micro'\"\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Syntax error in expression. Template delimiters are not supported in expressions: " \
        "expected token ':', got '}'") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a multi-span groups condition as an untrusted expression" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: \"{{ 'a' }}{{ 'b' }}\"\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Encountered untrusted template or expression.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails an empty groups condition under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: ''\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Empty conditional expressions are not allowed.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "skips a non-string groups entry under strict: false" do
      # ansible-core 2.21.6 refuses a list (and a dict or number) outright
      # instead of expanding it per item, so none of them may group a host
      # under the default strict: false (issue #2823).
      doc = yaml_doc("plugin: constructed\ngroups:\n  from_list: [true]\n  from_dict: {made: true}\n  from_int: 5\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_equal(["all", "ungrouped"])
    end

    it "fails a list-valued groups entry under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: [true]\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Conditional expressions must be strings.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a condition string kept in a list under strict: true" do
      # real no longer expands a list of conditions either, so this shape
      # fails like any other list rather than evaluating its member.
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: [\"instance_type == 't3.micro'\"]\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Conditional expressions must be strings.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a dict-valued groups entry under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: {made: true}\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Conditional expressions must be strings.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails an integer groups entry under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: 5\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Conditional expressions must be strings.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "fails a null groups entry as an empty conditional under strict: true" do
      doc = yaml_doc("plugin: constructed\nstrict: true\ngroups:\n  g1: null\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError,
        "Could not add host web1 to group g1: Empty conditional expressions are not allowed.") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      end
    end

    it "uses a bare boolean groups entry as the condition's result" do
      # real's evaluate_conditional returns a YAML bool as-is instead of
      # treating it as a non-string conditional (issue #2823).
      doc = yaml_doc("plugin: constructed\ngroups:\n  yes_group: true\n  no_group: false\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.hosts_in_group("yes_group").map(&.name).must_equal(["web1"])
      inventory.groups.keys.wont_include("no_group")
    end

    it "refuses a non-string scalar key the way real does" do
      inventory = inventory_with_host
      inventory.hosts["web1"].vars["num"] = JSON::Any.new(5_i64)
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: num\n    prefix: n\n")
      assert_raises_message(Krikri::InventoryPlugins::ConstructedError, "Invalid group name format") do
        Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      end
    end

    it "supports a custom separator, sanitizing group names" do
      doc = yaml_doc("plugin: constructed\nkeyed_groups:\n  - key: instance_type\n    prefix: aws\n    separator: '-'\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      # a dash is not a valid group-name character, so Ansible
      # sanitizes it to an underscore
      inventory.groups.keys.must_include("aws_t3_micro")
    end

    it "strips the leading separator when leading_separator is false" do
      doc = yaml_doc("plugin: constructed\nleading_separator: false\nkeyed_groups:\n  - key: instance_type\n    separator: '-'\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.groups.keys.must_include("t3_micro")
    end

    it "applies compose expressions to host vars" do
      doc = yaml_doc("plugin: constructed\ncompose:\n  ansible_user: ansible_user | default('ec2-user')\n  dummy: instance_type\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.hosts["web1"].vars["dummy"].as_s.must_equal("t3.micro")
      inventory.hosts["web1"].vars["ansible_user"].as_s.must_equal("ec2-user")
    end

    it "evaluates every constructed option with the host's magic vars" do
      inventory = Krikri::Inventory.new
      host = Krikri::Host.new("web1.example.com")
      inventory.add_host(host)
      inventory.get_or_create_group("all").add_host(host)
      inventory.get_or_create_group("app").add_host(host)

      # real's Constructable evaluates against Host#get_vars, which layers
      # get_magic_vars() on top of the host's own vars (issue #2825).
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        compose:
          me: inventory_hostname
          me_short: inventory_hostname_short
          grp: group_names
        groups:
          by_me: inventory_hostname == 'web1.example.com'
          by_short: inventory_hostname_short == 'web1'
          by_grp: "'app' in group_names"
        keyed_groups:
          - key: inventory_hostname_short
            prefix: k
        YAML
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)

      vars = inventory.hosts["web1.example.com"].vars
      vars["me"].as_s.must_equal("web1.example.com")
      vars["me_short"].as_s.must_equal("web1")
      # a compose result keeps its native type, as Templar.evaluate_expression
      # returns it: the magic group list stays a list, never its repr
      vars["grp"].as_a.map(&.as_s).must_equal(["app"])
      inventory.hosts_in_group("by_me").map(&.name).must_equal(["web1.example.com"])
      inventory.hosts_in_group("by_short").map(&.name).must_equal(["web1.example.com"])
      inventory.hosts_in_group("by_grp").map(&.name).must_equal(["web1.example.com"])
      inventory.groups.keys.must_include("k_web1")
    end

    it "lets the magic vars win over an inventory var of the same name" do
      inventory = inventory_with_host
      host = inventory.hosts["web1"]
      inventory.get_or_create_group("app").add_host(host)
      host.vars["inventory_hostname"] = JSON::Any.new("override")
      host.vars["group_names"] = JSON.parse(["stale"].to_json)
      doc = yaml_doc("plugin: constructed\ncompose:\n  me: inventory_hostname\n  grp: group_names\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      inventory.hosts["web1"].vars["me"].as_s.must_equal("web1")
      inventory.hosts["web1"].vars["grp"].as_a.map(&.as_s).must_equal(["app"])
    end

    it "exposes the declaring source as inventory_file and inventory_dir" do
      inventory = inventory_with_host
      source = File.join(root, "hosts.ini")
      write(source, "")
      inventory.hosts["web1"].inventory_source = source
      doc = yaml_doc("plugin: constructed\ncompose:\n  ifile: inventory_file\n  idir: inventory_dir\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      # real's add_host stamps both onto the host it creates
      inventory.hosts["web1"].vars["ifile"].as_s.must_equal(source)
      inventory.hosts["web1"].vars["idir"].as_s.must_equal(root)
    end

    it "leaves groups and playbook_dir undefined at constructed time" do
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        compose:
          seen_groups: groups
          seen_pdir: playbook_dir
        groups:
          no_groups: groups is undefined
          no_pdir: playbook_dir is undefined
        keyed_groups:
          - key: groups
            prefix: k
        YAML
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      # neither is one of real's Host magic vars: compose skips them under
      # strict: false and the is-defined tests still see them missing
      inventory.hosts["web1"].vars.has_key?("seen_groups").must_equal(false)
      inventory.hosts["web1"].vars.has_key?("seen_pdir").must_equal(false)
      inventory.groups.keys.must_include("no_groups")
      inventory.groups.keys.must_include("no_pdir")
      inventory.groups.keys.wont_include("k_undefined")
    end

    it "keeps groups and keyed_groups on the post-compose group_names snapshot" do
      inventory = inventory_with_host
      inventory.get_or_create_group("app").add_host(inventory.hosts["web1"])
      doc = yaml_doc(<<-YAML)
        plugin: constructed
        groups:
          first: instance_type == 't3.micro'
          second: "'first' in group_names"
        keyed_groups:
          - key: group_names
            prefix: k
        YAML
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      # real hands both blocks one hostvars snapshot taken after compose and
      # never refetches (fetch_hostvars=False), so a group this same source
      # creates is invisible to its own conditions and keys.
      inventory.groups.keys.must_include("first")
      inventory.groups.keys.must_include("k_app")
      inventory.groups.keys.wont_include("second")
      inventory.groups.keys.wont_include("k_first")
    end

    it "adds hosts to groups via condition-style groups" do
      doc = yaml_doc("plugin: constructed\ngroups:\n  micros: instance_type == 't3.micro'\n  bigs: instance_type == 'm5.large'\n")
      inventory = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      inventory.hosts_in_group("micros").map(&.name).must_equal(["web1"])
      inventory.hosts_in_group("bigs").must_be_empty
    end

    it "filters hosts out of transformations but not the inventory" do
      doc = yaml_doc("plugin: constructed\nfilters:\n  - tag.Env=prod\n")
      inventory = inventory_with_host
      host2 = Krikri::Host.new("db1")
      inventory.add_host(host2)
      inventory.get_or_create_group("all").add_host(host2)

      result = Krikri::InventoryPlugins.apply_constructed_options(inventory, doc)
      result.hosts.size.must_equal(2)
    end

    it "keeps hosts matching a bare key existence filter" do
      doc = yaml_doc("plugin: constructed\nfilters:\n  - instance_type\n")
      result = Krikri::InventoryPlugins.apply_constructed_options(inventory_with_host, doc)
      result.hosts.size.must_equal(1)
    end
  end

  describe "directory parsing with a constructed source" do
    it "applies constructed options to hosts from sibling sources" do
      write("#{root}/static.ini", "[web]\nweb1 ansible_host=1.2.3.4\n")
      write("#{root}/transform.yml", "plugin: constructed\nkeyed_groups:\n  - key: ansible_host\n    prefix: host\n")

      inventory = Krikri::InventoryParser.parse(root)
      inventory.hosts.keys.must_equal(["web1"])
      inventory.groups.keys.must_include("host_1_2_3_4")
      inventory.hosts_in_group("host_1_2_3_4").map(&.name).must_equal(["web1"])
    end

    it "applies a constructed source only in its sorted filename position" do
      write("#{root}/00-constructed.yml", "plugin: constructed\nstrict: false\ngroups:\n  early: \"true\"\n")
      write("#{root}/01-hosts.ini", "[app]\napp1 ansible_host=1.2.3.4\n")
      write("#{root}/02-constructed.yml", "plugin: constructed\nstrict: false\ngroups:\n  late: \"true\"\n")

      inventory = Krikri::InventoryParser.parse(root)
      # real processes a directory's sources in filename order, so the
      # 00- source ran before any host existed and grouped nobody.
      inventory.groups.keys.wont_include("early")
      inventory.groups.keys.must_include("late")
    end

    it "sees inline group vars of sources sorted before a constructed one" do
      write("#{root}/00-hosts.ini", "[app]\napp1 ansible_host=1.2.3.4\n\n[app:vars]\nmyvar=fromgroup\n")
      write("#{root}/01-constructed.yml", "plugin: constructed\nstrict: false\ngroups:\n  hasvar: myvar == 'fromgroup'\n")

      inventory = Krikri::InventoryParser.parse(root)
      inventory.hosts_in_group("hasvar").map(&.name).must_equal(["app1"])
    end

    it "does not treat normal YAML inventories as constructed sources" do
      write("#{root}/plain.yml", "all:\n  hosts:\n    web2: {}\n")
      inventory = Krikri::InventoryParser.parse(root)
      inventory.hosts.keys.must_equal(["web2"])
      inventory.groups.keys.wont_include("host_web2")
    end
  end

  describe "plugin files inside a directory" do
    it "rejects a plugin-config source instead of reading it as a file inventory" do
      # `plugin: host_list` in a FILE is refused: host_list's verify_file
      # only claims a non-existent path containing a comma, and the yaml
      # plugin refuses any plugin-config document (issue #2721).
      write("#{root}/hosts.yml", "plugin: host_list\nhosts: pl1,pl2\n")
      write("#{root}/static.ini", "[web]\nweb1\n")
      inventory = Krikri::InventoryParser.parse(root)
      inventory.hosts.keys.sort!.must_equal(["web1"])
    end
  end
end
