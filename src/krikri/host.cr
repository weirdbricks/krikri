require "json"
require "./var_origin"
require "./connection_settings"

module Krikri
  # Represents a target host for automation
  class Host
    property name : String
    property user : String?
    # nil means "the user never specified a port" - not the same thing as
    # port 22. Only an explicit `ansible_port` (inventory/CLI) sets this;
    # when nil, SSHManager omits `-p` entirely so ssh's own resolution
    # (~/.ssh/config Port directives, /etc/ssh/ssh_config) takes over,
    # matching Ansible's ssh connection plugin. An explicit port
    # still overrides ssh's config exactly as `-p` always has.
    property port : Int32?
    property vars : Hash(String, JSON::Any)
    # Where each of this host's inventory vars was defined - real
    # ansible-core labels a name-template error inside an inventory value
    # with the DEFINING INVENTORY LINE (no column; the excerpt's caret is
    # a full-line run). Only inventory-sourced vars carry an entry; vars
    # a host picks up elsewhere never consult this.
    property var_origins : Hash(String, VarOrigin)
    # True when the host entry came from an `add_host:` action (or was
    # merged into one) rather than the static inventory. TaskExecutor's
    # hostvars builder enriches such hosts' entries with the play magic
    # variables Ansible exposes on every hostvars entry.
    property? from_add_host : Bool = false
    # Ansible's PlayContext.update_vars() copies the RESOLVED connection
    # into a task's vars only AFTER VariableManager.get_vars() built the
    # `vars` snapshot, so a connection that came from the -c default is
    # not a variable there. -c has to write the value into vars (the
    # connection layer reads it from there), so this flag keeps the
    # distinction for the snapshot (issue #2290).
    property? connection_from_cli : Bool = false
    # The inventory source that FIRST declared this host - the file whose
    # parse created it, or the raw host-list string for `-i web1,web2,`.
    # Ansible's InventoryData.add_host writes inventory_file/inventory_dir
    # onto the host as ordinary vars at creation time and only for a host
    # it does not already know (inventory/data.py, "set to 'first source'
    # in which host was encountered"), so a later source declaring the same
    # host does NOT move them (issue #2792). Held apart from #vars because
    # task_executor's path magic vars read it per host rather than from the
    # run-global -i value.
    property inventory_source : String? = nil
    # The vault failure reason ("Decryption failed ...") of a
    # group_vars/host_vars file that applies to this host and no supplied
    # secret could open. ansible reads those vars lazily, when a play
    # first touches the host, so this is recorded at inventory-parse time
    # and only surfaced by the play loop (a play whose hosts never touch
    # the file runs normally) - see InventoryParser.apply_vars_file.
    property vault_error : String? = nil

    def initialize(@name : String, @user : String? = nil, @port : Int32? = nil)
      @vars = Hash(String, JSON::Any).new
      @var_origins = Hash(String, VarOrigin).new
    end

    # Create from JSON (for plugin communication). Uses the `?` variants
    # (as_s?/as_i?) rather than `.try(&.as_s)`: `try` only guards against a
    # missing key (Crystal nil), not a key present with a JSON `null`
    # value - `{"user": null}.try(&.as_s)` still raises, since the JSON::Any
    # itself is non-nil even though it wraps null. A host declared without
    # an explicit user (e.g. `localhost ansible_connection=local`, with no
    # ansible_user=) serializes exactly that way.
    def self.from_json(json : JSON::Any) : Host
      Host.new(
        name: json["name"].as_s,
        user: json["user"]?.try(&.as_s?),
        # JSON null (an un-set port serialized from a nilable Host) stays
        # nil - same tri-state as the property above.
        port: json["port"]?.try(&.as_i?)
      )
    end

    # The address the SSH/transport layer actually connects to, resolved
    # through the one shared ConnectionSettings ladder so the deprecated
    # ansible_ssh_host alias outranks ansible_host exactly as it does on
    # the wire (issue #3720/#3999).
    def connection_host : String
      ConnectionSettings.connection_host(self, nil)
    end
  end
end
