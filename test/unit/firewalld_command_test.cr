require "../minitest_helper"
require "../../src/krikri/plugin_helpers/firewalld_command"

# Command shapes and quirks verified empirically against a real
# firewalld 2.1.1 install (firewall-offline-cmd) in a real container -
# see plugins/firewalld.cr's module comment. Not derived from
# ansible-doc, which documents the Ansible module's own parameters, not
# the underlying CLI tool's exact flag names/quirks.
describe Krikri::PluginHelpers::FirewalldCommand do
  describe ".thing" do
    it "returns the one present thing param" do
      Krikri::PluginHelpers::FirewalldCommand.thing({"service" => "http"}).must_equal({"service", "http"})
    end

    it "returns nil when no thing param is present" do
      Krikri::PluginHelpers::FirewalldCommand.thing({} of String => String).must_be_nil
    end

    it "returns nil when more than one thing param is present (matches Ansible's mutually_exclusive constraint)" do
      Krikri::PluginHelpers::FirewalldCommand.thing({"service" => "http", "port" => "8080/tcp"}).must_be_nil
    end
  end

  describe ".query_command" do
    it "builds a query for a simple value" do
      Krikri::PluginHelpers::FirewalldCommand.query_command("public", "service", "http")
        .must_equal("firewall-offline-cmd --zone=public --query-service='http'")
    end

    it "switches to the live-daemon CLI for runtime-context commands" do
      Krikri::PluginHelpers::FirewalldCommand.query_command("public", "service", "http", "firewall-cmd")
        .must_equal("firewall-cmd --zone=public --query-service='http'")
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "port", "8080/tcp", "firewall-cmd")
        .must_equal("firewall-cmd --zone=public --add-port='8080/tcp'")
      Krikri::PluginHelpers::FirewalldCommand.forward_port_query_command("public", "port=8080:proto=tcp:toport=8081", "firewall-cmd")
        .must_equal("firewall-cmd --zone=public --query-forward-port='port=8080:proto=tcp:toport=8081'")
    end

    it "translates rich_rule to the rich-rule flag" do
      Krikri::PluginHelpers::FirewalldCommand.query_command("public", "rich_rule", "rule accept")
        .must_equal("firewall-offline-cmd --zone=public --query-rich-rule='rule accept'")
    end

    it "omits the value for masquerade" do
      Krikri::PluginHelpers::FirewalldCommand.query_command("public", "masquerade", "yes")
        .must_equal("firewall-offline-cmd --zone=public --query-masquerade")
    end

    # The zone is ONE flag value: a zone carrying a space must stay a
    # single --zone= token instead of word-splitting into a bare extra
    # option (issue #3729 - `zone: "trusted --add-service=ssh"` used to
    # emit `--zone=trusted --add-service=ssh`, which the shell split
    # into a separate firewall-cmd option).
    it "quotes a whitespace-bearing zone as one --zone= token" do
      Krikri::PluginHelpers::FirewalldCommand.query_command("trusted --add-service=ssh", "service", "http")
        .must_equal("firewall-offline-cmd --zone='trusted --add-service=ssh' --query-service='http'")
      Krikri::PluginHelpers::FirewalldCommand.list_command("trusted --add-service=ssh", "service", "firewall-cmd")
        .must_equal("firewall-cmd --zone='trusted --add-service=ssh' --list-services")
    end
  end

  describe ".add_command" do
    it "builds a plain --add-<thing>= command" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "port", "8080/tcp")
        .must_equal("firewall-offline-cmd --zone=public --add-port='8080/tcp'")
    end
  end

  describe ".remove_command" do
    it "uses --remove-service-from-zone for service on firewall-offline-cmd (real, confirmed quirk: plain --remove-service can't combine with --zone=)" do
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "service", "http")
        .must_equal("firewall-offline-cmd --zone=public --remove-service-from-zone='http'")
    end

    # round994003 kop_rocky: the offline-only quirk flag leaked into the
    # live-daemon CLI, whose --remove-service-from-zone doesn't exist at
    # all ("firewall-cmd: error: unrecognized arguments", verified in a
    # real firewalld container) - the cleanup disable task died msg-less.
    it "uses plain --remove-service on the live firewall-cmd (no -from-zone option exists there)" do
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "service", "http", "firewall-cmd")
        .must_equal("firewall-cmd --zone=public --remove-service='http'")
    end

    it "uses the plain --remove-<thing>= form for port/rich_rule/source/masquerade" do
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "port", "8080/tcp")
        .must_equal("firewall-offline-cmd --zone=public --remove-port='8080/tcp'")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "masquerade", "yes")
        .must_equal("firewall-offline-cmd --zone=public --remove-masquerade")
    end
  end

  it "single-quotes values so a rich_rule's embedded double quotes and spaces survive shell interpolation (regression: an unquoted value broke against a real firewall-offline-cmd)" do
    value = %(rule family="ipv4" source address="192.168.1.0/24" accept)
    cmd = Krikri::PluginHelpers::FirewalldCommand.add_command("public", "rich_rule", value)
    cmd.must_equal(%(firewall-offline-cmd --zone=public --add-rich-rule='#{value}'))
  end

  # Real bugs found via a proactive scope-cut audit: interface/
  # icmp_block/protocol/icmp_block_inversion/forward were entirely
  # unimplemented. Every command shape below was verified live against a
  # real `firewall-offline-cmd` (firewalld 2.3.1, installed fresh in a
  # throwaway Debian container specifically to check these - not
  # available on the regular dev machine, so not exercised by an
  # integration spec the way the pre-existing things are; this covers
  # the pure command-construction logic instead).
  describe "interface/icmp_block/protocol (plain value things)" do
    it "builds --add-interface=/--remove-interface=/--query-interface=" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "interface", "eth0")
        .must_equal("firewall-offline-cmd --zone=public --add-interface='eth0'")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "interface", "eth0")
        .must_equal("firewall-offline-cmd --zone=public --remove-interface='eth0'")
      Krikri::PluginHelpers::FirewalldCommand.query_command("public", "interface", "eth0")
        .must_equal("firewall-offline-cmd --zone=public --query-interface='eth0'")
    end

    it "builds --add-icmp-block=/--remove-icmp-block=" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "icmp_block", "echo-request")
        .must_equal("firewall-offline-cmd --zone=public --add-icmp-block='echo-request'")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "icmp_block", "echo-request")
        .must_equal("firewall-offline-cmd --zone=public --remove-icmp-block='echo-request'")
    end

    it "builds --add-protocol=/--remove-protocol=" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "protocol", "ah")
        .must_equal("firewall-offline-cmd --zone=public --add-protocol='ah'")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "protocol", "ah")
        .must_equal("firewall-offline-cmd --zone=public --remove-protocol='ah'")
    end
  end

  describe "icmp_block_inversion/forward (no-value boolean things, same pattern as masquerade)" do
    it "builds --add-icmp-block-inversion/--remove-icmp-block-inversion with no value" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "icmp_block_inversion", "true")
        .must_equal("firewall-offline-cmd --zone=public --add-icmp-block-inversion")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "icmp_block_inversion", "true")
        .must_equal("firewall-offline-cmd --zone=public --remove-icmp-block-inversion")
    end

    it "builds --add-forward/--remove-forward with no value" do
      Krikri::PluginHelpers::FirewalldCommand.add_command("public", "forward", "true")
        .must_equal("firewall-offline-cmd --zone=public --add-forward")
      Krikri::PluginHelpers::FirewalldCommand.remove_command("public", "forward", "true")
        .must_equal("firewall-offline-cmd --zone=public --remove-forward")
    end
  end

  describe ".thing (every supported thing key)" do
    it "recognizes every new thing as the one selected param" do
      %w[interface icmp_block protocol icmp_block_inversion forward].each do |key|
        Krikri::PluginHelpers::FirewalldCommand.thing({key => "x"}).must_equal({key, "x"})
      end
    end
  end

  # port_forward is structurally different from every other "thing" -
  # a dict, not a scalar - so it's not part of `.thing`/SUPPORTED_THINGS
  # at all; the plugin handles it as a separate case. Verified live
  # against a real `firewall-offline-cmd` (firewalld 1.3.3, Debian
  # bookworm container): `--add-forward-port=`/`--remove-forward-port=`/
  # `--query-forward-port=` are their own distinct flags taking this
  # compound value.
  describe ".port_forward_value" do
    it "builds the compound value with toaddr" do
      entry = JSON.parse(%({"port": 80, "proto": "tcp", "toport": 8080, "toaddr": "192.168.1.1"}))
      Krikri::PluginHelpers::FirewalldCommand.port_forward_value(entry)
        .must_equal({value: "port=80:proto=tcp:toport=8080:toaddr=192.168.1.1", error: nil})
    end

    it "omits toaddr from the value when absent (matches Ansible's own default of '')" do
      entry = JSON.parse(%({"port": 80, "proto": "tcp", "toport": 8080}))
      Krikri::PluginHelpers::FirewalldCommand.port_forward_value(entry)
        .must_equal({value: "port=80:proto=tcp:toport=8080", error: nil})
    end

    it "errors on a missing port (checked first, matching Ansible's own check order)" do
      entry = JSON.parse(%({"proto": "tcp", "toport": 8080}))
      Krikri::PluginHelpers::FirewalldCommand.port_forward_value(entry)
        .must_equal({value: nil, error: "port must be specified for port forward"})
    end

    it "errors on a missing proto" do
      entry = JSON.parse(%({"port": 80, "toport": 8080}))
      Krikri::PluginHelpers::FirewalldCommand.port_forward_value(entry)
        .must_equal({value: nil, error: "proto udp/tcp must be specified for port forward"})
    end

    it "errors on a missing toport" do
      entry = JSON.parse(%({"port": 80, "proto": "tcp"}))
      Krikri::PluginHelpers::FirewalldCommand.port_forward_value(entry)
        .must_equal({value: nil, error: "toport must be specified for port forward"})
    end
  end

  describe ".forward_port_query_command/.forward_port_add_command/.forward_port_remove_command" do
    it "builds the three distinct forward-port commands" do
      Krikri::PluginHelpers::FirewalldCommand.forward_port_query_command("public", "port=80:proto=tcp:toport=8080")
        .must_equal("firewall-offline-cmd --zone=public --query-forward-port='port=80:proto=tcp:toport=8080'")
      Krikri::PluginHelpers::FirewalldCommand.forward_port_add_command("public", "port=80:proto=tcp:toport=8080")
        .must_equal("firewall-offline-cmd --zone=public --add-forward-port='port=80:proto=tcp:toport=8080'")
      Krikri::PluginHelpers::FirewalldCommand.forward_port_remove_command("public", "port=80:proto=tcp:toport=8080")
        .must_equal("firewall-offline-cmd --zone=public --remove-forward-port='port=80:proto=tcp:toport=8080'")
    end
  end

  # The ZoneXml (direct zone-config-file) offline backend -
  # ansible.posix.firewalld's offline mode never runs
  # firewall-offline-cmd; it drives firewalld's Python Firewall(
  # offline=True) over the same zone XML files. Found by the
  # podman-diff firewalld round: firewall-offline-cmd dies entirely
  # where getprotobyname('esp') fails (slim containers), so every
  # permanent operation failed under the CLI backend while Ansible
  # succeeded.
  private def zone_xml
    <<-XML
    <?xml version="1.0" encoding="utf-8"?>
    <zone>
      <short>Public</short>
      <service name="ssh"/>
      <port port="8891" protocol="tcp"/>
    </zone>
    XML
  end

  describe "ZoneXml backend" do
    it "queries an existing element" do
      Krikri::PluginHelpers::FirewalldCommand.zone_query(zone_xml, "port", {"port" => "8891", "protocol" => "tcp"}).must_equal(true)
      Krikri::PluginHelpers::FirewalldCommand.zone_query(zone_xml, "service", {"name" => "ssh"}).must_equal(true)
      Krikri::PluginHelpers::FirewalldCommand.zone_query(zone_xml, "port", {"port" => "9999", "protocol" => "tcp"}).must_equal(false)
    end

    it "adds an element and serializes back to parseable zone XML" do
      content = Krikri::PluginHelpers::FirewalldCommand.zone_add(zone_xml, "service", {"name" => "http"}) || raise "zone_add returned nil"
      Krikri::PluginHelpers::FirewalldCommand.zone_query(content, "service", {"name" => "http"}).must_equal(true)
      Krikri::PluginHelpers::FirewalldCommand.zone_query(content, "service", {"name" => "ssh"}).must_equal(true)
      content.must_include(%(<service name="http"/>))
    end

    it "add is idempotent (nil when the element already exists)" do
      Krikri::PluginHelpers::FirewalldCommand.zone_add(zone_xml, "port", {"port" => "8891", "protocol" => "tcp"}).must_be_nil
    end

    it "removes an element" do
      content = Krikri::PluginHelpers::FirewalldCommand.zone_remove(zone_xml, "port", {"port" => "8891", "protocol" => "tcp"}) || raise "zone_remove returned nil"
      Krikri::PluginHelpers::FirewalldCommand.zone_query(content, "port", {"port" => "8891", "protocol" => "tcp"}).must_equal(false)
      Krikri::PluginHelpers::FirewalldCommand.zone_query(content, "service", {"name" => "ssh"}).must_equal(true)
    end

    it "remove is a no-op (nil) when the element is absent" do
      Krikri::PluginHelpers::FirewalldCommand.zone_remove(zone_xml, "masquerade", {} of String => String).must_be_nil
    end

    it "splits a port value across the port/protocol attributes" do
      element, attrs = Krikri::PluginHelpers::FirewalldCommand.zone_element("port", "8080/udp")
      element.must_equal("port")
      attrs.must_equal({"port" => "8080", "protocol" => "udp"})
    end

    it "builds a no-attribute element for the boolean things" do
      element, attrs = Krikri::PluginHelpers::FirewalldCommand.zone_element("icmp_block_inversion", "true")
      element.must_equal("icmp-block-inversion")
      attrs.must_be_empty
    end

    it "builds a forward-port element with to-addr omitted when absent" do
      entry = JSON.parse(%({"port": 8080, "proto": "tcp", "toport": 8090}))
      element, attrs = Krikri::PluginHelpers::FirewalldCommand.forward_port_element(entry)
      element.must_equal("forward-port")
      attrs.must_equal({"port" => "8080", "protocol" => "tcp", "to-port" => "8090"})

      entry = JSON.parse(%({"port": 8080, "proto": "tcp", "toport": 8090, "toaddr": "10.0.0.1"}))
      _element, attrs = Krikri::PluginHelpers::FirewalldCommand.forward_port_element(entry)
      attrs.must_equal({"port" => "8080", "protocol" => "tcp", "to-port" => "8090", "to-addr" => "10.0.0.1"})
    end

    it "sets the target attribute, and removes it for default" do
      content = Krikri::PluginHelpers::FirewalldCommand.zone_set_target(zone_xml, "DROP")
      content.must_include(%(<zone target="DROP">))
      Krikri::PluginHelpers::FirewalldCommand.zone_set_target(content, "default").wont_include("target=")
    end
  end

  # The query/add/remove commands are executed through /bin/bash -c (the
  # plugin's remote_exec), so a task param carrying a shell metacharacter
  # must arrive at the firewall CLI as a literal argv word, never as
  # shell syntax.
  describe "shell-injection regression" do
    it "escapes a zone carrying an apostrophe-breakout payload" do
      payload = "pub'; touch /tmp/krikri-spec-fw-pwn; #"
      cmd = Krikri::PluginHelpers::FirewalldCommand.add_command(payload, "service", "http")
      cmd.must_equal("firewall-offline-cmd --zone='pub'\\''; touch /tmp/krikri-spec-fw-pwn; #' --add-service='http'")

      # Swap the binary for printf so a real bash -c reveals exactly what
      # argv each token would become - the zone must be ONE word.
      File.delete("/tmp/krikri-spec-fw-pwn") if File.exists?("/tmp/krikri-spec-fw-pwn")
      stdout = IO::Memory.new
      Process.new("/bin/bash", ["-c", cmd.sub("firewall-offline-cmd ", "printf '[%s]' ")], output: stdout).wait
      stdout.to_s.must_equal("[--zone=#{payload}][--add-service=http]")
      File.exists?("/tmp/krikri-spec-fw-pwn").must_equal(false)
    end

    it "escapes an embedded apostrophe inside a rich_rule value" do
      value = %(rule family="ipv4' ; touch /tmp/krikri-spec-fw-pwn; ' accept)
      cmd = Krikri::PluginHelpers::FirewalldCommand.add_command("public", "rich_rule", value)
      cmd.must_equal(
        %(firewall-offline-cmd --zone=public --add-rich-rule='rule family="ipv4'\\'' ; touch /tmp/krikri-spec-fw-pwn; '\\'' accept')
      )
    end

    it "escapes an apostrophe inside a forward-port value" do
      cmd = Krikri::PluginHelpers::FirewalldCommand.forward_port_add_command(
        "public", "port=80:proto=tcp:toport=8080'; touch /tmp/x; #"
      )
      cmd.must_equal(
        "firewall-offline-cmd --zone=public --add-forward-port='port=80:proto=tcp:toport=8080'\\''; touch /tmp/x; #'"
      )
    end
  end

  describe "list_command/thing_list (firewall-cmd --list-* output)" do
    it "builds the --list-<flag>s probe Ansible's list-membership transactions use" do
      Krikri::PluginHelpers::FirewalldCommand.list_command("public", "service")
        .must_equal("firewall-cmd --zone=public --list-services")
      Krikri::PluginHelpers::FirewalldCommand.list_command("public", "icmp_block")
        .must_equal("firewall-cmd --zone=public --list-icmp-blocks")
      Krikri::PluginHelpers::FirewalldCommand.list_command("public", "protocol")
        .must_equal("firewall-cmd --zone=public --list-protocols")
      Krikri::PluginHelpers::FirewalldCommand.list_command("public", "source")
        .must_equal("firewall-cmd --zone=public --list-sources")
      Krikri::PluginHelpers::FirewalldCommand.list_command("public", "interface")
        .must_equal("firewall-cmd --zone=public --list-interfaces")
    end

    it "splits the space-separated one-line output real firewall-cmd prints" do
      Krikri::PluginHelpers::FirewalldCommand.thing_list("dhcpv6-client http ssh\n")
        .must_equal(["dhcpv6-client", "http", "ssh"])
    end

    it "treats empty output as no entries" do
      Krikri::PluginHelpers::FirewalldCommand.thing_list("\n").must_equal([] of String)
    end

    it "marks exactly the transactions whose Ansible probe is a list membership" do
      %w[service icmp_block protocol interface].each do |thing|
        Krikri::PluginHelpers::FirewalldCommand.listed_thing?(thing).must_equal(true)
      end
      # port/forward_port/rich_rule/masquerade/forward/icmp_block_inversion
      # are probed by Ansible with a real query flag instead, and source
      # stays on the query path because --query-source normalizes a MAC
      # the way firewalld stores it.
      %w[port forward_port rich_rule masquerade forward icmp_block_inversion source].each do |thing|
        Krikri::PluginHelpers::FirewalldCommand.listed_thing?(thing).must_equal(false)
      end
    end
  end
end
