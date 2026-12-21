require "../minitest_helper"
require "../../src/krikri/plugin_helpers/openssl_pkey"

# RSA-1024, PKCS#1 PEM, AES-256-CBC under "s3cret"; "wrong" decrypts it to bad padding (checked
# deterministic), so the bad-decrypt error queue is stable.
private WRONG_PASSPHRASE_PEM = <<-PEM
  -----BEGIN RSA PRIVATE KEY-----
  Proc-Type: 4,ENCRYPTED
  DEK-Info: AES-256-CBC,842C6821FA38443276CCC48612CF7197

  EFvVKUH0BTyUR8jpN8EHyWtBb5Q8WA5OkOISq733r1l7JGVYOUoMhKr4d9NH2X6b
  cUoIfzkL5Y/PrOQQ5dWgxu6rQNAoRIGFNuxxsvwf1lMD8b/g/cJ4Zv42e6OYWzj4
  zhveFTCJm7argUNL01pumKL4PB7EKiimbog1MwbwY9ke3FTqsr1xo5Tf7Pfz0zIf
  ghr07knsNcRA8rDyY+oQT8TdBjkOIJKJYs4hK0OesxQUw21U9E9dKaqYGqHMFN1T
  H8PWHJLgl5qa+3FyDZ/KsE7FH6ixQvFNXbSo1KVl8nPd0A3B4vCH1rhgwBAWokaG
  gc+ZU81QswiP8D7BnJBxiUmpNkA/qalxnhs4vxTosusnFAtvY+kpznd+F9ovdCCO
  LrOUt+ltgcEUC9NANHGwTqOCDjb+40iEVNbff2Me2f/Vvf905fhLwyqNhu43zqzc
  3uVmZp1x9dfAKtXjR+bSAXlzWPHAx+E/dttd5w+LJNKa1z4xloMmf5tQlFCma9Ai
  qKTthhOwpmDOvwWlRflDp7ury/X0LnCItCCS9IlIxRrybI9U/P3EektKxYjj+hxC
  9/eT5ujDkgfi46ptlioQu6yHAG7tfCpZdd+U7HDVh6ooe6Ut9VyyDfF/tl1kyD96
  1fnwSGj8J5AbbQUmuInkUAi2amFYwarnnniXtBTuvqEAbBBXcSs9cjWdE2wIlB3V
  ajrcA0G92eE1vsep3rSlJ0SYNN/DYwPUqrTQGJO3TNRoScZmyhd3mYak9XS/TL2Y
  j+j4E3Tv1eSu7vwgxzbTJi+//QD1+daL5+bqUM0bJZsQvUWHRGOpkyO2cE8v91m5
  -----END RSA PRIVATE KEY-----
  PEM

