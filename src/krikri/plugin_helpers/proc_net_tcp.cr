module Krikri
  module PluginHelpers
    # ProcNetTcp - pure logic for parsing /proc/net/tcp{,6} (Linux's own
    # kernel-exposed TCP connection table) and matching active connections the
    # way wait_for's `state: drained` needs. No I/O - plugins/wait_for.cr reads
    # the actual files and does the polling.
    #
    # Ansible's own LinuxTCPConnectionInfo reads BOTH files and matches a
    # connection's address in the file's own encoding: `/proc/net/tcp` prints
    # an IPv4 address as four little-endian bytes (so "127.0.0.1" reads
    # "0100007F"), `/proc/net/tcp6` prints an IPv6 address as four 32-bit words
    # each in host byte order (so "::1" reads "00000000000000000000000001000000"
    # - the last word byte-reversed). `host:`/`exclude_hosts:` go through
    # getaddrinfo first, and every IPv4 result is also considered in its
    # IPv4-mapped IPv6 form ("::ffff:127.0.0.1"), because a v4 socket a service
    # opened through a v6-mapped address shows up in the v6 table.
    #
    # The state-code mapping is Ansible's own `get_connection_state_id` table,
    # not guessed from /proc's sparse kernel documentation.
    module ProcNetTcp
      # Ansible's own connection-state name -> the two-hex-digit code
      # /proc/net/tcp itself uses.
      STATE_CODES = {
        "ESTABLISHED" => "01",
        "SYN_SENT"    => "02",
        "SYN_RECV"    => "03",
        "FIN_WAIT1"   => "04",
        "FIN_WAIT2"   => "05",
        "TIME_WAIT"   => "06",
      }

      # active_connection_states:'s own default, verified against
      # Ansible's argument_spec (not every STATE_CODES entry is
      # necessarily in the default set, though in this case all six are).
      DEFAULT_ACTIVE_STATES = %w[ESTABLISHED FIN_WAIT1 FIN_WAIT2 SYN_RECV SYN_SENT TIME_WAIT]

      # The two tables Ansible reads, keyed by the address family tag every
      # Connection carries.
      SOURCE_FILES = {
        "4" => "/proc/net/tcp",
        "6" => "/proc/net/tcp6",
      }

      # The all-zero address per family: what a wildcard bind prints, and the
      # only local address that matches a `host: 0.0.0.0` task.
      MATCH_ALL = {
        "4" => "00000000",
        "6" => "00000000000000000000000000000000",
      }

      # The IPv4-mapped IPv6 address space: every v4 host also matches a v6
      # table entry whose local address is the mapped form.
      IPV4_MAPPED_PREFIX    = "0000000000000000FFFF0000"
      IPV4_MAPPED_MATCH_ALL = "0000000000000000FFFF000000000000"

      # Ansible's own spelling of the v4 wildcard, kept as the constant other
      # code reads a `host:` against.
      ANY_ADDRESS = "00000000"

      record Connection, family : String, local_ip : String, local_port : String,
        remote_ip : String, state : String

      # Parses one file's content (header line included) into Connection
      # records carrying *family*'s tag - the raw hex fields, not yet matched
      # against anything. The tag defaults to /proc/net/tcp's own "4", so a
      # v4-only caller reads exactly as it did before tcp6 support.
      def self.parse(content : String, family : String = "4") : Array(Connection)
        connections = [] of Connection

        content.each_line do |line|
          fields = line.split
          next if fields.size < 4 || fields[1] == "local_address" # header line

          local = fields[1].split(':')
          remote = fields[2].split(':')
          next unless local.size == 2 && remote.size == 2

          connections << Connection.new(family, local[0], local[1], remote[0], fields[3])
        end

        connections
      end

      # The addresses getaddrinfo resolves *host* to, as {family, hex} pairs in
      # the /proc tables' own encodings - each IPv4 result also paired with its
      # IPv4-mapped IPv6 form, exactly like Ansible's _convert_host_to_ip.
      # Raises Socket::Addrinfo::Error when the name does not resolve, which
      # Ansible's uncaught socket.gaierror turns into a module crash.
      def self.host_addresses(host : String) : Array({String, String})
        addresses = [] of {String, String}
        Socket::Addrinfo.tcp(host, 80).each do |info|
          address = info.ip_address
          ip = address.address
          family = address.family == Socket::Family::INET6 ? "6" : "4"
          hex = address_hex(ip)
          next unless hex

          addresses << {family, hex}
          if family == "4"
            if mapped = address_hex("::ffff:#{ip}")
              addresses << {"6", mapped}
            end
          end
        end
        addresses
      end

      # Python's socket.gaierror str(): "[Errno -2] Name or service not known",
      # which is what Ansible's crash brief carries for an unusable host:.
      def self.resolution_failure(error : Socket::Addrinfo::Error) : String
        code = error.os_error.try(&.value)
        return error.message || "Name or service not known" unless code

        "[Errno #{code}] #{String.new(LibC.gai_strerror(code))}"
      end

      # *ip* as the /proc tables print it: every 32-bit word byte-reversed (the
      # kernel writes the raw address in host byte order, little-endian on every
      # platform Linux's /proc is read on). "127.0.0.1" -> "0100007F",
      # "::1" -> "00000000000000000000000001000000".
      def self.address_hex(ip : String) : String?
        bytes = ip_bytes(ip) || return nil
        String.build do |io|
          bytes.each_slice(4) do |word|
            word.reverse_each { |byte| io << byte.to_s(16, upcase: true).rjust(2, '0') }
          end
        end
      end

      # Converts a dotted IPv4 address into /proc/net/tcp's own byte-reversed
      # hex form. Returns nil for anything that isn't a plain dotted-quad
      # (hostnames go through #host_addresses, which resolves them first).
      def self.ipv4_to_hex(ip : String) : String?
        return nil if ip.includes?(':')

        address_hex(ip)
      end

      def self.port_to_hex(port : Int32) : String
        port.to_s(16, upcase: true).rjust(4, '0')
      end

      # Counts connections matching `state: drained`'s own criteria: an active
      # connection state, the target port, a local address in *host_addresses*
      # (or, for a `host:` that IS the wildcard, the wildcard itself, or a v6
      # entry whose local address is in the IPv4-mapped space when that space
      # is what the task asked for), and a remote address none of
      # *exclude_addresses* names.
      def self.count_active(
        connections : Array(Connection), host_addresses : Array({String, String}), port_hex : String,
        active_states : Array(String), exclude_addresses : Array({String, String}),
      ) : Int32
        state_codes = active_states.compact_map { |state| STATE_CODES[state]? }

        connections.count do |conn|
          state_codes.includes?(conn.state) &&
            conn.local_port == port_hex &&
            host_matches?(conn.family, conn.local_ip, host_addresses) &&
            !exclude_addresses.any? { |(family, hex)| family == conn.family && hex == conn.remote_ip }
        end
      end

      # Ansible's any((family, local_ip) in ips, (family, match_all) in ips,
      # local_ip.startswith(mapped_prefix) and (family, mapped_all) in ips).
      private def self.host_matches?(family : String, local_ip : String, host_addresses : Array({String, String})) : Bool
        return true if host_addresses.includes?({family, local_ip})
        return true if host_addresses.includes?({family, MATCH_ALL[family]})

        family == "6" && local_ip.starts_with?(IPV4_MAPPED_PREFIX) &&
          host_addresses.includes?({family, IPV4_MAPPED_MATCH_ALL})
      end

      # The address's own bytes: 4 for a dotted quad, 16 for IPv6 (an embedded
      # dotted quad in the last 32 bits, the RFC 4291 form).
      private def self.ip_bytes(ip : String) : Bytes?
        ip.includes?(':') ? ipv6_bytes(ip) : ipv4_bytes(ip)
      end

      private def self.ipv4_bytes(ip : String) : Bytes?
        parts = ip.split('.')
        return nil unless parts.size == 4

        bytes = Bytes.new(4)
        parts.each_with_index do |part, index|
          value = part.to_u8?
          return nil unless value

          bytes[index] = value
        end
        bytes
      end

      private def self.ipv6_bytes(ip : String) : Bytes?
        text = ip.split('%').first
        trailing : Bytes? = nil
        # An embedded dotted quad sits in the last 32 bits ("::ffff:127.0.0.1").
        if (colon = text.rindex(':')) && text[(colon + 1)..].includes?('.')
          trailing = ipv4_bytes(text[(colon + 1)..])
          return nil unless trailing

          text = text[0..colon]
        end

        head_text, compressed, tail_text = text.partition("::")
        head = hex_groups(head_text)
        rest = hex_groups(tail_text)
        return nil unless head && rest

        needed = 8 - (trailing ? 2 : 0)
        groups = if compressed.empty?
                   return nil unless head.size + rest.size == needed

                   head + rest
                 else
                   return nil if head.size + rest.size > needed

                   head + Array(UInt16).new(needed - head.size - rest.size, 0_u16) + rest
                 end

        bytes = Bytes.new(16)
        groups.each_with_index do |group, index|
          bytes[index * 2] = (group >> 8).to_u8!
          bytes[index * 2 + 1] = (group & 0xFF).to_u8!
        end
        if quad = trailing
          4.times { |index| bytes[12 + index] = quad[index] }
        end
        bytes
      end

      private def self.hex_groups(text : String) : Array(UInt16)?
        return [] of UInt16 if text.empty?

        groups = [] of UInt16
        text.split(':').each do |part|
          value = part.to_u16?(16)
          return nil unless value

          groups << value
        end
        groups
      end
    end
  end
end
