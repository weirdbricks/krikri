require "json"
require "../base_action_plugin"
require "../param_sentinels"

module Krikri
  # add_host: (ansible.builtin.addhost) as a controller-side action plugin -
  # Ansible's own add_host is action-plugin-only (no target-side
  # module exists), and its entire effect is a controller-side inventory
  # mutation, so a remote round trip would be meaningless. The plugin
  # mutates the ONE shared Inventory instance every play's host-pattern
  # resolution reads from (krikri-playbook.cr's own `inventory` local,
  # same object handed to every TaskExecutor) - that mutation is the whole
  # feature: a host added in play 1 only shows up when play 2's `hosts:`
  # pattern is resolved because play 2 re-calls Inventory#get_hosts on the
  # same object. It is deliberately NOT added to the current play's own
  # host list (already fixed before the task ran) - Ansible behaves
  # the same way, verified.
  #
  # Out of scope on purpose: exact host-var precedence layering for the
  # new host (its vars are plain host vars, same as any inventory-parsed
  # host), delegate_to: against a dynamically-added host, and inventory
  # plugins re-running over the mutated inventory.
  class AddHostActionPlugin < ActionPlugin
    # Real precedence (add_host.py's args.get chains): the host name is
    # the FIRST PRESENT of name/hostname/host; the group source the first
    # present of groupname/groups/group. `host` and `group` are NOT in
    # Ansible's special_args set, so they additionally land in the new
    # host's vars.
    NAME_PARAMS  = {"name", "hostname", "host"}
    GROUP_PARAMS = {"groupname", "groups", "group"}

    # Ansible's own special_args - the only params NOT copied into the new
    # host's vars (add_host.py's host_vars loop).
    SPECIAL_PARAMS = {"name", "hostname", "groupname", "groups"}

    # Python's two port patterns from ansible/parsing/utils/addresses.py:
    # a bracketed expression (the only way to give an IPv6 address a port,
    # so it allows colons inside the brackets) and a bare one (whose host
    # part excludes ':' outside brackets, so "a:b:22" never matches the
    # bare pattern and the bracketed one only matches with brackets).
    HOSTPORT_BRACKETED = /\A\[(.+)\]:([0-9]+)\z/
    HOSTPORT_PATTERN   = /\A((?:[^:\[\]]|\[[^\]]*\])*):([0-9]+)\z/

    # parse_address's host validation, minus the [x:y] range alternatives:
    # add_host asks for allow_ranges=False, so any name carrying a '['
    # raises there and then falls into the action's give-back-the-original
    # handler before a split could stand (see #split_host_port).
    IPV4_OCTET       = "(?:[01]?[0-9]{1,2}|2[0-4][0-9]|25[0-5])"
    IPV4_PATTERN     = Regex.new("\\A#{IPV4_OCTET}(?:\\.#{IPV4_OCTET}){3}\\z")
    HOSTNAME_LABEL   = "[\\w](?:[\\w_-])*(?<![_-])"
    HOSTNAME_PATTERN = Regex.new("\\A#{HOSTNAME_LABEL}(?:\\.#{HOSTNAME_LABEL})*\\z")
    IPV6_COMPONENT   = "[0-9a-f]{1,4}"
    # Python's ipv6 pattern, whose [x:y] range alternatives are dropped
    # here: add_host asks parse_address for allow_ranges=False, so a name
    # carrying a '[' never keeps a split anyway (see #split_host_port).
    IPV6_ALTERNATIVES = [
      "(?:#{IPV6_COMPONENT}:){7}#{IPV6_COMPONENT}",
      "(?:#{IPV6_COMPONENT}:){1,6}:",
      "(?:#{IPV6_COMPONENT}:)(?::#{IPV6_COMPONENT}){1,6}",
      "(?:#{IPV6_COMPONENT}:){2}(?::#{IPV6_COMPONENT}){1,5}",
      "(?:#{IPV6_COMPONENT}:){3}(?::#{IPV6_COMPONENT}){1,4}",
      "(?:#{IPV6_COMPONENT}:){4}(?::#{IPV6_COMPONENT}){1,3}",
      "(?:#{IPV6_COMPONENT}:){5}(?::#{IPV6_COMPONENT}){1,2}",
      "(?:#{IPV6_COMPONENT}:){6}(?::#{IPV6_COMPONENT})",
      ":(?::#{IPV6_COMPONENT}){1,6}",
      "#{IPV6_COMPONENT}?::",
      "(?:0:){6}(?:#{IPV6_COMPONENT}\\.){3}#{IPV6_COMPONENT}",
      "::(?:ffff:)?(?:#{IPV6_COMPONENT}\\.){3}#{IPV6_COMPONENT}",
      "(?:0:){5}ffff:(?:#{IPV6_COMPONENT}\\.){3}#{IPV6_COMPONENT}",
    ]
    IPV6_PATTERN = Regex.new("\\A(?:#{IPV6_ALTERNATIVES.join('|')})\\z", Regex::Options::IGNORE_CASE)

    def execute : ActionResult
      inventory = @inventory
      unless inventory
        return ActionResult.failure("add_host: no inventory available in this context")
      end

      # Real add_host pops `_raw_params` first and requires a Mapping there:
      # free-form string tokens without '=' reach the action as that raw
      # string and fail AnsibleActionFail with the tagged-str type name.
      if raw = @params["_raw_params"]?
        unless raw.empty?
          return ActionResult.action_failure(
            "Invalid raw parameters passed, requires a dictionary/mapping got a  <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>")
        end
      end

      # Ansible's action raises AnsibleActionFail BEFORE anything else when
      # the name chain resolves to None (add_host.py: "name, host or
      # hostname needs to be provided") - an ACTION-level failure, so no
      # "Module failed." segment anywhere. The executor's
      # add_host_literal_type_failure hook already catches the None
      # values it can see (absent key aside); this is the absent-key
      # fallback.
      name = find_param(NAME_PARAMS)
      unless name
        return ActionResult.action_failure("name, host or hostname needs to be provided")
      end

      # A `host:port` name is split before anything else, and the port
      # re-added as the `ansible_ssh_port` host var - see #split_host_port.
      name, port = split_host_port(name)

      # Real builds new_groups BEFORE it touches the inventory, so a
      # "Groups must be specified as a list." raise leaves it untouched.
      group_names = parse_group_names

      # `add_host`'s registered result carries the TASK's OWN args as
      # host_vars (minus Ansible's special_args), never the host's
      # accumulated vars: re-adding an inventory host reports only what
      # this task passed, while the host keeps every var it already had
      # (live-verified vs 2.21.6: re-adding kpg1 with `ansible_user: bob`
      # registers host_vars {"ansible_user": "bob"} alone).
      host_vars = build_host_vars(port)

      changed, failure = add_to_inventory(inventory, name, host_vars, group_names)
      return ActionResult.final(failure) if failure

      extra = {
        "add_host" => JSON::Any.new({
          "host_name" => JSON::Any.new(name),
          "groups"    => JSON::Any.new(group_names.map { |group_name| JSON::Any.new(group_name) }),
          "host_vars" => JSON::Any.new(host_vars),
        }),
      }
      ActionResult.final(ActionResult.plugin_result_json(changed, false, "", extra, key_order: ["changed", "add_host", "failed"]))
    end

    # Real add_dynamic_host, in its own order: a NEW host joins 'all'
    # first, then the vars merge, then the group loop - which is what makes
    # an empty group name fail AFTER the host and its vars are already in
    # the inventory (see the group loop). Returns the result's `changed`
    # flag and, when an unusable group name aborts the loop, the task
    # failure to report.
    private def add_to_inventory(inventory : Inventory, name : String, host_vars : Hash(String, JSON::Any),
                                 group_names : Array(String)) : Tuple(Bool, JSON::Any?)
      existing = inventory.hosts[name]?
      host = existing || Host.new(name)
      # Only a NEWLY CREATED host counts as dynamically added: real
      # add_dynamic_host re-adds an existing host WITHOUT touching the
      # 'all' group (no add_host call for a known name), so re-running
      # add_host: on an inventory host must not move it in groups['all'] -
      # the flag is what the groups magic var's ordering keys off.
      host.from_add_host = true unless existing

      # Real add_dynamic_host's own `changed` bookkeeping, which is what
      # the registered result, the recap counter and handler notification
      # all read: true for a new host, for a var merge that actually
      # alters the host's vars, for a group this creates and for a group
      # the host was not already in - false otherwise (live-verified vs
      # 2.21.6: a second identical add_host for the same host prints
      # `ok:`, not `changed:`).
      changed = false
      unless existing
        inventory.add_host(host)
        inventory.get_or_create_group("all").add_host(host)
        changed = true
      end

      # Real's combine_vars(host.get_vars(), host_vars): this task's vars
      # win per key, keys it does not name keep their existing value.
      host_vars.each do |key, value|
        changed = true unless host.vars[key]? == value
        host.vars[key] = value
      end

      # Mirror InventoryParser's own ansible_user/ansible_port handling -
      # the SSH/connection layer reads Host#user/#port, not just vars.
      host.user = host.vars["ansible_user"]?.try(&.as_s?) || host.user
      if (port_var = host.vars["ansible_port"]?) && (port_i = port_var.as_i? || port_var.as_s?.try(&.to_i?))
        host.port = port_i
      end

      group_names.each do |group_name|
        # Real's inventory raises AnsibleError("Invalid empty/false group
        # name provided: %s") for an empty group name - and it does so
        # while walking this same list, i.e. AFTER the host is in 'all'
        # and its vars merged, so a task that ignores the error still sees
        # the host and every group added before the empty one
        # (live-verified vs 2.21.6, issue #2630).
        if group_name.empty?
          return {changed, Krikri.add_host_inventory_failure("Invalid empty/false group name provided:")}
        end
        changed = true unless inventory.groups.has_key?(group_name)
        group = inventory.get_or_create_group(group_name)
        changed = true unless group.hosts.has_key?(host.name)
        group.add_host(host)
      end

      {changed, nil}
    end

    # The task's own args as native host variables - Ansible hands the
    # action their real YAML types, so `ansible_port: 2222` lands as an int
    # and `foo: ~` as None instead of either one's demoted text. The
    # plugin opts out of ActionPluginManager's marker stripping for
    # exactly this (see #native_param).
    private def build_host_vars(port : Int64? = nil) : Hash(String, JSON::Any)
      host_vars = Hash(String, JSON::Any).new
      @params.each do |raw_key, value|
        key = Krikri.module_param_key_text(raw_key)
        next if SPECIAL_PARAMS.includes?(key)
        # Only free-form raw params and real Ansible's reserved `_ansible_*`
        # namespace are engine-injected; any other key (even `_verbosity` or
        # `_krikri_*`) is a user-supplied host var and must survive.
        next if key == "_raw_params" || key.starts_with?("_ansible_")
        host_vars[key] = native_param(value)
      end
      # A `host:port` name re-adds its port as a host var, exactly where
      # real's `args['ansible_ssh_port'] = port` puts it: part of the same
      # key set, overwriting a user-passed value.
      host_vars["ansible_ssh_port"] = JSON::Any.new(port) if port
      # Keys SORTED, whatever order the task wrote them in: real's args
      # dict reaches add_host.py's host_vars loop already sorted, so the
      # registered dict reprs as {'aa_var': ..., 'zz_var': ...} for a task
      # that writes zz_var first (live-verified vs 2.21.6, issue #2630).
      sorted = Hash(String, JSON::Any).new
      host_vars.keys.sort!.each { |key| sorted[key] = host_vars[key] }
      sorted
    end

    # One param value in its native form: the parser's non-string-literal
    # markers (a YAML int/float/bool literal, or a non-string member of a
    # literal list) decode to their JSON value, the explicit-null sentinel
    # to null, and everything else - including a whole-span template's
    # rendered text - stays the string Ansible would also produce there.
    private def native_param(value : String) : JSON::Any
      return JSON::Any.new(nil) if value == Krikri::NONE_SENTINEL
      if scalar = Krikri.non_string_scalar(value)
        return scalar
      end
      # The parser comma-joins list params whose members include non-string
      # scalars (`lst: [a, 1, true]`) with NON_STRING_MEMBER_PREFIX markers.
      # Decode the members back into a real list with their native types;
      # calling only the scalar member helper leaked the marker text into
      # the host var / registered result.
      if members = Krikri.non_string_list_members(value)
        return JSON::Any.new(members)
      end
      Krikri.non_string_member_scalar(value) ||
        JSON::Any.new(value)
    end

    # Ansible's groups handling (add_host.py: `groups = args.get('groupname',
    # args.get('groups', args.get('group', '')))`): the FIRST PRESENT key
    # wins even when its value is null, the whole source is gated on Python
    # truthiness BEFORE the list/str check (`groups: ~` / `0` / `false` /
    # `""` all mean "no groups"), a list is used as-is, a plain string
    # splits on commas, and anything else raises AnsibleActionFail "Groups
    # must be specified as a list." - the executor's
    # add_host_literal_type_failure hook, which needs the param's Origin
    # for that block, catches the non-string shapes before this runs.
    #
    # Each member is appended STRIPPED but deduped against the UNSTRIPPED
    # text, so "a, b , c,a" yields [a, b, c] while ["dup", "dup", " dup "]
    # yields [dup, dup] - and an empty member survives as "" (real's
    # inventory then rejects it, see #execute).
    private def parse_group_names : Array(String)
      raw = first_present(GROUP_PARAMS)
      return [] of String unless raw

      source = group_source(raw)
      return [] of String unless python_truthy?(source)

      members = case value = source.raw
                when String then value.split(',')
                when Array  then value.map { |item| item.as_s? || Krikri.python_str_scalar(item) }
                else             return [] of String
                end

      seen = Set(String).new
      names = [] of String
      members.each do |member|
        next unless seen.add?(member)
        names << member.strip
      end
      names
    end

    # The group source as a native value: a literal's parsed type, an
    # explicit null, a container a whole-span `{{ some_list }}` template
    # rendered to (its own JSON text - the parser marks a literal list, so
    # this only affects the templated form), or the plain text itself.
    private def group_source(raw : String) : JSON::Any
      return JSON::Any.new(nil) if raw == Krikri::NONE_SENTINEL
      if members = Krikri.list_param_members(raw)
        return JSON::Any.new(members)
      end
      if native = Krikri.non_string_scalar(raw) || Krikri.non_string_member_scalar(raw)
        return native
      end
      stripped = raw.strip
      if stripped.starts_with?('[') || stripped.starts_with?('{')
        parsed = begin
          JSON.parse(stripped)
        rescue JSON::ParseException
          nil
        end
        return parsed if parsed
      end
      JSON::Any.new(raw)
    end

    # Python's truthiness for the group source - what add_host.py's bare
    # `if groups:` tests.
    private def python_truthy?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil     then false
      when Bool    then raw
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      when String  then !raw.empty?
      when Array   then !raw.empty?
      when Hash    then !raw.empty?
      else              true
      end
    end

    # The first key of *keys* that is PRESENT at all, whatever its value -
    # Ansible's args.get chain, where a key holding None still wins over a
    # later key.
    private def first_present(keys) : String?
      keys.each do |key|
        if value = @params[key]?
          return value
        end
      end
      nil
    end

    private def find_param(keys) : String?
      keys.each do |key|
        value = @params[key]?
        # Ansible's args.get chain only skips an ABSENT key (and a key
        # whose value is None): an empty or whitespace-only string is a
        # present, perfectly usable value there, so whitespace-only names
        # must reach inventory (live-verified vs 2.21.6 - `name: "   "`
        # adds a host literally named spaces).
        return value if value && value != Krikri::NONE_SENTINEL
      end
      nil
    end

    # Ansible's add_host parses a `host:port` suffix off the name with
    # parse_address(new_name, allow_ranges=False) and re-adds the port as
    # the `ansible_ssh_port` host var; the whole call sits in a
    # try/except that keeps the name VERBATIM when it fails, so only a
    # name whose host part is a real hostname/IPv4/IPv6 loses its port
    # (live-verified vs 2.21.6: `name: h9:2222` adds host "h9" with
    # ansible_ssh_port=2222, while "a:b:22", "h/a:22" and "h[1:3]:22" stay
    # whole - brackets because allow_ranges=False refuses a range).
    private def split_host_port(name : String) : Tuple(String, Int64?)
      match = HOSTPORT_BRACKETED.match(name) || HOSTPORT_PATTERN.match(name)
      return {name, nil} unless match

      host = match[1]
      port = match[2].to_i64
      return {name, nil} if host.includes?('[')
      return {host, port} if host_address?(host)
      {name, nil}
    end

    private def host_address?(host : String) : Bool
      return false if host.empty?
      HOSTNAME_PATTERN.matches?(host) || IPV4_PATTERN.matches?(host) || IPV6_PATTERN.matches?(host)
    end
  end
end
