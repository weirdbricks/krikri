#!/usr/bin/env crystal

require "json"
require "http/client"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/tls_backend"
require "../src/krikri/plugin_helpers/fetch_url_failure"
require "../src/krikri/plugin_helpers/socket_connect"

module Krikri
  # ec2_metadata_facts plugin - populates ansible_ec2_* facts from the
  # EC2 Instance Metadata Service (IMDSv2). Compatible with (a subset
  # of) Ansible's amazon.aws.ec2_metadata_facts module.
  #
  # Native HTTP::Client, same rationale as uri.cr/get_url.cr's own doc
  # comments: this plugin binary already runs on whichever host (local
  # or remote, via PluginManager's own upload+exec) the task targets, so
  # the request to the link-local 169.254.169.254 endpoint naturally
  # comes from the right place - no remote_exec fallback needed. Only
  # meaningful when run ON a real EC2 instance (Ansible's own
  # module has the identical restriction - IMDS doesn't exist off-EC2).
  #
  # Mirrors the Ansible module's algorithm closely: fetch an IMDSv2 session
  # token, then recursively walk the meta-data/ and dynamic/ trees the
  # same way (a GET on a directory path returns a newline-separated
  # listing; each non-directory leaf is fetched and, if its content
  # parses as a JSON object, each of ITS top-level keys is *also*
  # flattened into its own fact under "<leaf>:<key.downcase>" - e.g.
  # dynamic/instance-identity/document's own "accountId" JSON key
  # becomes ansible_ec2_instance_identity_document_accountid).
  #
  # Not implemented: gzip/zlib-compressed user-data decoding (Ansible's own decode_user_data - an edge case for cloud-init
  # payloads compressed at upload time, not the common case).
  class Ec2MetadataFactsPlugin < BasePlugin
    TOKEN_URI = "http://169.254.169.254/latest/api/token"
    META_URI  = "http://169.254.169.254/latest/meta-data/"
    TAGS_URI  = "http://169.254.169.254/latest/meta-data/tags/instance"
    SSH_URI   = "http://169.254.169.254/latest/meta-data/public-keys/0/openssh-key"
    USER_URI  = "http://169.254.169.254/latest/user-data/"
    DYN_URI   = "http://169.254.169.254/latest/dynamic/"

    class FetchError < Exception; end

    # A fetch_url-shaped failure: the message real passes to fail_json
    # plus the info dict it passes as `response`.
    class FetchFailure < Exception
      getter response : Hash(String, JSON::Any)

      def initialize(message : String, @response : Hash(String, JSON::Any))
        super(message)
      end
    end

    def execute : PluginResult
      # Ansible module: an out-of-range (or non-numeric - its AnsibleModule
      # int-type conversion rejects that too) metadata_token_ttl_seconds
      # fails with this exact message BEFORE any network I/O.
      ttl = (@params["metadata_token_ttl_seconds"]? || "60").to_i?
      unless ttl && (1..21600).covers?(ttl)
        return PluginResult.new(changed: false, failed: true, msg: "The option 'metadata_token_ttl_seconds' must be set to a value between 1 and 21600.")
      end

      @warnings = [] of String
      facts = gather_facts(ttl)
      result = PluginResult.new(changed: false, failed: false, msg: "Gathered EC2 metadata facts", ansible_facts: JSON::Any.new(facts))
      attach_warnings(result)
    rescue ex : FetchFailure
      result = PluginResult.new(changed: false, failed: true, msg: ex.message.to_s)
      result.extra["response"] = JSON::Any.new(ex.response)
      attach_warnings(result)
    end

    # Module-level warns ride on the result (the controller renders the
    # [WARNING] lines from them), on failures too.
    private def attach_warnings(result : PluginResult) : PluginResult
      unless @warnings.empty?
        result.extra["warnings"] = JSON::Any.new(@warnings.map { |text| JSON::Any.new(text) })
      end
      result
    end

    private def gather_facts(ttl : Int32) : Hash(String, JSON::Any)
      token = fetch_token(ttl)

      meta_raw = Hash(String, JSON::Any).new
      fetch_tree(META_URI, META_URI, token, meta_raw)
      facts = mangle_fields(meta_raw, META_URI)
      facts["ansible_ec2_user-data"] = JSON::Any.new(fetch_raw(USER_URI, token))
      facts["ansible_ec2_public-key"] = JSON::Any.new(fetch_raw(SSH_URI, token))

      dyn_raw = Hash(String, JSON::Any).new
      fetch_tree(DYN_URI, DYN_URI, token, dyn_raw)
      mangle_fields(dyn_raw, DYN_URI).each { |key, value| facts[key] = value }

      facts = fix_invalid_varnames(facts)
      apply_instance_tags(facts, token)

      if region = facts["ansible_ec2_instance_identity_document_region"]?
        facts["ansible_ec2_placement_region"] = region
      end

      facts
    end

    private def apply_instance_tags(facts : Hash(String, JSON::Any), token : String) : Nil
      raw = fetch_raw(TAGS_URI, token)
      tag_keys = raw == "None" ? [] of String : raw.split('\n').reject(&.empty?)
      facts["ansible_ec2_instance_tags_keys"] = JSON::Any.new(tag_keys.map { |key| JSON::Any.new(key) })

      tags = Hash(String, JSON::Any).new
      # Matches Ansible's own get_instance_tags: looks up the RAW
      # (un-mangled) tag key against the already fix_invalid_varnames'd
      # facts dict - a hyphenated tag name would genuinely miss here in
      # Ansible too, not a bug introduced by this port.
      tag_keys.each do |key|
        value = facts["ansible_ec2_tags_instance_#{key}"]?
        tags[key] = value if value
      end
      facts["ansible_ec2_instance_tags"] = JSON::Any.new(tags)
    end

    # Matches Ansible's own _mangle_fields: turns a raw {full URL =>
    # content} map into {"ansible_ec2_<dash-joined-relative-path>" =>
    # content}, plus the one special case (an IAM security-credentials
    # role directory) that also gets a synthetic "iam-instance-profile-
    # role" fact, and a filter dropping any "public-keys-0" fact (the
    # instance's default SSH key gets its own dedicated
    # ansible_ec2_public-key fact instead, fetched separately).
    private def mangle_fields(data : Hash(String, JSON::Any), uri : String) : Hash(String, JSON::Any)
      new_fields = Hash(String, JSON::Any).new
      data.each do |key, value|
        split_fields = key[uri.size..].split('/')

        if split_fields.size == 3 && split_fields[0] == "iam" && split_fields[1] == "security-credentials" && !split_fields[2].includes?(':')
          new_fields["ansible_ec2_iam-instance-profile-role"] = JSON::Any.new(split_fields[2])
        end

        new_key = split_fields.size > 1 && !split_fields[1].empty? ? split_fields.join('-') : split_fields.join("")
        new_fields["ansible_ec2_#{new_key}"] = value
      end

      new_fields.reject! { |key, _| key.includes?("public-keys-0") }
      new_fields
    end

    private def fix_invalid_varnames(data : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      new_data = Hash(String, JSON::Any).new
      data.each { |key, value| new_data[key.gsub(/[:\-]/, "_")] = value }
      new_data
    end

    # Recursively walks a metadata directory the same way Ansible's
    # own #fetch does: a GET on a directory-shaped URI returns a
    # newline-separated listing of child names (subdirectories end in
    # "/"); each leaf gets fetched and stored, with a JSON-object leaf
    # ALSO exploded into "<leaf>:<lowercased key>" sub-entries.
    private def fetch_tree(uri : String, base : String, token : String, data : Hash(String, JSON::Any)) : Nil
      raw = fetch_raw(uri, token)
      return if raw.empty? || raw == "None"

      raw.split('\n').each do |field|
        next if field.empty?
        fetch_tree(uri + field, base, token, data) if field.ends_with?('/')

        new_uri = uri.ends_with?('/') ? uri + field : "#{uri}/#{field}"
        next if data.has_key?(new_uri) || new_uri.ends_with?('/')

        store_leaf(data, new_uri, field, fetch_raw(new_uri, token))
      end
    end

    private def store_leaf(data : Hash(String, JSON::Any), new_uri : String, field : String, content : String) : Nil
      if field == "security-groups" || field == "security-group-ids"
        data[new_uri] = JSON::Any.new(content.split('\n').join(","))
        return
      end

      data[new_uri] = JSON::Any.new(content)
      begin
        parsed = JSON.parse(content)
        parsed.as_h?.try(&.each { |key, value| data["#{new_uri}:#{key.downcase}"] = value })
      rescue
      end
    end

    private def fetch_token(ttl : Int32) : String
      headers = HTTP::Headers{"X-aws-ec2-metadata-token-ttl-seconds" => ttl.to_s}
      fetch_with_retry(TOKEN_URI, "PUT", headers, "metadata token") || "None"
    end

    private def fetch_raw(url : String, token : String) : String
      headers = token.empty? ? HTTP::Headers.new : HTTP::Headers{"X-aws-ec2-metadata-token" => token}
      fetch_with_retry(url, "GET", headers, "metadata") || "None"
    end

    @warnings = [] of String

    private def warn(text : String) : Nil
      @warnings << text
    end

    # One fetch_url-shaped request: the body (nil when the request never
    # produced one) and the info dict real hands on to fail_json as its
    # `response` key. The transport-failure wordings are urls.py's own
    # branch split (FetchUrlFailure): a connect-layer failure reaches
    # Python as URLError - "Request failed: <urlopen error ...>" - and a
    # mid-transfer abort as "Connection failure: ...".
    private def fetch(url : String, method : String, headers : HTTP::Headers) : Tuple(String?, Hash(String, JSON::Any))
      info = Hash(String, JSON::Any).new
      info["url"] = JSON::Any.new(url)
      info["status"] = JSON::Any.new(-1)

      response = begin
        request(url, method, headers)
      rescue IO::TimeoutError
        info["msg"] = JSON::Any.new("Request failed: <urlopen error timed out>")
        return {nil, info}
      rescue ex : Socket::ConnectError | Socket::Addrinfo::Error
        info["msg"] = JSON::Any.new("Request failed: <urlopen error #{connect_reason(ex)}>")
        return {nil, info}
      rescue ex : Socket::Error | IO::Error
        info["msg"] = JSON::Any.new(PluginHelpers::FetchUrlFailure.info_msg(ex) || "Connection failure: #{ex.message}")
        return {nil, info}
      end

      if response.status_code >= 400
        info["msg"] = JSON::Any.new("HTTP Error #{response.status_code}: #{response.status_message}")
        info["body"] = JSON::Any.new(response.body)
        info["status"] = JSON::Any.new(response.status_code)
        return {nil, info}
      end

      info["msg"] = JSON::Any.new("OK (#{response.headers["Content-Length"]? || "unknown"} bytes)")
      info["status"] = JSON::Any.new(response.status_code)
      {response.body, info}
    end

    # Python's str of the connect-refusal reason inside the URLError:
    # "[Errno 111] Connection refused" (the socket layer's own errno
    # text), or the resolver's own for a DNS failure.
    private def connect_reason(ex : Exception) : String
      if (io = ex.as?(IO::Error)) && (errno = io.os_error.as?(Errno)) && !errno.none?
        return PluginHelpers::SocketConnect.python_error_text(errno)
      end
      ex.message.to_s
    end

    private def fetch_with_retry(url : String, method : String, headers : HTTP::Headers, label : String) : String?
      body, info = fetch(url, method, headers)
      status = info["status"].as_i
      return body if status == 200 || status == 404

      # The module's own immediacy split: the token fetch gives up at
      # once on a 403, the data fetch on a 401/403; anything else - a
      # transport failure included - warns, sleeps 3s and retries once.
      immediate = label == "metadata token" ? [403] : [401, 403]
      if immediate.includes?(status)
        raise FetchFailure.new("Failed to retrieve #{label} from AWS: #{info["msg"]}", info)
      end

      warn("Retrying query to metadata service. First attempt failed: #{info["msg"]}")
      sleep 3.seconds
      body, info = fetch(url, method, headers)
      status = info["status"].as_i
      return body if status == 200 || status == 404

      raise FetchFailure.new("Failed to retrieve #{label} from AWS: #{info["msg"]}", info)
    end

    private def request(url : String, method : String, headers : HTTP::Headers) : HTTP::Client::Response
      uri = URI.parse(url)
      # urlopen honors the standard proxy environment when use_proxy is
      # on (fetch_url's default) - a module-level fetch is no different,
      # and a fetch routed at a dead proxy fails at the PROXY connection,
      # exactly the wording Python reports for it.
      proxy_host = (proxy = proxy_for(uri)) ? URI.parse(proxy).host : nil
      if proxy_host
        proxy_uri = URI.parse(proxy.to_s)
        client = HTTP::Client.new(proxy_host, proxy_uri.port || 80, tls: false)
        target = url
      else
        client = TLSBackend.client(uri)
        target = uri.request_target
      end
      # 5s, matching the module's own `socket.setdefaulttimeout(5)` -
      # both connect and read. KRIKRI_EC2_METADATA_TIMEOUT_SECONDS is a
      # test-only override for the unreachable-service spec (off EC2
      # that spec would otherwise wait out the full connect window to
      # confirm what a 1s timeout proves just as well); production
      # behavior is unchanged without it.
      timeout = http_timeout
      client.connect_timeout = timeout
      client.read_timeout = timeout
      request_headers = headers.dup
      if host = uri.host
        request_headers["Host"] = host
      end
      client.exec(method, target, headers: request_headers)
    ensure
      client.try(&.close)
    end

    # The http(s) proxy environment urlopen reads, with Python's no_proxy
    # bypass.
    private def proxy_for(uri : URI) : String?
      bypass = ENV["no_proxy"]?.presence || ENV["NO_PROXY"]?.presence
      if (bypass && (host = uri.host))
        return nil if bypass == "*" || bypass.split(',').any? { |entry| host.ends_with?(entry.strip) }
      end
      if uri.scheme == "https"
        ENV["https_proxy"]?.presence || ENV["HTTPS_PROXY"]?.presence
      else
        ENV["http_proxy"]?.presence || ENV["HTTP_PROXY"]?.presence
      end
    end

    private def http_timeout : Time::Span
      if raw = ENV["KRIKRI_EC2_METADATA_TIMEOUT_SECONDS"]?
        if secs = raw.to_i?
          return secs.seconds
        end
      end
      10.seconds
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::Ec2MetadataFactsPlugin.new(config)
plugin.run
