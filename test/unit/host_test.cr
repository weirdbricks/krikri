require "../minitest_helper"
require "../../src/krikri/host"

describe Krikri::Host do
  describe ".from_json" do
    it "parses a host with a user and port" do
      host = Krikri::Host.from_json(JSON.parse(%({"name": "web1", "user": "deploy", "port": 2222})))

      host.name.must_equal("web1")
      host.user.must_equal("deploy")
      host.port.must_equal(2222)
    end

    it "leaves port nil (ssh config decides) when absent" do
      host = Krikri::Host.from_json(JSON.parse(%({"name": "web1", "user": "deploy"})))
      host.port.must_be_nil
    end

    it "leaves user nil when the key is simply absent" do
      host = Krikri::Host.from_json(JSON.parse(%({"name": "localhost"})))
      host.user.must_be_nil
    end

    it "leaves user nil when the key is present but JSON null (regression: .try(&.as_s) used to raise here)" do
      # This is exactly what an inventory host declared without an explicit
      # user (e.g. `localhost ansible_connection=local`, no ansible_user=)
      # serializes as: build_plugin_config always emits the "user" key,
      # and host.user being Crystal nil becomes JSON null, not an absent key.
      host = Krikri::Host.from_json(JSON.parse(%({"name": "localhost", "user": null, "port": 22})))
      host.user.must_be_nil
      host.name.must_equal("localhost")
    end

    it "leaves port nil when the key is present but JSON null" do
      host = Krikri::Host.from_json(JSON.parse(%({"name": "localhost", "port": null})))
      host.port.must_be_nil
    end
  end

  describe "#connection_host" do
    it "returns the inventory hostname when no ansible_host is set" do
      host = Krikri::Host.new("web1")
      host.connection_host.must_equal("web1")
    end

    it "returns ansible_host when set in vars" do
      host = Krikri::Host.new("web1")
      host.vars["ansible_host"] = JSON::Any.new("10.0.0.1")
      host.connection_host.must_equal("10.0.0.1")
    end

    it "returns ansible_host even when it matches the inventory name" do
      host = Krikri::Host.new("web1")
      host.vars["ansible_host"] = JSON::Any.new("web1")
      host.connection_host.must_equal("web1")
    end

    it "prefers ansible_host over the inventory name when both exist" do
      host = Krikri::Host.new("db.internal")
      host.vars["ansible_host"] = JSON::Any.new("192.168.1.50")
      host.connection_host.must_equal("192.168.1.50")
    end

    it "handles an ansible_host that is set but null gracefully" do
      host = Krikri::Host.new("web1")
      host.vars["ansible_host"] = JSON::Any.new(nil)
      host.connection_host.must_equal("web1")
    end

    it "prefers ansible_ssh_host over ansible_host (ansible-core ssh host option order)" do
      host = Krikri::Host.new("web1")
      host.vars["ansible_host"] = JSON::Any.new("10.0.0.1")
      host.vars["ansible_ssh_host"] = JSON::Any.new("127.0.0.1")
      host.connection_host.must_equal("127.0.0.1")
    end

    it "uses ansible_ssh_host alone when ansible_host is unset" do
      host = Krikri::Host.new("web1")
      host.vars["ansible_ssh_host"] = JSON::Any.new("127.0.0.1")
      host.connection_host.must_equal("127.0.0.1")
    end
  end
end
