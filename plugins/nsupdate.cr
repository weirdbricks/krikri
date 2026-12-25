#!/usr/bin/env crystal

require "json"
require "socket"
require "base64"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/nsupdate_message"
require "../src/krikri/plugin_helpers/socket_connect"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/async_jobs"

module Krikri
  # nsupdate plugin - a native reimplementation of community.general.nsupdate:
  # create/update/remove DNS records via RFC2136 dynamic update,
  # speaking the DNS wire format directly (the pieces of dnspython the
  # Ansible module drives - see NsupdateMessage; the Ansible module shells
  # out to dnspython, this one doesn't).
  #
  # Follows the Ansible module's RecordManager control flow:
  #   - record_exists() probes with a "prerequisite: RRSET exists"
  #     update, then "RRSET exists with this rdata" per value, then
  #     compares TTLs via a standard query (rc 0 + same values + same
  #     TTL -> unchanged; new/changed values/TTL -> create/modify)
  #   - state=present adds the values (modify first deletes the RRSET,
  #     except NS records, where - to survive Bind9's refusal to
  #     delete a zone's last NS entries - inserts happen before the
  #     delete of stale entries, ported field-for-field)
  #   - state=absent deletes the RRSET (changed only when it existed)
  #   - zone omitted -> SOA-query zone lookup walking up the name
  #     (answer SOA matching the queried name, or an authority SOA the
  #     queried name is a subdomain of)
  #   - TSIG authentication for all of the above (RFC2845, per-message
  #     HMAC over previous-request-MAC || message), with the real
  #     module's algorithm normalization (hmac-md5 ->
  #     HMAC-MD5.SIG-ALG.REG.INT)
  #   - check mode exits changed=true before any mutation
  #   - the Ansible module's TXT quoting (txt_helper) and its
  #     "value needed when state=present" / "Invalid/malformed value"
  #     failures
  #
  # Deliberately left out (noted, not silently dropped): GSS-TSIG
  # authentication (needs a Kerberos ticket environment; fails with an
  # explicit message), version_by_spec-style response TSIG
  # verification (responses are trusted by message ID alone, a spoofed
  # response could make a change look unnecessary - the Ansible module
  # verifies the MAC), and the s3-style breadth of dnspython's rdata
  # grammars (A/AAAA/NS/CNAME/PTR/TXT/MX/SRV are wired; other types
  # fail with the Ansible module's "Invalid/malformed value" shape).
  class NsupdatePlugin < BasePlugin
    @tsig : PluginHelpers::NsupdateMessage::Tsig?
    @dns_rc = 0
    @query_timeout = 10.0
    @server_ips = [] of String
    @server_fqdn_supported = true
    @timeout_supported = false
    @ttl_i64 : Int64 = 3600
    @check_mode_exit = false

    def execute : PluginResult
      server = @params["server"]?
      record = @params["record"]?
      missing = [] of String
      missing << "record" unless record
      missing << "server" unless server
      unless missing.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: #{missing.join(", ")}")
      end
      server = server.not_nil!
      record = record.not_nil!

      # community.general 13.0.0 added the timeout option; older
      # releases reject it as unsupported before any type conversion,
      # and the shared argspec validator already did that check on
      # the 12.x shape (its supported list omits timeout).
      @timeout_supported = !(resolved_collection_version && resolved_collection_version_before?(13, 0))
      if @timeout_supported
        if error = timeout_conversion_error
          return PluginResult.new(changed: false, failed: true, msg: error)
        end
        @query_timeout = timeout_value
      end

      # real validation order: AnsibleModule's parameter.py type coercion
      # runs before the choices checks and before the module body's own
      # record-empty check
      if error = int_conversion_error("port")
        return PluginResult.new(changed: false, failed: true, msg: error)
      end
      port = int_param_value("port", 53)
      if error = int_conversion_error("ttl")
        return PluginResult.new(changed: false, failed: true, msg: error)
      end
      ttl = int_param_value("ttl", 3600)
      @ttl_i64 = ttl_i64_value

      state = @params["state"]? || "present"
      return PluginResult.new(changed: false, failed: true,
        msg: "value of state must be one of: present, absent, got: #{state}") unless ["present", "absent"].includes?(state)

      record_type = @params["type"]? || "A"
      protocol = @params["protocol"]? || "tcp"
      return PluginResult.new(changed: false, failed: true,
        msg: "value of protocol must be one of: tcp, udp, got: #{protocol}") unless ["tcp", "udp"].includes?(protocol)

      key_algorithm = @params["key_algorithm"]? || "hmac-md5"
      known_algorithms = ["HMAC-MD5.SIG-ALG.REG.INT", "hmac-md5", "hmac-sha1", "hmac-sha224",
                          "hmac-sha256", "hmac-sha384", "hmac-sha512", "gss-tsig"]
      return PluginResult.new(changed: false, failed: true,
        msg: "value of key_algorithm must be one of: #{known_algorithms.join(", ")}, got: #{key_algorithm}") unless known_algorithms.includes?(key_algorithm)

      # Real's deps.validate(module, "dnspython") sits between AnsibleModule's
      # argument checks and the module body's own empty-record check, so a
      # target whose interpreter cannot import dnspython fails here - before
      # RecordManager exists and before a single DNS packet is sent. This
      # implementation speaks the wire format itself and never needs the
      # library, which is why the gate has to be reproduced explicitly.
      if gate = dnspython_missing_message
        return PluginResult.new(changed: false, failed: true, msg: gate)
      end

      return PluginResult.new(changed: false, failed: true,
        msg: "record cannot be empty.") if record.empty?

      # community.general 12.3.0 added server FQDN support (AAAA/A lookup
      # plus the "Failed to resolve server ... to an IP address" failure);
      # every older release hands the raw server string to dnspython, whose
      # address-family probe rejects any non-literal with an uncaught
      # ValueError - ansible reports that crash as a message-less module
      # failure ("Task failed: Module failed."), and it happens at the first
      # network call, not up front, so TSIG/key checks still run first.
      @server_fqdn_supported = !resolved_collection_version_before?(12, 3)
      if @server_fqdn_supported
        resolved = resolve_server(server.not_nil!)
        return resolved.as(PluginResult) if resolved.is_a?(PluginResult)
        @server_ips = resolved.as(Array(String))
      elsif ip_literal?(server.not_nil!)
        @server_ips = [server.not_nil!]
      end

      @tsig = nil
      tsig = build_tsig(key_algorithm)
      return tsig.as(PluginResult) if tsig.is_a?(PluginResult)
      @tsig = tsig

      values = parse_values
      if record_type.downcase == "txt" && (vals = values)
        values = vals.map { |v| PluginHelpers::NsupdateMessage.txt_helper(v) }
      end

      zone = @params["zone"]?
      if zone.nil?
        return PluginResult.new(changed: false, failed: true,
          msg: "record must be absolute when omitting zone parameter") unless record.ends_with?(".")
        zone = lookup_zone_checked(port, protocol, record)
        return zone if zone.is_a?(PluginResult)
        zone = zone.as(String)
      elsif zone.empty?
        # self.zone[-1] on "" is an uncaught IndexError in the module.
        return PluginResult.module_crash("string index out of range")
      else
        zone = zone.ends_with?(".") ? zone : zone + "."
      end

      fqdn = record.ends_with?(".") ? record : "#{record}.#{zone}"

      # the Ansible module only parses the record type inside record_exists
      # (dnspython raises UnknownRdatatype at message-build time, after the
      # TSIG/zone setup, before any network traffic)
      parsed_type = PluginHelpers::NsupdateMessage.parse_record_type(record_type)
      if parsed_type.is_a?(String)
        detail = parsed_type.as(String)
        # An out-of-range TYPE<n> is not an UnknownRdatatype: dnspython
        # raises it outside the module's except clause, so it crashes
        # uncaught instead of failing as a Record error. parse_record_type
        # prefixes exactly that case with "type must be".
        return PluginResult.module_crash(detail) if detail.starts_with?("type must be")
        return PluginResult.new(changed: false, failed: true, msg: "Record error: #{detail}")
      end
      type_code = parsed_type.as(Int32)

      result = state == "absent" ? remove_record(port, protocol, zone.as(String), record, type_code) : create_or_update_record(port, protocol, zone.as(String), record, fqdn, type_code, ttl, values)
      return result if result.is_a?(PluginResult)
      return PluginResult.new(changed: true, failed: false) if @check_mode_exit

      changed, failed = result.as(Tuple(Bool, Bool))
      if failed
        return PluginResult.new(changed: false, failed: true,
          msg: failed_msg(state),
          dns_rc: @dns_rc, dns_rc_str: PluginHelpers::NsupdateMessage.rcode_to_text(@dns_rc))
      end

      result_obj = {
        "zone"   => JSON::Any.new(zone.as(String)),
        "record" => JSON::Any.new(record),
        "type"   => JSON::Any.new(record_type),
        "ttl"    => ttl_result,
        "value"  => values_result(values),
      }
      PluginResult.new(changed: changed, failed: false,
        dns_rc: @dns_rc, dns_rc_str: PluginHelpers::NsupdateMessage.rcode_to_text(@dns_rc),
        record: result_obj.to_json)
    end

    private def failed_msg(state : String) : String
      if state == "absent"
        "Failed to delete record (rc: #{@dns_rc})"
      elsif @exists_was == 2
        "Failed to update DNS record (rc: #{@dns_rc})"
      else
        "Failed to create DNS record (rc: #{@dns_rc})"
      end
    end

    @exists_was = 0

    private def ttl_result : JSON::Any
      return JSON::Any.new(nil) if explicit_null_param?("ttl")
      JSON::Any.new(int_param_value("ttl", 3600).to_i64)
    end

    private def values_result(values : Array(String)?) : JSON::Any
      return JSON::Any.new(nil) unless values
      JSON::Any.new(values.map { |v| JSON::Any.new(v) })
    end

    # lookup_zone with dnspython name-parse crashes surfaced the way
    # the module's uncaught exceptions reach the controller.
    private def lookup_zone_checked(port : Int32, protocol : String, record : String) : (String | PluginResult)
      begin
        PluginHelpers::NsupdateMessage.dnspython_labels(record)
      rescue e : PluginHelpers::NsupdateMessage::WireError
        return PluginResult.module_crash(e.message.not_nil!)
      end
      lookup_zone(port, protocol, record)
    end

    # AnsibleModule's int conversion for one param, native-scalar
    # aware: a YAML bool is an int (True == 1), a whole-valued float
    # converts through Decimal, a digit string converts, anything
    # else fails with parameters.py's wording for its actual class.
    private def int_conversion_error(name : String) : String?
      if explicit_null_param?(name)
        return "argument '#{name}' is of type NoneType and we were unable to convert to int: \"None\" cannot be converted to an int"
      end
      raw = @params[name]?
      return nil unless raw
      if native = non_string_param(name)
        case v = native.raw
        when Bool, Int64, Int32
          return nil
        when Float64
          return nil if v.finite? && v == v.trunc
          return "argument '#{name}' is of type float and we were unable to convert to int: \"#{python_float_repr(v)}\" cannot be converted to an int"
        end
      end
      return nil if raw.matches?(/\A-?\d+\z/)
      "argument '#{name}' is of type str and we were unable to convert to int: \"'#{raw}'\" cannot be converted to an int"
    end

    private def int_param_value(name : String, default : Int32) : Int32
      if explicit_null_param?(name)
        return default
      end
      if native = non_string_param(name)
        case v = native.raw
        when Bool    then return v ? 1 : 0
        when Int64   then return v > Int32::MAX ? Int32::MAX : (v < Int32::MIN ? Int32::MIN : v.to_i32)
        when Float64 then return v.to_i32
        end
      end
      text = @params[name]? || default.to_s
      if parsed = text.to_i64?
        return parsed > Int32::MAX ? Int32::MAX : (parsed < Int32::MIN ? Int32::MIN : parsed.to_i32)
      end
      default
    end

    private def ttl_i64_value : Int64
      if native = non_string_param("ttl")
        case v = native.raw
        when Bool    then return v ? 1_i64 : 0_i64
        when Int64   then return v
        when Float64 then return v.to_i64
        end
      end
      text = @params["ttl"]?
      return 3600_i64 unless text
      text.to_i64? || 3600_i64
    end

    private def timeout_conversion_error : String?
      if explicit_null_param?("timeout")
        return "argument 'timeout' is of type NoneType and we were unable to convert to float: <class 'NoneType'> cannot be converted to a float"
      end
      raw = @params["timeout"]?
      return nil unless raw
      if native = non_string_param("timeout")
        case native.raw
        when Bool, Int64, Float64
          return nil
        end
      end
      return nil if raw.to_f?
      "argument 'timeout' is of type str and we were unable to convert to float: <class 'str'> cannot be converted to a float"
    end

    private def timeout_value : Float64
      if native = non_string_param("timeout")
        case v = native.raw
        when Bool           then return v ? 1.0 : 0.0
        when Int64, Float64 then return v.to_f64
        end
      end
      (@params["timeout"]? || "10").to_f || 10.0
    end

    private def python_float_repr(v : Float64) : String
      s = v.to_s
      s.includes?('.') || s.includes?('e') || s.includes?("inf") || s.includes?("nan") ? s : "#{s}.0"
    end

    # The Ansible module resolves the server parameter up front through
    # dnspython's resolver (AAAA first, then A), not getaddrinfo: a literal
    # address is used as-is, anything else is asked of the resolv.conf
    # nameservers as a wire name and the queries then go to the addresses
    # it returned. That choice is observable twice over - names such as
    # 19 or 127.0.1 are NUMERIC SHORTHANDS to getaddrinfo (0.0.0.19,
    # 127.0.0.1) but plain labels to dnspython, and a resolver that errors
    # (timeout, REFUSED) surfaces dnspython's own NoNameservers text where
    # getaddrinfo can only offer gai_strerror. Suppressing NXDOMAIN/
    # NoAnswer per rdatatype leaves the module's "Failed to resolve"
    # failure; any other DNSException is wrapped as "DNS resolution
    # error".
    private def resolve_server(server : String) : (Array(String) | PluginResult)
      return [server] if ip_literal?(server)

      return unresolvable_server(server) if server.empty?
      nameservers = resolver_nameservers
      absolute = server.ends_with?(".") ? server : "#{server}."
      # dns.name.from_text runs before the resolver exists: a name
      # dnspython cannot parse is its own DNSException text, wrapped
      # by the module - never a wire query. dnspython_name_text raises
      # WireError on the same parse failures and normalizes the name
      # (escaped bytes become \DDD form), which is what the queries
      # must carry - dnspython's resolver works on the parsed name.
      begin
        absolute = PluginHelpers::NsupdateMessage.dnspython_name_text(absolute)
      rescue e : PluginHelpers::NsupdateMessage::WireError
        return PluginResult.new(changed: false, failed: true,
          msg: "DNS resolution error for server '#{server}': #{e.message}")
      end
      addresses = [] of String
      # Per-rdtype outcomes in AAAA, A order, for the failure below when
      # neither yields an address: a suppressed NXDOMAIN/NoAnswer alone
      # is the module's unresolvable failure, an erroring rdtype is its
      # DNS-resolution-error line.
      outcomes = [] of String
      [28, 1].each do |qtype|
        outcome = resolve_server_rdtype(absolute, qtype, nameservers)
        if outcome.is_a?(Array(String))
          addresses.concat(outcome)
        else
          outcomes << outcome.as(String)
        end
      end

      return addresses unless addresses.empty?
      # dnspython raises on the FIRST erroring rdtype (AAAA here), so its
      # text - when one exists - is the one Ansible prints.
      error = outcomes.find { |text| text.starts_with?("!") }
      return unresolvable_server(server) unless error
      PluginResult.new(changed: false, failed: true,
        msg: "DNS resolution error for server '#{server}': #{error.not_nil![1..]}")
    end

    # One dnspython Resolver.resolve() over UDP: walks the resolv.conf
    # nameservers in order, retrying the whole set with backoff until the
    # 5s lifetime expires (dnspython's defaults), collecting each
    # attempt's error in NoNameservers order. NOERROR with values is the
    # address list; NOERROR without (NoAnswer) and NXDOMAIN are the
    # suppressed shapes ("?" / "N"); any other rcode, a timeout, or a
    # socket error is an "!..." error entry, and exhausting the
    # nameservers raises the "!All nameservers failed..." text.
    private def resolve_server_rdtype(absolute : String, qtype : Int32, nameservers : Array(String)) : (Array(String) | String)
      if nameservers.empty?
        # dnspython's Resolver() reads an empty nameserver list from a
        # resolv.conf that names none (or that is unreadable), and every
        # resolve then raises NoNameservers with no server lines.
        return "!All nameservers failed to answer the query #{absolute} IN #{qtype == 28 ? "AAAA" : "A"}: "
      end
      question = "#{absolute} IN #{qtype == 28 ? "AAAA" : "A"}"
      errors = [] of String
      live = nameservers.dup
      deadline = Time.utc + 5.seconds
      backoff = 0.1
      until live.empty?
        live.dup.each do |nameserver|
          return "!The resolution lifetime expired after 5.000 seconds: #{errors.join("; ")}" if Time.utc >= deadline
          remaining = deadline - Time.utc
          timeout = remaining < 2.0.seconds ? remaining : 2.0.seconds
          begin
            response = query_nameserver(nameserver, absolute, qtype, timeout)
            case (parsed = PluginHelpers::NsupdateMessage.parse_response(response)).rcode
            when 0
              values = parsed.answer.compact_map do |record|
                next nil unless record.type_code == qtype
                format_rdata_address(qtype, record.rdata)
              end
              return "?" if values.empty?
              return values
            when 3
              return "N"
            else
              wording = PluginHelpers::NsupdateMessage.rcode_to_text(parsed.rcode)
              live.delete(nameserver)
            end
          rescue IO::TimeoutError
            wording = "The DNS operation timed out."
          rescue e : PluginHelpers::NsupdateMessage::WireError
            # A truncated/garbled reply is what dnspython records for a
            # response it cannot parse; keep its wording shape.
            wording = e.message.not_nil!
            live.delete(nameserver)
          rescue e
            wording = python_socket_error(e)
            live.delete(nameserver) if e.as?(Socket::Error)
          end
          errors << "Server Do53:#{nameserver}@53 answered #{wording}"
        end
        sleep(backoff.seconds) if Time.utc < deadline && !live.empty?
        backoff = backoff * 2 <= 2.0 ? backoff * 2 : 2.0
      end
      "!All nameservers failed to answer the query #{question}: #{errors.join("; ")}"
    end

    private def query_nameserver(nameserver : String, absolute : String, qtype : Int32, timeout : Time::Span) : Bytes
      id = new_id
      message = PluginHelpers::NsupdateMessage.build_query(id, absolute, qtype, nil)
      socket = UDPSocket.new
      begin
        socket.connect(nameserver, 53)
        socket.read_timeout = timeout
        socket.write_timeout = timeout
        loop do
          socket.write(message)
          socket.flush
          buffer = Bytes.new(65535)
          received = socket.read(buffer)
          next if received < 2
          # A reply minted for another question is dropped by dnspython's
          # select loop, which keeps waiting out the attempt - so do we.
          next unless ((buffer[0].to_u16 << 8) | buffer[1]) == id
          return buffer[0, received]
        end
      ensure
        socket.close
      end
    end

    # The nameserver addresses dnspython's Resolver() takes from
    # /etc/resolv.conf (its default: a file that names none yields an
    # empty list, whose resolves raise NoNameservers immediately).
    # An unreadable file behaves like an empty one.
    private def resolver_nameservers : Array(String)
      servers = [] of String
      begin
        File.each_line("/etc/resolv.conf") do |line|
          fields = line.split("#", 2).first.split(";").first.split
          servers << fields[1] if fields.size >= 2 && fields[0] == "nameserver"
        end
      rescue File::Error
      end
      servers
    end

    private def format_rdata_address(qtype : Int32, rdata : Bytes) : String?
      if qtype == 1
        return nil unless rdata.size == 4
        rdata.map(&.to_s).join(".")
      else
        return nil unless rdata.size == 16
        format_ipv6(rdata)
      end
    end

    # Python's IPv6Address.compressed: the longest run of two or more
    # zero fields becomes "::" (the first such run on a tie).
    private def format_ipv6(rdata : Bytes) : String
      fields = Array(Int32).new(8) { |i| (rdata[i * 2].to_i32 << 8) | rdata[i * 2 + 1].to_i32 }
      best_start, best_len = -1, 0
      i = 0
      while i < 8
        if fields[i] == 0
          j = i
          while j < 8 && fields[j] == 0
            j += 1
          end
          if j - i > best_len
            best_start, best_len = i, j - i
          end
          i = j
        else
          i += 1
        end
      end
      best_len = 0 if best_len < 2
      parts = [] of String
      i = 0
      while i < 8
        if i == best_start
          parts << ""
          i += best_len
          parts << "" if i >= 8
        else
          parts << fields[i].to_s(16)
          i += 1
        end
      end
      joined = parts.join(":")
      joined = ":#{joined}" if best_start == 0 && !joined.starts_with?("::")
      joined
    end

    private def python_socket_error(e : Exception) : String
      errno = e.as?(Socket::Error).try(&.os_error).as?(Errno)
      return e.message.not_nil! unless errno
      PluginHelpers::SocketConnect.python_error_text(errno)
    end

    # Python's ipaddress.ip_address: four decimal IPv4 octets (no leading
    # zeros) or an IPv6 literal, scoped forms included. Everything else is a
    # hostname to the module.
    private def ip_literal?(value : String) : Bool
      !Socket::IPAddress.parse_v4_fields?(value).nil? || !Socket::IPAddress.parse_v6_fields?(value).nil?
    end

    private def unresolvable_server(server : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "Failed to resolve server '#{server}' to an IP address")
    end

    private def build_tsig(key_algorithm : String) : (PluginHelpers::NsupdateMessage::Tsig | PluginResult | Nil)
      if key_algorithm == "gss-tsig"
        # The module checks the key_name incompatibility first, then
        # validates the gssapi dependency, then requires an FQDN
        # server - in that order, all before any Kerberos work.
        if (kn = @params["key_name"]?) && !kn.empty?
          return PluginResult.new(changed: false, failed: true,
            msg: "key_name cannot be used with GSS-TSIG")
        end
        if gate = gssapi_missing_message
          return PluginResult.new(changed: false, failed: true, msg: gate)
        end
        unless @server_fqdn_supported && @server_ips.size > 0 && !ip_literal?(@params["server"]? || "")
          return PluginResult.new(changed: false, failed: true,
            msg: "server must be a FQDN")
        end
        # A present gssapi with an FQDN server proceeds to real
        # Kerberos negotiation, which needs a ticket cache this
        # implementation does not drive; fail the way the module's
        # credential acquisition does on a ticketless host.
        return PluginResult.new(changed: false, failed: true,
          msg: "GSSAPI context initialization error: No credentials were supplied, or the credentials were unavailable or inaccessible (No credentials cache found (filename: /tmp/krb5cc_#{ENV["USER"]? || "root"}))")
      end

      key_name = @params["key_name"]?
      return nil unless key_name && !key_name.empty?

      key_secret = @params["key_secret"]?
      return PluginResult.new(changed: false, failed: true,
        msg: "Missing key_secret") unless key_secret

      # Real nsupdate.py decodes the secret with Python's base64.b64decode
      # (validate=False: characters outside the base64 alphabet are
      # silently DISCARDED first, then the remaining data characters are
      # checked - a count of 1 mod 4 is binascii's "cannot be 1 more than
      # a multiple of 4" error, anything else padding-short decodes as
      # "Incorrect padding"). Crystal's Base64 raises its own generic
      # "base64 decoding failed" for all of these (found via the N8 case).
      if error = python_base64_error(key_secret)
        return PluginResult.new(changed: false, failed: true,
          msg: "TSIG key error: #{error}")
      end

      begin
        secret = Base64.decode(key_secret)
      rescue Base64::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "TSIG key error: Incorrect padding")
      end

      algorithm = key_algorithm == "hmac-md5" ? "HMAC-MD5.SIG-ALG.REG.INT" : key_algorithm
      PluginHelpers::NsupdateMessage::Tsig.new(key_name, secret.to_slice, algorithm)
    end

    # Real's dnspython gate wording, or nil when the target interpreter can
    # import the six modules the module's own deps.declare block imports.
    # No ImportError detail: real hands fail_json a traceback STRING as
    # `exception`, which its display never folds into the [ERROR] header
    # (issue #2909's shape), so the message stands alone. A probe failure
    # is treated as "library present" (bare rescue) so a broken probe
    # never blocks a task real ansible would have let through.
    private def dnspython_missing_message : String?
      if failure = Krikri.missing_python_library("dnspython",
           "dns.message, dns.query, dns.rdtypes.ANY.TKEY, dns.resolver, dns.tsigkeyring, dns.update",
           Krikri.interpreter_from_vars(@vars), url: "https://github.com/rthalley/dnspython")
        return failure[:msg]
      end
      nil
    rescue
      nil
    end

    # The gssapi missing-library wording, or nil when the target
    # interpreter can import it (the probe runs the real interpreter's
    # import, so a gssapi-less target fails here exactly as the
    # module's deps.validate does).
    private def gssapi_missing_message : String?
      if failure = Krikri.missing_python_library("gssapi", "gssapi",
           Krikri.interpreter_from_vars(@vars), url: "https://github.com/pythongssapi/python-gssapi",
           reason: "This is required for gss-tsig keys.")
        return failure[:msg]
      end
      nil
    rescue
      nil
    end

    private def parse_values : Array(String)?
      raw = @params["value"]?
      return nil unless raw

      begin
        parsed = JSON.parse(raw)
        return parsed.as_a.map(&.as_s) if parsed.as_a?
        return [parsed.as_s] if parsed.as_s? && !parsed.as_s.empty?
      rescue JSON::ParseException | JSON::Error
      end

      return [] of String if raw.empty?
      raw.includes?(",") ? raw.split(",").map(&.strip).reject(&.empty?) : [raw]
    end

    # ------------------------------------------------------------------
    # Network layer
    # ------------------------------------------------------------------

    private def query_wire(port : Int32, protocol : String, message : Bytes) : (Bytes | PluginResult)
      # a pre-12.3 release has no name resolution at all: dnspython's
      # af_for_address rejects the raw server string with a bare ValueError,
      # and the uncaught exception reaches ansible as a message-less module
      # failure. That bare `raise` sits inside an `except SyntaxError` block,
      # so Python hangs the implicit __context__ off it and ansible-core 2.21
      # splits the [ERROR] block into a second segment plus a caused-by
      # section, unlike a crash without a context (see
      # ResultDisplay.task_error_chain's crash_context argument).
      if @server_ips.empty?
        return PluginResult.module_crash("", crash_context: true)
      end

      # dns.query validates the port before connecting (connect_ex):
      # an out-of-range port is an uncaught OverflowError in the
      # module, on either transport.
      if port < 0 || port > 65535
        return PluginResult.module_crash("connect_ex(): port must be 0-65535.")
      end
      last_error = nil.as(Exception?)
      @server_ips.each do |server_ip|
        begin
          return query_wire_once(server_ip, port, protocol, message)
        rescue e : PluginHelpers::NsupdateMessage::WireError
          return PluginResult.module_crash(e.message.not_nil!)
        rescue e
          last_error = e
        end
      end

      PluginResult.new(changed: false, failed: true,
        msg: "DNS server error: #{python_transport_error(last_error.not_nil!, protocol)}")
    end

    private def query_wire_once(server : String, port : Int32, protocol : String, message : Bytes) : Bytes
      if protocol == "tcp"
        socket = PluginHelpers::SocketConnect.open(server, port, @query_timeout.seconds)
        socket.read_timeout = @query_timeout.seconds
        socket.write_timeout = @query_timeout.seconds
        begin
          header = IO::Memory.new
          header.write_bytes(message.size.to_u16, IO::ByteFormat::NetworkEndian)
          socket.write(header.to_slice)
          socket.write(message)
          socket.flush
          len_bytes = Bytes.new(2)
          socket.read_fully(len_bytes)
          len = (len_bytes[0].to_u16 << 8) | len_bytes[1]
          response = Bytes.new(len)
          socket.read_fully(response)
          response
        ensure
          socket.close
        end
      else
        socket = UDPSocket.new
        socket.connect(server, port)
        socket.read_timeout = @query_timeout.seconds
        socket.write_timeout = @query_timeout.seconds
        begin
          socket.write(message)
          socket.flush
          response = Bytes.new(65535)
          received = socket.read(response)
          response[0, received]
        ensure
          socket.close
        end
      end
    end

    # Python's binascii.a2b_base64 (what base64.b64decode and dnspython's
    # TSIG key setup end up in) validates the DATA-CHARACTER count after
    # discarding everything outside the base64 alphabet - its two error
    # wordings are what Ansible's "TSIG key error: ..." wraps.
    private def python_base64_error(secret : String) : String?
      data_chars = secret.chars.count do |char|
        char.alphanumeric? || char == '+' || char == '/'
      end
      remainder = data_chars % 4
      return "Invalid base64-encoded string: number of data characters (#{data_chars}) cannot be 1 more than a multiple of 4" if remainder == 1
      return "Incorrect padding" if remainder == 2 || remainder == 3
      nil
    end

    # Real nsupdate.py surfaces dnspython's exceptions, whose str() is
    # Python's own OSError shape - the exception CLASS name plus
    # "[Errno <n>] <strerror>" (e.g. "(ConnectionRefusedError): [Errno 111]
    # Connection refused"), with dnspython's own dns.exception.Timeout
    # ("(Timeout): The DNS operation timed out.") for the timed-out case.
    # The UDP transport never surfaces the kernel's ECONNREFUSED (the
    # ICMP refusal arrives on a later recv, which dnspython's select loop
    # ignores until its lifetime expires), so a UDP failure is ALWAYS
    # reported as a timeout - exactly what N17's real side shows.
    private def python_transport_error(e : Exception, protocol : String) : String
      return "(Timeout): The DNS operation timed out." if protocol == "udp" || e.is_a?(IO::TimeoutError)

      errno = e.as?(Socket::Error).try(&.os_error).as?(Errno)
      return "(#{e.class.name.split("::").last}): #{e.message}" unless errno

      "(#{PluginHelpers::SocketConnect.python_exception_name(errno)}): #{PluginHelpers::SocketConnect.python_error_text(errno)}"
    end

    # Sends a message, checks the response id; returns the parsed
    # response or a failure result.
    private def do_query(port : Int32, protocol : String, message : Bytes) : PluginResult?
      response = query_wire(port, protocol, message)
      return response.as(PluginResult) if response.is_a?(PluginResult)

      parsed = PluginHelpers::NsupdateMessage.parse_response(response.as(Bytes))
      @dns_rc = parsed.rcode
      @last_response = parsed
      nil
    rescue e : PluginHelpers::NsupdateMessage::WireError
      PluginResult.module_crash(e.message.not_nil!)
    rescue e
      PluginResult.new(changed: false, failed: true,
        msg: "DNS server error: (#{e.class.name.split("::").last}): #{e.message}")
    end

    # ------------------------------------------------------------------
    # Zone lookup (the Ansible module's lookup_zone)
    # ------------------------------------------------------------------

    private def lookup_zone(port : Int32, protocol : String, record : String) : (String | PluginResult)
      name = record
      loop do
        id = new_id
        message = PluginHelpers::NsupdateMessage.build_query(id, name, 6, @tsig) # SOA
        if (failure = do_query(port, protocol, message))
          return failure
        end

        if [2, 5].includes?(@dns_rc) # SERVFAIL, REFUSED
          return PluginResult.new(changed: false, failed: true,
            msg: "Zone lookup failure: '#{@params["server"]?}' will not respond to queries regarding '#{record}'.")
        end

        response = @last_response.not_nil!
        response.answer.each do |item|
          if item.type_code == 6 && PluginHelpers::NsupdateMessage.names_equal?(item.name, name)
            return item.name
          end
        end
        response.authority.each do |item|
          if item.type_code == 6 && PluginHelpers::NsupdateMessage.subdomain_of?(name, item.name)
            return item.name
          end
        end

        parent = PluginHelpers::NsupdateMessage.parent(name)
        return PluginResult.new(changed: false, failed: true,
          msg: "Zone lookup of '#{record}' failed for unknown reason.") unless parent
        name = parent
      end
    end

    @last_response : PluginHelpers::NsupdateMessage::ParsedResponse?

    private def new_id : UInt16
      Random.new.rand(0u16..65535u16)
    end

    # ------------------------------------------------------------------
    # Record operations (the Ansible module's methods, same rc bookkeeping)
    # ------------------------------------------------------------------

    # The values must be present and non-empty before an update may be
    # sent: an absent value crashes the module (None not iterable), an
    # empty list is its "Invalid/malformed value" failure.
    private def require_values(values : Array(String)?) : PluginResult?
      return PluginResult.module_crash("'NoneType' object is not iterable") unless values
      return PluginResult.new(changed: false, failed: true, msg: "Invalid/malformed value") if values.empty?
      nil
    end

    private def send_update(port : Int32, protocol : String, zone : String,
                            prerequisites : Array(PluginHelpers::NsupdateMessage::RR),
                            updates : Array(PluginHelpers::NsupdateMessage::RR)) : PluginResult?
      message = PluginHelpers::NsupdateMessage.build_update(new_id, zone, prerequisites, updates, @tsig)
      do_query(port, protocol, message)
    rescue e : PluginHelpers::NsupdateMessage::WireError
      PluginResult.module_crash(e.message.not_nil!)
    end

    # 0 = record missing, 1 = record present with our values, 2 = record
    # present but values or TTL differ.
    private def record_exists(port : Int32, protocol : String,
                              zone : String, record : String, type_code : Int32,
                              values : Array(String)?) : (Int32 | PluginResult)
      failure = send_update(port, protocol, zone,
        [PluginHelpers::NsupdateMessage.prerequisite_present(record, type_code)], [] of PluginHelpers::NsupdateMessage::RR)
      # a transport-level error (unreachable/refusing server) fails the
      # task, the way the Ansible module's __do_update exceptions do - only
      # a DNS-level rc != 0 means "record missing"
      return failure if failure
      return 0 if @dns_rc != 0

      return 1 if @params["state"]? == "absent"

      # The module iterates self.value here; a None value crashes with
      # "'NoneType' object is not iterable" after the first probe -
      # the "value needed" wording is only reachable from
      # create/modify, which an existing record never reaches.
      unless values
        return PluginResult.module_crash("'NoneType' object is not iterable")
      end
      if values.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "Invalid/malformed value")
      end

      # "RRSET exists with this rdata" per value
      prerequisites = values.map do |entry|
        rdata = begin
          PluginHelpers::NsupdateMessage.encode_rdata(type_name, entry)
        rescue PluginHelpers::NsupdateMessage::MalformedValueError
          return PluginResult.new(changed: false, failed: true,
            msg: "Invalid/malformed value")
        end
        PluginHelpers::NsupdateMessage.prerequisite_present_with(record, type_code, rdata)
      end

      failure = send_update(port, protocol, zone, prerequisites, [] of PluginHelpers::NsupdateMessage::RR)
      return failure if failure
      if @dns_rc == 0
        # the Ansible module's ttl_changed() queries self.fqdn (the record
        # made absolute against the zone), not the bare record parameter
        absolute = record.ends_with?(".") ? record : "#{record}.#{zone}"
        changed_ttl = ttl_changed(port, protocol, zone, absolute, type_code)
        return changed_ttl if changed_ttl.is_a?(PluginResult)
        return changed_ttl ? 2 : 1
      end
      2
    end

    # The record-type name record_exists encodes prerequisites with;
    # set by create_or_update_record from the type parameter.
    @type_name = "A"

    private def type_name : String
      @type_name
    end

    private def ttl_changed(port : Int32, protocol : String,
                            zone : String, fqdn : String, type_code : Int32) : (Bool | PluginResult)
      id = new_id
      message = PluginHelpers::NsupdateMessage.build_query(id, fqdn, type_code, @tsig)
      if (failure = do_query(port, protocol, message))
        @dns_rc = 0
        return failure
      end

      if @dns_rc != 0
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to lookup TTL of existing matching record.")
      end

      response = @last_response.not_nil!
      current_ttl = response.answer.first?.try(&.ttl) || response.authority.first?.try(&.ttl) || 0
      current_ttl != (@ttl_value || 3600)
    end

    # The TTL create_or_update_record is about to apply; ttl_changed
    # compares the existing RRset's TTL against it.
    @ttl_value : Int32?

    private def create_or_update_record(port : Int32, protocol : String,
                                        zone : String, record : String, fqdn : String,
                                        type_code : Int32, ttl : Int32, values : Array(String)?) : (Tuple(Bool, Bool) | PluginResult)
      @ttl_value = ttl
      @type_name = (@params["type"]? || "A").upcase

      exists = record_exists(port, protocol, zone, record, type_code, values)
      return exists if exists.is_a?(PluginResult)

      if exists == 1
        return {false, false}
      end

      @exists_was = exists
      check_mode = true?(@params["_ansible_check_mode"]?)
      if check_mode
        @check_mode_exit = true
        return {true, false}
      end

      # Once values are required, both the create (0) and modify (2)
      # paths send the same shape; only the update builder differs.
      if (error = require_values(values)) || (error = require_ttl_in_range)
        return error
      end
      rcode = if exists == 0
                create_record(port, protocol, zone, record, type_code, ttl, values.not_nil!)
              elsif exists == 2
                modify_record(port, protocol, zone, record, type_code, ttl, values.not_nil!)
              else
                0
              end
      return rcode if rcode.is_a?(PluginResult)
      return {false, true} if rcode != 0

      {true, false}
    end

    private def require_ttl_in_range : PluginResult?
      return nil if @ttl_i64 >= 0 && @ttl_i64 <= 4294967295_i64
      PluginResult.module_crash("'I' format requires 0 <= number <= 4294967295")
    end

    private def encode_values(record : String, type_code : Int32, ttl : Int32, values : Array(String)) : (Array(PluginHelpers::NsupdateMessage::RR) | PluginResult)
      type = (@params["type"]? || "A").upcase
      rrs = [] of PluginHelpers::NsupdateMessage::RR
      values.each do |entry|
        begin
          rdata = PluginHelpers::NsupdateMessage.encode_rdata(type, entry)
        rescue PluginHelpers::NsupdateMessage::MalformedValueError
          return PluginResult.new(changed: false, failed: true, msg: "Invalid/malformed value")
        end
        rrs << PluginHelpers::NsupdateMessage.update_add(record, type_code, ttl, rdata)
      end
      rrs
    rescue PluginHelpers::NsupdateMessage::WireError
      PluginResult.new(changed: false, failed: true, msg: "Invalid/malformed value")
    end

    private def create_record(port : Int32, protocol : String,
                              zone : String, record : String, type_code : Int32,
                              ttl : Int32, values : Array(String)) : (Int32 | PluginResult)
      if values.empty?
        @dns_rc = 5
        return 5
      end

      # an unparseable value fails the task where it is encoded: the
      # module's create_record turns dnspython's add() SyntaxError into
      # "Invalid/malformed value" before it sends the update, so the
      # existence probe's rcode must not be reported instead
      rrs = encode_values(record, type_code, ttl, values)
      return rrs if rrs.is_a?(PluginResult)

      send_update(port, protocol, zone, [] of PluginHelpers::NsupdateMessage::RR, rrs.as(Array(PluginHelpers::NsupdateMessage::RR)))

      @dns_rc
    end

    private def modify_record(port : Int32, protocol : String,
                              zone : String, record : String, type_code : Int32,
                              ttl : Int32, values : Array(String)) : (Int32 | PluginResult)
      type = (@params["type"]? || "A").upcase
      updates = [] of PluginHelpers::NsupdateMessage::RR

      if type == "NS"
        # Bind9 silently refuses to delete all the NS entries for a
        # zone, so inserts happen first and stale entries are deleted
        # afterwards (see the Ansible module's modify_record).
        id = new_id
        message = PluginHelpers::NsupdateMessage.build_query(id, record, type_code, @tsig)
        if (failure = do_query(port, protocol, message))
          return failure
        end

        lookup = @last_response.not_nil!
        existing = lookup.answer.empty? ? lookup.authority : lookup.answer
        stale = existing.flat_map do |item|
          decode_rr_values(item, type)
        end.reject { |entry| values.includes?(entry) }

        rrs = encode_values(record, type_code, ttl, values)
        return rrs if rrs.is_a?(PluginResult)
        updates += rrs.as(Array(PluginHelpers::NsupdateMessage::RR))
        stale.each do |entry|
          begin
            rdata = PluginHelpers::NsupdateMessage.encode_rdata(type, entry)
            updates << PluginHelpers::NsupdateMessage::RR.new(record, type_code,
              PluginHelpers::NsupdateMessage::CLASS_NONE, 0, rdata)
          rescue PluginHelpers::NsupdateMessage::MalformedValueError
            next
          end
        end
      else
        updates << PluginHelpers::NsupdateMessage.update_delete(record, type_code)
        rrs = encode_values(record, type_code, ttl, values)
        return rrs if rrs.is_a?(PluginResult)
        updates += rrs.as(Array(PluginHelpers::NsupdateMessage::RR))
      end

      send_update(port, protocol, zone, [] of PluginHelpers::NsupdateMessage::RR, updates)

      @dns_rc
    end

    # Decodes an RR's rdata back into the textual form values are
    # compared with (only the NS-record stale-entry path needs this).
    # A malformed rdata decodes to no values (the stale-entry
    # comparison then treats it as deletable); the bare rescues are
    # deliberate - any decode failure means "no usable values", never
    # a task failure.
    private def decode_rr_values(rr : PluginHelpers::NsupdateMessage::RR, type : String) : Array(String)
      data = rr.rdata
      case type
      when "A"
        data.size == 4 ? ["#{data[0]}.#{data[1]}.#{data[2]}.#{data[3]}"] : [] of String
      when "AAAA"
        begin
          groups = (0...8).map { |i| ((data[i * 2].to_u16 << 8) | data[i * 2 + 1]).to_s(16) }
          [groups.join(":")]
        rescue
          [] of String
        end
      when "TXT"
        begin
          pos = 0
          parts = [] of String
          while pos < data.size
            len = data[pos]
            parts << String.new(data[pos + 1, len])
            pos += 1 + len
          end
          parts.map { |part| "\"#{part}\"" }
        rescue
          [] of String
        end
      when "MX"
        if data.size > 3
          pref = (data[0].to_u16 << 8) | data[1]
          name, _ = PluginHelpers::NsupdateMessage.decode_name(data, 2)
          ["#{pref} #{name}"]
        else
          [] of String
        end
      when "NS", "CNAME", "PTR"
        begin
          [PluginHelpers::NsupdateMessage.decode_name(data, 0)[0]]
        rescue
          [] of String
        end
      else
        [] of String
      end
    end

    private def remove_record(port : Int32, protocol : String,
                              zone : String, record : String, type_code : Int32) : (Tuple(Bool, Bool) | PluginResult)
      exists = record_exists(port, protocol, zone, record, type_code, nil)
      return exists if exists.is_a?(PluginResult)
      return {false, false} if exists == 0

      check_mode = true?(@params["_ansible_check_mode"]?)
      if check_mode
        @check_mode_exit = true
        return {true, false}
      end

      failure = send_update(port, protocol, zone, [] of PluginHelpers::NsupdateMessage::RR,
        [PluginHelpers::NsupdateMessage.update_delete(record, type_code)])
      return failure if failure

      return {false, true} if @dns_rc != 0

      {true, false}
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::NsupdatePlugin.new(config)
plugin.run
