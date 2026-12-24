require "../minitest_helper"
require "file_utils"
require "base64"

# Parameter-coverage pass for the rpm_key plugin. rpm/dnf are NOT
# installed on the spec host (Debian-based), so - like
# dnf_param_coverage_spec - these specs pin the decision SHAPE only:
# a fake `rpm` answers -q/--version from env knobs and records
# --import/--erase argv, and the key file is a REAL armored ed25519
# key the plugin's packet parser reads in-process (the old gpg
# colon-dump shim is gone with the gpg shel-out it fed).
#
# Ansible.builtin.rpm_key's own argument_spec types fingerprint: as
# LIST, so after task-param substitution a real YAML list arrives at
# the plugin as a JSON-array-shaped STRING - the same wire-format
# situation unarchive.cr's parse_list_param documents. And the check
# is `fingerprints.issubset(keyfile_fingerprints)`: EVERY supplied
# fingerprint must be in the key material - a list mixing the real
# fingerprint with a wrong one FAILS (live-verified on Rocky 9 /
# ansible-core 2.21.6), where the old plugin accepted any match.
#
# The key below is a real generated ed25519 key (v4 fingerprint
# 41181A27...1A1AC, keyid 3676DFDA9FA1A1AC); the installed-keys shim
# serves its %{description} armor so is_key_imported sees exactly
# what librpm would enumerate.

RPM_KEY_FPR   = "41181A27E667271BB157DB0E3676DFDA9FA1A1AC"
RPM_KEY_KEYID = "3676DFDA9FA1A1AC"
RPM_KEY_ARMOR = <<-KEY
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaxt1XRYJKwYBBAHaRw8BAQdAGfsflxkkXo6hgXTtI8aJ6uNlb9FH7lrdS4QT
Fm43Xbq0GVByb2JlIDxwcm9iZUBleGFtcGxlLmNvbT6IkAQTFgoAOBYhBEEYGifm
ZycbsVfbDjZ239qfoaGsBQJrG3VdAhsjBQsJCAcCBhUKCQgLAgQWAgMBAh4BAheA
AAoJEDZ239qfoaGseTkA/ixUv9RbrDeQE4mrQUoVLGYwk9kyy2gdVQ3stxhnHtnR
AQCxy7xBuLCCNWuw/TAmdDvG4rYEbQymc/I6Olj8FuDnCg==
=wyWz
-----END PGP PUBLIC KEY BLOCK-----
KEY

# Fake `rpm`: `--version` reports RPM 4 (the rpm4 erase path) unless
# KRIKRI_FAKE_RPM_VERSION6 is set; `-q gpg-pubkey` exits 1 (no keys)
# unless KRIKRI_FAKE_RPM_INSTALLED is set, in which case the
# --qf %{description} query serves that literal armor text and the
# plain query exits 0; --import/--erase argv is appended to
# KRIKRI_FAKE_RPM_LOG. `rpmkeys` records --delete the same way.
RPM_KEY_RPM_SHIM = <<-'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then
  if [ -n "${KRIKRI_FAKE_RPM_VERSION6:-}" ]; then
    echo "RPM version 6.0.0"
  else
    echo "RPM version 4.16.1.3"
  fi
  exit 0
fi
if [ "$1" = "-q" ]; then
  if [ -z "${KRIKRI_FAKE_RPM_INSTALLED:-}" ]; then
    exit 1
  fi
  case "$*" in
    *description*) printf '%s' "$KRIKRI_FAKE_RPM_INSTALLED" ;;
    *) echo "gpg-pubkey-9fa1a1ac-65f2a100" ;;
  esac
  exit 0
fi
if [ "$1" = "--import" ] || [ "$1" = "--erase" ]; then
  printf '%s\n' "$*" >> "${KRIKRI_FAKE_RPM_LOG:?}"
  exit 0
fi
exit 1
SH

RPM_KEY_RPMKEYS_SHIM = <<-'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${KRIKRI_FAKE_RPMKEYS_LOG:?}"
exit 0
SH