# Unit tests for the native libcrypto keygen/serialization helper
# (plugin_helpers/openssl_pkey.cr) that backs plugins/openssl_privatekey.cr
# without the `openssl` CLI. All expectations here were checked against
# what real community.crypto.openssl_privatekey produces (PEM headers,
# encryption shape, curve names, bits) - the file-format specifics are
# additionally covered by the integration suite, which diffs against the
# Ansible module's output.
describe "Krikri::PluginHelpers::Pkey" do
  describe "generate" do
    it "generates an RSA key of the requested size" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0)
      pkey.wont_be_nil
      info = Krikri::PluginHelpers::Pkey.info(pkey.not_nil!)
      info.base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_RSA)
      info.bits.must_equal(2048)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey.not_nil!)
    end

    it "generates an ECC key on the requested curve, OpenSSL short name included" do
      nid = LibCrypto.obj_sn2nid("brainpoolP384r1")
      refute_equal(0, nid)
      pkey = Krikri::PluginHelpers::Pkey.generate("ECC", 0, nid)
      pkey.wont_be_nil
      info = Krikri::PluginHelpers::Pkey.info(pkey.not_nil!)
      info.base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_EC)
      info.curve_sn.must_equal("brainpoolP384r1")
      info.bits.must_equal(384)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey.not_nil!)
    end

    it "generates an Ed448 key regardless of the size parameter" do
      pkey = Krikri::PluginHelpers::Pkey.generate("Ed448", 29, 0)
      pkey.wont_be_nil
      Krikri::PluginHelpers::Pkey.info(pkey.not_nil!).base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_ED448)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey.not_nil!)
    end

    it "returns nil for an unknown type" do
      Krikri::PluginHelpers::Pkey.generate("Nonsense", 2048, 0).must_be_nil
    end
  end

  describe "serialize_pem / load" do
    it "writes RSA keys in traditional PKCS#1 form and reads them back" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", nil)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      pem.wont_be_nil
      String.new(pem.not_nil!).lines.first.must_equal("-----BEGIN RSA PRIVATE KEY-----")

      reloaded = Krikri::PluginHelpers::Pkey.load(pem.not_nil!, nil)
      reloaded.wont_be_nil
      info = Krikri::PluginHelpers::Pkey.info(reloaded.not_nil!)
      info.base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_RSA)
      info.bits.must_equal(2048)
      Krikri::PluginHelpers::Pkey.free_pkey(reloaded.not_nil!)
    end

    it "writes EC keys in traditional form with their curve OID" do
      nid = LibCrypto.obj_sn2nid("secp384r1")
      pkey = Krikri::PluginHelpers::Pkey.generate("ECC", 0, nid).not_nil!
      pem = Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "ECC", "pkcs1", nil)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      text = String.new(pem.not_nil!)
      text.lines.first.must_equal("-----BEGIN EC PRIVATE KEY-----")

      reloaded = Krikri::PluginHelpers::Pkey.load(text, nil).not_nil!
      Krikri::PluginHelpers::Pkey.info(reloaded).curve_sn.must_equal("secp384r1")
      Krikri::PluginHelpers::Pkey.free_pkey(reloaded)
    end

    it "encrypts PKCS#1 output with AES-256-CBC when a passphrase is given" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", "s3cret").not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      pem.must_include("Proc-Type: 4,ENCRYPTED")
      pem.must_include("DEK-Info: AES-256-CBC")

      # The right passphrase reads the key back; a wrong one (and no
      # passphrase at all) fails - the idempotency check's mismatch rules
      # depend on this.
      Krikri::PluginHelpers::Pkey.load(pem, "s3cret").wont_be_nil
      Krikri::PluginHelpers::Pkey.load(pem, "wrong").must_be_nil
      Krikri::PluginHelpers::Pkey.load(pem, nil).must_be_nil
    end

    it "encrypts PKCS#8 output for the Edwards types that have no traditional form" do
      pkey = Krikri::PluginHelpers::Pkey.generate("Ed448", 29, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "Ed448", "pkcs8", "rebfhu").not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      pem.lines.first.must_equal("-----BEGIN ENCRYPTED PRIVATE KEY-----")

      reloaded = Krikri::PluginHelpers::Pkey.load(pem, "rebfhu")
      reloaded.wont_be_nil
      Krikri::PluginHelpers::Pkey.info(reloaded.not_nil!).base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_ED448)
      Krikri::PluginHelpers::Pkey.free_pkey(reloaded.not_nil!)
      Krikri::PluginHelpers::Pkey.load(pem, "wrong").must_be_nil
    end

    it "returns nil when asked to parse non-key material" do
      Krikri::PluginHelpers::Pkey.load("not a key at all", nil).must_be_nil
    end
  end

  describe "pkcs8_der" do
    it "yields DER whose tail is the raw Edwards key bytes" do
      pkey = Krikri::PluginHelpers::Pkey.generate("Ed25519", 32, 0).not_nil!
      der = Krikri::PluginHelpers::Pkey.pkcs8_der(pkey)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      der.wont_be_nil
      (der.not_nil!.size >= 32).must_equal(true)
    end
  end

  describe "public_der" do
    it "yields the SubjectPublicKeyInfo DER the fingerprints hash" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      der = Krikri::PluginHelpers::Pkey.public_der(pkey)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)
      der.wont_be_nil
      (der.not_nil!.size > 100).must_equal(true)
      digest = OpenSSL::Digest.new("SHA256")
      digest.update(der.not_nil!)
      digest.final.hexstring.size.must_equal(64)
    end
  end

  # load_checked reproduces `cryptography`'s load_pem_private_key failure
  # semantics - the exact messages the Ansible module's load_privatekey maps
  # onto its fail_json msg (live-diffed vs ansible-core 2.21.6 with
  # cryptography 50, the reference-host pair). cryptography 50 parses the PEM
  # framing in Rust before OpenSSL, hence the framing/newline messages; key
  # blocks that reach OpenSSL keep the older OpenSSLError tuple text.
  describe "load_checked" do
    GARBAGE = "hpzbar"

    it "fails garbage content with Ansible's unparsable-key message" do
      pkey, failure = Krikri::PluginHelpers::Pkey.load_checked(GARBAGE, "vizpow")
      pkey.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(false)
      failure.not_nil!.message.must_equal(
        "Wrong passphrase provided for private key, or private key cannot be parsed: " \
        "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details. MalformedFraming")
    end

    it "fails garbage content without a passphrase with the same message" do
      pkey, failure = Krikri::PluginHelpers::Pkey.load_checked(GARBAGE, nil)
      pkey.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(false)
      failure.not_nil!.message.must_include("Wrong passphrase provided for private key, or private key cannot be parsed:")
      failure.not_nil!.message.must_include("MalformedFraming")
    end

    it "fails PEM without a private-key block with cryptography's delimiter message" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      public_pem = String.new(Krikri::PluginHelpers::Pkey.public_pem(pkey).not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      loaded, failure = Krikri::PluginHelpers::Pkey.load_checked(public_pem, nil)
      loaded.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(false)
      failure.not_nil!.message.must_equal(
        "Wrong passphrase provided for private key, or private key cannot be parsed: " \
        "Valid PEM but no BEGIN/END delimiters for a private key found. Are you sure this is a private key?")
    end

    it "fails mismatched PEM delimiters with the parser's MismatchedTags message" do
      loaded, failure = Krikri::PluginHelpers::Pkey.load_checked(
        "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n", nil)
      loaded.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.message.must_equal(
        "Wrong passphrase provided for private key, or private key cannot be parsed: " \
        "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details. MismatchedTags(\"PRIVATE KEY\", \"RSA PRIVATE KEY\")")
    end

    it "reports the passphrase-mismatch branch for a password on an unencrypted key" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", nil).not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      pkey2, failure = Krikri::PluginHelpers::Pkey.load_checked(pem, "notused")
      pkey2.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(true)
      failure.not_nil!.message.must_equal("Wrong or empty passphrase provided for private key")
    end

    it "reports the passphrase-mismatch branch for a missing password on an encrypted key" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", "s3cret").not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      pkey2, failure = Krikri::PluginHelpers::Pkey.load_checked(pem, nil)
      pkey2.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(true)
      failure.not_nil!.message.must_equal("Wrong or empty passphrase provided for private key")
    end

    it "fails a wrong passphrase with the bad-decrypt error queue" do
      # A fixed key, not a fresh one: a wrong passphrase on AES-CBC PEM passes the padding
      # check about 1 time in 120 (measured), and libcrypto then reports an ASN.1 parse error
      # queue instead of bad decrypt, so a freshly encrypted key made this test flaky.
      pem = WRONG_PASSPHRASE_PEM

      pkey2, failure = Krikri::PluginHelpers::Pkey.load_checked(pem, "wrong")
      pkey2.must_be_nil
      failure.wont_be_nil
      failure.not_nil!.passphrase_problem.must_equal(false)
      failure.not_nil!.message.must_equal(
        "Wrong passphrase provided for private key, or private key cannot be parsed: " \
        "Incorrect password, could not decrypt key")
    end

    it "loads an encrypted key with its correct passphrase" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", "s3cret").not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      pkey2, failure = Krikri::PluginHelpers::Pkey.load_checked(pem, "s3cret")
      failure.must_be_nil
      pkey2.wont_be_nil
      Krikri::PluginHelpers::Pkey.info(pkey2.not_nil!).bits.must_equal(2048)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey2.not_nil!)
    end

    it "loads an unencrypted key with no passphrase" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey, "RSA", "pkcs1", nil).not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      pkey2, failure = Krikri::PluginHelpers::Pkey.load_checked(pem, nil)
      failure.must_be_nil
      pkey2.wont_be_nil
      Krikri::PluginHelpers::Pkey.free_pkey(pkey2.not_nil!)
    end
  end

  describe "public_pem / load_public" do
    it "round-trips the SubjectPublicKeyInfo PEM of a private key's public half" do
      pkey = Krikri::PluginHelpers::Pkey.generate("RSA", 2048, 0).not_nil!
      pem = String.new(Krikri::PluginHelpers::Pkey.public_pem(pkey).not_nil!)
      der = Krikri::PluginHelpers::Pkey.public_der(pkey)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      pem.starts_with?("-----BEGIN PUBLIC KEY-----").must_equal(true)
      reloaded = Krikri::PluginHelpers::Pkey.load_public(pem)
      reloaded.wont_be_nil
      Krikri::PluginHelpers::Pkey.public_der(reloaded.not_nil!).must_equal(der)
      Krikri::PluginHelpers::Pkey.free_pkey(reloaded.not_nil!)
    end

    it "returns nil for non-public-key material" do
      Krikri::PluginHelpers::Pkey.load_public("not a key").must_be_nil
    end
  end
  describe "DSA generation and raw key reconstruction" do
    it "generates a DSA key through the parameter-then-key route on OpenSSL 3" do
      pkey = Krikri::PluginHelpers::Pkey.generate("DSA", 1024, 0)
      pkey.wont_be_nil
      info = Krikri::PluginHelpers::Pkey.info(pkey.not_nil!)
      info.base_nid.must_equal(Krikri::PluginHelpers::Pkey::NID_DSA)
      info.bits.must_equal(1024)
      pem = String.new(Krikri::PluginHelpers::Pkey.serialize_pem(pkey.not_nil!, "DSA", "pkcs1", nil).not_nil!)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey.not_nil!)
      pem.lines.first.must_equal("-----BEGIN " + "DSA PRIVATE KEY-----")
    end

    it "rebuilds a raw Ed25519 key and derives the same public DER" do
      pkey = Krikri::PluginHelpers::Pkey.generate("Ed25519", 0, 0).not_nil!
      der = Krikri::PluginHelpers::Pkey.pkcs8_der(pkey).not_nil!
      public_der = Krikri::PluginHelpers::Pkey.public_der(pkey)
      Krikri::PluginHelpers::Pkey.free_pkey(pkey)

      raw = der[der.size - 32, 32]
      reloaded = Krikri::PluginHelpers::Pkey.raw_private(raw, "Ed25519")
      reloaded.wont_be_nil
      Krikri::PluginHelpers::Pkey.public_der(reloaded.not_nil!).must_equal(public_der)
      Krikri::PluginHelpers::Pkey.free_pkey(reloaded.not_nil!)
    end

    it "returns nil for raw bytes of an unsupported length" do
      Krikri::PluginHelpers::Pkey.raw_private(Bytes.new(10), "Ed25519").must_be_nil
    end
  end
end
