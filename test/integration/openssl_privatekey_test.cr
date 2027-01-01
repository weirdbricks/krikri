require "../minitest_helper"
require "file_utils"
require "base64"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# community.crypto.openssl_privatekey. Every expectation here was
# differentialed against the Ansible module (community.crypto 3.1.1 on
# ansible-core 2.19.4) rather than taken from its documentation - the
# idempotency matrix in particular, which is what roles like
# robertdebock.openssl, buluma.ca and mrlesmithjr.haproxy depend on
# across reruns.

# The classic suite pre-created a shared spec/tmp root in before_suite;
# every test now gets its own tmp_path subtree.
private def key_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

# Under minitest the tests are shuffled and run concurrently, so any
# test that reads an existing key seeds it into its own tmp_path subtree
# first (the classic suite inherited rsa.key/pw.key/ec.key state from
# the linear test order).
private def seed_key(path : String, params : Hash(String, String)) : Nil
  return if File.exists?(path)
  PluginSpecHelper.run("openssl_privatekey", params.merge({"path" => path}))
end

private def key_text(path : String, passphrase : String? = nil) : String
  args = ["pkey", "-in", path, "-noout", "-text"]
  args.concat(["-passin", "pass:#{passphrase}"]) if passphrase
  `openssl #{args.join(" ")} 2>/dev/null`
end

# An interpreter that resolves `cryptography` to *stub_dir* (where the caller
# put either a module that fails to import or a stub package with an old
# __version__) instead of whatever the machine has installed - a target the
# collection's assert_required_cryptography_version refuses.
private def python_with_cryptography_stub(stub_dir : String) : String?
  python = %w[python3 python].find { |name| Process.find_executable(name) }
  return nil unless python
  path = File.join(stub_dir, "gate-python")
  File.write(path, "#!/bin/sh\nPYTHONPATH=\"#{stub_dir}\" exec #{python} \"$@\"\n")
  File.chmod(path, 0o755)
  path
end

