require "json"
require "set"
require "./docker_resources"
require "./docker_healthcheck"

module Krikri
  module PluginHelpers
    # Pure param-preprocessing for docker_container, mirroring
    # community.docker's `_module_container` preprocessors: expected-vs-
    # container comparison operands are built here and reused both for
    # the create payload and for idempotency diffing.
    module DockerContainerOptions
      extend self

      VOLUME_PERMISSIONS = %w[rw ro z Z consistent delegated cached rprivate private rshared shared rslave slave nocopy].to_set

      # `value_type` records are the (comparison_type, default mode,
      # updatable?) triple from real's Option table.
      record FieldSpec, comparison_type : String, default_mode : String, updatable : Bool

      FIELDS = {
        "auto_remove"         => FieldSpec.new("value", "strict", false),
        "blkio_weight"        => FieldSpec.new("value_int", "strict", true),
        "capabilities"        => FieldSpec.new("set", "allow_more_present", false),
        "cap_drop"            => FieldSpec.new("set", "allow_more_present", false),
        "cgroupns_mode"       => FieldSpec.new("value", "strict", false),
        "cgroup_parent"       => FieldSpec.new("value", "strict", false),
        "command"             => FieldSpec.new("list", "strict", false),
        "cpu_period"          => FieldSpec.new("value_int", "strict", true),
        "cpu_quota"           => FieldSpec.new("value_int", "strict", true),
        "cpus"                => FieldSpec.new("value_int", "strict", false),
        "cpu_shares"          => FieldSpec.new("value_int", "strict", true),
        "cpuset_cpus"         => FieldSpec.new("value", "strict", true),
        "cpuset_mems"         => FieldSpec.new("value", "strict", true),
        "detach"              => FieldSpec.new("value_bool", "strict", false),
        "devices"             => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_read_bps"     => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_write_bps"    => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_read_iops"    => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_write_iops"   => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_requests"     => FieldSpec.new("set(dict)", "allow_more_present", false),
        "device_cgroup_rules" => FieldSpec.new("list", "strict", false),
        "dns_servers"         => FieldSpec.new("list", "strict", false),
        "dns_opts"            => FieldSpec.new("set", "allow_more_present", false),
        "dns_search_domains"  => FieldSpec.new("list", "strict", false),
        "domainname"          => FieldSpec.new("value", "strict", false),
        "entrypoint"          => FieldSpec.new("list", "strict", false),
        "env"                 => FieldSpec.new("set", "allow_more_present", false),
        "etc_hosts"           => FieldSpec.new("set", "allow_more_present", false),
        "exposed_ports"       => FieldSpec.new("set", "allow_more_present", false),
        "groups"              => FieldSpec.new("set", "allow_more_present", false),
        "healthcheck"         => FieldSpec.new("dict", "allow_more_present", false),
        "hostname"            => FieldSpec.new("value", "strict", false),
        "image"               => FieldSpec.new("value", "strict", false),
        "init"                => FieldSpec.new("value_bool", "strict", false),
        "interactive"         => FieldSpec.new("value_bool", "strict", false),
        "ipc_mode"            => FieldSpec.new("value", "strict", false),
        "kernel_memory"       => FieldSpec.new("value_int", "strict", true),
        "labels"              => FieldSpec.new("dict", "allow_more_present", false),
        "links"               => FieldSpec.new("set", "allow_more_present", false),
        "log_driver"          => FieldSpec.new("value", "strict", false),
        "log_options"         => FieldSpec.new("dict", "allow_more_present", false),
        "mac_address"         => FieldSpec.new("value", "strict", false),
        "memory"              => FieldSpec.new("value_int", "strict", true),
        "memory_reservation"  => FieldSpec.new("value_int", "strict", true),
        "memory_swap"         => FieldSpec.new("value_int", "strict", true),
        "memory_swappiness"   => FieldSpec.new("value_int", "strict", false),
        "mounts"              => FieldSpec.new("set(dict)", "allow_more_present", false),
        "network_mode"        => FieldSpec.new("value", "strict", false),
        "networks"            => FieldSpec.new("set(dict)", "allow_more_present", false),
        "oom_killer"          => FieldSpec.new("value_bool", "strict", false),
        "oom_score_adj"       => FieldSpec.new("value_int", "strict", false),
        "pid_mode"            => FieldSpec.new("value", "strict", false),
        "pids_limit"          => FieldSpec.new("value_int", "strict", false),
        "platform"            => FieldSpec.new("value", "strict", false),
        "privileged"          => FieldSpec.new("value_bool", "strict", false),
        "publish_all_ports"   => FieldSpec.new("value_bool", "strict", false),
        "published_ports"     => FieldSpec.new("dict", "allow_more_present", false),
        "read_only"           => FieldSpec.new("value_bool", "strict", false),
        "restart_policy"      => FieldSpec.new("value", "strict", true),
        "restart_retries"     => FieldSpec.new("value_int", "strict", true),
        "runtime"             => FieldSpec.new("value", "strict", false),
        "security_opts"       => FieldSpec.new("set", "allow_more_present", false),
        "shm_size"            => FieldSpec.new("value_int", "strict", false),
        "stop_signal"         => FieldSpec.new("value", "strict", false),
        "stop_timeout"        => FieldSpec.new("value_int", "ignore", false),
        "storage_opts"        => FieldSpec.new("dict", "allow_more_present", false),
        "sysctls"             => FieldSpec.new("dict", "allow_more_present", false),
        "tmpfs"               => FieldSpec.new("dict", "allow_more_present", false),
        "tty"                 => FieldSpec.new("value_bool", "strict", false),
        "ulimits"             => FieldSpec.new("set(dict)", "allow_more_present", false),
        "user"                => FieldSpec.new("value", "strict", false),
        "userns_mode"         => FieldSpec.new("value", "strict", false),
        "uts"                 => FieldSpec.new("value", "strict", false),
        "volume_driver"       => FieldSpec.new("value", "strict", false),
        "volumes"             => FieldSpec.new("set", "allow_more_present", false),
        "volume_binds"        => FieldSpec.new("set", "allow_more_present", false),
        "volumes_from"        => FieldSpec.new("set", "allow_more_present", false),
        "working_dir"         => FieldSpec.new("value", "strict", false),
      }

      # Aliases that resolve onto a canonical comparison key.
      ALIASES = {
        "ports"            => "published_ports",
        "expose"           => "exposed_ports",
        "exposed"          => "exposed_ports",
        "log_opt"          => "log_options",
        "oom_kill_disable" => "oom_killer",
      }

      # Real OPTIONS group order (community.docker 5.2.1
      # _module_container/base.py): create payload keys, comparison
      # order and update_parameters keys all follow this order, not
      # alphabetical option names.
      OPTIONS_ORDER = %w[
        auto_remove blkio_weight capabilities cap_drop cgroupns_mode
        cgroup_parent command cpu_period cpu_quota cpuset_cpus cpuset_mems
        cpu_shares entrypoint cpus detach interactive devices
        device_read_bps device_write_bps device_read_iops device_write_iops
        device_requests device_cgroup_rules dns_servers dns_opts
        dns_search_domains domainname env etc_hosts groups healthcheck
        hostname image init ipc_mode kernel_memory labels links log_driver
        log_options mac_address memory memory_reservation memory_swap
        memory_swappiness stop_timeout network_mode networks oom_killer
        oom_score_adj pid_mode pids_limit platform privileged read_only
        restart_policy restart_retries runtime security_opts shm_size
        stop_signal storage_opts sysctls tmpfs tty ulimits user userns_mode
        uts volume_driver volumes_from working_dir mounts volumes
        volume_binds exposed_ports publish_all_ports published_ports
      ]

      # Python's str() of a JSON value, with its spellings for booleans
      # (True/False) and None.
      def self.python_str(value : JSON::Any) : String
        raw = value.raw
        case raw
        when String
          raw
        when Bool
          raw ? "True" : "False"
        when Int64
          raw.to_s
        when Float64
          raw.to_s
        when Nil
          "None"
        when Array
          "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
        when Hash
          "{" + raw.map { |key, val| "#{python_repr(JSON::Any.new(key))}: #{python_repr(val)}" }.join(", ") + "}"
        else
          raw.to_s
        end
      end

      # Python repr() for the scalar shapes these options can carry.
      def self.python_repr(value : JSON::Any) : String
        raw = value.raw
        case raw
        when String
          if raw.includes?('\'') && !raw.includes?('"')
            "\"#{raw.gsub("\\", "\\\\").gsub("\"", "\\\"")}\""
          else
            "'#{raw.gsub("\\", "\\\\").gsub("'", "\\'").gsub("\n", "\\n")}'"
          end
        when Bool, Int64, Float64
          python_str(value)
        when Nil
          "None"
        else
          python_str(value)
        end
      end

      def self.raw_dict_param(raw : String?) : Hash(String, JSON::Any)?
        return nil unless raw
        if raw.starts_with?('[')
          parsed = JSON.parse(raw) rescue nil
          arr = parsed.try(&.as_a?)
          return nil unless arr
          result = {} of String => JSON::Any
          arr.each do |item|
            if text = item.as_s?
              key, sep, value = text.partition('=')
              result[key] = JSON::Any.new(sep.empty? ? nil : value)
            elsif h = item.as_h?
              h.each { |key, value| result[key] = value }
            end
          end
          return result
        end
        parsed = JSON.parse(raw) rescue nil
        if h = parsed.try(&.as_h?)
          return h
        end
        return nil unless raw.includes?("=")
        result = {} of String => JSON::Any
        raw.split(',').each do |pair|
          key, _, value = pair.partition('=')
          result[key.strip] = JSON::Any.new(value)
        end
        result
      end

      class Fail < Exception
      end

      # An uncaught exception inside real's module body (an option
      # preprocess ValueError, filesystem error, ...), which Ansible's
      # module wrapper turns into ModuleCrashWording.
      class Crash < Exception
      end

      # An error that real raises as DockerException, caught by
      # DockerAPIEngineDriver.run and reported with its prefix.
      class DockerError < Exception
      end

      def self.fail!(msg : String) : Nil
        raise Fail.new(msg)
      end

      def self.valid_volume_permissions?(mode : String) : Bool
        return false if mode.empty?
        mode.split(',').all? { |part| VOLUME_PERMISSIONS.includes?(part) }
      end

      # A list param's elements: the literal-JSON wire form (leading
      # `[`) verbatim, else comma-split. Members keep their text.
      def self.list_param(raw : String?) : Array(String)?
        return nil unless raw
        items = literal_items(raw)
        return items if items
        return [] of String if raw.empty?
        raw.split(',').map(&.strip)
      end

      def self.items_for(raw : String?, field : String) : Array(String)?
        # DockerContainerOptions has no access to plugin params; the
        # plugin passes already-decoded lists for dict-shaped params.
        _ = field
        list_param(raw)
      end

      def self.literal_items(raw : String) : Array(String)?
        return nil unless raw.starts_with?('[')
        parsed = JSON.parse(raw) rescue nil
        arr = parsed.try(&.as_a?)
        return nil unless arr
        arr.map { |item| item.as_s? || python_str(item) }
      end

      def self.dict_param(raw : String?) : Hash(String, String)?
        return nil unless raw
        if items = literal_items(raw)
          result = Hash(String, String).new
          items.each do |item|
            key, _, value = item.partition('=')
            result[key] = value
          end
          return result
        end
        parsed = JSON.parse(raw) rescue nil
        h = parsed.try(&.as_h?)
        h ? h.transform_values { |value_entry| value_entry.as_s? || value_entry.raw.to_s } : Hash(String, String).new
      end

      def self.dict_list_json(raw : String?) : Array(JSON::Any)?
        return nil unless raw
        return nil unless raw.starts_with?('[')
        parsed = JSON.parse(raw) rescue nil
        parsed.try(&.as_a?)
      end

      def self.raw_list_json(raw : String?) : Array(JSON::Any)?
        dict_list_json(raw)
      end

      def self.bytes(value : String, name : String, unlimited : Bool = false) : Int64
        return -1_i64 if unlimited && (value == "unlimited" || value == "-1")
        DockerResources.human_to_bytes(value)
      rescue ex : Exception
        raise Fail.new("Failed to convert #{name} to bytes: #{ex.message}")
      end

      def self.parse_env_file(path : String) : Hash(String, String)
        result = Hash(String, String).new
        begin
          lines = File.read(path).lines
        rescue ex : File::Error
          errno = ex.os_error.as?(Errno)
          detail = case errno
                   when .try(&.enoent?) then "No such file or directory"
                   when .try(&.eacces?) then "Permission denied"
                   when .try(&.eisdir?) then "Is a directory"
                   else                      ex.message || ex.to_s
                   end
          if errno
            raise Crash.new("[Errno #{errno.value}] #{detail}: '#{path}'")
          end
          raise Crash.new(ex.message || ex.to_s)
        end
        lines.each do |raw_line|
          next if raw_line.starts_with?('#')
          line = raw_line.strip
          next if line.empty?
          key, sep, value = line.partition('=')
          if sep.empty?
            raise DockerError.new("Invalid line in environment file #{path}:\n#{line}")
          end
          result[key] = value
        end
        result
      end

      # The `env` value_type operand: "KEY=VALUE" strings with env_file
      # first, explicit env winning per key.
      def self.environment(env_raw : String?, env_file_raw : String?) : Array(String)?
        return nil unless env_raw || env_file_raw
        merged = Hash(String, String).new
        if file = env_file_raw
          paths = (literal_items(file) || file.split(',').map(&.strip)).reject(&.empty?)
          paths.each do |path|
            parse_env_file(path).each { |key_entry, value_entry| merged[key_entry] = value_entry }
          end
        end
        if env_raw
          raw = raw_dict_param(env_raw)
          if raw
            raw.each do |key_entry, value_entry|
              unless value_entry.raw.is_a?(String)
                raise Fail.new("Non-string value found for env option. Ambiguous env options must be wrapped in quotes to avoid them being interpreted when directly specified in YAML, or explicitly converted to strings when the option is templated. Key: #{key_entry}")
              end
              merged[key_entry] = value_entry.as_s
            end
          end
        end
        merged.map { |key_entry, value_entry| "#{key_entry}=#{value_entry}" }
      end

      def self.preprocess_devices(items : Array(String)) : Array(JSON::Any)
        items.map do |device|
          parts = device.split(':')
          json = {} of String => JSON::Any
          if parts.size == 1
            json["CgroupPermissions"] = JSON::Any.new("rwm")
            json["PathInContainer"] = JSON::Any.new(parts[0])
            json["PathOnHost"] = JSON::Any.new(parts[0])
          elsif parts.size == 2
            json["CgroupPermissions"] = JSON::Any.new("rwm")
            json["PathInContainer"] = JSON::Any.new(parts[1])
            json["PathOnHost"] = JSON::Any.new(parts[0])
          else
            json["CgroupPermissions"] = JSON::Any.new(parts[2])
            json["PathInContainer"] = JSON::Any.new(parts[1])
            json["PathOnHost"] = JSON::Any.new(parts[0])
          end
          JSON::Any.new(json)
        end
      end

      def self.python_int(text : String) : Int64
        stripped = text.strip
        if stripped.matches?(/\A[+-]?\d+\z/)
          return stripped.to_i64
        end
        raise Crash.new("invalid literal for int() with base 10: #{python_repr(JSON::Any.new(text))}")
      end

      def self.preprocess_rate(items : Array(JSON::Any), field : String) : Array(JSON::Any)
        items.map do |item|
          h = item.as_h
          rate_json = if field.ends_with?("_bps")
                        begin
                          JSON::Any.new(DockerResources.human_to_bytes(python_str(h["rate"])))
                        rescue ex : Exception
                          raise Crash.new(ex.message.to_s)
                        end
                      else
                        value = h["rate"]
                        JSON::Any.new(value.raw.is_a?(Number) ? value.as_i64 : python_int(value.as_s? || python_str(value)))
                      end
          entry = {} of String => JSON::Any
          entry["Path"] = JSON::Any.new(h["path"].as_s)
          entry["Rate"] = rate_json
          JSON::Any.new(entry)
        end
      end

      def self.python_truthy(value : JSON::Any?) : Bool
        return false unless value
        case raw = value.raw
        when Nil, Bool
          raw == true
        when String, Array, Hash
          !raw.empty?
        when Int64
          raw != 0
        when Float64
          raw != 0.0
        else
          true
        end
      end

      def self.preprocess_device_requests(items : Array(JSON::Any)) : Array(JSON::Any)
        items.map do |item|
          h = item.as_h
          json = {} of String => JSON::Any
          json["Driver"] = h["driver"]? || JSON::Any.new(nil)
          json["Count"] = h["count"]? || JSON::Any.new(nil)
          json["DeviceIDs"] = h["device_ids"]? || JSON::Any.new(nil)
          caps = h["capabilities"]?
          json["Capabilities"] = if caps && !caps.raw.nil?
                                   if list = caps.as_a?
                                     JSON::Any.new(list.map { |caps_entry| caps_entry.as_a? ? caps_entry : JSON::Any.new([caps_entry]) })
                                   else
                                     JSON::Any.new([JSON::Any.new([caps])])
                                   end
                                 else
                                   JSON::Any.new(nil)
                                 end
          json["Options"] = h["options"]? || JSON::Any.new(nil)
          JSON::Any.new(json)
        end
      end

      def self.preprocess_etc_hosts(dict : Hash(String, String)) : Array(String)
        dict.map { |key_entry, value_entry| "#{key_entry}:#{value_entry}" }
      end

      def self.preprocess_links(items : Array(String), container_name : String) : Array(String)
        items.map do |link|
          parts = link.split(':', 2)
          link_name = parts[0]
          alias_name = parts.size > 1 ? parts[1] : link_name
          "/#{link_name}:/#{container_name}/#{alias_name}"
        end
      end

      def self.preprocess_tmpfs(items : Array(String)) : Hash(String, String)
        result = Hash(String, String).new
        items.each do |spec|
          parts = spec.split(':', 2)
          result[parts[0]] = parts.size > 1 ? parts[1] : ""
        end
        result
      end

      def self.preprocess_ulimits(items : Array(String)) : Array(JSON::Any)
        items.map do |limit|
          pieces = limit.split(':')
          json = {} of String => JSON::Any
          if pieces.size >= 2
            json["Name"] = JSON::Any.new(pieces[0])
            soft = python_int(pieces[1])
            json["Soft"] = JSON::Any.new(soft)
            json["Hard"] = JSON::Any.new(soft)
          end
          if pieces.size == 3
            json["Hard"] = JSON::Any.new(python_int(pieces[2]))
          end
          JSON::Any.new(json)
        end
      end

      # Port preprocessing: returns {exposed (sorted "port/proto"),
      # bindings operand (container_port[/proto] -> [{HostIp, HostPort}])}
      # with the default-ip sentinel left in place for the caller to
      # resolve against the daemon's bridge option.
      DEFAULT_IP_SENTINEL = "[[DEFAULT_IP:iewahhaeB4Sae6Aen8IeShairoh4zeph7xaekoh8Geingunaesaeweiy3ooleiwi]]"

      record PortResult, exposed : Array(String), bindings : Hash(String, Array(JSON::Any)) do
        # real's create payload iterates values["ports"], a sorted list of
        # (int port, proto) tuples, so numeric port order wins there.
        def exposed_for_payload : Array(String)
          exposed.sort_by do |entry|
            port_part, proto = entry.split('/', 2)
            {port_part.to_i64, proto}
          end
        end
      end

      def self.split_colon_ipv6(text : String) : Array(String)
        return text.split(':') unless text.includes?('[')
        result = [] of String
        start = 0
        while start < text.size
          i = text.index('[', start)
          unless i
            result.concat(text[start..].split(':'))
            break
          end
          j = text.index(']', i)
          unless j
            raise Fail.new(%(Cannot find closing "]" in input "#{text}" for opening "[" at index #{i + 1}!))
          end
          head = text[start...i]
          parts = head.split(':')
          result.concat(parts[0...-1]) if parts.size > 1
          last = parts[-1]
          k = text.index(':', j)
          if k.nil?
            result << (last + text[i..])
            start = text.size
          else
            result << (last + text[i...k])
            if k == text.size - 1
              result << ""
              break
            end
            start = k + 1
          end
        end
        result
      end

      def self.parse_port_range(text : String) : Array(Int32)
        if text.includes?('-')
          parts = text.split('-')
          begin
            start_port = parts[0].to_i
            end_port = parts[1].to_i
          rescue
            raise Fail.new(%(Invalid port range: "#{text}"))
          end
          raise Fail.new(%(Invalid port range: "#{text}")) if end_port < start_port || parts.size != 2
          (start_port..end_port).to_a
        else
          begin
            [text.to_i]
          rescue
            raise Fail.new(%(Invalid port: "#{text}"))
          end
        end
      end

      def self.preprocess_ports(published : Array(String), exposed_items : Array(String)) : PortResult # ameba:disable Metrics/CyclomaticComplexity
        binds = Hash(String, Array(JSON::Any)).new
        if published.any? { |port_entry| port_entry == "all" }
          raise Fail.new(%(Specifying "all" in published_ports is no longer allowed. Set publish_all_ports to "true" instead to randomly assign port mappings for those not specified by published_ports.))
        end
        published.each do |port|
          parts = split_colon_ipv6(port)
          container_part = parts[-1]
          protocol = ""
          if container_part.includes?('/')
            container_part, protocol = container_part.split('/', 2)
          end
          container_ports = parse_port_range(container_part)
          port_binds = [] of Tuple(String, String?)
          case parts.size
          when 1
            container_ports.each { port_binds << {DEFAULT_IP_SENTINEL, nil} }
          when 2
            if container_ports.size == 1
              port_binds << {DEFAULT_IP_SENTINEL, parts[0]}
            else
              parse_port_range(parts[0]).each { |port_entry| port_binds << {DEFAULT_IP_SENTINEL, port_entry.to_s} }
            end
          when 3
            ipaddr = parts[0]
            unless ipaddr.matches?(/\A[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\z/) || ipaddr.matches?(/\A\[[0-9a-fA-F:]+(?:\%[^\]\/]+)?\]\z/)
              raise Fail.new("Bind addresses for published ports must be IPv4 or IPv6 addresses, not hostnames. Use the dig lookup to resolve hostnames. (Found hostname: #{ipaddr})")
            end
            ipaddr = ipaddr[1...-1] if ipaddr.matches?(/\A\[[0-9a-fA-F:]+\]\z/)
            if parts[1].empty?
              container_ports.each { port_binds << {ipaddr, nil} }
            elsif container_ports.size == 1
              port_binds << {ipaddr, parts[1]}
            else
              parse_port_range(parts[1]).each { |port_entry| port_binds << {ipaddr, port_entry.to_s} }
            end
          else
            raise Fail.new(%(Invalid port description "#{port}" - expected 1 to 3 colon-separated parts, but got #{parts.size}. Maybe you forgot to use square brackets ([...]) around an IPv6 address?))
          end
          port_binds.each_with_index do |bind, idx|
            key = protocol.empty? ? container_ports[idx].to_s : "#{container_ports[idx]}/#{protocol}"
            entry = {} of String => JSON::Any
            entry["HostIp"] = JSON::Any.new(bind[0])
            entry["HostPort"] = JSON::Any.new(bind[1] || "")
            (binds[key] ||= [] of JSON::Any) << JSON::Any.new(entry)
          end
        end

        exposed = Set(String).new
        exposed_items.each do |raw|
          port_str = raw.strip
          protocol = "tcp"
          if port_str.includes?('/')
            port_str, protocol = port_str.split('/', 2)
          end
          if port_str.includes?('-')
            range = port_str.split('-', 2)
            begin
              start_port = python_int(range[0])
              end_port = python_int(range[1])
            rescue ex : Crash
              raise Fail.new("Cannot parse port range #{python_repr(JSON::Any.new(port_str))}: #{ex.message}")
            end
            if start_port > end_port
              raise Fail.new("Cannot parse port range #{python_repr(JSON::Any.new(port_str))}: start port must be smaller or equal to end port.")
            end
            (start_port..end_port).each { |port_entry| exposed << "#{port_entry}/#{protocol}" }
          else
            begin
              port_no = python_int(port_str)
            rescue ex : Crash
              raise Fail.new("Cannot parse port #{python_repr(JSON::Any.new(port_str))}: #{ex.message}")
            end
            exposed << "#{port_no}/#{protocol}"
          end
        end
        binds.each_key do |key|
          if key.includes?('/')
            port_part, proto = key.split('/', 2)
            exposed << "#{port_part.to_i64}/#{proto}"
          else
            exposed << "#{key.to_i64}/tcp"
          end
        end
        PortResult.new(exposed.to_a.sort, binds)
      end

      def self.normalize_port_key(key : String) : String
        key.includes?('/') ? key : "#{key}/tcp"
      end

      # The mounts operand (the set(dict) comparison value) plus the three
      # create-payload fragments. `combined` is the real create dict for one
      # mount (links normalised), `expected` is the comparison operand.
      record MountsResult, expected : Array(JSON::Any), mounts : Array(JSON::Any), volumes : Hash(String, JSON::Any), binds : Array(String)

      MOUNT_TYPES_WITH_SOURCE_OPTIONAL = %w[tmpfs volume image cluster]

      def self.mount_error(target : String, name : String) : String
        %(The mount point "#{target}" appears twice in the #{name} option)
      end

      def self.preprocess_mounts(mount_items : Array(JSON::Any), volume_items : Array(String), home : String, cwd : String) : MountsResult # ameba:disable Metrics/CyclomaticComplexity
        seen = Hash(String, String).new
        check = ->(target : String, name : String) {
          if (prev = seen[target]?)
            if prev == name
              raise Fail.new(%(The mount point "#{target}" appears twice in the #{name} option))
            else
              raise Fail.new(%(The mount point "#{target}" appears both in the #{name} and #{prev} option))
            end
          end
          seen[target] = name
        }

        expected = [] of JSON::Any
        mounts = [] of JSON::Any
        mount_items.each do |item|
          h = item.as_h
          target = h["target"]?.try(&.as_s?) || ""
          mount_type = h["type"]?.try(&.as_s?) || "volume"
          check.call(target, "mounts")
          source = h["source"]?.try(&.as_s?)
          if source.nil? && !MOUNT_TYPES_WITH_SOURCE_OPTIONAL.includes?(mount_type)
            raise Fail.new(%(source must be specified for mount "#{target}" of type "#{mount_type}"))
          end
          # Type-restricted suboptions (real's _MOUNT_OPTION_TYPES gate).
          {
            "create_mountpoint"         => %w[bind],
            "labels"                    => %w[volume],
            "no_copy"                   => %w[volume],
            "non_recursive"             => %w[bind],
            "propagation"               => %w[bind],
            "read_only_force_recursive" => %w[bind],
            "read_only_non_recursive"   => %w[bind],
            "subpath"                   => %w[volume image],
            "tmpfs_size"                => %w[tmpfs],
            "tmpfs_mode"                => %w[tmpfs],
            "tmpfs_options"             => %w[tmpfs],
            "volume_driver"             => %w[volume],
            "volume_options"            => %w[volume],
          }.each do |opt, types|
            v = h[opt]?
            if v && !v.raw.nil? && !types.includes?(mount_type)
              type_plural = types.size == 1 ? "" : "s"
              type_list = types.join("\", \"")
              raise Fail.new("#{opt} cannot be specified for mount \"#{target}\" of type \"#{mount_type}\" (needs type#{type_plural} \"#{type_list}\")")
            end
          end

          # Streamline options the way real's _preprocess_mounts does.
          tmpfs_size_val : JSON::Any? = nil
          if (v = h["tmpfs_size"]?) && !v.raw.nil?
            begin
              tmpfs_size_val = JSON::Any.new(DockerResources.human_to_bytes(python_str(v)))
            rescue ex : Exception
              raise Fail.new(%(Failed to convert tmpfs_size of mount "#{target}" to bytes: #{ex.message}))
            end
          end
          tmpfs_mode_val : JSON::Any? = nil
          if (v = h["tmpfs_mode"]?) && !v.raw.nil?
            begin
              tmpfs_mode_val = JSON::Any.new(python_str(v).to_i64(8))
            rescue
              raise Fail.new(%(tmp_fs mode of mount "#{target}" is not an octal string!))
            end
          end
          tmpfs_options_val : JSON::Any? = nil
          if (v = h["tmpfs_options"]?) && !v.raw.nil?
            opts = [] of JSON::Any
            v.as_a.each_with_index do |opt, idx|
              oh = opt.as_h
              if oh.size != 1
                raise Fail.new(%(tmpfs_options[#{idx + 1}] of mount "#{target}" must be a one-element dictionary!))
              end
              k, oval = oh.first
              unless k.is_a?(String)
                raise Fail.new(%(key #{python_repr(JSON::Any.new(k))} in tmpfs_options[#{idx + 1}] of mount "#{target}" must be a string!))
              end
              if !oval.raw.nil? && !oval.as_s?
                raise Fail.new(%(value #{python_repr(oval)} in tmpfs_options[#{idx + 1}] of mount "#{target}" must be a string or null/none!))
              end
              opts << JSON::Any.new(oval.raw.nil? ? [JSON::Any.new(k)] : [JSON::Any.new(k), JSON::Any.new(oval.as_s)])
            end
            tmpfs_options_val = JSON::Any.new(opts)
          end
          volume_options_val : JSON::Any? = nil
          if (v = h["volume_options"]?) && !v.raw.nil?
            vd = h["volume_driver"]?.try(&.as_s?)
            if vd && !v.raw.nil? && !(v.as_h?.try(&.empty?))
              volume_options_val = stringify_dict(v)
            end
          end
          labels_val : JSON::Any? = nil
          if (v = h["labels"]?) && !v.raw.nil?
            labels_val = stringify_dict(v)
          end

          exp = {} of String => JSON::Any
          h.each_key do |key|
            value = h[key]?
            next unless value && !value.raw.nil?
            case key
            when "target"
              exp["target"] = value
            when "source"
              exp["source"] = value
            when "type"
              exp["type"] = value
            when "tmpfs_size"
              exp["tmpfs_size"] = tmpfs_size_val if tmpfs_size_val
            when "tmpfs_mode"
              exp["tmpfs_mode"] = tmpfs_mode_val if tmpfs_mode_val
            when "tmpfs_options"
              exp["tmpfs_options"] = tmpfs_options_val if tmpfs_options_val
            when "labels"
              exp["labels"] = labels_val if labels_val
            when "volume_options"
              exp["volume_options"] = volume_options_val if volume_options_val
            when "read_only", "consistency", "propagation", "no_copy", "volume_driver",
                 "non_recursive", "create_mountpoint", "read_only_non_recursive",
                 "read_only_force_recursive", "subpath"
              exp[key] = value
            end
          end
          exp["target"] = JSON::Any.new(target) unless exp.has_key?("target")
          exp["type"] = JSON::Any.new(mount_type) unless exp.has_key?("type")
          expected << JSON::Any.new(exp)

          # Create fragment (real's _set_values_mounts).
          res = {} of String => JSON::Any
          res["Target"] = JSON::Any.new(target)
          res["Source"] = (v = h["source"]?) && !v.raw.nil? ? v : JSON::Any.new(nil)
          res["Type"] = JSON::Any.new(mount_type)
          ro = h["read_only"]?
          res["ReadOnly"] = ro && !ro.raw.nil? ? ro : JSON::Any.new(nil)
          if (v = h["consistency"]?) && !v.raw.nil?
            res["Consistency"] = v
          end
          if mount_type == "bind"
            bopts = {} of String => JSON::Any
            if (v = h["propagation"]?) && !v.raw.nil?
              bopts["Propagation"] = v
            end
            if (v = h["non_recursive"]?) && !v.raw.nil?
              bopts["NonRecursive"] = v
            end
            if (v = h["create_mountpoint"]?) && !v.raw.nil?
              bopts["CreateMountpoint"] = v
            end
            if (v = h["read_only_non_recursive"]?) && !v.raw.nil?
              bopts["ReadOnlyNonRecursive"] = v
            end
            if (v = h["read_only_force_recursive"]?) && !v.raw.nil?
              bopts["ReadOnlyForceRecursive"] = v
            end
            res["BindOptions"] = JSON::Any.new(bopts) unless bopts.empty?
          end
          if mount_type == "volume"
            vopts = {} of String => JSON::Any
            if h["no_copy"]?.try(&.as_bool?) == true
              vopts["NoCopy"] = JSON::Any.new(true)
            end
            if labels_val
              vopts["Labels"] = labels_val
            end
            if (vd = h["volume_driver"]?) && !vd.raw.nil? && !vd.as_s?.try(&.empty?)
              dc = {} of String => JSON::Any
              dc["Name"] = JSON::Any.new(vd.as_s)
              dc["Options"] = volume_options_val if volume_options_val
              vopts["DriverConfig"] = JSON::Any.new(dc)
            end
            if (v = h["subpath"]?) && !v.raw.nil?
              vopts["Subpath"] = v
            end
            res["VolumeOptions"] = JSON::Any.new(vopts) unless vopts.empty?
          end
          if mount_type == "tmpfs"
            topts = {} of String => JSON::Any
            if tmpfs_mode_val && tmpfs_mode_val.as_i64 != 0
              topts["Mode"] = tmpfs_mode_val
            end
            if tmpfs_size_val && tmpfs_size_val.as_i64 != 0
              topts["SizeBytes"] = tmpfs_size_val
            end
            if tmpfs_options_val
              topts["Options"] = tmpfs_options_val
            end
            res["TmpfsOptions"] = JSON::Any.new(topts) unless topts.empty?
          end
          if mount_type == "image"
            iopts = {} of String => JSON::Any
            if (v = h["subpath"]?) && !v.raw.nil?
              iopts["Subpath"] = v
            end
            res["ImageOptions"] = JSON::Any.new(iopts) unless iopts.empty?
          end
          mounts << JSON::Any.new(res)
        end

        # volumes: validation + volume_binds derivation.
        new_vols = [] of String
        volume_items.each do |vol|
          parts = vol.split(':')
          if vol.includes?(':')
            if parts.size == 3
              host, container_path, mode = parts
              unless valid_volume_permissions?(mode)
                raise Fail.new("Found invalid volumes mode: #{mode}")
              end
              host = expand_host(host, home, cwd) if host.starts_with?('~') || host.starts_with?('.')
              check.call(container_path, "volumes")
              new_vols << "#{host}:#{container_path}:#{mode}"
              next
            end
            if parts.size == 2 && !valid_volume_permissions?(parts[1]) && (parts[0].starts_with?('~') || parts[0].starts_with?('.'))
              host = expand_host(parts[0], home, cwd)
              check.call(parts[1], "volumes")
              new_vols << "#{host}:#{parts[1]}:rw"
              next
            end
          end
          check.call(parts[[1, parts.size - 1].min], "volumes")
          new_vols << vol
        end

        binds = [] of String
        volumes_map = Hash(String, JSON::Any).new
        new_vols.each do |vol|
          host : String? = nil
          container_path = vol
          mode = "rw"
          if vol.includes?(':')
            parts = vol.split(':')
            if parts.size == 3
              host, container_path, mode = parts
              unless valid_volume_permissions?(mode)
                raise Fail.new("Found invalid volumes mode: #{mode}")
              end
            elsif parts.size == 2 && !valid_volume_permissions?(parts[1])
              host, container_path, mode = parts[0], parts[1], "rw"
            end
          end
          binds << "#{host}:#{container_path}:#{mode}" if host
          unless host
            next if vol.includes?(':') && vol.split(':').size == 3
            volumes_map[vol] = JSON.parse("{}") unless vol.includes?(':') && vol.split(':').size == 2 && !valid_volume_permissions?(vol.split(':')[1])
          end
        end
        volumes_map = Hash(String, JSON::Any).new
        new_vols.each do |vol|
          parts = vol.split(':')
          next if parts.size == 3
          next if parts.size == 2 && !valid_volume_permissions?(parts[1])
          volumes_map[vol] = JSON.parse("{}")
        end

        MountsResult.new(expected, mounts, volumes_map, binds)
      end

      def self.expand_host(host : String, home : String, cwd : String) : String
        expanded = host.starts_with?('~') ? home + host[1..] : host
        return expanded if expanded.starts_with?('/')
        File.expand_path(expanded, cwd)
      end

      def self.stringify_dict(value : JSON::Any) : JSON::Any
        h = value.as_h
        result = {} of String => JSON::Any
        h.each do |key_entry, value_entry|
          raw = value_entry.raw
          result[key_entry] = case raw
                              when Bool then JSON::Any.new(raw ? "true" : "false")
                              when Nil  then JSON::Any.new("None")
                              else           JSON::Any.new(value_entry.as_s? || python_str(value_entry))
                              end
        end
        JSON::Any.new(result)
      end

      def self.healthcheck_create_dict(raw : String?) : Hash(String, JSON::Any)? # ameba:disable Metrics/CyclomaticComplexity
        return nil unless raw
        parsed = JSON.parse(raw) rescue nil
        return nil unless parsed
        h = parsed.as_h? || return nil
        test = h["test"]?
        cli = h["test_cli_compatible"]?.try(&.as_bool?) == true
        test_present = !test.nil? && !test.raw.nil?
        test_truthy = python_truthy(test)
        unless test_truthy || (cli && !test_present)
          return {"Test" => JSON::Any.new([JSON::Any.new("NONE")])}
        end
        result = {} of String => JSON::Any
        if test_truthy && test
          normalized = begin
            DockerHealthcheck.normalize_test(test)
          rescue ex : Exception
            raise Crash.new(ex.message.to_s)
          end
          result["Test"] = JSON::Any.new(normalized.map { |test_entry| JSON::Any.new(test_entry) })
        end
        %w[interval timeout start_period start_interval].each do |key|
          if (v = h[key]?) && !v.raw.nil?
            text = python_str(v)
            next if text.empty?
            begin
              ns = DockerHealthcheck.duration_to_ns(text)
            rescue ex : Exception
              raise Crash.new(ex.message.to_s)
            end
            next if ns == 0
            cap = key == "interval" ? "Interval" : key == "timeout" ? "Timeout" : key == "start_period" ? "StartPeriod" : "StartInterval"
            result[cap] = JSON::Any.new(ns)
          end
        end
        if (v = h["retries"]?) && !v.raw.nil? && python_truthy(v)
          begin
            retries = v.raw.is_a?(Number) ? v.as_i64 : python_int(python_str(v))
            result["Retries"] = JSON::Any.new(retries) unless retries == 0
          rescue
            raise Crash.new(%(Cannot parse number of retries for healthcheck. Expected an integer, got "#{python_str(v)}".))
          end
        end
        result
      end

      # The comparison operand for healthcheck (real's get_value
      # postprocess means an absent container healthcheck compares as
      # {"Test": ["NONE"]}).
      def self.healthcheck_expected(raw : String?) : Hash(String, JSON::Any)?
        create = healthcheck_create_dict(raw)
        return nil unless create
        create
      end

      def self.healthcheck_actual(container_hc : JSON::Any?) : Hash(String, JSON::Any)
        if container_hc.nil? || container_hc.raw.nil? || container_hc.as_h?.try { |hash_entry| hash_entry["Test"]? }.try { |test_entry| test_entry.as_a? && test_entry.as_a.map(&.as_s?) == ["NONE"] }
          return {"Test" => JSON::Any.new([JSON::Any.new("NONE")])}
        end
        container_hc.as_h.transform_values { |value_entry| value_entry }
      end

      # compare_generic port: a = expected (param), b = container value.
      def self.compare_generic(a : JSON::Any, b : JSON::Any, mode : String, datatype : String) : Bool # ameba:disable Metrics/CyclomaticComplexity
        return true if mode == "ignore"
        if a.raw.nil? || b.raw.nil?
          return true if a.raw.nil? && b.raw.nil?
          return false if datatype == "value" || datatype == "value_int" || datatype == "value_bool"
          return true if mode == "allow_more_present" && a.raw.nil?
          other = a.raw.nil? ? b : a
          return other.as_a?.try(&.empty?) || other.as_h?.try(&.empty?) || (other.raw.is_a?(String) && other.as_s.empty?)
        end
        case datatype
        when "value", "value_int", "value_bool"
          json_equal?(a, b)
        when "list"
          return json_equal?(a, b) if mode == "strict"
          av = a.as_a.map { |entry_value| entry_value.raw }
          bv = b.as_a.map { |entry_value| entry_value.raw }
          idx = 0
          av.each do |value_raw|
            found = false
            while idx < bv.size
              if bv[idx] == value_raw
                found = true
                idx += 1
                break
              end
              idx += 1
            end
            return false unless found
          end
          true
        when "dict"
          return json_equal?(a, b) if mode == "strict"
          dict_subset_json?(a.as_h, b.as_h)
        when "set"
          # Python's set(dict) iterates the dictionary's keys.
          set_items = ->(v : JSON::Any) do
            if h = v.as_h?
              h.keys.map { |k| JSON::Any.new(k) }
            else
              v.as_a
            end
          end
          sa = set_items.call(a).map { |entry_value| entry_value.raw }.to_set
          sb = set_items.call(b).map { |entry_value| entry_value.raw }.to_set
          mode == "strict" ? sa == sb : sa.subset_of?(sb)
        when "set(dict)"
          a.as_a.all? { |expected_item| b.as_a.any? { |actual_item| dict_subset_json?(expected_item.as_h, actual_item.as_h) } } &&
            (mode != "strict" || b.as_a.all? { |actual_item| a.as_a.any? { |expected_item| dict_subset_json?(expected_item.as_h, actual_item.as_h) } })
        else
          json_equal?(a, b)
        end
      end

      def self.dict_subset_json?(expected : Hash(String, JSON::Any), actual : Hash(String, JSON::Any)) : Bool
        expected.all? do |key_entry, value_entry|
          actual.has_key?(key_entry) && json_equal?(value_entry, actual[key_entry])
        end
      end

      def self.json_equal?(a : JSON::Any, b : JSON::Any) : Bool
        return true if a.raw == b.raw
        # Python int/float equality: 1 == 1.0.
        if a.raw.is_a?(Number) && b.raw.is_a?(Number)
          return a.raw.as(Number).to_f == b.raw.as(Number).to_f
        end
        false
      end

      def self.json_s(value : JSON::Any) : JSON::Any
        JSON::Any.new(value.as_s? || value.raw.to_s)
      end

      def self.jstr(values : Array(String)) : JSON::Any
        JSON::Any.new(values.map { |value_entry| JSON::Any.new(value_entry) })
      end

      def self.jhash(values : Hash(String, String)) : JSON::Any
        JSON::Any.new(values.map { |key_entry, value_entry| {key_entry, JSON::Any.new(value_entry)} }.to_h)
      end
    end
  end
end
