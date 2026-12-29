require "../minitest_helper"
require "socket"

# crypto plugin module-wire result key order, originally captured on
# ansible-core 2.19.11 (community.crypto 3.1.1) and re-verified against
# the 2.21.6 target via `{{ r | to_json }}` dumps on localhost plays
# (changed / unchanged rerun / check mode where they differ; registered
# assertions follow 2.21.6's field-led export). `failed: false` is backfilled by the executor after the plugin
# JSON, so the plugin-level pins omit it, exactly as Ansible's wire shows it
# between the module keys and the trailing `warnings`.
describe "openssl_privatekey plugin result key order" do
  it "serializes a fresh RSA generation as type-size-fingerprint before filename" do
    dir = PluginSpecHelper.tmp_path("ko-pk1")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "type", "size", "fingerprint", "diff", "filename", "changed",
    ])
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-pk2")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal([
      "type", "size", "fingerprint", "diff", "filename", "changed",
    ])
  end

  it "places curve between fingerprint and filename for ECC keys" do
    dir = PluginSpecHelper.tmp_path("ko-pk3")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "ECC", "curve" => "secp256r1", "size" => "256"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "type", "size", "fingerprint", "curve", "diff", "filename", "changed",
    ])
  end
end

describe "openssl_privatekey_info plugin result key order" do
  it "serializes an RSA key read with the info keys in Ansible's order" do
    dir = PluginSpecHelper.tmp_path("ko-pki1")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    result = PluginSpecHelper.run("openssl_privatekey_info", {"path" => path})

    result["can_load_key"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "can_load_key", "can_parse_key", "key_is_consistent", "public_key",
      "public_key_fingerprints", "type", "public_data", "changed",
    ])
  end

  it "places private_data after public_data with return_private_key_data" do
    dir = PluginSpecHelper.tmp_path("ko-pki2")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "return_private_key_data" => "true"})

    result["can_load_key"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "can_load_key", "can_parse_key", "key_is_consistent", "public_key",
      "public_key_fingerprints", "type", "public_data", "private_data", "changed",
    ])
  end
end

describe "openssl_publickey plugin result key order" do
  it "serializes a fresh derivation as privatekey-filename-format-changed-fingerprint-diff" do
    dir = PluginSpecHelper.tmp_path("ko-pub1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    result = PluginSpecHelper.run("openssl_publickey",
      {"path" => File.join(dir, "pub.pem"), "privatekey_path" => key})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "privatekey", "filename", "format", "changed", "fingerprint", "diff",
    ])
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-pub2")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    PluginSpecHelper.run("openssl_publickey",
      {"path" => File.join(dir, "pub.pem"), "privatekey_path" => key})
    result = PluginSpecHelper.run("openssl_publickey",
      {"path" => File.join(dir, "pub.pem"), "privatekey_path" => key})

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal([
      "privatekey", "filename", "format", "changed", "fingerprint", "diff",
    ])
  end
end

describe "openssl_publickey_info plugin result key order" do
  it "serializes a PEM public key read with the info keys in Ansible's order" do
    dir = PluginSpecHelper.tmp_path("ko-pubi1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    pub = File.join(dir, "pub.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    PluginSpecHelper.run("openssl_publickey", {"path" => pub, "privatekey_path" => key})
    result = PluginSpecHelper.run("openssl_publickey_info", {"path" => pub})

    result.as_h.keys.must_equal([
      "can_load_key", "can_parse_key", "key_is_consistent", "fingerprints",
      "type", "public_data", "changed",
    ])
  end
end

describe "openssl_dhparam plugin result key order" do
  it "serializes a fresh 512-bit generation as size-filename-changed" do
    dir = PluginSpecHelper.tmp_path("ko-dh1")
    FileUtils.mkdir_p(dir)
    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => File.join(dir, "dh.pem"), "size" => "512"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal(["size", "filename", "changed"])
    result.as_h.has_key?("msg").must_equal(false)
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-dh2")
    FileUtils.mkdir_p(dir)
    PluginSpecHelper.run("openssl_dhparam",
      {"path" => File.join(dir, "dh.pem"), "size" => "512"})
    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => File.join(dir, "dh.pem"), "size" => "512"})

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal(["size", "filename", "changed"])
    result.as_h.has_key?("msg").must_equal(false)
  end