# Installs fake `rpm`/`rpmkeys` at the front of PATH. The plugin's
# local remote_exec shells out via bash and inherits the spec
# process's environment.
def with_rpm_key_shims(installed : String? = nil, rpm6 : Bool = false, &)
  bin_dir = File.tempname("krikri-fake-rpmkey")
  Dir.mkdir_p(bin_dir)
  rpm = File.join(bin_dir, "rpm")
  File.write(rpm, RPM_KEY_RPM_SHIM)
  File.chmod(rpm, 0o755)
  rpmkeys = File.join(bin_dir, "rpmkeys")
  File.write(rpmkeys, RPM_KEY_RPMKEYS_SHIM)
  File.chmod(rpmkeys, 0o755)

  log = File.tempname("krikri-fake-rpmkey-log")
  rpmkeys_log = "#{log}.rpmkeys"
  previous_path = ENV["PATH"]?
  previous_log = ENV["KRIKRI_FAKE_RPM_LOG"]?
  previous_rpmkeys_log = ENV["KRIKRI_FAKE_RPMKEYS_LOG"]?
  previous_installed = ENV["KRIKRI_FAKE_RPM_INSTALLED"]?
  previous_v6 = ENV["KRIKRI_FAKE_RPM_VERSION6"]?
  ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
  ENV["KRIKRI_FAKE_RPM_LOG"] = log
  ENV["KRIKRI_FAKE_RPMKEYS_LOG"] = rpmkeys_log
  installed ? (ENV["KRIKRI_FAKE_RPM_INSTALLED"] = installed) : ENV.delete("KRIKRI_FAKE_RPM_INSTALLED")
  rpm6 ? (ENV["KRIKRI_FAKE_RPM_VERSION6"] = "1") : ENV.delete("KRIKRI_FAKE_RPM_VERSION6")
  begin
    yield log
  ensure
    previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
    previous_log ? (ENV["KRIKRI_FAKE_RPM_LOG"] = previous_log) : ENV.delete("KRIKRI_FAKE_RPM_LOG")
    previous_rpmkeys_log ? (ENV["KRIKRI_FAKE_RPMKEYS_LOG"] = previous_rpmkeys_log) : ENV.delete("KRIKRI_FAKE_RPMKEYS_LOG")
    previous_installed ? (ENV["KRIKRI_FAKE_RPM_INSTALLED"] = previous_installed) : ENV.delete("KRIKRI_FAKE_RPM_INSTALLED")
    previous_v6 ? (ENV["KRIKRI_FAKE_RPM_VERSION6"] = previous_v6) : ENV.delete("KRIKRI_FAKE_RPM_VERSION6")
    FileUtils.rm_r(bin_dir)
    File.delete(log) if File.exists?(log)
    File.delete(rpmkeys_log) if File.exists?(rpmkeys_log)
  end
end

def with_key_file(content : String = RPM_KEY_ARMOR, &)
  path = File.tempname("krikri-spec-rpm-key")
  File.write(path, content)
  begin
    yield path
  ensure
    File.delete(path) rescue nil
  end
end

