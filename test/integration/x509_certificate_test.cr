require "../minitest_helper"
require "file_utils"

# community.crypto.x509_certificate, providers selfsigned and ownca.
# Behavior differentialed against the Ansible module (community.crypto
# 3.1.1 / ansible-core 2.19.4), including its extension output
# (SubjectKeyIdentifier always, AuthorityKeyIdentifier for ownca) and
# its idempotency rules - a certificate carries a random serial and
# fresh timestamps, so "unchanged" can never mean "same bytes".
# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def path_for(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

private def make_key(name : String) : String
  path = path_for(name)
  PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
  path
end

private def make_csr(name : String, key : String, common_name : String, extra = {} of String => String) : String
  path = path_for(name)
  params = {"path" => path, "privatekey_path" => key, "common_name" => common_name}
  extra.each { |k, v| params[k] = v }
  PluginSpecHelper.run("openssl_csr", params)
  path
end

private def cert_text(path : String) : String
  `openssl x509 -in #{path} -noout -text 2>/dev/null`
end

# Subject/issuer one-line output format drifts across OpenSSL versions
# (3.0 prints "CN = example.com", 3.5 prints "CN=example.com"), so the
# assertions normalize to the no-space form before comparing.
private def subject_line(path : String) : String
  `openssl x509 -in #{path} -noout -subject 2>/dev/null`.strip.gsub(" = ", "=")
end

private def issuer_line(path : String) : String
  `openssl x509 -in #{path} -noout -issuer 2>/dev/null`.strip.gsub(" = ", "=")
end

