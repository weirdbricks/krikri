require "json"

module Krikri
  module PluginHelpers
    # Pure text parsers for ansible-core 2.21.6's Darwin fact collectors
    # (facts/hardware/darwin.py, facts/network/darwin.py and its
    # Generic_BSD_Ifconfig parent, facts/virtual/base.py, and the platform
    # hostname derivation). The command runners stay in facts_gatherer.cr
    # behind `flag?(:darwin)` so these can be unit-tested on Linux.
    #
    # Keys are returned in the stripped spelling the setup module's
    # namespace_facts uses ("interfaces", "en0", "processor", ...); the
    # gatherer adds the `ansible_` prefix.
    module DarwinFacts
      extend self

      def parse_sysctl(output : String) : Hash(String, String)
        sysctl = {} of String => String
        key = ""
        value = ""
        output.each_line do |raw|
          line = raw.chomp
          next if line.strip.empty?
          if line.starts_with?(' ')
            value += "\n" + line
            next
          end
          sysctl[key] = value.strip unless key.empty?
          if match = line.match(/\A(.*?)(?:\s?=\s?|: )(.*)\z/)
            key = match[1]
            value = match[2]
          end
        end
        sysctl[key] = value.strip unless key.empty?
        sysctl
      end

      def parse_system_profile(output : String) : Hash(String, String)
        profile = {} of String => String
        output.each_line do |raw|
          line = raw.chomp
          next unless line.includes?(": ")
          key, _, value = line.partition(": ")
          profile[key.strip] = value.strip.split(/\s+/).join(' ')
        end
        profile
      end

      def parse_vm_stat(output : String) : Hash(String, JSON::Any)
        stats = {} of String => JSON::Any
        output.each_line do |raw|
          line = raw.chomp.rstrip('.')
          next unless line.includes?(':')
          key, _, value = line.partition(':')
          trimmed = value.lstrip
          if number = trimmed.to_i64?
            stats[key] = JSON::Any.new(number)
          else
            stats[key] = JSON::Any.new(trimmed)
          end
        end
        stats
      end

      def mac_facts(sysctl : Hash(String, String)) : Hash(String, JSON::Any)?
        osversion = sysctl["kern.osversion"]? || return nil
        osrevision = sysctl["kern.osrevision"]? || return nil
        facts = {} of String => JSON::Any
        if model = sysctl["hw.model"]?
          facts["model"] = JSON::Any.new(model)
          facts["product_name"] = JSON::Any.new(model)
        end
        facts["osversion"] = JSON::Any.new(osversion)
        facts["osrevision"] = JSON::Any.new(osrevision)
        facts
      end

      def cpu_facts(sysctl : Hash(String, String), system_profile_output : String?) : Hash(String, JSON::Any)?
        facts = {} of String => JSON::Any
        if brand = sysctl["machdep.cpu.brand_string"]?
          cores = sysctl["machdep.cpu.core_count"]? || return nil
          facts["processor"] = JSON::Any.new(brand)
          facts["processor_cores"] = JSON::Any.new(cores)
        else
          profile = system_profile_output ? parse_system_profile(system_profile_output) : {} of String => String
          name = profile["Processor Name"]? || return nil
          speed = profile["Processor Speed"]? || return nil
          cores = sysctl["hw.physicalcpu"]? || return nil
          facts["processor"] = JSON::Any.new("#{name} @ #{speed}")
          facts["processor_cores"] = JSON::Any.new(cores)
        end
        vcpus = sysctl["hw.logicalcpu"]?
        vcpus = sysctl["hw.ncpu"]? if vcpus.nil? || vcpus.empty?
        vcpus = "" if vcpus.nil?
        facts["processor_vcpus"] = JSON::Any.new(vcpus)
        facts
      end

      def memory_facts(sysctl : Hash(String, String), vm_stat_output : String?) : Hash(String, JSON::Any)
        memsize = sysctl["hw.memsize"]?.try(&.to_i64?) || return {} of String => JSON::Any
        memtotal_mb = memsize // 1024 // 1024
        memfree_mb = 0_i64
        page_size = sysctl["hw.pagesize"]?.try(&.to_i64?) || 4096_i64
        if vm_stat_output
          stats = parse_vm_stat(vm_stat_output)
          total_used = 0_i64
          ["Pages wired down", "Pages active", "Pages inactive"].each do |key|
            if value = stats[key]?.try(&.as_i64?)
              total_used += value * page_size if value != 0
            end
          end
          memfree_mb = memtotal_mb - (total_used // 1024 // 1024)
        end
        {
          "memtotal_mb" => JSON::Any.new(memtotal_mb),
          "memfree_mb"  => JSON::Any.new(memfree_mb),
        } of String => JSON::Any
      end

      def parse_boottime_bytes(bytes : Bytes) : Int64?
        return nil if bytes.size < 8
        value = 0_u64
        8.times do |i|
          value |= bytes[i].to_u64 << (8 * i)
        end
        value.to_i64
      end

      def parse_boottime_text(sysctl : Hash(String, String)) : Int64?
        line = sysctl["kern.boottime"]? || return nil
        match = line.match(/\{\s*sec = (\d+), usec = \d+ \}/)
        match ? match[1].to_i64? : nil
      end

      def hardware_facts(
        sysctl_output : String,
        vm_stat_output : String?,
        system_profile_output : String?,
        boottime_seconds : Int64?,
        now : Float64,
      ) : Hash(String, JSON::Any)
        empty = {} of String => JSON::Any
        sysctl = parse_sysctl(sysctl_output)
        return empty if sysctl.empty?
        mac = mac_facts(sysctl) || return empty
        cpu = cpu_facts(sysctl, system_profile_output) || return empty
        memory = memory_facts(sysctl, vm_stat_output)
        return empty if memory.empty?
        facts = {} of String => JSON::Any
        mac.each { |key, value| facts[key] = value }
        cpu.each { |key, value| facts[key] = value }
        memory.each { |key, value| facts[key] = value }
        if boot = boottime_seconds
          facts["uptime_seconds"] = JSON::Any.new((now - boot.to_f64).to_i64)
        end
        facts
      end

      def virtualization_facts : Hash(String, JSON::Any)
        {
          "virtualization_type"       => JSON::Any.new(""),
          "virtualization_role"       => JSON::Any.new(""),
          "virtualization_tech_guest" => JSON::Any.new([] of JSON::Any),
          "virtualization_tech_host"  => JSON::Any.new([] of JSON::Any),
        } of String => JSON::Any
      end

      def hostname_facts(nodename : String, fqdn : String) : Hash(String, JSON::Any)
        short = nodename.split('.', 2).first? || nodename
        domain = fqdn.split('.', 2)[1]? || ""
        {
          "hostname" => JSON::Any.new(short),
          "nodename" => JSON::Any.new(nodename),
          "fqdn"     => JSON::Any.new(fqdn),
          "domain"   => JSON::Any.new(domain),
        } of String => JSON::Any
      end

      def options_list(option_string : String) : Array(String)
        start_idx = option_string.index('<')
        end_idx = option_string.rindex('>')
        return [] of String unless start_idx && end_idx
        start = start_idx + 1
        return [] of String unless start > 0 && end_idx > 0 && end_idx > start + 1
        option_string[start...end_idx].split(',')
      end

      def parse_default_route(output : String) : Hash(String, JSON::Any)
        interface = {} of String => JSON::Any
        output.each_line do |raw|
          words = raw.chomp.strip.split(": ")
          next unless words.size > 1
          case words[0]
          when "interface"
            interface["interface"] = JSON::Any.new(words[1])
          when "gateway"
            interface["gateway"] = JSON::Any.new(words[1])
          when "if address"
            interface["address"] = JSON::Any.new(words[1])
          when "local addr"
            interface["address"] = JSON::Any.new(words[1])
          end
        end
        interface
      end

      private def string_array(values : Array(String)) : JSON::Any
        JSON::Any.new(values.map { |value| JSON::Any.new(value) })
      end

      private def parse_interface_line(words : Array(String)) : Hash(String, JSON::Any)
        iface = {} of String => JSON::Any
        device = words[0][0...-1]
        iface["device"] = JSON::Any.new(device)
        iface["ipv4"] = JSON::Any.new([] of JSON::Any)
        iface["ipv6"] = JSON::Any.new([] of JSON::Any)
        flags = options_list(words[1])
        iface["type"] = JSON::Any.new(flags.includes?("LOOPBACK") ? "loopback" : "unknown")
        iface["flags"] = string_array(flags)
        iface["macaddress"] = JSON::Any.new("unknown")
        if words.size >= 5
          iface["metric"] = JSON::Any.new(words[3])
          if mtu = words[5]?
            iface["mtu"] = JSON::Any.new(mtu)
          elsif mtu = words[3]?
            iface["mtu"] = JSON::Any.new(mtu)
          end
        elsif mtu = words[3]?
          iface["mtu"] = JSON::Any.new(mtu)
        end
        iface
      end

      private def parse_darwin_media_line(words : Array(String), current_if : Hash(String, JSON::Any))
        return if current_if.empty? || words.size < 2
        current_if["media"] = JSON::Any.new("Unknown")
        current_if["media_select"] = JSON::Any.new(words[1])
        if words.size > 2
          if words[1] == "<unknown" && words[2] == "type>"
            current_if["media_select"] = JSON::Any.new("Unknown")
            current_if["media_type"] = JSON::Any.new("unknown type")
          else
            word = words[2]
            media_type = word.size >= 2 ? word[1, word.size - 2] : ""
            current_if["media_type"] = JSON::Any.new(media_type)
          end
        end
        if words.size > 3
          current_if["media_options"] = string_array(options_list(words[3]))
        end
      end

      private def ipv4_u32(ip : String) : UInt32?
        parts = ip.split('.')
        return nil unless parts.size == 4
        value = 0_u32
        parts.each do |part|
          return nil unless part.matches?(/\A\d+\z/)
          octet = part.to_u32?
          return nil unless octet && octet <= 255
          value = (value << 8) | octet
        end
        value
      end

      private def u32_to_ipv4(value : UInt32) : String
        "#{(value >> 24) & 0xFF}.#{(value >> 16) & 0xFF}.#{(value >> 8) & 0xFF}.#{value & 0xFF}"
      end

      # ameba:disable Metrics/CyclomaticComplexity
      private def parse_inet_line(words : Array(String), current_if : Hash(String, JSON::Any), all_ipv4 : Array(String))
        return if current_if.empty? || words.size < 2
        words = words.dup
        words.delete_at(1) if words[1] == "alias"
        return if words.size < 2
        token = words[1]
        address = {} of String => JSON::Any
        address["address"] = JSON::Any.new(token)
        if slash = token.index('/')
          ip = token[0...slash]
          cidr = token[(slash + 1)..]
          address["address"] = JSON::Any.new(ip)
          masklen = cidr.to_i?
          return unless masklen && masklen >= 0 && masklen <= 32
          netmask_bin = ((1_u64 << 32) - ((1_u64 << 32) >> masklen)) & 0xffffffff_u64
          address["netmask"] = JSON::Any.new(u32_to_ipv4(netmask_bin.to_u32))
          if words.size > 5
            address["broadcast"] = JSON::Any.new(words[3])
          end
        else
          netmask_idx = if idx = words.index("netmask")
                          idx + 1
                        else
                          3
                        end
          netmask_token = words[netmask_idx]?
          return unless netmask_token
          netmask_str = netmask_token.matches?(/\A[0-9a-f]{8}\z/) ? "0x#{netmask_token}" : netmask_token
          if netmask_str.starts_with?("0x")
            value = netmask_str[2..].to_u64?(16)
            return unless value
            address["netmask"] = JSON::Any.new(u32_to_ipv4((value & 0xffffffff_u64).to_u32))
          else
            address["netmask"] = JSON::Any.new(netmask_str)
          end
        end
        address_bin = ipv4_u32(address["address"].as_s)
        netmask_bin = ipv4_u32(address["netmask"].as_s)
        return unless address_bin && netmask_bin
        address["network"] = JSON::Any.new(u32_to_ipv4(address_bin & netmask_bin))
        unless address.has_key?("broadcast")
          broadcast = if idx = words.index("broadcast")
                        words[idx + 1]?
                      end
          broadcast ||= u32_to_ipv4(address_bin | (~netmask_bin & 0xffffffff_u32))
          address["broadcast"] = JSON::Any.new(broadcast)
        end
        unless token.starts_with?("127.")
          all_ipv4 << address["address"].as_s
        end
        current_if["ipv4"].as_a << JSON::Any.new(address)
      end

      private def parse_inet6_line(words : Array(String), current_if : Hash(String, JSON::Any), all_ipv6 : Array(String))
        return if current_if.empty? || words.size < 2
        token = words[1]
        address = {} of String => JSON::Any
        address["address"] = JSON::Any.new(token)
        if slash = token.index('/')
          ip = token[0...slash]
          cidr = token[(slash + 1)..]
          address["address"] = JSON::Any.new(ip)
          address["prefix"] = JSON::Any.new(cidr)
          if words.size > 5 && (scope = words[5]?)
            address["scope"] = JSON::Any.new(scope)
          end
        else
          if words.size >= 4 && words[2] == "prefixlen"
            address["prefix"] = JSON::Any.new(words[3])
          end
          if words.size >= 6 && words[4] == "scopeid"
            if scope = words[5]?
              address["scope"] = JSON::Any.new(scope)
            end
          end
        end
        addr = address["address"].as_s
        unless ["::1", "::1/128", "fe80::1%lo0"].includes?(addr)
          all_ipv6 << addr
        end
        current_if["ipv6"].as_a << JSON::Any.new(address)
      end

      # ameba:disable Metrics/CyclomaticComplexity
      private def parse_interfaces(output : String) : {Hash(String, Hash(String, JSON::Any)), Array(String), Array(String)}
        interfaces = {} of String => Hash(String, JSON::Any)
        current_if = {} of String => JSON::Any
        all_ipv4 = [] of String
        all_ipv6 = [] of String
        output.each_line do |raw|
          line = raw.chomp
          next if line.empty?
          words = line.split
          next if words.empty?
          first = words[0]
          if first == "pass"
            next
          elsif line[0] != ' ' && line[0] != '\t' && words.size > 3
            current_if = parse_interface_line(words)
            interfaces[current_if["device"].as_s] = current_if
          elsif first.starts_with?("options=")
            next if current_if.empty?
            current_if["options"] = string_array(options_list(first))
          elsif first == "nd6"
            next if current_if.empty?
            if option = words[1]?
              current_if["options"] = string_array(options_list(option))
            end
          elsif first == "ether"
            next if current_if.empty?
            if mac = words[1]?
              current_if["macaddress"] = JSON::Any.new(mac)
              current_if["type"] = JSON::Any.new("ether")
            end
          elsif first == "media:"
            parse_darwin_media_line(words, current_if)
          elsif first == "status:"
            next if current_if.empty?
            if status = words[1]?
              current_if["status"] = JSON::Any.new(status)
            end
          elsif first == "lladdr"
            next if current_if.empty?
            if lladdr = words[1]?
              current_if["lladdr"] = JSON::Any.new(lladdr)
            end
          elsif first == "inet"
            parse_inet_line(words, current_if, all_ipv4)
          elsif first == "inet6"
            parse_inet6_line(words, current_if, all_ipv6)
          elsif first == "tunnel"
            next if current_if.empty?
            current_if["type"] = JSON::Any.new("tunnel")
          end
        end
        {interfaces, all_ipv4, all_ipv6}
      end

      private def merge_default_interface(
        defaults : Hash(String, JSON::Any),
        interfaces : Hash(String, Hash(String, JSON::Any)),
        ip_type : String,
      ) : Nil
        interface_name = defaults["interface"]?.try(&.as_s?)
        return unless interface_name
        ifinfo = interfaces[interface_name]?
        return unless ifinfo
        ifinfo.each do |item, value|
          next if item == "ipv4" || item == "ipv6"
          defaults[item] = value
        end
        ipinfo = [] of Hash(String, JSON::Any)
        if address = defaults["address"]?.try(&.as_s?)
          ipinfo = ifinfo[ip_type].as_a
            .select { |entry| entry.as_h["address"]?.try(&.as_s?) == address }
            .map(&.as_h)
        end
        if ipinfo.empty?
          ipinfo = ifinfo[ip_type].as_a.map(&.as_h)
        end
        unless ipinfo.empty?
          ipinfo[0].each do |item, value|
            defaults[item] = value
          end
        end
      end

      def network_facts(default_v4_output : String, default_v6_output : String, ifconfig_output : String) : Hash(String, JSON::Any)
        default_v4 = parse_default_route(default_v4_output)
        default_v6 = parse_default_route(default_v6_output)
        interfaces, all_ipv4, all_ipv6 = parse_interfaces(ifconfig_output)
        interfaces.each_value do |iface|
          if media = iface["media"]?.try(&.as_s?)
            if media.downcase.includes?("ether")
              iface["type"] = JSON::Any.new("ether")
            end
          end
        end
        merge_default_interface(default_v4, interfaces, "ipv4")
        merge_default_interface(default_v6, interfaces, "ipv6")
        facts = {} of String => JSON::Any
        facts["interfaces"] = string_array(interfaces.keys.sort!)
        interfaces.each do |name, info|
          facts[name] = JSON::Any.new(info)
        end
        facts["default_ipv4"] = JSON::Any.new(default_v4)
        facts["default_ipv6"] = JSON::Any.new(default_v6)
        facts["all_ipv4_addresses"] = string_array(all_ipv4)
        facts["all_ipv6_addresses"] = string_array(all_ipv6)
        facts
      end
    end
  end
end
