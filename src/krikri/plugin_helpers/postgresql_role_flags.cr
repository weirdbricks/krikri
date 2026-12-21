module Krikri
  module PluginHelpers
    # PostgresqlRoleFlags - pure logic for parsing/rendering/comparing a
    # postgresql_user `role_attr_flags:` string. No I/O - postgresql_user.cr
    # does the actual CREATE/ALTER ROLE and pg_roles lookups.
    module PostgresqlRoleFlags
      FLAGS             = %w[SUPERUSER CREATEROLE CREATEDB INHERIT LOGIN REPLICATION BYPASSRLS]
      BASE_FLAGS        = %w[SUPERUSER CREATEROLE CREATEDB INHERIT LOGIN REPLICATION]
      BYPASSRLS_VERSION = 90500

      # community.postgresql's own InvalidFlagsError wording, raised from
      # parse_role_attrs over the set's difference from its valid-flag
      # whitelist. Only reachable once a server connection is open: the
      # module parses role_attr_flags after connect_to_db and
      # get_server_version (issue #2187).
      class InvalidFlagsError < Exception
        getter flags : Array(String)

        def initialize(@flags : Array(String))
          super("Invalid role_attr_flags specified: #{@flags.join(" ")}")
        end
      end

      # Python's frozenset iteration order under PYTHONHASHSEED=0 (the
      # corpus pins it), reproduced because real joins role_attr_flags
      # (and the invalid-flag difference) straight from a frozenset:
      # SipHash13 over UTF-8 bytes with the zero key, then CPython's
      # open-addressed set table layout (8 slots, resized at fill*5 >=
      # mask*3 to used*4 rounded up to a power of two; 9 linear probes).
      module PythonSetOrder
        PERTURB_SHIFT = 5
        LINEAR_PROBES = 9
        MASK64        = UInt64::MAX

        def self.order(tokens : Array(String)) : Array(String)
          unique = [] of String
          tokens.each { |token| unique << token unless unique.includes?(token) }
          return unique if unique.size <= 1

          hashes = Hash(String, Int64).new
          unique.each { |token| hashes[token] = python_hash(token) }
          table = Array(String?).new(8, nil)
          mask = 7
          fill = 0
          unique.each do |token|
            insert(table, mask, token, hashes[token])
            fill += 1
            if fill * 5 >= mask * 3
              new_size = 8
              min_used = fill * 4
              while new_size <= min_used
                new_size <<= 1
              end
              new_table = Array(String?).new(new_size, nil)
              new_mask = new_size - 1
              table.each do |entry|
                next unless entry
                insert(new_table, new_mask, entry, hashes[entry])
              end
              table = new_table
              mask = new_mask
            end
          end
          table.compact
        end

        private def self.insert(table : Array(String?), mask : Int32, key : String, hash : Int64) : Nil
          uhash = hash.to_u64!
          perturb = uhash
          i = (uhash & mask.to_u64).to_i32
          loop do
            if table[i].nil?
              table[i] = key
              return
            end
            if i + LINEAR_PROBES <= mask
              probe = 1
              while probe <= LINEAR_PROBES
                if table[i + probe].nil?
                  table[i + probe] = key
                  return
                end
                probe += 1
              end
            end
            perturb >>= PERTURB_SHIFT
            i = ((i.to_u64 &* 5_u64 &+ 1_u64 &+ perturb) & mask.to_u64).to_i32
          end
        end

        # SipHash-1-3 over the UTF-8 bytes, CPython 3.13's
        # unicode_hash with PYTHONHASHSEED=0 (zero hash secret).
        def self.python_hash(text : String) : Int64
          return 0_i64 if text.empty?
          data = text.to_slice
          v0 = 0x736f6d6570736575_u64
          v1 = 0x646f72616e646f6d_u64
          v2 = 0x6c7967656e657261_u64
          v3 = 0x7465646279746573_u64
          full = data.size // 8 * 8
          offset = 0
          while offset < full
            m = read_le(data[offset, 8])
            v3 ^= m
            v0, v1, v2, v3 = sip_round(v0, v1, v2, v3)
            v0 ^= m
            offset += 8
          end
          m = (data.size & 0xff).to_u64 << 56
          i = 0
          while offset + i < data.size
            m |= data[offset + i].to_u64 << (8 * i)
            i += 1
          end
          v3 ^= m
          v0, v1, v2, v3 = sip_round(v0, v1, v2, v3)
          v0 ^= m
          v2 ^= 0xff_u64
          3.times { v0, v1, v2, v3 = sip_round(v0, v1, v2, v3) }
          value = (v0 ^ v1 ^ v2 ^ v3).to_i64!
          value == -1_i64 ? -2_i64 : value
        end

        private def self.read_le(bytes : Bytes) : UInt64
          value = 0_u64
          bytes.each_with_index { |byte, i| value |= byte.to_u64 << (8 * i) }
          value
        end

        private def self.rotl(value : UInt64, bits : Int32) : UInt64
          (value << bits) | (value >> (64 - bits))
        end

        private def self.sip_round(v0 : UInt64, v1 : UInt64, v2 : UInt64, v3 : UInt64) : {UInt64, UInt64, UInt64, UInt64}
          v0 = v0 &+ v1
          v1 = rotl(v1, 13)
          v1 ^= v0
          v0 = rotl(v0, 32)
          v2 = v2 &+ v3
          v3 = rotl(v3, 16)
          v3 ^= v2
          v0 = v0 &+ v3
          v3 = rotl(v3, 21)
          v3 ^= v0
          v2 = v2 &+ v1
          v1 = rotl(v1, 17)
          v1 ^= v2
          v2 = rotl(v2, 32)
          {v0, v1, v2, v3}
        end
      end

      def self.valid_flags(server_version : Int32) : Array(String)
        flags = BASE_FLAGS.dup
        flags << "BYPASSRLS" if server_version >= BYPASSRLS_VERSION
        flags + flags.map { |flag| "NO#{flag}" }
      end

      # Real's parse_role_attrs(): split(',') without trimming, uppercase,
      # drop empty members, reject anything outside the version's
      # whitelist, and return the flags in frozenset iteration order.
      def self.parse(spec : String, server_version : Int32 = Int32::MAX) : Hash(String, Bool)
        tokens = spec.split(',').reject(&.empty?).map(&.upcase)
        valid = valid_flags(server_version)
        invalid = PythonSetOrder.order(tokens).reject { |token| valid.includes?(token) }
        raise InvalidFlagsError.new(invalid) unless invalid.empty?

        flags = Hash(String, Bool).new
        tokens.each do |token|
          negated = token.starts_with?("NO")
          flag = negated ? token[2..] : token
          next unless FLAGS.includes?(flag)
          flags[flag] = !negated
        end
        flags
      end

      # Renders the parsed flags back into the actual `role_attr_flags`
      # string real's parse_role_attrs returns (frozenset order, with the
      # original NO-prefixed spellings).
      def self.to_sql(flags : Hash(String, Bool)) : String
        tokens = flags.map { |flag, value| value ? flag : "NO#{flag}" }
        PythonSetOrder.order(tokens).join(" ")
      end

      # The pg_roles column backing a given flag - verified against a real
      # PostgreSQL 17 server's pg_roles view.
      def self.column_for(flag : String) : String
        case flag
        when "LOGIN"       then "rolcanlogin"
        when "CREATEDB"    then "rolcreatedb"
        when "CREATEROLE"  then "rolcreaterole"
        when "SUPERUSER"   then "rolsuper"
        when "INHERIT"     then "rolinherit"
        when "REPLICATION" then "rolreplication"
        when "BYPASSRLS"   then "rolbypassrls"
        else                    raise "unknown role attribute flag: #{flag.inspect}"
        end
      end
    end
  end
end