describe "rpm_key plugin fingerprint param" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "accepts a JSON-array-shaped list (a real YAML list after task-param substitution)" do
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => %(["#{RPM_KEY_FPR}"]),
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        # Ansible 2.19.11 success exits carry no msg key (bare exit_json(changed=...),
        # key_order_sweep8): the borrowed "Key imported" msg was dropped.
        result["msg"]?.must_be_nil
      end
    end
  end

  it "keeps a Python-repr fingerprint list a plain string (never re-parsed into a list)" do
    # ansible-core's native typing requires a template's whole
    # parsed AST to be exactly one output node wrapping one expression,
    # so a value that merely LOOKS like a container - a literal
    # `"['<fp>']"` string, or a `{% if %}...{% else %}['<fp>']{% endif
    # %}` block's rendered output - is a plain STRING (live-verified vs
    # ansible-playbook 2.19.11 for the same bug class on apt's name:
    # Ansible comma-splits the repr-looking string and fails
    # looking the garbage names up). A whole-value `{{ list_var }}`
    # container arg arrives as double-quoted JSON (see
    # substitute_task_params's whole-single-span comment), so the
    # single-quote "repair" this spec used to assert was only ever
    # reachable for values that are strings in Ansible - here the
    # garbage fingerprint text then fails the match exactly like
    # Ansible's own comma-split would.
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "['#{RPM_KEY_FPR}']",
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include("does not match any key fingerprints")
      end
    end
  end

  it "accepts a comma-separated fingerprint string (Ansible's check_type_list backward compat)" do
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "#{RPM_KEY_FPR}",
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        # Ansible 2.19.11 success exits carry no msg key (bare exit_json(changed=...),
        # key_order_sweep8): the borrowed "Key imported" msg was dropped.
        result["msg"]?.must_be_nil
      end
    end
  end

  it "normalizes fingerprints with embedded spaces like Ansible" do
    spaced = RPM_KEY_FPR.scan(/.{4}/).map(&.[0]).join(" ")
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => spaced,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
      end
    end
  end

  it "treats an empty fingerprint string as the one empty fingerprint Ansible's check_type_list yields" do
    # Ansible's check_type_list splits "" into [""], and RpmKey keeps the
    # empty string in its fingerprint set, so the subset check fails with
    # that set's repr; it is not "no fingerprint given".
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "",
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "The specified fingerprint, '{''}', does not match any key fingerprints in 'frozenset({'#{RPM_KEY_FPR}'})'"
        )
      end
    end
  end

  it "fails and does not import when a JSON-array fingerprint list matches no key" do
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => %(["0000000000000000000000000000000000000000"]),
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include("does not match any key fingerprints")
        result["msg"].as_s.must_include("fingerprint, '{'0000000000000000000000000000000000000000'}', does not match any key fingerprints in 'frozenset({'")
        (!File.exists?(log) || File.read(log).empty?).must_equal(true)
      end
    end
  end

  it "fails when one of several supplied fingerprints matches nothing (issubset, not any)" do
    # Live-verified on Rocky 9 / ansible-core 2.21.6: the real
    # fingerprint plus a wrong one fails, where the old plugin's
    # "any supplied fingerprint matches" rule imported the key.
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => %(["#{RPM_KEY_FPR}","0000000000000000000000000000000000000000"]),
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include("does not match any key fingerprints")
        (!File.exists?(log) || File.read(log).empty?).must_equal(true)
      end
    end
  end

  it "renders the key material's fingerprints as a Python frozenset like ansible" do
    # rpm_key.py puts the `fingerprint:` param in a plain `set` but
    # getfingerprints returns `frozenset(fingerprints)`, and both reach the
    # message through %s - so only the key material's half carries the
    # frozenset wrapper (the round transcript in issue #2491 shows real
    # ansible printing exactly that wrapper on a Rocky host).
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "0000000000000000000000000000000000000000",
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "The specified fingerprint, '{'0000000000000000000000000000000000000000'}', " \
          "does not match any key fingerprints in 'frozenset({'#{RPM_KEY_FPR}'})'"
        )
      end
    end
  end

  # rpm_key declares supports_check_mode=True and import_key/drop_key skip
  # ONLY the rpm call itself: Ansible reports changed=True for the key it
  # would have imported and leaves the database untouched, so a second
  # --check pass is still "changed" (kpg rpm_key happy, issue #1508).
  it "reports changed in check mode without importing the key" do
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"                 => key_path,
          "_ansible_check_mode" => "True",
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        (!File.exists?(log) || File.read(log).empty?).must_equal(true)
      end
    end
  end

  it "reports changed in check mode for an installed key it would drop, without erasing it" do
    with_rpm_key_shims(installed: RPM_KEY_ARMOR) do |log|
      result = PluginSpecHelper.run("rpm_key", {
        "key"                 => RPM_KEY_KEYID,
        "state"               => "absent",
        "_ansible_check_mode" => "True",
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (!File.exists?(log) || File.read(log).empty?).must_equal(true)
    end
  end

  it "recognizes an already-imported key whatever fingerprint was asked for (live-verified order)" do
    # state=present checks is_key_imported BEFORE the fingerprint
    # subset check: an installed key with a wrong fingerprint: exits
    # changed=False (verified on Rocky 9 / ansible 2.21.6), it does
    # not fail the task.
    with_rpm_key_shims(installed: RPM_KEY_ARMOR) do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "0000000000000000000000000000000000000000",
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
      end
    end
  end

  it "refuses a state outside absent/present in setup wording (case-sensitive)" do
    with_rpm_key_shims do
      result = PluginSpecHelper.run("rpm_key", {
        "key"   => RPM_KEY_KEYID,
        "state" => "Present",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: Present")
    end
  end

  # A binary (non-armored) key export: open(keyfile, 'r').read() in
  # ansible raises UnicodeDecodeError on byte 0 - a module-crash brief,
  # where the old gpg shel-out happily parsed it (live-verified on
  # Rocky 9). The first byte 0x98 is the binary packet tag.
  it "crashes like ansible on a binary key file (utf-8 decode error)" do
    with_rpm_key_shims do
      with_key_file("\x98\x33\x04\x6bgarbage") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "Task failed: Module failed: 'utf-8' codec can't decode byte 0x98 in position 0: invalid start byte")
      end
    end
  end

  it "crashes like ansible on garbage armor (Unable to parse PGP key armor)" do
    with_rpm_key_shims do
      # '!!!' is not base64 at all: pgpParsePkts rejects the armor ->
      # LibRPM raises -> module-crash brief.
      with_key_file("-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n!!!not-base64!!!\n-----END PGP PUBLIC KEY BLOCK-----\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
      end
    end
  end

  it "reports Failed to get keyid for armor whose packets hold no key" do
    # Well-formed packet stream, no PUBLIC_KEY/SUBKEY tag (a lone
    # USER_ID packet, tag 13): identify_keys returns [], so
    # getkeyid's own fail_json("Failed to get keyid") fires - NOT the
    # crash brief. (A stream whose declared length overruns the buffer
    # IS the crash brief - oracle-verified; the walk must not
    # overrun-march past the end.)
    packet = IO::Memory.new
    packet.write_byte(0xCD_u8)
    packet.write_byte(0x05_u8)
    packet.write("hello".to_slice)
    b64 = Base64.strict_encode(packet.to_slice)
    with_rpm_key_shims do
      with_key_file("-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{b64}\n-----END PGP PUBLIC KEY BLOCK-----\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Failed to get keyid")
      end
    end
  end

  it "reports Failed to get keyid when a packet length overruns the buffer" do
    # "garbage" base64 (7 bytes): the first packet (new-format tag 0x27,
    # one-octet length 0x61) declares a body past the end. librpm's walk
    # records no key packet and never fails the parse, so getkeyid's own
    # fail_json fires - live-verified on Rocky 10 / rpm 4.19 /
    # ansible-core 2.21.6 with librpm's pgpParsePkts and through the
    # module (issue #2548: this case used to claim the crash brief).
    with_rpm_key_shims do
      with_key_file("-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nZ2FyYmFnZQ==\n-----END PGP PUBLIC KEY BLOCK-----\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Failed to get keyid")
      end
    end
  end

  it "reads the version byte of a packet whose declared length runs past the buffer" do
    # A five-octet length of 0xffffffff is not clamped by librpm: the
    # packet is recorded, the version read is the byte that follows the
    # six-byte header ('g' of "garbage"), and identify_keys raises its
    # own "Unhandled key version". Live-verified on Rocky 10 / rpm 4.19 /
    # ansible-core 2.21.6 (issue #2548; this case used to claim the
    # crash brief, and before that an Int32 length crashed the plugin
    # with "Arithmetic overflow").
    b64 = Base64.strict_encode("\xc6\xff\xff\xff\xff\xffgarbage")
    with_rpm_key_shims do
      with_key_file("-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{b64}\n-----END PGP PUBLIC KEY BLOCK-----\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Task failed: Module failed: Unhandled key version 0x67")
      end
    end
  end

  it "parses a two-octet-length packet header (UInt8 widening regression)" do
    # New-format tag 6 with a 0xC1 first length byte (two-octet length
    # 525): `(first - 192)` computed on the raw UInt8 wraps negative
    # and crashed the plugin ("Arithmetic overflow") - a Rocky
    # `rpm -q gpg-pubkey --qf %{description}` dump hits exactly this
    # header shape. A well-formed 525-byte v4 body parses and imports.
    body = Bytes.new(525)
    body[0] = 0x04_u8
    packet = IO::Memory.new
    packet.write_byte(0xC6_u8)
    packet.write_byte(0xC1_u8)
    packet.write_byte(0x4D_u8)
    packet.write(body)
    b64 = Base64.strict_encode(packet.to_slice)
    with_rpm_key_shims do
      with_key_file("-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n#{b64}\n-----END PGP PUBLIC KEY BLOCK-----\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
      end
    end
  end

  it "crashes like ansible on a plain-text file that is no armor at all" do
    with_rpm_key_shims do
      with_key_file("garbage no armor\n") do |key_path|
        result = PluginSpecHelper.run("rpm_key", {"key" => key_path})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Task failed: Module failed: Unable to parse PGP key armor")
      end
    end
  end

  it "erases an installed key given by full fingerprint (rpm4 path)" do
    # Ansible's is_key_imported matches a supplied fingerprint
    # against installed fingerprints; _drop_key_rpm4 then resolves it
    # to the short ID: gpg-pubkey-<last8 of keyid>.
    with_rpm_key_shims(installed: RPM_KEY_ARMOR) do |log|
      result = PluginSpecHelper.run("rpm_key", {
        "key"   => RPM_KEY_FPR,
        "state" => "absent",
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(log).must_include("--erase --allmatches gpg-pubkey-9fa1a1ac")
    end
  end

  it "deletes by fingerprint through rpmkeys on rpm 6" do
    with_rpm_key_shims(installed: RPM_KEY_ARMOR, rpm6: true) do |log|
      result = PluginSpecHelper.run("rpm_key", {
        "key"   => RPM_KEY_KEYID,
        "state" => "absent",
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read("#{log}.rpmkeys").must_include("--delete #{RPM_KEY_FPR}")
    end
  end
end
