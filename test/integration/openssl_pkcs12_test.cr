require "../minitest_helper"
require "file_utils"

# community.crypto.openssl_pkcs12 (action: export), differentialed
# against the Ansible module (community.crypto 3.1.1 / ansible-core
# 2.19.4) - including its unusually tight 0400 default mode and the
# fact that an unchanged export must not rewrite the (salted, never
# byte-identical) archive.
# The classic suite built the shared key/csr/cert fixtures once in
# before_suite under a fixed spec/tmp root and let later tests consume
# archives earlier tests had exported. Under minitest the tests are
# shuffled and run concurrently, so every test seeds its own inputs (and
# re-creates whatever archive it reads) inside its own tmp_path subtree.
private def path_for(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

private def seed_pkcs12_inputs : Nil
  return if File.exists?(path_for("a.key"))

  PluginSpecHelper.run("openssl_privatekey", {"path" => path_for("a.key"), "size" => "2048"})
  PluginSpecHelper.run("openssl_csr",
    {"path" => path_for("a.csr"), "privatekey_path" => path_for("a.key"), "common_name" => "p12.example.com"})
  PluginSpecHelper.run("x509_certificate",
    {"path" => path_for("a.crt"), "privatekey_path" => path_for("a.key"),
     "csr_path" => path_for("a.csr"), "provider" => "selfsigned"})
end

private def export_params(name : String, extra = {} of String => String)
  seed_pkcs12_inputs
  params = {
    "action"           => "export",
    "path"             => path_for("a.p12"),
    "friendly_name"    => name,
    "privatekey_path"  => path_for("a.key"),
    "certificate_path" => path_for("a.crt"),
    "state"            => "present",
  }
  extra.each { |k, v| params[k] = v }
  params
end

describe "openssl_pkcs12 plugin" do
  it "exports a bundle of the key and certificate, 0400 by default" do
    result = PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))

    result["changed"].as_bool.must_equal(true)
    result["filename"].as_s.must_equal(path_for("a.p12"))
    result["privatekey_path"].as_s.must_equal(path_for("a.key"))
    result["mode"].as_s.must_equal("0400")
    File.info(path_for("a.p12")).permissions.value.must_equal(0o400)

    dump = `openssl pkcs12 -in #{path_for("a.p12")} -nodes -passin pass: 2>/dev/null`
    dump.must_include("friendlyName: myname")
    dump.must_include("-----BEGIN CERTIFICATE-----")
  end

  it "is idempotent even though every export is salted differently" do
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))
    before = File.read(path_for("a.p12"))
    result = PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))

    result["changed"].as_bool.must_equal(false)
    File.read(path_for("a.p12")).must_equal(before)
  end

  it "re-exports when the friendly name changes" do
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))
    result = PluginSpecHelper.run("openssl_pkcs12", export_params("othername"))

    result["changed"].as_bool.must_equal(true)
    `openssl pkcs12 -in #{path_for("a.p12")} -nodes -passin pass: 2>/dev/null`
      .must_include("friendlyName: othername")
  end

  it "re-exports when the certificate changes" do
    seed_pkcs12_inputs
    PluginSpecHelper.run("openssl_pkcs12", export_params("othername"))
    PluginSpecHelper.run("x509_certificate",
      {"path" => path_for("a.crt"), "privatekey_path" => path_for("a.key"),
       "csr_path" => path_for("a.csr"), "provider" => "selfsigned", "force" => "true"})

    result = PluginSpecHelper.run("openssl_pkcs12", export_params("othername"))
    result["changed"].as_bool.must_equal(true)
  end

  it "encrypts with a passphrase and stays idempotent behind it" do
    params = export_params("pw", {"path" => path_for("b.p12"), "passphrase" => "p12secret"})
    result = PluginSpecHelper.run("openssl_pkcs12", params)
    result["changed"].as_bool.must_equal(true)

    # Readable with the passphrase, not without it.
    `openssl pkcs12 -in #{path_for("b.p12")} -nodes -passin pass:p12secret 2>/dev/null`
      .must_include("-----BEGIN CERTIFICATE-----")
    `openssl pkcs12 -in #{path_for("b.p12")} -nodes -passin pass:wrong 2>/dev/null`.must_equal("")

    PluginSpecHelper.run("openssl_pkcs12", params)["changed"].as_bool.must_equal(false)
  end

  it "honours an explicit mode over the 0400 default" do
    params = export_params("moded", {"path" => path_for("c.p12"), "mode" => "0640"})
    PluginSpecHelper.run("openssl_pkcs12", params)
    File.info(path_for("c.p12")).permissions.value.must_equal(0o640)
  end

  it "removes the archive for state: absent" do
    PluginSpecHelper.run("openssl_pkcs12", export_params("moded", {"path" => path_for("c.p12"), "mode" => "0640"}))
    removed = PluginSpecHelper.run("openssl_pkcs12", {"path" => path_for("c.p12"), "state" => "absent"})
    removed["changed"].as_bool.must_equal(true)
    File.exists?(path_for("c.p12")).must_equal(false)
    PluginSpecHelper.run("openssl_pkcs12",
      {"path" => path_for("c.p12"), "state" => "absent"})["changed"].as_bool.must_equal(false)
  end

  it "action: parse converts the archive to a PEM bundle (key first, then certs)" do
    # The Ansible module's parse is a converter: reads `src:`, writes the
    # private key followed by the certificates as PEM to `path:`.
    src = path_for("parse.p12")
    dest = path_for("parsed.pem")
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname").merge({"path" => src}))

    result = PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "parse", "src" => src, "path" => dest})

    result["changed"].as_bool.must_equal(true)
    result["filename"].as_s.must_equal(dest)
    content = File.read(dest)
    content.must_include("PRIVATE KEY")
    content.must_include("CERTIFICATE")
    # Key block comes before the certificate block.
    key_at = content.index!("PRIVATE KEY")
    cert_at = content.index!("CERTIFICATE")
    (key_at < cert_at).must_equal(true)
    # The constructor rewrites an unset mode to 0400 for BOTH actions, so a
    # parse bundle gets export's tight default too (and the result reports
    # the file's own mode).
    File.info(dest).permissions.value.must_equal(0o400)
    result["mode"].as_s.must_equal("0400")
  end

  it "action: parse is idempotent for an unchanged archive" do
    src = path_for("parse.p12")
    dest = path_for("parsed.pem")
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname").merge({"path" => src}))
    PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "parse", "src" => src, "path" => dest})

    result = PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "parse", "src" => src, "path" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "action: parse rewrites when the archive changes" do
    src = path_for("parse.p12")
    dest = path_for("parsed.pem")
    seed_pkcs12_inputs
    # Regenerate the certificate (force: true) - the friendly name is
    # deliberately NOT used here, since it never reaches the PEM dump
    # and the Ansible module's idempotency comparison doesn't see it either.
    PluginSpecHelper.run("x509_certificate",
      {"path" => path_for("a.crt"), "privatekey_path" => path_for("a.key"),
       "csr_path" => path_for("a.csr"), "provider" => "selfsigned", "force" => "true"})
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname").merge({"path" => src}))

    result = PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "parse", "src" => src, "path" => dest})

    result["changed"].as_bool.must_equal(true)
  end

  it "action: parse fails for a missing src" do
    result = PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "parse", "path" => path_for("never.pem")})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("src")
  end

  # A check-mode export's result comes from the module's dump() alone - no
  # `mode` key - and, with no archive on disk yet, the key material is never
  # parsed, so junk privatekey_content still reports changed.
  it "reports a check-mode export without mode and without parsing the key" do
    result = PluginSpecHelper.run("openssl_pkcs12",
      export_params("checked").merge({"path" => path_for("check.p12"), "_ansible_check_mode" => "true"}))

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("mode").must_equal(false)
    File.exists?(path_for("check.p12")).must_equal(false)

    junk = PluginSpecHelper.run("openssl_pkcs12",
      {"action" => "export", "path" => path_for("junk.p12"), "friendly_name" => "n",
       "privatekey_content" => "jxwome", "certificate_path" => path_for("a.crt"),
       "_ansible_check_mode" => "true"})
    junk["changed"].as_bool.must_equal(true)
    junk.as_h.has_key?("failed").must_equal(false)
    junk.as_h.has_key?("privatekey_path").must_equal(false)
  end

  it "only returns privatekey_path when the task passed it" do
    params = export_params("fromcontent", {"path" => path_for("content.p12")})
    content = File.read(path_for("a.key"))
    params.delete("privatekey_path")
    params["privatekey_content"] = content
    result = PluginSpecHelper.run("openssl_pkcs12", params)

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("privatekey_path").must_equal(false)
  end

  it "carries the file's mode on an unchanged real-mode export" do
    PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))
    result = PluginSpecHelper.run("openssl_pkcs12", export_params("myname"))

    result["changed"].as_bool.must_equal(false)
    result["mode"].as_s.must_equal("0400")
  end

  # The backend constructor parses other_certificates before main()'s try, so
  # a directory or a non-certificate there is an unhandled exception, not a
  # silent success.
  it "fails when an other_certificates entry is a directory" do
    dir = path_for("otherdir")
    Dir.mkdir_p(dir)
    result = PluginSpecHelper.run("openssl_pkcs12",
      export_params("other", {"other_certificates" => dir, "_ansible_check_mode" => "true"}))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Is a directory")
  end

  it "fails when an other_certificates entry is not a certificate" do
    File.write(path_for("notacert.pem"), "not a certificate\n")
    result = PluginSpecHelper.run("openssl_pkcs12",
      export_params("other", {"other_certificates"  => path_for("notacert.pem"),
                              "_ansible_check_mode" => "true"}))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unable to load PEM file")
  end
end