end

# A PKCS#12 export needs a certificate alongside the key; make a
# throwaway self-signed one with the openssl CLI (same as the live
# verification play did).
private def self_signed_cert(dir : String, key : String) : String
  cert = File.join(dir, "cert.pem")
  status = Process.run("openssl", ["req", "-x509", "-new", "-key", key,
                                   "-subj", "/CN=test.example.com", "-days", "365", "-out", cert])
  status.success?.must_equal(true)
  cert
end

describe "openssl_pkcs12 plugin result key order" do
  it "serializes a fresh export as filename-privatekey_path-changed-mode" do
    dir = PluginSpecHelper.tmp_path("ko-p12-1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    cert = self_signed_cert(dir, key)
    result = PluginSpecHelper.run("openssl_pkcs12", {
      "path"             => File.join(dir, "chain.p12"),
      "privatekey_path"  => key,
      "certificate_path" => cert,
      "friendly_name"    => "test",
      "action"           => "export",
    })

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "filename", "privatekey_path", "changed", "mode",
    ])
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-p12-2")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    cert = self_signed_cert(dir, key)
    PluginSpecHelper.run("openssl_pkcs12", {
      "path"             => File.join(dir, "chain.p12"),
      "privatekey_path"  => key,
      "certificate_path" => cert,
      "friendly_name"    => "test",
      "action"           => "export",
    })
    result = PluginSpecHelper.run("openssl_pkcs12", {
      "path"             => File.join(dir, "chain.p12"),
      "privatekey_path"  => key,
      "certificate_path" => cert,
      "friendly_name"    => "test",
      "action"           => "export",
    })

    result["changed"].as_bool.must_equal(false)
    # An unchanged export still reports the resulting file mode: real 2.21.6
    # + community.crypto 3.1.1 answers
    # {"changed": false, "filename", "privatekey_path", "mode": "0400"} for
    # this exact rerun (live-verified; issue #2658).
    result.as_h.keys.must_equal([
      "filename", "privatekey_path", "changed", "mode",
    ])
    result["mode"].as_s.must_equal("0400")
  end
end

