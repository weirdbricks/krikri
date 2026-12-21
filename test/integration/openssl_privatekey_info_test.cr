require "../minitest_helper"
require "file_utils"

# community.crypto.openssl_privatekey_info - read-only private key
# facts. Result shape matched against the Ansible module (community.crypto
# 3.1.1): can_load_key/can_parse_key always present, key_is_consistent
# nil unless checked, PEM public key, all-algorithm fingerprints of the
# DER SubjectPublicKeyInfo, type + public_data per key type.
# The classic suite pre-created a shared spec/tmp root in before_suite;
# every test now gets its own tmp_path subtree.
describe "openssl_privatekey_info plugin" do
  it "reports can_load_key/can_parse_key, the PEM public key, fingerprints and RSA facts" do
    path = PluginSpecHelper.tmp_path("rsa.key")
    `openssl genrsa -out #{path} 2048 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey_info", {"path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["can_load_key"].as_bool.must_equal(true)
    result["can_parse_key"].as_bool.must_equal(true)
    # key_is_consistent stays nil unless check_consistency: true - the
    # Ansible module leaves it None there too.
    result["key_is_consistent"].as_s?.must_be_nil
    result["type"].as_s.must_equal("RSA")
    result["public_key"].as_s.must_include("-----BEGIN PUBLIC KEY-----")
    public_data = result["public_data"].as_h
    public_data["size"].as_i.must_equal(2048)
    public_data["exponent"].as_i.must_equal(65537)
    # The modulus is wider than Int64 - a real wide integer, carried as
    # the BIGINT_SENTINEL_PREFIX-marked decimal string (its exact digits,
    # 617 for a 2048-bit key, unquoted by every renderer) rather than
    # truncated through a float.
    modulus = Krikri.bigint_digits(public_data["modulus"]).not_nil!
    modulus.size.must_equal(617)
    fingerprints = result["public_key_fingerprints"].as_h
    fingerprints["sha256"].as_s.must_match(/^(..:){31}..$/)
    fingerprints["md5"].as_s.must_match(/^(..:){15}..$/)
  end

  it "warns 'Cannot determine consistency' with key_is_consistent nil for check_consistency on an RSA key" do
    path = PluginSpecHelper.tmp_path("rsa-consistency.key")
    `openssl genrsa -out #{path} 2048 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "check_consistency" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # cryptography >= 42 dropped key._backend, so community.crypto cannot
    # run its RSA_check_key consistency check for RSA and warns instead
    # of returning a verdict (DSA/ECC/Ed25519/Ed448 sign-verify silently).
    result["key_is_consistent"].as_s?.must_be_nil
    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.size.must_equal(1)
    warnings[0].as_s.must_equal(
      "Cannot determine consistency for key of type " \
      "<class 'cryptography.hazmat.bindings._rust.openssl.rsa.RSAPrivateKey'>")
  end

  it "reports ECC facts: curve, exponent_size, decimal x/y coordinates" do
    path = PluginSpecHelper.tmp_path("ec.key")
    `openssl ecparam -genkey -name prime256v1 -out #{path} 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey_info", {"path" => path})

    result["type"].as_s.must_equal("ECC")
    public_data = result["public_data"].as_h
    # cryptography's curve.name, as the module reports it (live: secp256r1, not openssl's prime256v1)
    public_data["curve"].as_s.must_equal("secp256r1")
    public_data["exponent_size"].as_i.must_equal(256)
    # Both coordinates are 77-78 digit decimals for a 256-bit curve,
    # carried as marked wide integers (see the modulus note above).
    x = Krikri.bigint_digits(public_data["x"]).not_nil!
    y = Krikri.bigint_digits(public_data["y"]).not_nil!
    (x.size >= 70).must_equal(true)
    (x.size <= 80).must_equal(true)
    (y.size >= 70).must_equal(true)
    (y.size <= 80).must_equal(true)
  end

  it "fails with can_parse_key false for an unparseable key" do
    path = PluginSpecHelper.tmp_path("garbage.key")
    File.write(path, "this is not a key")

    result = PluginSpecHelper.run("openssl_privatekey_info", {"path" => path})

    result["failed"].as_bool.must_equal(true)
    result["can_load_key"].as_bool.must_equal(true)
    result["can_parse_key"].as_bool.must_equal(false)
  end

  it "fails for a missing file with can_load_key false" do
    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => PluginSpecHelper.tmp_path("nope.key")})

    result["failed"].as_bool.must_equal(true)
    result["can_load_key"].as_bool.must_equal(false)
    result["can_parse_key"].as_bool.must_equal(false)
  end

  it "decrypts a passphrase-protected key" do
    path = PluginSpecHelper.tmp_path("enc.key")
    `openssl genrsa -aes256 -passout pass:s3cret -out #{path} 2048 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "passphrase" => "s3cret"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["type"].as_s.must_equal("RSA")

    wrong = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "passphrase" => "wrong"})
    wrong["failed"].as_bool.must_equal(true)
    wrong["can_parse_key"].as_bool.must_equal(false)
  end
  it "reports DSA public p/q/g/y and private x facts" do
    path = PluginSpecHelper.tmp_path("dsa.key")
    `openssl dsaparam -genkey -out #{path} 1024 2>/dev/null`

    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "return_private_key_data" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["type"].as_s.must_equal("DSA")
    result["public_data"].as_h.keys.must_equal(%w[size p q g y])
    result["private_data"].as_h.keys.must_equal(%w[x])
  end

  it "checks consistency for DSA/ECC/Ed25519 and warns for X25519" do
    dsa_path = PluginSpecHelper.tmp_path("dsa-cons.key")
    `openssl dsaparam -genkey -out #{dsa_path} 1024 2>/dev/null`
    dsa = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => dsa_path, "check_consistency" => "true"})
    dsa["key_is_consistent"].as_bool.must_equal(true)

    ec_path = PluginSpecHelper.tmp_path("ec-cons.key")
    `openssl ecparam -genkey -name prime256v1 -out #{ec_path} 2>/dev/null`
    ec = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => ec_path, "check_consistency" => "true"})
    ec["key_is_consistent"].as_bool.must_equal(true)

    ed_path = PluginSpecHelper.tmp_path("ed-cons.key")
    `openssl genpkey -algorithm Ed25519 -out #{ed_path} 2>/dev/null`
    ed = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => ed_path, "check_consistency" => "true"})
    ed["key_is_consistent"].as_bool.must_equal(true)

    x_path = PluginSpecHelper.tmp_path("x-cons.key")
    `openssl genpkey -algorithm X25519 -out #{x_path} 2>/dev/null`
    x = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => x_path, "check_consistency" => "true"})
    x["key_is_consistent"].raw.must_be_nil
    x["warnings"].as_a.map(&.as_s).must_equal([
      "Cannot determine consistency for key of type " \
      "<class 'cryptography.hazmat.bindings._rust.openssl.x25519.X25519PrivateKey'>",
    ])
  end

  it "fails for a directory path with the module's read error and result flags" do
    dir = PluginSpecHelper.tmp_path("pki-dir")
    Dir.mkdir_p(dir)
    result = PluginSpecHelper.run("openssl_privatekey_info", {"path" => dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Error while reading private key file from disk: [Errno 21] Is a directory: '#{dir}'")
    result["can_load_key"].as_bool.must_equal(false)
    result["can_parse_key"].as_bool.must_equal(false)
    result["key_is_consistent"].raw.must_be_nil
  end

  it "reports the cryptography-50 parse error wording for garbage content" do
    result = PluginSpecHelper.run("openssl_privatekey_info", {"content" => "not a key"})

    result["failed"].as_bool.must_equal(true)
    result["can_load_key"].as_bool.must_equal(true)
    result["can_parse_key"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Wrong passphrase provided for private key, or private key cannot be parsed: " \
      "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details. MalformedFraming")
  end

  it "rejects an empty passphrase as a password mismatch" do
    path = PluginSpecHelper.tmp_path("plain-empty.key")
    `openssl genrsa -out #{path} 1024 2>/dev/null`
    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "passphrase" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Wrong or empty passphrase provided for private key")
    result["can_load_key"].as_bool.must_equal(true)
    result["can_parse_key"].as_bool.must_equal(false)
  end

  it "treats a null passphrase as no passphrase" do
    path = PluginSpecHelper.tmp_path("plain-null.key")
    `openssl genrsa -out #{path} 1024 2>/dev/null`
    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => path, "passphrase" => Krikri::NONE_SENTINEL})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["type"].as_s.must_equal("RSA")
  end

  it "reproduces the uncaught TypeError for a null path" do
    result = PluginSpecHelper.run("openssl_privatekey_info",
      {"path" => Krikri::NONE_SENTINEL})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: expected str, bytes or os.PathLike object, not NoneType")
    result["can_load_key"]?.must_be_nil
  end
end