describe "x509_certificate plugin" do
  it "issues a self-signed certificate from a CSR, valid for ten years" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("a.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    result["changed"].as_bool.must_equal(true)
    result["filename"].as_s.must_equal(path)
    result["csr"].as_s.must_equal(csr)
    result["notBefore"].as_s.must_match(/\A\d{14}Z\z/)
    (result["serial_number"].as_i64 > 0).must_equal(true)

    subject_line(path).must_equal("subject=CN=self.example.com")
    issuer_line(path).must_equal("issuer=CN=self.example.com")

    # ~10 years out, matching selfsigned_not_after's "+3650d" default.
    days = (Time.parse_utc(result["notAfter"].as_s, "%Y%m%d%H%M%SZ") - Time.utc).total_days
    days.must_be_close_to(3650, 2)
  end

  # The CSR's extensions have to survive into the certificate, and a
  # SubjectKeyIdentifier is added on top - the Ansible module's output
  # exactly.
  it "copies the CSR's extensions and adds a subject key identifier" do
    key = make_key("ext.key")
    csr = make_csr("ext.csr", key, "ext.example.com",
      {"subject_alt_name" => %(["DNS:ext.example.com","DNS:alt.example.com"]),
       "key_usage"        => %(["digitalSignature"])})
    path = path_for("ext.crt")

    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    text = cert_text(path)
    text.must_include("DNS:ext.example.com, DNS:alt.example.com")
    text.must_include("Digital Signature")
    text.must_include("X509v3 Subject Key Identifier")
  end

  it "is idempotent despite the random serial and fresh timestamps" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("a.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})
    before = File.read(path)

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(before)
  end

  it "reissues when the CSR's subject changes" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("a.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    csr = make_csr("a.csr", key, "renamed.example.com")
    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    result["changed"].as_bool.must_equal(true)
    subject_line(path).must_equal("subject=CN=renamed.example.com")
  end

  it "reissues when the private key no longer matches the certificate" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("a.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    new_key = make_key("a2.key")
    csr = make_csr("a.csr", new_key, "renamed.example.com")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => new_key, "csr_path" => csr, "provider" => "selfsigned"})
    result["changed"].as_bool.must_equal(true)
  end

  it "signs with an own CA, recording the CA as issuer and adding an authority key identifier" do
    ca_key = make_key("ca.key")
    ca_csr = make_csr("ca.csr", ca_key, "My CA",
      {"basic_constraints" => %(["CA:TRUE"]), "basic_constraints_critical" => "true",
       "key_usage" => %(["keyCertSign"])})
    ca_crt = path_for("ca.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => ca_crt, "privatekey_path" => ca_key, "csr_path" => ca_csr, "provider" => "selfsigned"})

    leaf_key = make_key("leaf.key")
    leaf_csr = make_csr("leaf.csr", leaf_key, "leaf.example.com")
    leaf_crt = path_for("leaf.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => leaf_crt, "csr_path" => leaf_csr, "ownca_path" => ca_crt,
       "ownca_privatekey_path" => ca_key, "provider" => "ownca"})

    result["changed"].as_bool.must_equal(true)
    issuer_line(leaf_crt).must_equal("issuer=CN=My CA")
    cert_text(leaf_crt).must_include("X509v3 Authority Key Identifier")
    `openssl verify -CAfile #{ca_crt} #{leaf_crt} 2>&1`.must_include("OK")

    rerun = PluginSpecHelper.run("x509_certificate",
      {"path" => leaf_crt, "csr_path" => leaf_csr, "ownca_path" => ca_crt,
       "ownca_privatekey_path" => ca_key, "provider" => "ownca"})
    rerun["changed"].as_bool.must_equal(false)
  end

  # The case a subject comparison alone cannot see: the CA is rebuilt
  # under the same name, so every certificate it signed is now
  # unverifiable and has to be reissued. Caught via the authority key
  # identifier, which is what the Ansible module compares too.
  it "reissues when the CA is regenerated under the same subject name" do
    ca_key = make_key("ca.key")
    ca_csr = make_csr("ca.csr", ca_key, "My CA",
      {"basic_constraints" => %(["CA:TRUE"]), "basic_constraints_critical" => "true",
       "key_usage" => %(["keyCertSign"])})
    ca_crt = path_for("ca.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => ca_crt, "privatekey_path" => ca_key, "csr_path" => ca_csr, "provider" => "selfsigned"})

    leaf_key = make_key("leaf.key")
    leaf_csr = make_csr("leaf.csr", leaf_key, "leaf.example.com")
    leaf_crt = path_for("leaf.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => leaf_crt, "csr_path" => leaf_csr, "ownca_path" => ca_crt,
       "ownca_privatekey_path" => ca_key, "provider" => "ownca"})

    # The case a subject comparison alone cannot see: the CA is rebuilt
    # under the same name, so every certificate it signed is now
    # unverifiable and has to be reissued. Caught via the authority key
    # identifier, which is what the Ansible module compares too.
    PluginSpecHelper.run("openssl_privatekey", {"path" => ca_key, "size" => "2048", "force" => "true"})
    ca_csr = make_csr("ca.csr", ca_key, "My CA",
      {"basic_constraints" => %(["CA:TRUE"]), "basic_constraints_critical" => "true",
       "key_usage" => %(["keyCertSign"])})
    PluginSpecHelper.run("x509_certificate",
      {"path" => ca_crt, "privatekey_path" => ca_key, "csr_path" => ca_csr,
       "provider" => "selfsigned", "force" => "true"})

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => leaf_crt, "csr_path" => leaf_csr, "ownca_path" => ca_crt,
       "ownca_privatekey_path" => ca_key, "provider" => "ownca"})

    result["changed"].as_bool.must_equal(true)
    `openssl verify -CAfile #{ca_crt} #{leaf_crt} 2>&1`.must_include("OK")
  end

  it "honours a relative not_after other than the default" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("shortlived.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned",
       "selfsigned_not_after" => "+30d"})

    days = (Time.parse_utc(result["notAfter"].as_s, "%Y%m%d%H%M%SZ") - Time.utc).total_days
    days.must_be_close_to(30, 2)
  end

  it "leaves permissions to the umask unless mode is given" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("perm.crt")

    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})
    umask = `umask`.strip.to_i(8)
    File.info(path).permissions.value.must_equal(0o666 & ~umask)
  end

  it "removes the certificate for state: absent" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("perm.crt")
    PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned"})

    removed = PluginSpecHelper.run("x509_certificate", {"path" => path, "state" => "absent"})
    removed["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
    PluginSpecHelper.run("x509_certificate", {"path" => path, "state" => "absent"})["changed"].as_bool.must_equal(false)
  end

  # The backends' dump() check_mode branch reports the timespec they
  # resolved and the serial they would have used, instead of reading a
  # certificate that was never written (issue #2590).
  it "reports the would-be dates and serial in check mode without writing" do
    key = make_key("check.key")
    csr = make_csr("check.csr", key, "check.example.com")
    path = path_for("check.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr,
       "provider" => "selfsigned", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
    result["notBefore"].as_s.must_match(/\A\d{14}Z\z/)
    result["notAfter"].as_s.must_match(/\A\d{14}Z\z/)
    result["diff"]["before"].as_h.must_be_empty
    result["diff"]["after"].as_h.must_be_empty
    # x509.random_serial_number() is a 159-bit int, so the wire value is
    # a BIGINT_SENTINEL_PREFIX-marked string after the bigint-aware parse.
    serial = result["serial_number"]
    digits = serial.as_i64?.try(&.to_s) || serial.as_s?.try { |text| Krikri.bigint_digits(text) }
    digits.to_s.must_match(/\A\d+\z/)
  end

  # certificate_selfsigned.py creates an empty CSR when neither csr_path
  # nor csr_content is given, so a selfsigned task without a CSR succeeds
  # and is idempotent (issue #2590).
  it "issues from an empty CSR when selfsigned is given no csr" do
    key = make_key("nocsr.key")
    path = path_for("nocsr.crt")
    params = {"path" => path, "privatekey_path" => key, "provider" => "selfsigned"}

    first = PluginSpecHelper.run("x509_certificate", params)
    first["changed"].as_bool.must_equal(true)
    subject_line(path).must_equal("subject=")
    second = PluginSpecHelper.run("x509_certificate", params)
    second["changed"].as_bool.must_equal(false)
  end

  it "rejects providers it does not implement instead of pretending" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path_for("acme.crt"), "csr_path" => csr, "provider" => "acme"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("not supported")
  end

  # Only the SELECTED provider's not_before/not_after pair is validated -
  # live-verified against ansible-core 2.19.11 + community.crypto 3.1.1:
  # provider=selfsigned issues the certificate while ownca_not_before is
  # garbage (certificate_selfsigned.py never reads ownca_not_*), and
  # fails with the time-spec message for its OWN selfsigned_not_before.
  it "ignores an invalid ownca time spec when the provider is selfsigned" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("self-ignores-ownca.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned",
       "ownca_not_before" => "garbage-time", "ownca_not_after" => "also-garbage"})

    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(true)
  end

  it "fails on an invalid time spec for the selected provider before writing the file" do
    key = make_key("a.key")
    csr = make_csr("a.csr", key, "self.example.com")
    path = path_for("self-bad-time.crt")

    result = PluginSpecHelper.run("x509_certificate",
      {"path" => path, "privatekey_path" => key, "csr_path" => csr, "provider" => "selfsigned",
       "selfsigned_not_before" => "garbage-time"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(The time spec "garbage-time" for selfsigned_not_before is invalid))
    File.exists?(path).must_equal(false)
  end
end