describe "openssl_privatekey plugin" do
  it "generates an RSA key in traditional PKCS#1 form with 0600 mode by default" do
    path = key_path("rsa.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(true)
    result["type"].as_s.must_equal("RSA")
    result["size"].as_i.must_equal(2048)
    result["filename"].as_s.must_equal(path)

    File.read(path).lines.first.must_equal("-----BEGIN RSA PRIVATE KEY-----")
    File.info(path).permissions.value.must_equal(0o600)
    key_text(path).must_include("Private-Key: (2048 bit")
  end

  it "is idempotent for an unchanged key" do
    path = key_path("rsa.key")
    seed_key(path, {"size" => "2048"})
    before = File.read(path)
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(before)
  end

  # The Ansible module regenerates on a size or type mismatch under its
  # default regenerate: full_idempotence.
  it "regenerates when the requested size differs" do
    path = key_path("rsa.key")
    seed_key(path, {"size" => "2048"})
    before = File.read(path)
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "3072"})

    result["changed"].as_bool.must_equal(true)
    result["size"].as_i.must_equal(3072)
    File.read(path).wont_equal(before)
    key_text(path).must_include("Private-Key: (3072 bit")
  end

  it "leaves a mismatched key alone with regenerate: never" do
    path = key_path("rsa.key")
    seed_key(path, {"size" => "2048"})
    before = File.read(path)
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "4096", "regenerate" => "never"})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(before)
  end

  it "fails rather than regenerating with regenerate: fail, using the Ansible module's wording" do
    path = key_path("rsa.key")
    seed_key(path, {"size" => "2048"})
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "4096", "regenerate" => "fail"})

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s, "Key has wrong type and/or size.")).must_equal(true)
  end

  it "generates an ECC key on the requested curve, mapping IANA curve names to OpenSSL's" do
    path = key_path("ec.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "ECC", "curve" => "secp256r1"})

    result["changed"].as_bool.must_equal(true)
    result["curve"].as_s.must_equal("secp256r1")
    File.read(path).lines.first.must_equal("-----BEGIN EC PRIVATE KEY-----")
    # secp256r1 is prime256v1 to OpenSSL - genpkey rejects the IANA
    # spelling outright, so an unmapped name would fail here.
    key_text(path).must_include("ASN1 OID: prime256v1")

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "ECC", "curve" => "secp256r1"})
    rerun["changed"].as_bool.must_equal(false)
  end

  it "regenerates when the curve changes" do
    path = key_path("ec.key")
    seed_key(path, {"type" => "ECC", "curve" => "secp256r1"})
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "ECC", "curve" => "secp384r1"})

    result["changed"].as_bool.must_equal(true)
    key_text(path).must_include("ASN1 OID: secp384r1")
  end

  it "rejects an unknown curve with the Ansible module's argspec message" do
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("nope.key"), "type" => "ECC", "curve" => "nonsense"})

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s, "value of curve must be one of: secp224r1, secp256k1, secp256r1")).must_equal(true)
    expect(str_ends_with?(result["msg"].as_s, "got: nonsense")).must_equal(true)
  end

  # The real module's pre-generation isdir check fail_json's with
  # name=base_dir beside the msg, so the failure JSON carries "name" as
  # well - dhach.acme_letsencrypt's --check run dies on exactly this
  # failure (its directory task only simulates in check mode) and the
  # fatal line's JSON must match byte for byte.
  it "carries the missing base directory in the failure result's name key" do
    path = PluginSpecHelper.tmp_path("missing-dir", "account.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("The directory #{File.dirname(path)} does not exist or the file is not a directory")
    result["name"].as_s.must_equal(File.dirname(path))
  end

  it "writes Ed25519 keys as PKCS#8, the only format they have" do
    path = key_path("ed.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "type" => "Ed25519"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).lines.first.must_equal("-----BEGIN PRIVATE KEY-----")

    rerun = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "type" => "Ed25519"})
    rerun["changed"].as_bool.must_equal(false)
  end

  # format: raw is bare key material - no PEM header, not valid UTF-8,
  # and nothing openssl can parse back. Reading it as a String threw and
  # made every rerun regenerate it.
  it "writes and re-recognizes a raw Ed25519 key" do
    path = key_path("raw.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "Ed25519", "format" => "raw"})

    result["changed"].as_bool.must_equal(true)
    File.size(path).must_equal(32)

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "Ed25519", "format" => "raw"})
    rerun["changed"].as_bool.must_equal(false)
  end

  it "encrypts with AES-256-CBC when a passphrase is given, and stays idempotent" do
    path = key_path("pw.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => "s3cret", "cipher" => "auto"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("Proc-Type: 4,ENCRYPTED")
    content.must_include("DEK-Info: AES-256-CBC")
    key_text(path, "s3cret").must_include("Private-Key: (2048 bit")

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => "s3cret", "cipher" => "auto"})
    rerun["changed"].as_bool.must_equal(false)
  end

  # Real behavior, verified live: a wrong (or missing, or unexpected)
  # passphrase is NOT a failure under the default regenerate mode - the
  # key is simply regenerated.
  it "regenerates rather than failing when the passphrase does not match" do
    path = key_path("pw.key")
    seed_key(path, {"size" => "2048", "passphrase" => "s3cret", "cipher" => "auto"})
    before = File.read(path)
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => "different"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).wont_equal(before)
  end

  it "regenerates when a passphrase is dropped from a previously encrypted key" do
    path = key_path("pw.key")
    seed_key(path, {"size" => "2048", "passphrase" => "s3cret", "cipher" => "auto"})
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).wont_include("ENCRYPTED")
  end

  it "does not hold an existing key's format against it by default (auto_ignore)" do
    path = key_path("fmt.key")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048", "format" => "pkcs8"})
    File.read(path).lines.first.must_equal("-----BEGIN PRIVATE KEY-----")

    rerun = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    rerun["changed"].as_bool.must_equal(false)
    File.read(path).lines.first.must_equal("-----BEGIN PRIVATE KEY-----")
  end

  it "converts instead of regenerating with format_mismatch: convert" do
    path = key_path("conv.key")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    modulus_before = `openssl rsa -in #{path} -noout -modulus 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "format" => "pkcs8", "format_mismatch" => "convert"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).lines.first.must_equal("-----BEGIN PRIVATE KEY-----")
    # Converted, not regenerated: same key material.
    `openssl rsa -in #{path} -noout -modulus 2>/dev/null`.must_equal(modulus_before)

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "format" => "pkcs8", "format_mismatch" => "convert"})
    rerun["changed"].as_bool.must_equal(false)
  end

  it "honours mode, force and backup" do
    path = key_path("attrs.key")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048", "mode" => "0640"})
    File.info(path).permissions.value.must_equal(0o640)

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "mode" => "0640", "force" => "true", "backup" => "true"})

    result["changed"].as_bool.must_equal(true)
    backup = result["backup_file"].as_s
    File.exists?(backup).must_equal(true)
    File.read(backup).wont_equal(File.read(path))
  end

  it "returns the key content only when asked" do
    path = key_path("content.key")
    plain = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})
    plain["privatekey"]?.must_be_nil

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "return_content" => "true"})
    expect(str_starts_with?(result["privatekey"].as_s, "-----BEGIN RSA PRIVATE KEY-----")).must_equal(true)
  end

  # The Ansible module fingerprints the DER SubjectPublicKeyInfo of the
  # public key; verified equal to the Ansible module's own output for the
  # same key file, algorithm by algorithm.
  it "reports public-key fingerprints matching openssl's own digests" do
    path = key_path("fp.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    fingerprint = result["fingerprint"].as_h
    %w[md5 sha1 sha224 sha256 sha384 sha512 sha3_256 blake2b blake2s].each do |algorithm|
      fingerprint.has_key?(algorithm).must_equal(true)
    end

    expected = `openssl pkey -in #{path} -pubout -outform DER 2>/dev/null | openssl dgst -sha256 -c`
      .split("= ").last.strip
    fingerprint["sha256"].as_s.must_equal(expected)
  end

  it "removes the key for state: absent and reports no change when already gone" do
    path = key_path("gone.key")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    removed = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "state" => "absent"})
    removed["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)

    again = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "state" => "absent"})
    again["changed"].as_bool.must_equal(false)
  end

  it "reports the change without writing anything in check mode" do
    path = key_path("checkmode.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
  end

  # community.crypto builds every module's backend through
  # assert_required_cryptography_version, so a target whose Python cannot
  # import `cryptography` fails the task before any key is touched. krikri's
  # native backend never imports it; without reproducing the gate it
  # generated the key where real failed the task (issue #2024,
  # pacifica.ansible_certinfra).
  it "reproduces the module's missing-cryptography gate" do
    dir = PluginSpecHelper.tmp_path("missing-cryptography")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "cryptography.py"), "raise ImportError(\"No module named 'cryptography'\")\n")
    interpreter = python_with_cryptography_stub(dir)
    skip "python3 not available" unless interpreter

    path = File.join(dir, "gated.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path},
      vars: {"ansible_python_interpreter" => interpreter})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      Krikri.missing_required_lib_message("cryptography >= 3.3", Krikri.python_executable(interpreter)))
    File.exists?(path).must_equal(false)
  end

  # The other half of the same collection gate: an importable but too old
  # library names its version and its own file instead of the interpreter.
  it "reproduces the module's too-old-cryptography gate" do
    dir = PluginSpecHelper.tmp_path("old-cryptography")
    package = File.join(dir, "cryptography")
    FileUtils.mkdir_p(package)
    File.write(File.join(package, "__init__.py"), %(__version__ = "3.2"\n))
    File.write(File.join(package, "x509.py"), "")
    interpreter = python_with_cryptography_stub(dir)
    skip "python3 not available" unless interpreter

    path = File.join(dir, "gated.key")
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path},
      vars: {"ansible_python_interpreter" => interpreter})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Cannot detect the required Python library cryptography (>= 3.3). " \
      "Only found a too old version (3.2) at #{File.join(package, "__init__.py")}.")
    File.exists?(path).must_equal(false)
  end

  # The module builds `diff` on every success run (PrivateKeyBackend#dump):
  # get_privatekey_info dumps of the key material before and after its own
  # work. The callback renders them under --diff (sorted 4-space JSON fed
  # through difflib) and a registered result carries them either way, so
  # kpg's read-only destination - plain text, not a key - shows up as the
  # module's unparsable-key dict on the old side (issue #2362).
  it "reports the before/after key facts of a regeneration" do
    path = key_path("diff.key")
    File.write(path, "kpg read-only dest\n")

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => "pw", "regenerate" => "full_idempotence"})

    result["changed"].as_bool.must_equal(true)
    diff = result["diff"].as_h

    before = diff["before"].as_h
    before.size.must_equal(2)
    before["can_parse_key"].as_bool.must_equal(false)
    before["key_is_consistent"].as_s?.must_be_nil

    after = diff["after"].as_h
    after["can_parse_key"].as_bool.must_equal(true)
    after["key_is_consistent"].as_s?.must_be_nil
    after["type"].as_s.must_equal("RSA")
    after["public_data"].as_h["size"].as_i.must_equal(2048)
    after["public_data"].as_h["exponent"].as_i.must_equal(65_537)
    after["public_key"].as_s.starts_with?("-----BEGIN PUBLIC KEY-----").must_equal(true)
    # prefer_one_fingerprint: the module's dict holds sha256 alone here.
    after["public_key_fingerprints"].as_h.keys.must_equal(["sha256"])
  end

  # Both sides come from the same key material when the run left the key
  # alone, which is exactly why the callback prints nothing then.
  it "reports the same key facts on both sides of a no-op run" do
    path = key_path("diff-noop.key")
    PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "size" => "2048"})

    result["changed"].as_bool.must_equal(false)
    diff = result["diff"].as_h
    diff["before"].as_h.size.must_equal(6)
    diff["before"].to_json.must_equal(diff["after"].to_json)
  end

  # remove() hands the backend None first, so an absent run's two sides are
  # the module's empty dict rather than the key it deleted.
  it "reports an empty diff on both sides of a state=absent run" do
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("diff-absent.key"), "state" => "absent"})

    diff = result["diff"].as_h
    diff["before"].as_h.empty?.must_equal(true)
    diff["after"].as_h.empty?.must_equal(true)
  end

  # format: raw leaves bare key material behind, and the module dumps the
  # bytes it just wrote - which it cannot parse back as a key - so the new
  # side is the same two-field dict the unparsable case above starts from.
  it "reports an unparsable after side for a raw Ed25519 key" do
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("diff-raw.key"), "type" => "Ed25519", "format" => "raw"})

    after = result["diff"].as_h["after"].as_h
    after.size.must_equal(2)
    after["can_parse_key"].as_bool.must_equal(false)
  end
  it "returns the full present-result shape for state=absent" do
    path = key_path("absent-shape.key")
    seed_key(path, {"size" => "2048"})

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "state" => "absent", "return_content" => "true"})

    result.as_h.keys.must_equal(%w[type size fingerprint privatekey diff filename changed])
    result["type"].as_s.must_equal("RSA")
    result["size"].as_i.must_equal(4096)
    result["fingerprint"].raw.must_be_nil
    result["privatekey"].raw.must_be_nil
    result["diff"].as_h["before"].as_h.empty?.must_equal(true)
    result["diff"].as_h["after"].as_h.empty?.must_equal(true)
  end

  it "reports the null privatekey for a check-mode create with return_content" do
    path = key_path("check-content.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "return_content" => "true",
       "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["privatekey"].raw.must_be_nil
    result["fingerprint"].raw.must_be_nil
    File.exists?(path).must_equal(false)
  end

  it "fingerprints raw Ed25519 keys and returns their content Base64-encoded" do
    path = key_path("raw-content.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "Ed25519", "format" => "raw", "return_content" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["fingerprint"].as_h["sha256"].as_s.must_match(/^(..:){31}..$/)
    encoded = result["privatekey"].as_s
    encoded.size.must_equal(44)
    Base64.decode(encoded).size.must_equal(32)

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "Ed25519", "format" => "raw", "return_content" => "true"})
    rerun["changed"].as_bool.must_equal(false)
    rerun["fingerprint"].as_h["sha256"].as_s.must_equal(result["fingerprint"].as_h["sha256"].as_s)
    rerun["privatekey"].as_s.must_equal(encoded)
  end

  it "reports unsupported serialization formats with the module's message" do
    ed = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("fail-ed-pkcs1.key"), "type" => "Ed25519", "format" => "pkcs1"})
    ed["failed"].as_bool.must_equal(true)
    ed["msg"].as_s.must_equal(
      "Cryptography backend cannot serialize the private key in the required format \"pkcs1\"")

    raw = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("fail-rsa-raw.key"), "size" => "1024", "format" => "raw"})
    raw["failed"].as_bool.must_equal(true)
    raw["msg"].as_s.must_equal(
      "Cryptography backend cannot serialize the private key in the required format \"raw\"")

    encrypted_raw = PluginSpecHelper.run("openssl_privatekey",
      {"path" => key_path("fail-ed-raw-enc.key"), "type" => "Ed25519",
       "format" => "raw", "passphrase" => "secret"})
    encrypted_raw["failed"].as_bool.must_equal(true)
    encrypted_raw["msg"].as_s.must_equal(
      "Cryptography backend cannot serialize the private key in the required format \"raw\"")
  end

  it "reports but does not apply mode drift in check mode" do
    path = key_path("check-chmod.key")
    seed_key(path, {"size" => "2048"})
    File.chmod(path, 0o640)

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "mode" => "0600",
       "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.info(path).permissions.value.must_equal(0o640)
  end

  it "fails for a directory destination with load_file_if_exists wording" do
    dir = PluginSpecHelper.tmp_path("adir")
    Dir.mkdir_p(dir)
    result = PluginSpecHelper.run("openssl_privatekey", {"path" => dir, "size" => "1024"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Error while loading #{dir} - [Errno 21] Is a directory: '#{dir}'")
  end

  it "fails with the invalid symbolic mode result shape" do
    path = key_path("bad-mode.key")
    seed_key(path, {"size" => "2048"})

    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "mode" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: bogus")
    result["path"].as_s.must_equal(path)
    result["state"].as_s.must_equal("file")
  end

  it "treats an empty passphrase as a mismatch and a null passphrase as absent" do
    path = key_path("null-pass.key")
    seed_key(path, {"size" => "2048"})
    File.chmod(path, 0o600)

    empty = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => "", "regenerate" => "fail"})
    empty["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(empty["msg"].as_s, "Unable to read the key.")).must_equal(true)

    null_pass = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "passphrase" => Krikri::NONE_SENTINEL,
       "regenerate" => "fail"})
    falsey?(null_pass["failed"]?.try(&.as_bool)).must_equal(true)
    null_pass["changed"].as_bool.must_equal(false)
  end

  it "generates DSA keys and reports DSA diff public facts" do
    path = key_path("dsa.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "DSA", "size" => "1024"})

    result["changed"].as_bool.must_equal(true)
    result["type"].as_s.must_equal("DSA")
    result["size"].as_i.must_equal(1024)
    after = result["diff"].as_h["after"].as_h
    after["type"].as_s.must_equal("DSA")
    after["public_data"].as_h.keys.must_equal(%w[size p q g y])

    rerun = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "type" => "DSA", "size" => "1024"})
    rerun["changed"].as_bool.must_equal(false)
  end

  it "reports an absent key in a missing directory with name" do
    path = PluginSpecHelper.tmp_path("missing-absent-dir", "x.key")
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "state" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "The directory #{File.dirname(path)} does not exist or the file is not a directory")
    result["name"].as_s.must_equal(File.dirname(path))
  end

  it "fails an unresolvable owner lookup in check mode on an existing file" do
    path = key_path("check-bad-owner.key")
    seed_key(path, {"size" => "2048"})
    result = PluginSpecHelper.run("openssl_privatekey",
      {"path" => path, "size" => "2048", "owner" => "no_such_user_xyz",
       "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user no_such_user_xyz")
    result["path"].as_s.must_equal(path)
  end

  it "fails with write_file's unwritable-directory message" do
    skip "root ignores the 0555 directory this spec needs" if PluginSpecHelper.running_as_root?

    dir = key_path("unwritable-dir")
    Dir.mkdir_p(dir)
    path = File.join(dir, "key.pem")
    File.chmod(dir, 0o555)
    begin
      result = PluginSpecHelper.run("openssl_privatekey", {"path" => path, "type" => "Ed25519"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Error while writing result: The destination directory '#{dir}' is not writable by the current user.")
      File.exists?(path).must_equal(false)
    ensure
      File.chmod(dir, 0o755)
    end
  end
end
