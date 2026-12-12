require "socket"
require "openssl/hmac"
require "base64"

module Krikri
  module PluginHelpers
    # NsupdateMessage - a minimal RFC2136 dynamic-DNS client (wire
    # format + RFC2845 TSIG signing), the pieces of dnspython that
    # community.general.nsupdate actually drives: SOA queries (zone
    # lookup), standard queries (TTL check), and UPDATE messages with
    # prerequisites (record-exists probes), add/delete RR operations.
    # Pure byte plumbing + response parsing so it is unit-testable
    # without a DNS server; the plugin executes the network I/O.
    module NsupdateMessage
      TYPES = {
        "A" => 1, "NS" => 2, "CNAME" => 5, "SOA" => 6, "PTR" => 12,
        "MX" => 15, "TXT" => 16, "AAAA" => 28, "SRV" => 33, "ANY" => 255,
      }
      TYPE_NAMES = {
        1 => "A", 2 => "NS", 5 => "CNAME", 6 => "SOA", 12 => "PTR",
        15 => "MX", 16 => "TXT", 28 => "AAAA", 33 => "SRV", 255 => "ANY",
      }
      CLASS_IN   =   1
      CLASS_NONE = 254
      CLASS_ANY  = 255
      TYPE_TSIG  = 250

      # dnspython's dns.rcode.to_text table (the ones a DDNS update flow
      # can realistically see).
      RCODES = {
        0 => "NOERROR", 1 => "FORMERR", 2 => "SERVFAIL", 3 => "NXDOMAIN",
        4 => "NOTIMP", 5 => "REFUSED", 6 => "YXDOMAIN", 7 => "YXRRSET",
        8 => "NXRRSET", 9 => "NOTAUTH", 10 => "NOTZONE", 11 => "DSOTYPENI",
        12 => "BADSIG", 13 => "BADKEY", 14 => "BADTIME", 15 => "BADMODE",
        16 => "BADNAME", 17 => "BADALG", 18 => "BADTRUNC", 19 => "BADCOOKIE",
      }

      def self.rcode_to_text(rcode : Int32) : String
        RCODES[rcode]? || "RCODE#{rcode}"
      end

      # dnspython's named rdatatype table (the names dns.rdatatype
      # knows), narrowed to the ones an nsupdate caller can plausibly
      # hand it - the existence probes build messages with any of
      # these, so an unknown name must fail exactly where dnspython
      # fails and a known one must not.
      ALL_TYPES = {
        "NONE" => 0, "A" => 1, "NS" => 2, "MD" => 3, "MF" => 4, "CNAME" => 5,
        "SOA" => 6, "MB" => 7, "MG" => 8, "MR" => 9, "NULL" => 10, "WKS" => 11,
        "PTR" => 12, "HINFO" => 13, "MINFO" => 14, "MX" => 15, "TXT" => 16,
        "RP" => 17, "AFSDB" => 18, "X25" => 19, "ISDN" => 20, "RT" => 21,
        "NSAP" => 22, "NSAP_PTR" => 23, "SIG" => 24, "KEY" => 25, "PX" => 26,
        "GPOS" => 27, "AAAA" => 28, "LOC" => 29, "NXT" => 30, "SRV" => 33,
        "NAPTR" => 35, "KX" => 36, "CERT" => 37, "A6" => 38, "DNAME" => 39,
        "OPT" => 41, "APL" => 42, "DS" => 43, "SSHFP" => 44, "IPSECKEY" => 45,
        "RRSIG" => 46, "NSEC" => 47, "DNSKEY" => 48, "DHCID" => 49,
        "NSEC3" => 50, "NSEC3PARAM" => 51, "TLSA" => 52, "SMIMEA" => 53,
        "HIP" => 55, "NINFO" => 56, "CDS" => 59, "CDNSKEY" => 60,
        "OPENPGPKEY" => 61, "CSYNC" => 62, "ZONEMD" => 63, "SVCB" => 64,
        "HTTPS" => 65, "SPF" => 99, "UNSPEC" => 103, "NID" => 104,
        "L32" => 105, "L64" => 106, "LP" => 107, "EUI48" => 108,
        "EUI64" => 109, "TKEY" => 249, "TSIG" => 250, "IXFR" => 251,
        "AXFR" => 252, "MAILB" => 253, "MAILA" => 254, "ANY" => 255,
        "URI" => 256, "CAA" => 257, "AVC" => 258, "AMTRELAY" => 260,
        "RESINFO" => 261, "WALLET" => 262, "TA" => 32768, "DLV" => 32769,
      }

      # dns.rdatatype.from_text: a case-insensitive named type, or the
      # generic TYPE<n> form (which dnspython accepts for any
      # 0..65535, names included - "type65" is HTTPS). Returns the
      # code, or the dnspython error text ("DNS resource record type
      # is unknown." / the out-of-range line for TYPE65536+).
      def self.parse_record_type(text : String) : (Int32 | String)
        if (code = ALL_TYPES[text.upcase]?)
          return code
        end
        if (match = text.match(/\ATYPE(\d+)\z/i))
          n = match[1].to_i64
          return "type must be an int between >= 0 and <= 65535" if n > 65535
          return n.to_i32
        end
        "DNS resource record type is unknown."
      end

      # The TSIG signing material for one message flow.
      record Tsig, key_name : String, secret : Slice(UInt8), algorithm : String

      # One resource record, generic enough for build and parse.
      record RR, name : String, type_code : Int32, class_code : Int32, ttl : Int32, rdata : Slice(UInt8)

      class WireError < Exception
      end

      class MalformedValueError < Exception
      end

      # ------------------------------------------------------------------
      # Name encoding/decoding
      # ------------------------------------------------------------------

      # Encodes a (possibly relative) dotted name. No escape sequences,
      # no compression.
      def self.encode_name(name : String) : Bytes
        return Bytes.new(0) if name.empty? || name == "."

        buf = IO::Memory.new
        name.chomp(".").split(".", remove_empty: true).each do |label|
          raise WireError.new("label too long: #{label}") if label.bytesize > 63
          raise WireError.new("empty label in #{name}") if label.empty?
          buf.write_byte(label.bytesize.to_u8)
          buf.write(label.to_slice)
        end
        buf.write_byte(0)
        buf.to_slice
      end

      # One dnspython dns.name.from_text label list (unescaped bytes),
      # the way every name the module hands dnspython is parsed:
      # backslash escapes (\. and \DDD) stay inside their label, an
      # empty label and an over-63 label raise dnspython's own texts.
      # "" is the root.
      def self.dnspython_labels(text : String) : Array(Bytes)
        return [] of Bytes if text.empty? || text == "."
        absolute = text.ends_with?(".")
        labels = [] of Bytes
        current = IO::Memory.new
        i = 0
        chars = text.chars
        while i < chars.size
          c = chars[i]
          if c == '\\'
            if i + 3 < chars.size && chars[i + 1].number? && chars[i + 2].number? && chars[i + 3].number?
              current.write_byte((chars[i + 1].to_i * 100 + chars[i + 2].to_i * 10 + chars[i + 3].to_i).to_u8)
              i += 4
            elsif i + 1 < chars.size
              current.write(chars[i + 1].to_s.to_slice)
              i += 2
            else
              raise WireError.new("A DNS label is empty.")
            end
          elsif c == '.'
            labels << current.to_slice
            current = IO::Memory.new
            i += 1
          else
            current.write(c.to_s.to_slice)
            i += 1
          end
        end
        labels << current.to_slice unless absolute && current.size == 0
        labels.each do |label|
          raise WireError.new("A DNS label is empty.") if label.empty?
          raise WireError.new("A DNS label is > 63 octets long.") if label.size > 63
        end
        labels
      end

      # dnspython-name wire encoding for plugin-side names: labels as
      # dnspython parses them, root-terminated.
      def self.encode_name_dnspython(text : String) : Bytes
        buf = IO::Memory.new
        dnspython_labels(text).each do |label|
          buf.write_byte(label.size.to_u8)
          buf.write(label)
        end
        buf.write_byte(0)
        buf.to_slice
      end

      # dns.name.from_text(text).to_text(): label bytes rendered with
      # dnspython's escaping (\032-style for non-printables and the
      # separators), trailing dot.
      def self.dnspython_name_text(text : String) : String
        labels = dnspython_labels(text)
        return "." if labels.empty?
        labels.map do |label|
          String.build do |str|
            label.each do |b|
              if b == 46 || b == 59 || b == 40 || b == 41 || b == 92 || b <= 32 || b >= 127
                str << '\\' << b.to_s.rjust(3, '0')
              else
                str.write_byte(b)
              end
            end
          end
        end.join(".") + "."
      end

      # Decodes a name at *offset* in *message*, following compression
      # pointers; returns {name (absolute, trailing dot), next_offset}.
      def self.decode_name(message : Bytes, offset : Int32) : {String, Int32}
        labels = [] of String
        jumped = false
        next_offset = offset
        seen = 0
        pos = offset
        loop do
          seen += 1
          raise WireError.new("name decompression loop") if seen > 255
          len = message[pos]?
          raise WireError.new("truncated name") unless len
          if len == 0
            next_offset = pos + 1 unless jumped
            break
          elsif (len & 0xC0) == 0xC0
            b2 = message[pos + 1]?
            raise WireError.new("truncated compression pointer") unless b2
            pointer = (((len & 0x3F).to_i32 << 8) | b2.to_i32)
            next_offset = pos + 2 unless jumped
            jumped = true
            pos = pointer
          elsif (len & 0xC0) != 0
            raise WireError.new("invalid label type")
          else
            chunk = message[pos + 1, len]
            raise WireError.new("truncated label") unless chunk.size == len
            labels << String.new(chunk)
            pos += 1 + len
          end
        end
        name = labels.empty? ? "." : labels.join(".") + "."
        {name, next_offset}
      end

      # Case-insensitive DNS name equality on label sequences.
      def self.names_equal?(a : String, b : String) : Bool
        a.downcase == b.downcase
      end

      # True when *name* is a subdomain of (or equal to) *zone*.
      def self.subdomain_of?(name : String, zone : String) : Bool
        n = name.downcase.chomp(".")
        z = zone.downcase.chomp(".")
        return true if z.empty?
        n == z || n.ends_with?(".#{z}")
      end

      # Drops the leftmost label of an absolute name (dns.name#parent).
      def self.parent(name : String) : String?
        labels = name.chomp(".").split(".", remove_empty: true)
        return nil if labels.size <= 1
        labels[1..].join(".") + "."
      end

      # ------------------------------------------------------------------
      # RR section packing
      # ------------------------------------------------------------------

      private def self.pack_rr(io : IO::Memory, rr : RR) : Nil
        io.write(encode_name_dnspython(rr.name))
        put16(io, rr.type_code.to_u16)
        put16(io, rr.class_code.to_u16)
        put32(io, rr.ttl.to_u32)
        put16(io, rr.rdata.size.to_u16)
        io.write(rr.rdata)
      end

      private def self.put16(io : IO, v : UInt16) : Nil
        io.write_bytes(v, IO::ByteFormat::NetworkEndian)
      end

      private def self.put32(io : IO, v : UInt32) : Nil
        io.write_bytes(v, IO::ByteFormat::NetworkEndian)
      end

      # ------------------------------------------------------------------
      # RDATA encoding (the value grammar the Ansible module feeds
      # dnspython's rdata constructors with).
      # ------------------------------------------------------------------

      def self.encode_rdata(type_name : String, value : String) : Bytes
        case type_name.upcase
        when "TYPE65"
          encode_svcb("HTTPS", value)
        when "A"
          ipv4_bytes(value)
        when "AAAA"
          ipv6_bytes(value)
        when "NS", "CNAME", "PTR", "DNAME", "MB", "MG", "MR", "MINFO"
          if type_name.upcase == "MINFO"
            parts = value.split(/\s+/)
            raise MalformedValueError.new unless parts.size == 2
            buf = IO::Memory.new
            buf.write(encode_name_dnspython(parts[0]))
            buf.write(encode_name_dnspython(parts[1]))
            buf.to_slice
          else
            encode_name_dnspython(value)
          end
        when "TXT"
          encode_txt(value)
        when "MX", "AFSDB", "KX"
          parts = value.split(/\s+/, 2)
          raise MalformedValueError.new unless parts.size == 2
          pref = parts[0].to_i?
          raise MalformedValueError.new unless pref && pref >= 0 && pref <= 65535
          buf = IO::Memory.new
          put16(buf, pref.to_u16)
          buf.write(encode_name_dnspython(parts[1]))
          buf.to_slice
        when "RP"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 2
          buf = IO::Memory.new
          buf.write(encode_name_dnspython(parts[0]))
          buf.write(encode_name_dnspython(parts[1]))
          buf.to_slice
        when "SRV"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 4
          prio = parts[0].to_i?
          weight = parts[1].to_i?
          port = parts[2].to_i?
          raise MalformedValueError.new unless prio && weight && port
          buf = IO::Memory.new
          put16(buf, prio.to_u16)
          put16(buf, weight.to_u16)
          put16(buf, port.to_u16)
          buf.write(encode_name_dnspython(parts[3]))
          buf.to_slice
        when "CAA"
          encode_caa(value)
        when "SVCB", "HTTPS"
          encode_svcb(type_name.upcase, value)
        when "NULL"
          generic_rdata(value)
        when "TLSA", "SMIMEA"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 4
          nums = parts[0, 3].map do |part|
            n = part.to_i?
            raise MalformedValueError.new unless n && n >= 0 && n <= 255
            n.to_u8
          end
          buf = IO::Memory.new
          nums.each { |num| buf.write_byte(num) }
          buf.write(hex_bytes(parts[3]))
          buf.to_slice
        when "SSHFP"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 4
          alg = parts[0].to_i?
          fptype = parts[1].to_i?
          raise MalformedValueError.new unless alg && fptype && alg >= 0 && alg <= 255 && fptype >= 0 && fptype <= 255
          buf = IO::Memory.new
          buf.write_byte(alg.to_u8)
          buf.write_byte(fptype.to_u8)
          buf.write(hex_bytes(parts[2] + parts[3]))
          buf.to_slice
        when "DS", "CDS"
          encode_ds(value)
        when "DNSKEY", "CDNSKEY", "KEY"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size >= 4
          flags = parts[0].to_i?
          proto = parts[1].to_i?
          alg = parts[2].to_i?
          raise MalformedValueError.new unless flags && proto && alg
          raise MalformedValueError.new unless flags >= 0 && flags <= 65535 && proto >= 0 && proto <= 255 && alg >= 0 && alg <= 255
          buf = IO::Memory.new
          put16(buf, flags.to_u16)
          buf.write_byte(proto.to_u8)
          buf.write_byte(alg.to_u8)
          buf.write(base64_bytes(parts[3..].join))
          buf.to_slice
        when "CERT"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size >= 4
          ctype = parts[0].to_i?
          keytag = parts[1].to_i?
          alg = parts[2].to_i?
          raise MalformedValueError.new unless ctype && keytag && alg
          raise MalformedValueError.new unless ctype >= 0 && ctype <= 65535 && keytag >= 0 && keytag <= 65535 && alg >= 0 && alg <= 255
          buf = IO::Memory.new
          put16(buf, ctype.to_u16)
          put16(buf, keytag.to_u16)
          buf.write_byte(alg.to_u8)
          buf.write(base64_bytes(parts[3..].join))
          buf.to_slice
        when "OPENPGPKEY", "DHCID"
          base64_bytes(value.gsub(/\s+/, ""))
        when "CSYNC"
          encode_csync(value)
        when "ZONEMD"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 4
          serial = parts[0].to_i?
          scheme = parts[1].to_i?
          alg = parts[2].to_i?
          raise MalformedValueError.new unless serial && scheme && alg
          raise MalformedValueError.new unless serial >= 0 && serial <= 4294967295 && scheme >= 0 && scheme <= 255 && alg >= 0 && alg <= 255
          buf = IO::Memory.new
          put32(buf, serial.to_u32)
          buf.write_byte(scheme.to_u8)
          buf.write_byte(alg.to_u8)
          buf.write(hex_bytes(parts[3]))
          buf.to_slice
        when "URI"
          parts = value.split(/\s+/, 3)
          raise MalformedValueError.new unless parts.size == 3
          prio = parts[0].to_i?
          weight = parts[1].to_i?
          raise MalformedValueError.new unless prio && weight && prio >= 0 && prio <= 65535 && weight >= 0 && weight <= 65535
          target = parts[2].strip
          target = target[1..-2] if target.size >= 2 && target.starts_with?("\"") && target.ends_with?("\"")
          buf = IO::Memory.new
          put16(buf, prio.to_u16)
          put16(buf, weight.to_u16)
          buf.write(target.to_slice)
          buf.to_slice
        when "EUI48"
          eui_bytes(value, 6)
        when "EUI64"
          eui_bytes(value, 8)
        when "HINFO"
          parts = parse_quoted_parts(value)
          raise MalformedValueError.new unless parts.size == 2
          buf = IO::Memory.new
          parts.each do |part|
            raise MalformedValueError.new if part.bytesize > 255
            buf.write_byte(part.bytesize.to_u8)
            buf.write(part.to_slice)
          end
          buf.to_slice
        when "NAPTR"
          encode_naptr(value)
        when "NSEC3PARAM"
          parts = value.split(/\s+/)
          raise MalformedValueError.new unless parts.size == 5
          alg = parts[0].to_i?
          flags = parts[1].to_i?
          iters = parts[2].to_i?
          raise MalformedValueError.new unless alg && flags && iters
          raise MalformedValueError.new unless alg >= 0 && alg <= 255 && flags >= 0 && flags <= 255 && iters >= 0 && iters <= 65535
          buf = IO::Memory.new
          buf.write_byte(alg.to_u8)
          buf.write_byte(flags.to_u8)
          put16(buf, iters.to_u16)
          salt = hex_bytes(parts[3])
          buf.write_byte(salt.size.to_u8)
          buf.write(salt)
          digest = hex_bytes(parts[4])
          buf.write_byte(digest.size.to_u8)
          buf.write(digest)
          buf.to_slice
        else
          # A registered-but-unimplemented grammar (SIG/RRSIG/NSEC/...)
          # and never-registered names alike: dnspython's generic
          # \# form covers any type, and anything else is malformed.
          generic_rdata(value)
        end
      rescue WireError
        raise MalformedValueError.new
      rescue IndexError
        raise MalformedValueError.new
      rescue OverflowError
        raise MalformedValueError.new
      end

      # Python ipaddress strict IPv4: four decimal octets, no signs, no
      # leading zeros beyond a bare "0".
      def self.ipv4_bytes(value : String) : Bytes
        parts = value.split(".")
        raise MalformedValueError.new unless parts.size == 4
        bytes = parts.map do |part|
          raise MalformedValueError.new unless part.matches?(/\A(0|[1-9][0-9]{0,2})\z/)
          octet = part.to_i
          raise MalformedValueError.new if octet > 255
          octet.to_u8
        end
        Slice(UInt8).new(bytes.size) { |i| bytes[i] }
      end

      # RFC 3597 \# <len> <hex> generic rdata, the only text form
      # dnspython accepts for types it has no grammar for.
      def self.generic_rdata(value : String) : Bytes
        parts = value.split(/\s+/, 3)
        raise MalformedValueError.new unless parts.size == 3 && parts[0] == "\\#"
        len = parts[1].to_i?
        raise MalformedValueError.new unless len && len >= 0
        data = hex_bytes(parts[2].gsub(/\s+/, ""))
        raise MalformedValueError.new unless data.size == len
        data
      end

      def self.hex_bytes(text : String) : Bytes
        raise MalformedValueError.new if text.size.odd?
        raise MalformedValueError.new unless text.matches?(/\A[0-9A-Fa-f]*\z/)
        Slice(UInt8).new(text.size // 2) { |i| text[i * 2, 2].to_i(16).to_u8 }
      end

      def self.base64_bytes(text : String) : Bytes
        Base64.decode(text).to_slice
      rescue
        raise MalformedValueError.new
      end

      def self.eui_bytes(value : String, count : Int32) : Bytes
        parts = value.split("-")
        raise MalformedValueError.new unless parts.size == count
        bytes = parts.map do |part|
          raise MalformedValueError.new unless part.matches?(/\A[0-9A-Fa-f]{2}\z/)
          part.to_i(16).to_u8
        end
        Slice(UInt8).new(bytes.size) { |i| bytes[i] }
      end

      # Whitespace-split honouring double quotes (dnspython's tokenizer
      # for HINFO-style character-strings).
      def self.parse_quoted_parts(value : String) : Array(String)
        parts = [] of String
        i = 0
        chars = value.chars
        while i < chars.size
          while i < chars.size && chars[i].whitespace?
            i += 1
          end
          break if i >= chars.size
          if chars[i] == '"'
            j = i + 1
            s = String.build do |str|
              while j < chars.size && chars[j] != '"'
                if chars[j] == '\\' && j + 1 < chars.size
                  str << chars[j + 1]
                  j += 2
                else
                  str << chars[j]
                  j += 1
                end
              end
            end
            raise MalformedValueError.new if j >= chars.size
            parts << s
            i = j + 1
          else
            j = i
            while j < chars.size && !chars[j].whitespace?
              j += 1
            end
            parts << chars[i...j].join
            i = j
          end
        end
        parts
      end

      def self.encode_caa(value : String) : Bytes
        head, rest = value.split(/\s+/, 2)
        raise MalformedValueError.new if rest.nil?
        flags = head.to_i?
        raise MalformedValueError.new unless flags && flags >= 0 && flags <= 255
        tag, val = rest.split(/\s+/, 2)
        raise MalformedValueError.new if val.nil? || tag.nil? || tag.empty? || tag.bytesize > 255
        val = val.strip
        val = val[1..-2] if val.size >= 2 && val.starts_with?("\"") && val.ends_with?("\"")
        buf = IO::Memory.new
        buf.write_byte(flags.to_u8)
        buf.write_byte(tag.bytesize.to_u8)
        buf.write(tag.to_slice)
        buf.write(val.to_slice)
        buf.to_slice
      end

      def self.encode_svcb(type_name : String, value : String) : Bytes
        prio_text, rest = value.split(/\s+/, 2)
        raise MalformedValueError.new if rest.nil?
        prio = prio_text.to_i?
        raise MalformedValueError.new unless prio && prio >= 0 && prio <= 65535
        target_text, params_text = rest.split(/\s+/, 2)
        raise MalformedValueError.new if target_text.nil?
        raise MalformedValueError.new if prio == 0 && params_text && !params_text.strip.empty?
        raise MalformedValueError.new if prio != 0 && target_text.empty?
        buf = IO::Memory.new
        put16(buf, prio.to_u16)
        buf.write(target_text == "." ? Bytes.new(1, 0u8) : encode_name_dnspython(target_text))
        buf.write(svcb_params(params_text || "")) if prio != 0
        buf.to_slice
      end

      # SVCB SvcParams: only alpn (and the no-params default) are
      # wired; an unknown key or a malformed list is malformed here,
      # which matches dnspython for the shapes it rejects outright.
      def self.svcb_params(text : String) : Bytes
        return Bytes.empty if text.strip.empty?
        buf = IO::Memory.new
        text.strip.split(/\s+/).each do |token|
          key, val = token.split("=", 2)
          raise MalformedValueError.new unless key == "alpn" && val && !val.empty?
          ids = val.split(",")
          raise MalformedValueError.new if ids.any?(&.empty?)
          payload = IO::Memory.new
          ids.each do |id|
            data = decode_svcb_id(id)
            raise MalformedValueError.new if data.bytesize > 255
            payload.write_byte(data.bytesize.to_u8)
            payload.write(data.to_slice)
          end
          put16(buf, 1u16)
          put16(buf, payload.size.to_u16)
          buf.write(payload.to_slice)
        end
        buf.to_slice
      end

      def self.encode_ds(value : String) : Bytes
        parts = value.split(/\s+/)
        raise MalformedValueError.new unless parts.size == 4
        keytag = parts[0].to_i?
        alg = parts[1].to_i?
        dtype = parts[2].to_i?
        raise MalformedValueError.new unless keytag && alg && dtype
        raise MalformedValueError.new unless keytag >= 0 && keytag <= 65535 && alg >= 0 && alg <= 255 && dtype >= 0 && dtype <= 255
        digest = hex_bytes(parts[3])
        expected = {1 => 20, 2 => 32, 4 => 48}[dtype]?
        raise MalformedValueError.new if expected && digest.size != expected
        buf = IO::Memory.new
        put16(buf, keytag.to_u16)
        buf.write_byte(alg.to_u8)
        buf.write_byte(dtype.to_u8)
        buf.write(digest)
        buf.to_slice
      end

      def self.encode_csync(value : String) : Bytes
        parts = value.split(/\s+/)
        raise MalformedValueError.new if parts.size < 3
        serial = parts[0].to_i?
        flags = parts[1].to_i?
        raise MalformedValueError.new unless serial && flags
        raise MalformedValueError.new unless serial >= 0 && serial <= 4294967295 && flags >= 0 && flags <= 65535
        buf = IO::Memory.new
        put32(buf, serial.to_u32)
        put16(buf, flags.to_u16)
        types = [] of Int32
        parts[2..].each do |type_text|
          code = parse_record_type(type_text)
          raise MalformedValueError.new unless code.is_a?(Int32)
          types << code.as(Int32)
        end
        buf.write(type_bitmaps(types))
        buf.to_slice
      end

      # SVCB alpn id with \DDD escapes decoded (dnspython's presentation
      # form); a bare id passes through unchanged.
      def self.decode_svcb_id(text : String) : String
        return text unless text.includes?('\\')
        String.build do |str|
          chars = text.chars
          i = 0
          while i < chars.size
            if chars[i] == '\\' && i + 3 < chars.size && chars[i + 1].number? && chars[i + 2].number? && chars[i + 3].number?
              str << (chars[i + 1].to_i * 100 + chars[i + 2].to_i * 10 + chars[i + 3].to_i).chr
              i += 4
            else
              str << chars[i]
              i += 1
            end
          end
        end
      end

      def self.type_bitmaps(codes : Array(Int32)) : Bytes
        buf = IO::Memory.new
        windows = codes.map { |code| code >> 8 }.uniq!.sort!
        windows.each do |window|
          in_window = codes.select { |code| (code >> 8) == window }
          highest = in_window.max % 256
          len = (highest // 8) + 1
          bitmap = Bytes.new(len, 0u8)
          in_window.each do |code|
            bit = code % 256
            bitmap[bit // 8] |= (0x80 >> (bit % 8)).to_u8
          end
          buf.write_byte(window.to_u8)
          buf.write_byte(len.to_u8)
          buf.write(bitmap)
        end
        buf.to_slice
      end

      def self.encode_naptr(value : String) : Bytes
        parts = parse_quoted_parts(value)
        raise MalformedValueError.new unless parts.size == 6
        order = parts[0].to_i?
        pref = parts[1].to_i?
        raise MalformedValueError.new unless order && pref && order >= 0 && order <= 65535 && pref >= 0 && pref <= 65535
        buf = IO::Memory.new
        put16(buf, order.to_u16)
        put16(buf, pref.to_u16)
        parts[2, 3].each do |part|
          raise MalformedValueError.new if part.bytesize > 255
          buf.write_byte(part.bytesize.to_u8)
          buf.write(part.to_slice)
        end
        buf.write(encode_name_dnspython(parts[5]))
        buf.to_slice
      end

      private def self.ipv6_bytes(value : String) : Bytes
        # Python ipaddress.IPv6Address: hex groups, one optional "::",
        # an optional strict trailing IPv4 quad (counting as two
        # groups), no zone/scope suffix - anything else is malformed
        # where dnspython raises SyntaxError.
        raise MalformedValueError.new if value.includes?("%")
        raise MalformedValueError.new if value.split("::").size > 2
        fields = Socket::IPAddress.parse_v6_fields?(value)
        raise MalformedValueError.new unless fields
        out = Array(UInt8).new(16, 0u8)
        fields.to_a.each_with_index do |field, i|
          out[i * 2] = (field >> 8).to_u8
          out[i * 2 + 1] = (field & 0xFF).to_u8
        end
        Slice(UInt8).new(16) { |i| out[i] }
      end

      # The value has already passed the Ansible module's txt_helper (so it
      # carries its own quotes when quoted): strip them, then emit
      # <=255-byte character-strings.
      private def self.encode_txt(value : String) : Bytes
        unquoted = value.size >= 2 && value[0] == '"' && value[-1] == '"' ? value[1..-2] : value
        buf = IO::Memory.new
        data = unquoted.to_slice
        i = 0
        while i < data.size
          chunk = data[i, Math.min(255, data.size - i)]
          buf.write_byte(chunk.size.to_u8)
          buf.write(chunk)
          i += 255
        end
        buf.write_byte(0) if data.empty?
        buf.to_slice
      end

      # The Ansible module's txt_helper: make sure a TXT value carries
      # quotes so dnspython's character-string parser sees one string.
      def self.txt_helper(entry : String) : String
        return entry if entry.size >= 2 && entry[0] == '"' && entry[-1] == '"'
        "\"#{entry}\""
      end

      # ------------------------------------------------------------------
      # Message building
      # ------------------------------------------------------------------

      # A standard query (opcode QUERY, RD set), optional TSIG in
      # additional.
      def self.build_query(id : UInt16, qname : String, qtype : Int32, tsig : Tsig?) : Bytes
        io = IO::Memory.new
        put16(io, id)
        flags = 0x0100 # RD
        put16(io, flags.to_u16)
        put16(io, 1u16) # QDCOUNT
        put16(io, 0u16) # ANCOUNT
        put16(io, 0u16) # NSCOUNT
        put16(io, tsig ? 1u16 : 0u16)
        io.write(encode_name_dnspython(qname))
        put16(io, qtype.to_u16)
        put16(io, CLASS_IN.to_u16)
        append_tsig(io, tsig, id) if tsig
        io.to_slice
      end

      # An RFC2136 UPDATE message: zone section, prerequisite RRs
      # (class ANY, "must exist" style), update RRs (add: class IN;
      # RRset delete: class ANY).
      def self.build_update(id : UInt16, zone : String, prerequisites : Array(RR), updates : Array(RR), tsig : Tsig?) : Bytes
        io = IO::Memory.new
        put16(io, id)
        flags = (5 << 11) # OPCODE=UPDATE
        put16(io, flags.to_u16)
        put16(io, 1u16)                      # ZOCOUNT
        put16(io, prerequisites.size.to_u16) # PRCOUNT
        put16(io, updates.size.to_u16)       # UPCOUNT
        put16(io, tsig ? 1u16 : 0u16)        # ARCOUNT
        io.write(encode_name_dnspython(zone))
        # ZTYPE/ZCLASS: RFC2136 2.3 makes the zone section one record
        # (ZNAME ZTYPE ZCLASS), so omitting the type and class shifted every
        # following section by four bytes and Bind9 answered FORMERR where
        # Ansible's message got a real rcode.
        put16(io, 6u16)            # ZTYPE = SOA
        put16(io, CLASS_IN.to_u16) # ZCLASS
        prerequisites.each { |record| pack_rr(io, absolute_name(record, zone)) }
        updates.each { |record| pack_rr(io, absolute_name(record, zone)) }
        append_tsig(io, tsig, id) if tsig
        io.to_slice
      end

      # dnspython resolves the names Ansible hands Update#add/present/delete
      # against the zone (they go on the wire relative to it), so a record
      # given as "host" becomes host.<zone>. Encoding it as a bare "host."
      # leaves every RR outside the zone, which a real server answers
      # NOTZONE, failing the task where Ansible succeeds.
      private def self.absolute_name(rr : RR, zone : String) : RR
        name = rr.name
        return rr if name.empty? || name == "." || name.ends_with?(".")
        RR.new("#{name}.#{zone}", rr.type_code, rr.class_code, rr.ttl, rr.rdata)
      end

      # "this RRSET exists (independent of rdata)" prerequisite. Class ANY
      # (RFC2136 2.4.1), not the zone class: a class-IN A RR with an empty
      # rdata is malformed, and Bind9 answers the whole message FORMERR -
      # where Ansible's dnspython-built probe gets a normal rcode.
      def self.prerequisite_present(name : String, type_code : Int32) : RR
        RR.new(name, type_code, CLASS_ANY, 0, Bytes.new(0))
      end

      # "RRSET exists with this rdata" prerequisite.
      def self.prerequisite_present_with(name : String, type_code : Int32, rdata : Bytes) : RR
        RR.new(name, type_code, CLASS_IN, 0, rdata)
      end

      def self.update_add(name : String, type_code : Int32, ttl : Int32, rdata : Bytes) : RR
        RR.new(name, type_code, CLASS_IN, ttl, rdata)
      end

      # "delete this RRSET" (RFC2136 2.5.2): class ANY with an empty rdata.
      # Class NONE is the delete-an-individual-RR form and needs the rdata it
      # removes, so an empty-rdata class-NONE RR is malformed and Bind9
      # answers FORMERR - which is what Ansible's dnspython delete never sends.
      def self.update_delete(name : String, type_code : Int32) : RR
        RR.new(name, type_code, CLASS_ANY, 0, Bytes.new(0))
      end

      # RFC2845 TSIG RR appended to the additional section: the MAC is
      # computed over the whole message with an empty MAC field
      # (dnspython's signing order), then spliced in. Returns the final
      # bytes.
      private def self.append_tsig(io : IO::Memory, tsig : Tsig, id : UInt16) : Nil
        io.write(encode_name(tsig.key_name))
        put16(io, TYPE_TSIG.to_u16)
        put16(io, CLASS_ANY.to_u16)
        put32(io, 0u32) # TTL
        rdlength_at = io.pos
        put16(io, 0u16) # rdata length placeholder
        rdata_start = io.pos
        io.write(encode_name(tsig.algorithm))
        now = Time.utc.to_unix
        # Time Signed: 6 bytes (48-bit seconds)
        5.downto(0) { |shift| io.write_byte(((now >> (shift * 8)) & 0xFF).to_u8) }
        put16(io, 300u16) # Fudge
        mac_field_at = io.pos
        put16(io, 0u16) # MAC size (empty while signing)
        put16(io, id)   # Original ID
        put16(io, 0u16) # Error
        put16(io, 0u16) # Other len
        rdata_end = io.pos

        # sign over the message with the MAC field empty (rdlength
        # reflects the empty MAC), per RFC2845
        put16_at(io, rdlength_at, (rdata_end - rdata_start).to_u16)
        mac = hmac(tsig, io.to_slice[0, rdata_end])

        # splice the MAC in: its 16-64 bytes widen the rdata past the
        # signed-over layout, and the MAC size field gains its value
        put16_at(io, rdlength_at, (rdata_end - rdata_start + mac.size).to_u16)
        final = IO::Memory.new
        original = io.to_slice
        final.write(original[0, mac_field_at])
        put16(final, mac.size.to_u16)
        final.write(mac)
        final.write(original[(mac_field_at + 2)..]) # Original ID, Error, Other len
        io.clear
        io.write(final.to_slice)
      end

      private def self.put16_at(io : IO::Memory, offset : Int32, v : UInt16) : Nil
        buf = io.to_slice
        buf[offset] = (v >> 8).to_u8
        buf[offset + 1] = (v & 0xFF).to_u8
      end

      def self.hmac(tsig : Tsig, data : Bytes) : Bytes
        algo = tsig.algorithm.downcase.chomp(".")
        # the Ansible module's (dnspython's) canonical hmac-md5 name
        algo = "hmac-md5" if algo == "hmac-md5.sig-alg.reg.int"
        algorithm = case algo
                    when "hmac-md5"    then OpenSSL::Algorithm::MD5
                    when "hmac-sha1"   then OpenSSL::Algorithm::SHA1
                    when "hmac-sha224" then OpenSSL::Algorithm::SHA224
                    when "hmac-sha256" then OpenSSL::Algorithm::SHA256
                    when "hmac-sha384" then OpenSSL::Algorithm::SHA384
                    when "hmac-sha512" then OpenSSL::Algorithm::SHA512
                    else
                      raise WireError.new("unsupported TSIG algorithm #{tsig.algorithm}")
                    end
        OpenSSL::HMAC.digest(algorithm, tsig.secret, data).to_slice
      end

      # ------------------------------------------------------------------
      # Response parsing
      # ------------------------------------------------------------------

      record ParsedResponse, id : UInt16, rcode : Int32, answer : Array(RR), authority : Array(RR)

      def self.parse_response(message : Bytes) : ParsedResponse
        raise WireError.new("truncated response") if message.size < 12
        id = (message[0].to_u16 << 8) | message[1].to_u16
        flags = (message[2].to_u16 << 8) | message[3].to_u16
        rcode = (flags & 0x0F).to_i32
        qd = ((message[4].to_u16 << 8) | message[5]).to_i32
        an = ((message[6].to_u16 << 8) | message[7]).to_i32
        ns = ((message[8].to_u16 << 8) | message[9]).to_i32
        pos = 12
        qd.times do
          _, pos = decode_name(message, pos)
          raise WireError.new("truncated question") if pos + 4 > message.size
          pos += 4
        end
        answer = parse_section(message, pos, an)
        pos = answer[1]
        authority = parse_section(message, pos, ns)
        ParsedResponse.new(id, rcode, answer[0], authority[0])
      end

      private def self.parse_section(message : Bytes, start : Int32, count : Int32) : {Array(RR), Int32}
        records = [] of RR
        pos = start
        count.times do
          name, p = decode_name(message, pos)
          raise WireError.new("truncated RR") if p + 10 > message.size
          type_code = ((message[p].to_u16 << 8) | message[p + 1]).to_i32
          class_code = ((message[p + 2].to_u16 << 8) | message[p + 3]).to_i32
          ttl = ((message[p + 4].to_u32 << 24) | (message[p + 5].to_u32 << 16) | (message[p + 6].to_u32 << 8) | message[p + 7].to_u32).to_i32
          rdlength = (message[p + 8].to_u16 << 8) | message[p + 9].to_u16
          data_start = p + 10
          raise WireError.new("truncated rdata") if data_start + rdlength > message.size
          records << RR.new(name, type_code, class_code, ttl, message[data_start, rdlength])
          pos = data_start + rdlength
        end
        {records, pos}
      end
    end
  end
end
