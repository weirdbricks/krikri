require "../minitest_helper"
require "base64"
require "file_utils"

# Issue #2548 (kpg-playbook discovery: rpm_key divergent in 8.9% of cases,
# "review krikri's rpm_key handling"). The plugin's armor decoder and
# packet walk had been written to the *shape* of ansible's rpm_key.py,
# not to the framing rules librpm's pgpParsePkts and LibRPM.identify_keys
# actually enforce, so a key file ansible refuses could import here and
# vice versa. Every rule pinned below was verified live against
# ansible-core 2.21.6 on Rocky Linux 10 / rpm 4.19.1 (the module's own
# open() + pgpParsePkts + identify_keys path), by running the same
# playbook under real ansible and under krikri-playbook in a real-rpm
# container.
#
# The module needs librpm, which this Debian spec host does not have, so
# these specs drive the plugin binary directly with fake rpm/rpmkeys on
# its PATH (the same shims rpm_key_param_coverage_test.cr uses) and a
# real armored ed25519 key.
RPM_KEY_ARMOR_FRAMING_FPR   = "41181A27E667271BB157DB0E3676DFDA9FA1A1AC"
RPM_KEY_ARMOR_FRAMING_ARMOR = <<-KEY
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaxt1XRYJKwYBBAHaRw8BAQdAGfsflxkkXo6hgXTtI8aJ6uNlb9FH7lrdS4QT
Fm43Xbq0GVByb2JlIDxwcm9iZUBleGFtcGxlLmNvbT6IkAQTFgoAOBYhBEEYGifm
ZycbsVfbDjZ239qfoaGsBQJrG3VdAhsjBQsJCAcCBhUKCQgLAgQWAgMBAh4BAheA
AAoJEDZ239qfoaGseTkA/ixUv9RbrDeQE4mrQUoVLGYwk9kyy2gdVQ3stxhnHtnR
AQCxy7xBuLCCNWuw/TAmdDvG4rYEbQymc/I6Olj8FuDnCg==
=wyWz
-----END PGP PUBLIC KEY BLOCK-----
KEY