describe "x509_certificate plugin result key order" do
  it "serializes a fresh selfsigned generation with the cert details after csr" do
    dir = PluginSpecHelper.tmp_path("ko-x509-1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    csr = File.join(dir, "req.csr")
    PluginSpecHelper.run("openssl_csr", {
      "path"            => csr,
      "privatekey_path" => key,
      "common_name"     => "test.example.com",
    })
    result = PluginSpecHelper.run("x509_certificate", {
      "path"            => File.join(dir, "cert.pem"),
      "privatekey_path" => key,
      "csr_path"        => csr,
      "provider"        => "selfsigned",
    })

    result["changed"].as_bool.must_equal(true)
    # 2.21.6's module dict carries the backend's diff right after csr; the
    # registered form hoists diff to the front (ResultShape).
    result.as_h.keys.must_equal([
      "privatekey", "csr", "diff", "notBefore", "notAfter", "serial_number",
      "changed", "filename",
    ])
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-x509-2")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    csr = File.join(dir, "req.csr")
    PluginSpecHelper.run("openssl_csr", {
      "path"            => csr,
      "privatekey_path" => key,
      "common_name"     => "test.example.com",
    })
    params = {
      "path"            => File.join(dir, "cert.pem"),
      "privatekey_path" => key,
      "csr_path"        => csr,
      "provider"        => "selfsigned",
    }
    PluginSpecHelper.run("x509_certificate", params)
    result = PluginSpecHelper.run("x509_certificate", params)

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal([
      "privatekey", "csr", "diff", "notBefore", "notAfter", "serial_number",
      "changed", "filename",
    ])
  end

  it "serializes a state=absent removal changed-first" do
    dir = PluginSpecHelper.tmp_path("ko-x509-3")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    csr = File.join(dir, "req.csr")
    PluginSpecHelper.run("openssl_csr", {
      "path"            => csr,
      "privatekey_path" => key,
      "common_name"     => "test.example.com",
    })
    PluginSpecHelper.run("x509_certificate", {
      "path"            => File.join(dir, "cert.pem"),
      "privatekey_path" => key,
      "csr_path"        => csr,
      "provider"        => "selfsigned",
    })
    result = PluginSpecHelper.run("x509_certificate", {
      "path" => File.join(dir, "cert.pem"), "state" => "absent",
    })

    result["changed"].as_bool.must_equal(true)
    # CertificateAbsent.dump() carries privatekey/csr as null.
    result.as_h.keys.must_equal(["changed", "filename", "privatekey", "csr"])
  end
end

describe "x509_certificate_info plugin result key order" do
  it "serializes a certificate read in Ansible's info order" do
    dir = PluginSpecHelper.tmp_path("ko-x509i-1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    csr = File.join(dir, "req.csr")
    PluginSpecHelper.run("openssl_csr", {
      "path"            => csr,
      "privatekey_path" => key,
      "common_name"     => "test.example.com",
    })
    PluginSpecHelper.run("x509_certificate", {
      "path"            => File.join(dir, "cert.pem"),
      "privatekey_path" => key,
      "csr_path"        => csr,
      "provider"        => "selfsigned",
    })
    result = PluginSpecHelper.run("x509_certificate_info",
      {"path" => File.join(dir, "cert.pem")})

    # The cert krikri's selfsigned provider issues from this CSR carries
    # subjectAltName (the CSR's CN-derived SAN) and no basicConstraints,
    # keyUsage or extendedKeyUsage - those come out as None/false pairs at
    # their SUCCESS_KEY_ORDER slots. Every key below is always present in
    # the real module's result (live-verified on a certificate with no
    # extensions at all: the key identifiers and AIA URIs are None).
    result.as_h.keys.must_equal([
      "signature_algorithm", "subject", "subject_ordered", "issuer",
      "issuer_ordered", "version", "key_usage", "key_usage_critical",
      "extended_key_usage", "extended_key_usage_critical",
      "basic_constraints", "basic_constraints_critical",
      "ocsp_must_staple", "ocsp_must_staple_critical",
      "subject_alt_name", "subject_alt_name_critical", "not_before",
      "not_after", "expired", "public_key", "public_key_type",
      "public_key_data", "public_key_fingerprints", "fingerprints",
      "subject_key_identifier", "authority_key_identifier",
      "authority_cert_issuer", "authority_cert_serial_number",
      "serial_number", "extensions_by_oid", "ocsp_uri", "issuer_uri",
      "valid_at", "failed", "changed",
    ])
  end
end

describe "openssh_keypair plugin result key order" do
  it "serializes a fresh rsa generation as size-type-filename-fingerprint-public_key-comment" do
    dir = PluginSpecHelper.tmp_path("ko-ssh-1")
    FileUtils.mkdir_p(dir)
    result = PluginSpecHelper.run("openssh_keypair",
      {"path" => File.join(dir, "id_test"), "type" => "rsa", "size" => "2048"})

    result["changed"].as_bool.must_equal(true)
    # exit_json(**result): the six _result keys, then the controller's
    # changed. No msg - real never adds one (issue #2639).
    result.as_h.keys.must_equal([
      "size", "type", "filename", "fingerprint", "public_key", "comment", "changed",
    ])
  end

  it "keeps the same order on an idempotent unchanged rerun" do
    dir = PluginSpecHelper.tmp_path("ko-ssh-2")
    FileUtils.mkdir_p(dir)
    params = {"path" => File.join(dir, "id_test"), "type" => "rsa", "size" => "2048"}
    PluginSpecHelper.run("openssh_keypair", params)
    result = PluginSpecHelper.run("openssh_keypair", params)

    result["changed"].as_bool.must_equal(false)
    # exit_json(**result): the six _result keys, then the controller's
    # changed. No msg - real never adds one (issue #2639).
    result.as_h.keys.must_equal([
      "size", "type", "filename", "fingerprint", "public_key", "comment", "changed",
    ])
  end
end

describe "get_certificate plugin result key order" do
  it "serializes a fetched cert as changed-cert then the info keys" do
    dir = PluginSpecHelper.tmp_path("ko-getcert-1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    cert = File.join(dir, "cert.pem")
    status = Process.run("openssl", ["req", "-x509", "-new", "-key", key,
                                     "-subj", "/CN=test.example.com", "-days", "365", "-out", cert])
    status.success?.must_equal(true)

    # Local TLS endpoint serving that cert (mirrors the live-verification
    # play). A random fixed port collided with another test's listener
    # under the suite's parallel load: the readiness probe then reached
    # that other process's server, which could close before this test's
    # get_certificate connected, so the plugin reported "no peer
    # certificate has been returned" (issue #2669). Let the kernel assign
    # an unused port and have the server publish it - no two runs, in this
    # process or another shard, can then share one.
    port_file = File.join(dir, "port")
    server = File.join(dir, "tlssrv.py")
    File.write(server, <<-PYTHON)
      import ssl, socket, time
      context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
      context.load_cert_chain(#{cert.inspect}, #{key.inspect})
      srv = socket.socket()
      srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
      srv.bind(("127.0.0.1", 0))
      srv.listen(4)
      with open(#{port_file.inspect}, "w") as f:
          f.write(str(srv.getsockname()[1]))
      while True:
          try:
              conn, _ = srv.accept()
              with context.wrap_socket(conn, server_side=True) as tls:
                  tls.recv(1024)
                  tls.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\n\\r\\nok")
          except Exception:
              time.sleep(0.05)
      PYTHON
    proc = Process.new("python3", [server], output: Process::Redirect::Close,
      error: Process::Redirect::Close)
    begin
      # Up to 20s for python3 to bind: under the full suite's parallel load a
      # 5s budget flaked. The port file is written only after listen(), so
      # its appearance is also the readiness signal.
      port = 0
      100.times do
        if File.exists?(port_file) && !(text = File.read(port_file)).empty?
          port = text.to_i
          break if port > 0
        end
        sleep 200.milliseconds
      end
      (port > 0).must_equal(true, "the TLS server did not publish its port")
      ready = false
      100.times do
        begin
          TCPSocket.new("127.0.0.1", port).close
          ready = true
          break
        rescue IO::Error
          sleep 200.milliseconds
        end
      end
      ready.must_equal(true)

      result = PluginSpecHelper.run("get_certificate",
        {"host" => "127.0.0.1", "port" => port.to_s})
      # krikri used to merge the full X509CertInfo.parse key set in; it
      # now passes only the parsed-info keys Ansible's result dict carries,
      # so the registered result is exactly the eleven keys below plus the
      # controller-added ansible_facts/warnings tails.
      keys = result.as_h.keys
      keys.must_equal([
        "changed", "cert", "subject", "expired", "extensions", "issuer",
        "not_after", "not_before", "serial_number", "signature_algorithm",
        "version",
      ], result.to_s)
      # get_certificate's own assembly, not x509_certificate_info's: DN keys
      # are cryptography's short names, version is the pyOpenSSL offset (a v3
      # certificate reports 2), and `extensions` is the
      # critical/asn1_data/name list (issue #2603).
      result["subject"].as_h.keys.must_equal(["CN"])
      result["version"].as_i.must_equal(2)
      result["cert"].as_s.ends_with?("-----END CERTIFICATE-----\n").must_equal(true)
      extensions = result["extensions"].as_a
      extensions.empty?.must_equal(false)
      extensions.each { |entry| entry.as_h.keys.must_equal(["critical", "asn1_data", "name"]) }
      x509_only_keys = %w[fingerprints public_key_fingerprints public_key public_key_type
        public_key_data key_usage subject_alt_name basic_constraints
        extended_key_usage ocsp_must_staple subject_key_identifier
        authority_key_identifier signature_valid subject_ordered
        issuer_ordered]
      (keys & x509_only_keys).must_equal([] of String)
    ensure
      proc.terminate(graceful: false) rescue nil
    end
  end
end

describe "xml plugin result key order" do
  it "serializes an attribute set as actions-changed" do
    dir = PluginSpecHelper.tmp_path("ko-xml-1")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "test.xml")
    File.write(path, %(<?xml version='1.0' encoding='UTF-8'?>\n<config><setting name="a" value="1"/></config>))
    result = PluginSpecHelper.run("xml", {
      "path"      => path,
      "xpath"     => "/config/setting",
      "attribute" => "value",
      "value"     => "2",
    })

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal(["actions", "changed"])
  end

  it "serializes a count query as actions-changed-count-msg" do
    dir = PluginSpecHelper.tmp_path("ko-xml-2")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "test.xml")
    File.write(path, %(<?xml version='1.0' encoding='UTF-8'?>\n<config><setting name="a" value="1"/></config>))
    result = PluginSpecHelper.run("xml", {
      "path"  => path,
      "xpath" => "/config/setting",
      "count" => "true",
    })

    result.as_h.keys.must_equal(["actions", "changed", "count", "msg"])
  end
end

describe "git_config plugin result key order" do
  it "serializes a setting change as msg-diff-changed with Ansible's diff shape" do
    dir = PluginSpecHelper.tmp_path("ko-gitcfg-1")
    FileUtils.mkdir_p(dir)
    result = PluginSpecHelper.run("git_config", {
      "name"  => "user.name",
      "value" => "Test User",
      "scope" => "file",
      "file"  => File.join(dir, "gitconfig"),
    })

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal(["msg", "diff", "changed"])
    # Ansible's diff: both headers are " ".join(set_args) (the resolved git
    # path leading), before/after run through build_diff_value (empty ->
    # "\n", single -> "value\n"). Live-verified vs community.general
    # git_config against ansible-core 2.19.11.
    result["diff"].as_h["before_header"].as_s.must_equal(result["diff"].as_h["after_header"].as_s)
    result["diff"].as_h["before_header"].as_s.includes?(
      "git config --includes -f #{File.join(dir, "gitconfig")} --replace-all user.name Test User").must_equal(true)
    result["diff"].as_h["before"].as_s.must_equal("\n")
    result["diff"].as_h["after"].as_s.must_equal("Test User\n")
  end

  it "serializes a converged no-op as changed-msg with the empty msg key kept" do
    dir = PluginSpecHelper.tmp_path("ko-gitcfg-2")
    FileUtils.mkdir_p(dir)
    params = {
      "name"  => "user.name",
      "value" => "Test User",
      "scope" => "file",
      "file"  => File.join(dir, "gitconfig"),
    }
    PluginSpecHelper.run("git_config", params)
    result = PluginSpecHelper.run("git_config", params)

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal(["changed", "msg"])
    result["msg"].as_s.must_equal("")
  end

  it "serializes an unset change as msg-changed too" do
    dir = PluginSpecHelper.tmp_path("ko-gitcfg-3")
    FileUtils.mkdir_p(dir)
    PluginSpecHelper.run("git_config", {
      "name"  => "user.name",
      "value" => "Test User",
      "scope" => "file",
      "file"  => File.join(dir, "gitconfig"),
    })
    result = PluginSpecHelper.run("git_config", {
      "name"  => "user.name",
      "state" => "absent",
      "scope" => "file",
      "file"  => File.join(dir, "gitconfig"),
    })

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal(["msg", "diff", "changed"])
    result["diff"].as_h["before"].as_s.must_equal("Test User\n")
    result["diff"].as_h["after"].as_s.must_equal("\n")
  end
end

describe "openssl_csr plugin result key order" do
  it "serializes a generated CSR with extension keys in Ansible's order" do
    dir = PluginSpecHelper.tmp_path("ko-csr1")
    FileUtils.mkdir_p(dir)
    key = File.join(dir, "key.pem")
    PluginSpecHelper.run("openssl_privatekey", {"path" => key, "size" => "2048"})
    result = PluginSpecHelper.run("openssl_csr", {
      "path"            => File.join(dir, "req.csr"),
      "privatekey_path" => key,
      "common_name"     => "test.example.com",
    })

    result.as_h.keys.must_equal([
      "privatekey", "subject", "subjectAltName", "keyUsage", "extendedKeyUsage",
      "basicConstraints", "ocspMustStaple", "name_constraints_permitted",
      "name_constraints_excluded", "diff", "filename", "changed",
    ])
  end
end