# Fake rpm/rpmkeys that answer `--version` (rpm4 path) and succeed every
# import/erase, logging the argv; `-q gpg-pubkey` reports no installed
# keys. Distinct helper names from the sibling spec (one minitest binary).
def with_armor_framing_shims(&)
  bin_dir = PluginSpecHelper.tmp_path("rpm-armor-shim-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(bin_dir)
  File.write(File.join(bin_dir, "rpm"), <<-'SH')
#!/bin/sh
if [ "$1" = "--version" ]; then echo "RPM version 4.19.1"; exit 0; fi
if [ "$1" = "-q" ]; then exit 1; fi
printf '%s\n' "$*" >> "${KRIKRI_ARMOR_RPM_LOG:?}"
exit 0
SH
  File.write(File.join(bin_dir, "rpmkeys"), "#!/bin/sh\nexit 0\n")
  File.chmod(File.join(bin_dir, "rpm"), 0o755)
  File.chmod(File.join(bin_dir, "rpmkeys"), 0o755)
  log = PluginSpecHelper.tmp_path("rpm-armor-log-#{Random::Secure.hex(4)}")
  previous_path = ENV["PATH"]?
  previous_log = ENV["KRIKRI_ARMOR_RPM_LOG"]?
  ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
  ENV["KRIKRI_ARMOR_RPM_LOG"] = log
  begin
    yield log
  ensure
    previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
    previous_log ? (ENV["KRIKRI_ARMOR_RPM_LOG"] = previous_log) : ENV.delete("KRIKRI_ARMOR_RPM_LOG")
    FileUtils.rm_r(bin_dir)
  end
end

def with_armor_key_file(content : String, &)
  path = PluginSpecHelper.tmp_path("rpm-armor-key-#{Random::Secure.hex(4)}")
  File.write(path, content)
  begin
    yield path
  ensure
    File.delete(path) if File.exists?(path)
  end
end

# Runs one key file through the plugin and returns the parsed result.
def armor_framing_run(content : String) : JSON::Any
  with_armor_framing_shims do
    with_armor_key_file(content) do |key_path|
      return PluginSpecHelper.run("rpm_key", {"key" => key_path, "state" => "present"})
    end
  end
end

# The key's base64 body lines (CRC excluded), for re-framing in a case.
def armor_framing_body : Array(String)
  RPM_KEY_ARMOR_FRAMING_ARMOR.split("\n\n", 2)[1].split("\n-----END", 2)[0]
    .split('\n').reject(&.empty?).reject(&.starts_with?('='))
end

def armor_framing_b64(raw : Bytes) : String
  b64 = Base64.strict_encode(raw)
  (0...b64.size).step(by: 64).map { |i| b64[i, 64] }.join('\n')
end

describe "rpm_key armor framing (issue #2548)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "requires the END marker to name the same armor type as BEGIN" do
    # A key server that serves a MESSAGE block under a PUBLIC KEY BLOCK end
    # marker (and the reverse) is refused by librpm, where the old decoder
    # stopped at any "-----END PGP " (live-verified: real fails with the
    # module-crash brief).
    mismatched = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("-----END PGP PUBLIC KEY BLOCK-----", "-----END PGP MESSAGE-----")
    armor_framing_run(mismatched)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
    missing = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("\n-----END PGP PUBLIC KEY BLOCK-----", "")
    armor_framing_run(missing)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
  end

  it "accepts the five armor types librpm knows and refuses the others" do
    # librpm's pgpParsePkts accepts PUBLIC KEY BLOCK, MESSAGE, PRIVATE KEY
    # BLOCK, SIGNATURE and ARMORED FILE; "SIGNED MESSAGE" (and anything
    # else) is a parse failure. Every accepted type reaches `rpm --import`
    # here, so the shim reports changed.
    %w[MESSAGE SIGNATURE ARMORED\ FILE PRIVATE\ KEY\ BLOCK].each do |type|
      framed = RPM_KEY_ARMOR_FRAMING_ARMOR
        .sub("-----BEGIN PGP PUBLIC KEY BLOCK-----", "-----BEGIN PGP #{type}-----")
        .sub("-----END PGP PUBLIC KEY BLOCK-----", "-----END PGP #{type}-----")
      result = armor_framing_run(framed)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, "#{type}: #{result}")
      result["changed"].as_bool.must_equal(true)
    end
    signed = RPM_KEY_ARMOR_FRAMING_ARMOR
      .sub("-----BEGIN PGP PUBLIC KEY BLOCK-----", "-----BEGIN PGP SIGNED MESSAGE-----")
      .sub("-----END PGP PUBLIC KEY BLOCK-----", "-----END PGP SIGNED MESSAGE-----")
    armor_framing_run(signed)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
  end

  it "treats the marker dash runs as cosmetic" do
    # Any dash count, including none, on either marker parses (live-verified
    # 0..7); a space inside the marker, a lowercased marker or a marker
    # glued to preceding text does not.
    [0, 1, 7].each do |dashes|
      framed = RPM_KEY_ARMOR_FRAMING_ARMOR
        .sub("-----BEGIN", "#{"-" * dashes}BEGIN")
        .sub("-----END", "#{"-" * dashes}END")
      falsey?(armor_framing_run(framed)["failed"]?.try(&.as_bool)).must_equal(true, "dashes=#{dashes}")
    end
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("-----BEGIN PGP PUBLIC KEY BLOCK-----", "---- BEGIN PGP PUBLIC KEY BLOCK-----"))["failed"].as_bool.must_equal(true)
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("BEGIN PGP PUBLIC KEY BLOCK", "begin pgp public key block"))["failed"].as_bool.must_equal(true)
    armor_framing_run("junk" + RPM_KEY_ARMOR_FRAMING_ARMOR)["failed"].as_bool.must_equal(true)
  end

  it "needs the blank line that ends the armor headers" do
    # "Version: ..." lines are headers only before the blank line; without
    # that blank line (or with a colon line inside the body) librpm's
    # base64 reader hits a non-base64 byte and the parse fails.
    body = armor_framing_body.join('\n')
    no_blank = "-----BEGIN PGP PUBLIC KEY BLOCK-----\nVersion: test\n#{body}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(no_blank)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
    header_ok = "-----BEGIN PGP PUBLIC KEY BLOCK-----\nVersion: test\n\n#{body}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(header_ok)["changed"].as_bool.must_equal(true)
    colon_body = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{armor_framing_body.first}\nComment: injected\n#{armor_framing_body[1..].join('\n')}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(colon_body)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
  end

  it "ignores interior whitespace and blank lines in the base64 body" do
    # librpm's base64 reader drops spaces and tabs anywhere in a body line
    # (live-verified), where the old decoder failed the whole parse.
    spaced = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("mDMEaxt1", "mDME axt1")
    armor_framing_run(spaced)["changed"].as_bool.must_equal(true)
    tabbed = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("mDMEaxt1", "mDME\taxt1")
    armor_framing_run(tabbed)["changed"].as_bool.must_equal(true)
    blank = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("mDMEaxt1", "\nmDMEaxt1")
    armor_framing_run(blank)["changed"].as_bool.must_equal(true)
    unpadded = RPM_KEY_ARMOR_FRAMING_ARMOR.sub("DnCg==\n", "DnCg\n")
    armor_framing_run(unpadded)["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
  end

  it "accepts a CRLF-framed armor block" do
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.gsub('\n', "\r\n"))["changed"].as_bool.must_equal(true)
  end

  it "only accepts a CRC line of exactly '=' plus four characters, and never verifies it" do
    # "=AAAA" is a wrong checksum but a well-formed line (accepted), a
    # short or long '=' line is a parse failure, a CRC spelled without its
    # '=' is just body data (decodes to extra bytes after the key, so the
    # import still succeeds here).
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("=wyWz", "=AAAA"))["changed"].as_bool.must_equal(true)
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("=wyWz", "=wy"))["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("=wyWz", "=wyWzAA"))["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
    armor_framing_run(RPM_KEY_ARMOR_FRAMING_ARMOR.sub("=wyWz", "wyWz"))["changed"].as_bool.must_equal(true)
  end

  it "keeps the whole decoded buffer and never clamps it to packet lengths" do
    # identify_keys walks every decoded byte: a valid key followed by a
    # truncated packet still imports (the trailing packet computes no
    # fingerprint), while a truncated FIRST packet yields no key id at all.
    with_trailing = IO::Memory.new
    with_trailing.write(Base64.decode(armor_framing_body.join))
    with_trailing.write("garbage".to_slice)
    trailing = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{armor_framing_b64(with_trailing.to_slice)}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(trailing)["changed"].as_bool.must_equal(true)
    truncated = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{Base64.strict_encode("garbage")}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(truncated)["msg"].as_s.must_equal("Failed to get keyid")
  end

  it "crashes like librpm on a key packet with no version byte" do
    # A zero-length key packet at the end of the buffer reads version None,
    # and librpm's f"Unhandled key version {version:#04x}" dies formatting
    # it - Python's TypeError text is the module-crash brief.
    zero = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{Base64.strict_encode(Bytes[0xc6, 0x00])}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(zero)["msg"].as_s.must_equal("Task failed: Module failed: unsupported format string passed to NoneType.__format__")
  end

  it "reads the version byte past a declared length that overruns the buffer" do
    # A five-octet length of 0xffffffff is not clamped: the packet is
    # recorded, the version read is the byte after its six-byte header.
    huge_raw = IO::Memory.new
    huge_raw.write(Bytes[0xc6, 0xff, 0xff, 0xff, 0xff, 0xff])
    huge_raw.write("garbage".to_slice)
    huge = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{armor_framing_b64(huge_raw.to_slice)}\n-----END PGP PUBLIC KEY BLOCK-----\n"
    armor_framing_run(huge)["msg"].as_s.must_equal("Task failed: Module failed: Unhandled key version 0x67")
  end
end
