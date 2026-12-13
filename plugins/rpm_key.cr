#!/usr/bin/env crystal

require "json"
require "http/status"
require "socket"
require "uri"
require "base64"
require "digest/sha1"
require "digest/sha256"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/fetch_url_failure"
require "../src/krikri/plugin_helpers/socket_connect"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # Rpm_key plugin - imports/removes a GPG key into the target's RPM
  # database via `rpm --import`/`rpm --erase` (or `rpmkeys --delete` on
  # rpm 6+). Compatible with Ansible's ansible.builtin.rpm_key module.
  # Control flow mirrors ansible-core 2.21.6's rpm_key.py branch for
  # branch: get_bin_path('rpm') then get_bin_path('rpmkeys') before
  # anything else, fingerprint param normalized into a set, librpm
  # loaded (here: the packet parser below, which needs no librpm),
  # key resolved as URL -> bare key ID -> existing file (anything else
  # "Not a valid key <key>"), installed keys enumerated from
  # `rpm -q gpg-pubkey --qf "%{description}"`, then the present/absent
  # branches.
  #
  # The old implementation shelled out to `gpg --with-colons` to derive
  # key IDs/fingerprints and enumerated installed keys via the
  # `%{version}` short-ID field. Both diverged: gpg parses binary key
  # material ansible's module rejects (its open(..., 'r') decode path),
  # short-ID-only enumeration cannot tell a subkey apart from its
  # primary (ansible's is_key_imported matches a supplied ID against
  # EVERY installed key's full keyid tail and fingerprint, and rpm 6
  # deletion needs each matching key's own fingerprint), and the
  # ~/.gnupg side effect of a bare gpg call needed a throwaway homedir
  # workaround. This plugin instead ports LibRPM's packet walk
  # (identify_keys/_parse_packet_header, pgpParsePkts' ASCII-armor
  # decode included) so key material is read in-process exactly where
  # librpm reads it module-side, no gpg binary involved at all.
  class RpmKeyPlugin < BasePlugin
    # ansible.builtin.rpm_key's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.rpm_key). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[validate_certs]
    end

    # One installed key packet (primary or subkey) from
    # `rpm -q gpg-pubkey --qf "%{description}"` armor: the 16-hex key ID
    # (last 16 of a v4 fingerprint, first 16 of a v6 one) and the full
    # fingerprint, both uppercase - LibRPM.identify_keys' output shape.
    record InstalledKey, keyid : String, fingerprint : String

    # One key packet from a key file / installed description: the 16-hex
    # key ID and the full fingerprint, both uppercase.
    record KeyPacket, keyid : String, fingerprint : String

    # The outcome of resolving `key:` module-side.
    enum Resolution
      Url
      BareKeyId
      File
      Invalid
    end

    # The failure get_keyid stashed when it returned nil.
    property keyid_failure : PluginResult? = nil

    def execute : PluginResult
      validate_bool_params!

      # AnsibleModule validates `state` choices before the module body
      # runs (argument_spec choices=['absent', 'present']): a value
      # outside the set fails with this wording whatever the case - the
      # old plugin downcased, so `state: Present` imported the key where
      # ansible fails the task (live-verified vs ansible-playbook
      # 2.21.6: "value of state must be one of: absent, present, got:
      # Present"). The argspec validator does not reach plugins, so the
      # check lives here, before the missing-key check as in setup.
      state = @params["state"]? || "present"
      unless state == "absent" || state == "present"
        # argspec_validator.cr's choices wording (same shape ansible
        # prints) - duplicated here because plugins run past it.
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state}")
      end

      key = @params["key"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: key") unless key

      # `key` is `type: str`, so a YAML integer reaches real Python as
      # str(int) - bare digits. An integer too wide for Int64 arrives here
      # BIGINT_SENTINEL_PREFIX-marked, and its digits are what the module's
      # is_keyid test sees: `key: 0xdeadbeefcafeb00d` is the int
      # 16045690984503095309, whose leading "16045690" is hex, so Ansible
      # resolves it as a key ID (live-verified: state=absent exits ok with
      # changed=False, never "Not a valid key").
      key = Krikri.bigint_digits(key) || key

      check_mode = true?(@params["_ansible_check_mode"]?)

      # RpmKey.__init__ resolves BOTH binaries before anything touches
      # the key, in this order: get_bin_path('rpm', True) then
      # get_bin_path('rpmkeys', True). The old plugin checked only rpm,
      # so a host with rpm but no rpmkeys (rpm < 4.14 ships no rpmkeys
      # binary) proceeded where ansible fails with
      # 'Failed to find required executable "rpmkeys" ...' - and the
      # rpmkeys precondition fires even before a garbage `key:` is
      # judged (live-verified on a Rocky 9 container, ansible 2.21.6:
      # renaming /usr/bin/rpmkeys away makes an otherwise-invalid key
      # report the rpmkeys failure, not "Not a valid key").
      unless remote_exec("command -v rpm >/dev/null 2>&1")[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("rpm"))
      end
      unless remote_exec("command -v rpmkeys >/dev/null 2>&1")[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("rpmkeys"))
      end

      # fingerprint: normalized the way RpmKey.__init__ does -
      # set(f.replace(' ', '').upper() for f in fingerprint), where the
      # argument_spec's list typing already turned a scalar into a
      # one-element list (and a comma string into several elements).
      fingerprints = parse_list_param(@params["fingerprint"]?).map { |fingerprint| fingerprint.gsub(" ", "").upcase }.uniq!

      resolve_and_run(key, state, fingerprints, check_mode)
    end

    private def resolve_and_run(key : String, state : String, fingerprints : Array(String), check_mode : Bool) : PluginResult
      resolution = if key.includes?("://")
                     Resolution::Url
                   elsif bare_keyid?(key)
                     Resolution::BareKeyId
                   elsif File.file?(key)
                     Resolution::File
                   else
                     Resolution::Invalid
                   end

      return PluginResult.new(changed: false, failed: true, msg: "Not a valid key #{key}") if resolution.invalid?

      # RpmKey.__init__ resolves a `key:` URL to a downloaded temp file
      # BEFORE it branches on state, so state=absent derives the key ID
      # from the fetched key exactly as state=present does - and a fetch
      # failure or a non-public-key body fails the task identically in
      # both states (issue #1438's shape). Yields the target-side path
      # of the key material.
      with_key_material(key, resolution) do |keyfile|
        # getkeyid(keyfile) for the URL/file resolutions; the bare-ID
        # resolution carries the user's own string. normalize_keyid:
        # strip, uppercase, drop a leading 0x - INTERNAL spaces are NOT
        # removed here (is_keyid matched on the space-stripped string,
        # but the ID that flows on keeps them: a `key: "dead beef"`
        # normalizes to "DEAD BEEF" and then matches nothing).
        raw_keyid = if resolution.bare_key_id?
                      key
                    else
                      kid = get_keyid(keyfile)
                      unless kid
                        failure = keyid_failure
                        return failure if failure
                        return PluginResult.new(changed: false, failed: true, msg: "Failed to get keyid")
                      end
                      kid
                    end
        keyid = normalize_keyid(raw_keyid)

        installed = installed_keys
        imported = key_imported?(keyid, installed)

        if state == "present"
          present_result(keyfile, resolution, fingerprints, check_mode, imported)
        else
          absent_result(keyid, installed, check_mode, imported)
        end
      end
    end

    # state=present, in ansible's order: already-imported exits
    # unchanged BEFORE the fingerprint check (live-verified: an
    # installed key with a wrong fingerprint: still exits
    # changed=False); a bare ID that is not installed cannot be
    # imported from nothing; then the fingerprint subset check;
    # then `rpm --import` (skipped in check mode, still changed).
    private def present_result(keyfile : String, resolution : Resolution, fingerprints : Array(String), check_mode : Bool, imported : Bool) : PluginResult
      return PluginResult.new(changed: false, failed: false, key_order: %w[changed]) if imported

      # "When importing a key, a valid file must be given".
      if resolution.bare_key_id?
        return PluginResult.new(changed: false, failed: true, msg: "When importing a key, a valid file must be given")
      end

      if failure = fingerprint_failure(keyfile, fingerprints)
        return failure
      end

      unless check_mode
        result = remote_exec("rpm --import #{shell_single_quote(keyfile)}")
        return PluginResult.new(changed: false, failed: true, msg: result[:stderr]) unless result[:exit_code] == 0
      end

      PluginResult.new(changed: true, failed: false, key_order: %w[changed])
    end

    # state=absent: not imported exits unchanged; imported drops the
    # key (drop_key itself honors check mode - reports changed
    # without erasing, issue #1508's shape).
    private def absent_result(keyid : String, installed : Array(InstalledKey), check_mode : Bool, imported : Bool) : PluginResult
      return PluginResult.new(changed: false, failed: false, key_order: %w[changed]) unless imported

      drop_key(keyid, installed, check_mode)
    end

    # The fingerprint subset check's failure, or nil when every
    # supplied fingerprint is in the key material. `if not
    # fingerprints.issubset(keyfile_fingerprints)` - EVERY supplied
    # fingerprint must be present, not any one of them. The old
    # plugin accepted a match on any one, so a list mixing the key's
    # real fingerprint with a wrong one imported where ansible fails
    # with "The specified fingerprint, ..., does not match any key
    # fingerprints ..." (live-verified on Rocky 9 / ansible 2.21.6).
    private def fingerprint_failure(keyfile : String, fingerprints : Array(String)) : PluginResult?
      return nil if fingerprints.empty?

      keyfile_fingerprints, fp_error = get_fingerprints(keyfile)
      return PluginResult.new(changed: false, failed: true, msg: fp_error) if fp_error

      missing = fingerprints.reject { |wanted| keyfile_fingerprints.includes?(wanted) }
      return nil if missing.empty?

      PluginResult.new(changed: false, failed: true,
        msg: "The specified fingerprint, '#{python_set_repr(fingerprints)}', does not match any key fingerprints in '#{python_set_repr(keyfile_fingerprints, frozenset: true)}'")
    end

    # RpmKey#is_keyid's own regex, `(0x)?[0-9a-f]{8}` matched (not
    # full-matched) against the space-stripped key: 8+ leading hex chars
    # are enough, trailing junk and all, so `deadbeefXYZ` is still a key ID
    # to Ansible while a shorter `67` is not.
    private def bare_keyid?(key : String) : Bool
      stripped = key.strip.gsub(" ", "")
      stripped.matches?(/\A(?:0[xX])?[0-9a-fA-F]{8}/)
    end

    private def normalize_keyid(keyid : String) : String
      ret = keyid.strip.upcase
      ret = ret[2..] if ret.starts_with?("0x") || ret.starts_with?("0X")
      ret
    end

    # ----------------------------------------------------------------
    # Target-side key material (LibRPM port)
    # ----------------------------------------------------------------

    # Result of reading+parsing one key file the way
    # LibRPM.get_key_ids_from_armor(identify_keys(open(keyfile,'r').read()))
    # would: the (keyid, fingerprint) pairs, or the exact result the
    # task must fail with - a module-crash brief for the LibRPM
    # exceptions and the decode error, a fail_json msg for the
    # empty-result case.
    record ParseOutcome, packets : Array(KeyPacket), failure : PluginResult?

    private def crash_outcome(detail : String) : ParseOutcome
      ParseOutcome.new([] of KeyPacket, PluginResult.module_crash(detail))
    end

    private def identify_keys_in_file(path : String) : ParseOutcome
      text = read_key_text(path)
      case text
      when String
        identify_keys(text)
      when PluginResult
        ParseOutcome.new([] of KeyPacket, text)
      else
        crash_outcome("Unable to parse PGP key armor")
      end
    end

    # Reads *path*'s bytes module-side and decodes them UTF-8 the way
    # Python's open(keyfile, 'r') does - the first undecodable byte
    # raises UnicodeDecodeError at that exact position, which ansible
    # surfaces as a module-crash brief ('utf-8' codec can't decode byte
    # 0x98 in position 0: invalid start byte - live-verified on a binary
    # key export, Rocky 9 / ansible 2.21.6).
    private def read_key_text(path : String) : String | PluginResult
      bytes = begin
        File.read(path).to_slice
      rescue ex : File::Error
        return PluginResult.module_crash(python_io_error_msg(path, ex))
      end
      unless String.new(bytes).valid_encoding?
        return PluginResult.module_crash(python_decode_error(bytes))
      end
      String.new(bytes)
    end

    # Python's str(OSError) for open(keyfile, 'r') failures: ansible
    # surfaces it verbatim inside the module-crash brief.
    private def python_io_error_msg(path : String, ex : Exception) : String
      errno_name = ex.class.name
      detail = case errno_name
               when "File::AccessDeniedError", "File::PermissionError"
                 "[Errno 13] Permission denied: '#{path}'"
               when "File::NotFoundError"
                 "[Errno 2] No such file or directory: '#{path}'"
               else
                 "#{ex.message}: '#{path}'"
               end
      detail
    end

    # Python's UnicodeDecodeError str() for the first undecodable byte
    # of *bytes*: "'utf-8' codec can't decode byte 0xXX in position N:
    # <reason>", the reason following CPython's utf-8 decoder.
    private def python_decode_error(bytes : Bytes) : String
      i = 0
      while i < bytes.size
        b = bytes[i]
        if b < 0x80
          i += 1
          next
        end
        if b >= 0xC2 && b <= 0xDF
          len = 2
        elsif b >= 0xE0 && b <= 0xEF
          len = 3
        elsif b >= 0xF0 && b <= 0xF4
          len = 4
        else
          return "'utf-8' codec can't decode byte #{hex_byte(b)} in position #{i}: invalid start byte"
        end
        if i + len > bytes.size
          return "'utf-8' codec can't decode byte #{hex_byte(b)} in position #{i}: unexpected end of data"
        end
        if invalid_continuation_second?(bytes, i, b, len)
          return "'utf-8' codec can't decode byte #{hex_byte(b)} in position #{i}: invalid continuation byte"
        end
        (2...len).each do |j|
          unless (bytes[i + j] & 0xC0) == 0x80
            return "'utf-8' codec can't decode byte #{hex_byte(bytes[i + j])} in position #{i + j}: invalid continuation byte"
          end
        end
        i += len
      end
      "'utf-8' codec can't decode byte 0x00 in position 0: invalid start byte"
    end

    # Overlong / surrogate / out-of-range lead-second-byte checks,
    # worded as CPython words them (invalid continuation byte at the
    # lead byte's position).
    private def invalid_continuation_second?(bytes : Bytes, i : Int32, b : UInt8, len : Int32) : Bool
      second = bytes[i + 1]
      # (lead byte, sequence length) -> the tightest legal second byte CPython accepts.
      bounds = {0xE0_u8 => {3, 0xA0_u8}, 0xED_u8 => {3, 0x9F_u8}, 0xF0_u8 => {4, 0x90_u8}, 0xF4_u8 => {4, 0x8F_u8}}
      if bound = bounds[b]?
        bound_len, bound_byte = bound
        violates = bound_len == len && ((b == 0xED_u8 || b == 0xF4_u8) ? second > bound_byte : second < bound_byte)
        return true if violates
      end
      (second & 0xC0_u8) != 0x80_u8
    end

    private def hex_byte(b : UInt8) : String
      "0x#{b.to_s(16).rjust(2, '0')}"
    end

    # LibRPM.identify_keys over one armor text: pgpParsePkts decode,
    # packet walk, per-packet fingerprint. Unparseable armor and an
    # unknown key version RAISE in librpm's port - module-crash briefs
    # here; zero key packets is an empty success (getkeyid's
    # fail_json("Failed to get keyid") / getfingerprints' twin).
    #
    # The per-packet branch is librpm's own, quirks included (every rule
    # here was live-verified against rpm 4.19's librpm through
    # ansible-core 2.21.6 on a Rocky 10 host):
    #  * a fingerprint that cannot be computed - the declared body runs
    #    past the decoded buffer, or the version byte is not the one the
    #    branch expects - appends NOTHING and moves on, it does not fail
    #    the parse (a truncated packet stream reports "Failed to get
    #    keyid", a truncated TRAILING packet still imports the key);
    #  * a key packet shorter than its own version byte (a zero-length
    #    body at the end of the buffer) reads version None, and librpm's
    #    f"Unhandled key version {version:#04x}" then dies formatting
    #    None - Python's own TypeError text, which ansible surfaces as
    #    the module-crash brief below;
    #  * any other version byte is librpm's own "Unhandled key version".
    private def identify_keys(armor : String) : ParseOutcome
      bytes = decode_armor(armor)
      return crash_outcome("Unable to parse PGP key armor") unless bytes

      result = [] of KeyPacket
      find_key_packets(bytes).each do |(body_off, body_len)|
        version = body_off < bytes.size ? bytes[body_off.to_i].to_i : nil
        case version
        when 4
          if fp = v4_fingerprint(bytes, body_off, body_len)
            result << KeyPacket.new(fp[-16..], fp)
          end
        when 6
          if fp = v6_fingerprint(bytes, body_off, body_len)
            result << KeyPacket.new(fp[0, 16], fp)
          end
        when nil
          # librpm's f-string on None: NoneType has no __format__.
          return crash_outcome(NONE_VERSION_CRASH)
        else
          return crash_outcome("Unhandled key version #{format_version(version)}")
        end
      end
      ParseOutcome.new(result, nil)
    end

    # Python's TypeError text for f"{None:#04x}" (see identify_keys).
    NONE_VERSION_CRASH = "unsupported format string passed to NoneType.__format__"

    # LibRPM raises f"Unhandled key version {version:#04x}" - lowercase
    # hex, zero-padded to 2 (0x03, 0x0a...).
    private def format_version(version : Int) : String
      "0x#{version.to_s(16).rjust(2, '0')}"
    end

    # The BEGIN line of a PGP armor block, as pgpParsePkts matches it: it
    # must START a line (leading blanks are tolerated), be uppercase, and
    # name one of the five types librpm knows - "SIGNED MESSAGE", "PUBLIC
    # KEY", "PKCS7" and everything else outside this list are refused
    # (live-verified). The surrounding dash runs are cosmetic to librpm
    # (any count, including none, parses - live-verified 0 through 7); a
    # lowercased marker, a space inside it, a marker glued to preceding
    # text with no newline before it, or junk after it are refused.
    ARMOR_TYPES    = ["PUBLIC KEY BLOCK", "MESSAGE", "PRIVATE KEY BLOCK", "SIGNATURE", "ARMORED FILE"]
    ARMOR_BEGIN_RE = /\A[ \t]*-*BEGIN PGP ([A-Z0-9 ]+)-*\z/
    # The END line: same dash tolerance, and everything after the marker
    # is ignored (live-verified: "-----END PGP PUBLIC KEY BLOCK----- x"
    # parses). The type must match the BEGIN line's, case included.
    ARMOR_END_RE = /\A[ \t]*-*END PGP ([A-Z0-9 ]+)/

    # pgpParsePkts' CRC-24 line: '=' plus exactly four characters. The
    # checksum is never verified (a wrong one parses fine); a short,
    # long or missing '=' line does not (live-verified).
    ARMOR_CRC_RE = /\A=[A-Za-z0-9+\/]{4}\z/

    # pgpParsePkts' ASCII-armor decode, ported to the framing rules
    # librpm actually enforces (each live-verified; the old decoder
    # failed several of them, which is issue #2548's divergence):
    #  * the block is closed by an END marker of the SAME armor type -
    #    "-----BEGIN PGP MESSAGE----- ... -----END PGP PUBLIC KEY BLOCK-----"
    #    does not parse, and a missing END never does;
    #  * armor headers ("Version: ...") are only recognized BEFORE the
    #    blank line that ends them; a header line with no blank line
    #    after it, or a header-looking line inside the body, is a parse
    #    failure (it is not base64);
    #  * body lines may carry interior spaces/tabs (the decoder ignores
    #    them) and blank lines are skipped, but the assembled body must
    #    be 4-character-aligned, correctly padded base64 - unpadded or
    #    otherwise malformed bodies fail;
    #  * a CRC line closes a well-formed body; END must still follow.
    # Everything after END is ignored. The returned buffer is the WHOLE
    # decoded body: pgpParsePkts never truncates it to the packet
    # lengths the walker reads out of it (live-verified: a declared body
    # longer than the buffer still yields the full buffer).
    private def decode_armor(text : String) : Bytes?
      lines = text.split('\n')
      found = find_armor_begin(lines)
      return nil unless found
      begin_idx, armor_type = found
      idx = begin_idx + 1
      # Armor headers, then the blank line that ends them.
      while idx < lines.size && lines[idx].includes?(':')
        idx += 1
      end
      return nil unless idx < lines.size && lines[idx].strip.empty?
      body = armor_body(lines, idx + 1, armor_type)
      return nil unless body
      decode_armor_quanta(body)
    end

    # The first BEGIN marker's line index and armor type, or nil when the
    # marker names a type librpm does not know.
    private def find_armor_begin(lines : Array(String)) : {Int32, String}?
      lines.each_with_index do |line, i|
        match = line.rstrip.match(ARMOR_BEGIN_RE) || next
        return nil unless ARMOR_TYPES.includes?(match[1])
        return {i, match[1]}
      end
      nil
    end

    # The block's base64 body with interior blanks and blank lines
    # removed, or nil when no END of the same type closes the block (or a
    # CRC line is malformed). Nothing after the END marker is body.
    private def armor_body(lines : Array(String), start : Int32, armor_type : String) : String?
      body = IO::Memory.new
      crc_seen = false
      idx = start
      while idx < lines.size
        line = lines[idx].strip
        idx += 1
        next if line.empty?
        if (end_match = line.match(ARMOR_END_RE)) && end_match[1] == armor_type
          return body.to_s
        end
        if line.starts_with?('=')
          return nil unless line.matches?(ARMOR_CRC_RE)
          crc_seen = true
          next
        end
        next if crc_seen
        body << line.delete { |char| char == ' ' || char == '\t' || char == '\r' }
      end
      nil
    end

    # Base64 decode quantum by quantum, the way librpm's reader does:
    # padding ends a quantum, so data after an earlier pad decodes as the
    # next quantum instead of failing. Every quantum must be four base64
    # characters with at most two '=' at the end.
    private def decode_armor_quanta(b64 : String) : Bytes?
      return nil if b64.empty? || b64.size % 4 != 0
      decoded = IO::Memory.new
      idx = 0
      while idx < b64.size
        quantum = b64[idx, 4]
        return nil unless quantum.matches?(/\A[A-Za-z0-9+\/]{2}(?:[A-Za-z0-9+\/]{2}|[A-Za-z0-9+\/]=|==)\z/)
        begin
          decoded.write(Base64.decode(quantum))
        rescue
          return nil
        end
        idx += 4
      end
      decoded.to_slice
    end

    # LibRPM._find_key_packets: walks the decoded buffer collecting tags
    # 6 (PUBLIC_KEY) and 14 (PUBLIC_SUBKEY) as (body_offset,
    # body_length) pairs. An unparseable header ENDS the walk - librpm
    # breaks out of the loop, it does not fail the parse - and a
    # declared body length is never clamped against the buffer: the
    # packet is still collected and the next offset lands past the end,
    # ending the loop (live-verified: a truncated body reports "Failed
    # to get keyid", never "Unable to parse PGP key armor"). Lengths and
    # offsets are Int64 because a five-octet length can be any 32-bit
    # value and librpm's Python adds them without wrapping.
    private def find_key_packets(bytes : Bytes) : Array({Int64, Int64})
      result = [] of {Int64, Int64}
      offset = 0_i64
      while offset < bytes.size
        parsed = parse_packet_header(bytes, offset)
        break unless parsed
        tag, body_len, header_len = parsed
        result << {offset + header_len, body_len} if tag == 6 || tag == 14
        offset += header_len.to_i64 + body_len
      end
      result
    end

    # _parse_packet_header: (tag, body_length, header_length) or nil for
    # a header librpm cannot parse (a partial-body length, an
    # indeterminate-length old-format packet, a truncated header).
    private def parse_packet_header(bytes : Bytes, offset : Int64) : {Int32, Int64, Int32}?
      return nil if offset >= bytes.size
      tag_byte = bytes[offset.to_i]
      if (tag_byte & 0x40) != 0
        new_format_header(bytes, offset)
      else
        old_format_header(bytes, offset)
      end
    end

    private def new_format_header(bytes : Bytes, offset : Int64) : {Int32, Int64, Int32}?
      tag = (bytes[offset.to_i] & 0x3f).to_i
      offset += 1
      return nil if offset >= bytes.size
      first = bytes[offset.to_i]
      return {tag, first.to_i64, 2} if first < 192
      if first < 224
        return nil if offset + 1 >= bytes.size
        return {tag, (first.to_i64 - 192) * 256 + bytes[(offset + 1).to_i].to_i64 + 192, 3}
      end
      # 224..254 are partial body lengths, which librpm refuses.
      return nil unless first == 255
      return nil if offset + 4 >= bytes.size
      length = (bytes[(offset + 1).to_i].to_i64 << 24) | (bytes[(offset + 2).to_i].to_i64 << 16) |
               (bytes[(offset + 3).to_i].to_i64 << 8) | bytes[(offset + 4).to_i].to_i64
      {tag, length, 6}
    end

    private def old_format_header(bytes : Bytes, offset : Int64) : {Int32, Int64, Int32}?
      tag_byte = bytes[offset.to_i]
      tag = ((tag_byte >> 2) & 0x0f).to_i
      length_type = (tag_byte & 0x03).to_i
      # Indeterminate length (length type 3) is refused, ending the walk.
      return nil if length_type == 3
      width = 1 << length_type
      return nil if offset + width >= bytes.size
      length = 0_i64
      (1..width).each { |i| length = (length << 8) | bytes[(offset + i).to_i].to_i64 }
      {tag, length, 1 + width}
    end

    # _compute_v4_fingerprint: SHA-1(0x99 || 2-byte body length || body),
    # RFC 4880 - nil where librpm returns None (body past the buffer, a
    # body whose first byte is not 0x04).
    private def v4_fingerprint(bytes : Bytes, body_off : Int64, body_len : Int64) : String?
      return nil if body_len < 0 || body_off + body_len > bytes.size
      return nil unless bytes[body_off.to_i]? == 0x04
      data = IO::Memory.new
      data.write_byte(0x99_u8)
      data.write_byte(((body_len >> 8) & 0xff).to_u8)
      data.write_byte((body_len & 0xff).to_u8)
      data.write(bytes[body_off.to_i, body_len.to_i])
      Digest::SHA1.hexdigest(data.to_slice).upcase
    end

    # _compute_v6_fingerprint: SHA-256(0x9B || 4-byte body length ||
    # body), RFC 9580 - same None conditions as v4.
    private def v6_fingerprint(bytes : Bytes, body_off : Int64, body_len : Int64) : String?
      return nil if body_len < 0 || body_off + body_len > bytes.size
      return nil unless bytes[body_off.to_i]? == 0x06
      data = IO::Memory.new
      data.write_byte(0x9B_u8)
      ((24).downto(0).step(8)).each { |shift| data.write_byte(((body_len >> shift) & 0xff).to_u8) }
      data.write(bytes[body_off.to_i, body_len.to_i])
      Digest::SHA256.hexdigest(data.to_slice).upcase
    end

    # getkeyid: first key's ID, with ansible's two failure shapes -
    # module-crash brief for the LibRPM exceptions and the decode
    # error, fail_json("Failed to get keyid") when the armor parses to
    # zero key packets.
    private def get_keyid(keyfile : String) : String?
      outcome = identify_keys_in_file(keyfile)
      if failure = outcome.failure
        @keyid_failure = failure
        return nil
      end
      if outcome.packets.empty?
        @keyid_failure = PluginResult.new(changed: false, failed: true, msg: "Failed to get keyid")
        return nil
      end
      outcome.packets.first.keyid
    end

    # getfingerprints: frozenset of every key packet's fingerprint, or
    # the same failure shapes (fail_json "Failed to get fingerprint"
    # when empty - unreachable after a successful getkeyid on the same
    # file, kept for parity).
    private def get_fingerprints(keyfile : String) : {Array(String), String?}
      outcome = identify_keys_in_file(keyfile)
      if failure = outcome.failure
        # Module crashes and fail_jsons both surface as that msg.
        return {[] of String, failure.msg}
      end
      if outcome.packets.empty?
        return {[] of String, "Failed to get fingerprint"}
      end
      {outcome.packets.map(&.fingerprint), nil}
    end

    # ----------------------------------------------------------------
    # Installed keys (get_installed_keys / is_key_imported)
    # ----------------------------------------------------------------

    # `rpm -q gpg-pubkey` failing (rc != 0) means no key is installed -
    # an empty list, NOT an error (ansible returns [] there). Otherwise
    # every %{description} armor block is parsed with the same
    # identify_keys walk, subkeys included - the old plugin's
    # `%{version}` enumeration only ever saw each primary's short ID, so
    # a subkey ID (or a full fingerprint) given as `key:` never matched
    # an installed key. A block librpm cannot parse raises in ansible;
    # an installed garbage block cannot exist in a real rpmdb, so here
    # it simply contributes no keys.
    private def installed_keys : Array(InstalledKey)
      result = remote_exec("rpm -q gpg-pubkey")
      return [] of InstalledKey unless result[:exit_code] == 0

      described = remote_exec(%(rpm -q gpg-pubkey --qf '%{description}'))
      return [] of InstalledKey unless described[:exit_code] == 0

      keys = [] of InstalledKey
      split_key_blocks(described[:stdout]).each do |armor|
        outcome = identify_keys(armor)
        outcome.packets.each do |pkt|
          keys << InstalledKey.new(pkt.keyid, pkt.fingerprint)
        end
      end
      keys
    rescue
      [] of InstalledKey
    end

    # get_installed_keys' block splitter: BEGIN..END PUBLIC KEY BLOCK
    # spans, each rejoined with '\n'.
    private def split_key_blocks(stdout : String) : Array(String)
      blocks = [] of String
      current = nil.as(Array(String)?)
      stdout.each_line do |line|
        stripped = line.strip
        if stripped == "-----BEGIN PGP PUBLIC KEY BLOCK-----"
          current = [line]
        elsif stripped == "-----END PGP PUBLIC KEY BLOCK-----"
          if cur = current
            cur << line
            blocks << cur.join("\n")
          end
          current = nil
        elsif cur = current
          cur << line
        end
      end
      blocks
    end

    # is_key_imported: the (normalized) supplied keyid - of ANY length -
    # matches the tail of an installed key's full 16-hex keyid, or an
    # installed key's full fingerprint. The old plugin only ever
    # compared the last 8 hex chars (the %{version} short ID), so a
    # full fingerprint given as `key:` for deletion, or a 12-char ID,
    # never matched a key that was installed.
    private def key_imported?(keyid : String, installed : Array(InstalledKey)) : Bool
      len = keyid.size
      return true if len > 0 && installed.any? { |k| len <= k.keyid.size && k.keyid[-len..] == keyid }
      installed.any? { |k| k.fingerprint == keyid }
    end

    # ----------------------------------------------------------------
    # drop_key (rpm 4 / rpm 6)
    # ----------------------------------------------------------------

    private def drop_key(keyid : String, installed : Array(InstalledKey), check_mode : Bool) : PluginResult
      return PluginResult.new(changed: true, failed: false, key_order: %w[changed]) if check_mode

      if rpm6?
        drop_key_rpm6(keyid, installed)
      else
        drop_key_rpm4(keyid, installed)
      end
    end

    # LibRPM.using_librpm6: the RPMVERSION librpm was built against,
    # compared with LooseVersion >= '6.0.0'. `rpm --version` reports
    # the same library's version ("RPM version 4.16.1.3") on every
    # rpm/rpmkeys split; a capture that does not parse reads as < 6
    # (the old path), never as a failure - LooseVersion('') < '6.0.0'
    # is the same fallthrough.
    private def rpm6? : Bool
      if cached = @rpm6
        return cached
      end
      result = remote_exec("rpm --version")
      match = result[:stdout].match(/(\d+)\.(\d+)(?:\.(\d+))?/)
      @rpm6 = !!(match && match[1].to_i >= 6)
    end

    # _drop_key_rpm6: collect the fingerprint of every installed key
    # whose keyid tail (or full fingerprint) matches; exactly one ->
    # `rpmkeys --delete <fingerprint>`; none or several -> ansible's two
    # fail_json wordings. (The none case is unreachable through
    # drop_key - is_key_imported already matched - but a key installed
    # between the two enumerations could still land here.)
    private def drop_key_rpm6(keyid : String, installed : Array(InstalledKey)) : PluginResult
      len = keyid.size
      fingerprints = [] of String
      installed.each do |k|
        if len > 0 && len <= k.keyid.size && k.keyid[-len..] == keyid
          fingerprints << k.fingerprint
        elsif k.fingerprint == keyid
          fingerprints << k.fingerprint
        end
      end

      if fingerprints.empty?
        PluginResult.new(changed: false, failed: true, msg: "Supplied key ID #{keyid} is not installed.")
      elsif fingerprints.size == 1
        result = remote_exec("rpmkeys --delete #{Shell.quote_arg(fingerprints[0])}")
        return PluginResult.new(changed: false, failed: true, msg: result[:stderr]) unless result[:exit_code] == 0
        PluginResult.new(changed: true, failed: false, key_order: %w[changed])
      else
        PluginResult.new(changed: false, failed: true, msg: "Supplied key ID #{keyid} matches more than one fingerprint. Try using the fingerprint instead.")
      end
    end

    # _drop_key_rpm4: a full-fingerprint `key:` resolves to that key's
    # 16-hex ID first, then `rpm --erase --allmatches gpg-pubkey-<last8>`.
    private def drop_key_rpm4(keyid : String, installed : Array(InstalledKey)) : PluginResult
      resolved = keyid
      installed.each do |k|
        if k.fingerprint == keyid
          resolved = k.keyid
          break
        end
      end
      result = remote_exec("rpm --erase --allmatches gpg-pubkey-#{Shell.quote_arg(resolved[-8..].downcase)}")
      return PluginResult.new(changed: false, failed: true, msg: result[:stderr]) unless result[:exit_code] == 0
      PluginResult.new(changed: true, failed: false, key_order: %w[changed])
    end

    # ----------------------------------------------------------------
    # URL fetching (fetch_key)
    # ----------------------------------------------------------------

    # RpmKey.__init__ resolves a `key:` URL to a downloaded temp file
    # BEFORE it branches on state, so state=absent derives the key ID
    # from the fetched key exactly as state=present does (issue #1438).
    # Yields the target-side path of the key material; a fetch failure
    # or a non-public-key body becomes the task's failed result.
    private def with_key_material(key : String, resolution : Resolution, & : String -> PluginResult) : PluginResult
      return yield key unless resolution.url?

      # File.tempfile (unguessable name + O_EXCL + 0600), not
      # Random.rand: the old guessable name let a local user plant a
      # symlink that curl -o then wrote through as root. (Ansible's own
      # mkstemp name is what the RPM_KEY_TMP tester mask expects on the
      # ansible side; the krikri-side name is masked too.)
      tmp = File.tempfile(".krikri-playbook-rpm-key-", nil)
      tmp_path = tmp.path
      tmp.close
      begin
        if error = download_key(key, tmp_path)
          return PluginResult.new(changed: false, failed: true, msg: error)
        end
        # is_pubkey gate (fetch_key): the fetched bytes must contain a
        # PUBLIC KEY BLOCK armor span. A 200 with any other body -
        # an HTML error page, a binary .gpg export - fails here with
        # "Not a public key: <masked url>" where the old plugin went on
        # to parse it (live-verified: a binary key over http fails
        # exactly this way in ansible 2.21.6).
        unless pubkey_body?(tmp_path)
          return PluginResult.new(changed: false, failed: true, msg: "Not a public key: #{mask_url(key)}")
        end
        yield tmp_path
      ensure
        remote_exec("rm -f #{Shell.quote_arg(tmp_path)}")
      end
    end

    # is_pubkey: `re.match(".*?(-----BEGIN PGP PUBLIC KEY BLOCK-----.*?
    # -----END PGP PUBLIC KEY BLOCK-----).*", string, DOTALL)` over the
    # fetched bytes decoded utf-8/surrogateescape. A body that is not
    # even decodable still cannot match (its non-ASCII bytes are all
    # high bytes, never the ASCII armor markers), so a byte scan for
    # the two markers is the same predicate.
    private def pubkey_body?(path : String) : Bool
      bytes = File.read(path)
      begin_idx = bytes.index("-----BEGIN PGP PUBLIC KEY BLOCK-----")
      return false unless begin_idx
      end_idx = bytes.index("-----END PGP PUBLIC KEY BLOCK-----", begin_idx)
      !end_idx.nil?
    rescue
      false
    end

    # mask_url (urls.py): a URL without credentials passes through
    # untouched; userinfo becomes **** (password) or ****@ (username
    # only). Every fetch-failure and not-a-public-key message carries
    # the MASKED url - the old plugin interpolated the raw `key:`, so a
    # credentialed key URL leaked its password into the transcript
    # (live-verified: "http://user:secret@host/nope" reports as
    # "http://****:****@host/nope" in ansible 2.21.6).
    private def mask_url(url : String) : String
      uri = URI.parse(url)
      username = uri.user
      return url unless username
      password = uri.password
      hostport = uri.host.to_s
      hostport += ":#{uri.port}" if uri.port
      masked_netloc = password ? "****:****@#{hostport}" : "****@#{hostport}"
      out = String.build do |io|
        io << uri.scheme << "://" << masked_netloc << uri.path
      end
      if query = uri.query
        out += "?#{query}" unless query.empty?
      end
      if fragment = uri.fragment
        out += "##{fragment}" unless fragment.empty?
      end
      out
    rescue URI::Error
      mask_url_fallback(url)
    end

    # mask_url's own fallback shape for an unparseable URL: replace the
    # userinfo span textually. (urlparse rarely raises; this only keeps
    # a credentialed-but-malformed key: from leaking.)
    private def mask_url_fallback(url : String) : String
      url.sub(/(\/\/)[^\/@]*@/, "\\1****@")
    end

    private def download_key(key : String, tmp_path : String) : String?
      insecure_flag = true?(@params["validate_certs"]?, default: true) ? "" : "--insecure "
      displayed = mask_url(key)
      result = remote_exec("curl --fail --silent --show-error --location #{PluginHelpers::FetchUrlFailure.curl_timeout_args} #{insecure_flag}-w '%{http_code} #{PluginHelpers::FetchUrlFailure::CURL_TIME_CONNECT_FIELD}' -o #{Shell.quote_arg(tmp_path)} #{shell_single_quote(key)}")
      write_out = PluginHelpers::FetchUrlFailure.parse_write_out(result[:stdout])
      code = write_out.code

      # fetch_url's `if info['status'] != 200` gate: ANY non-200 status
      # fails the fetch - a 201 Created or a 204 No Content carries the
      # key but still reports "failed to fetch key at <url> , error was:
      # OK (<N> bytes)" (info['msg'] for a 2xx is the OK-bytes text;
      # live-verified with a 201 against ansible 2.21.6). curl --fail
      # exits 0 for 2xx, so the body may be sitting in tmp_path while
      # the task must still fail. Content-Length is what fetch_url
      # counts ('unknown' when the header is absent - the byte count
      # of the body curl wrote is the same number when present).
      if code && code != 200 && code >= 200 && code < 300
        size = File.exists?(tmp_path) ? File.size(tmp_path) : 0
        return "failed to fetch key at #{displayed} , error was: OK (#{size} bytes)"
      end

      # A bare 3xx (no Location to follow) surfaces in urllib as
      # HTTPError too ("HTTP Error 301: Moved Permanently" -
      # live-verified); curl exits 0 with the (empty) body, so the -w
      # code is the only witness.
      if code && code >= 300 && code < 400
        return "failed to fetch key at #{displayed} , error was: HTTP Error #{code}: #{HTTP::Status.new(code).description}"
      end

      return nil if result[:exit_code] == 0

      curl_failure_msg(key, displayed, result, write_out)
    end

    # fetch_url's info['msg'] for a curl exit code, wrapped in
    # rpm_key's "failed to fetch key at <masked url> , error was: "
    # prefix - the branches the status gate above does not cover.
    private def curl_failure_msg(key : String, displayed : String, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), write_out : PluginHelpers::FetchUrlFailure::CurlWriteOut) : String
      code = write_out.code

      # Real rpm_key fetches through fetch_url, whose HTTPError's str() is
      # urllib's "HTTP Error <code>: <reason phrase>" - NOT curl's own stderr
      # text, which is what a bare `curl: (22) The requested URL returned
      # error: 404` gave this message. -w '%{http_code}' recovers codes curl
      # exits 22 for (the same trick apt_key.cr's url branch uses).
      if result[:exit_code] == 22 && code && code >= 400
        return "failed to fetch key at #{displayed} , error was: HTTP Error #{code}: #{HTTP::Status.new(code).description}"
      end

      # urlopen gives up after fetch_url's 10 seconds (see
      # FetchUrlFailure::TIMEOUT_SECONDS); curl does the same under --timeout
      # args and reports it as exit 28, whose message depends on whether the
      # transfer had connected - the URLError branch's "<urlopen error timed
      # out>" or the OSError branch's scheme-specific read timeout. Without
      # this bound a key server that answered at ~24s let krikri import the
      # key and run the rest of the role while real ansible had already
      # failed the task (issue #2375, deekayen.alremote).
      if msg = PluginHelpers::FetchUrlFailure.curl_timeout_info_msg(result[:exit_code], write_out.time_connect, url_scheme(key))
        return "failed to fetch key at #{displayed} , error was: #{msg}"
      end

      # Transport-level failures (unresolvable name, refused/unreachable
      # connect) are fetch_url's separate URLError branch, formatted as
      # "Request failed: <urlopen error ...>" with Python's str(OSError)
      # inside - not curl's stderr, whose wording varies by curl version
      # ("port 80: Connection refused" vs "after 0 ms: Could not connect to
      # server") and whose text never carries the errno itself
      # (alvistack.mitmproxy, issue #821). The plugin binary runs target-side,
      # the same place ansible's urllib runs, so the failed step is re-done
      # in-process to read the kernel's real errno; apt_key.cr's static map
      # is the fallback when the probe cannot reproduce the failure.
      if detail = urllib_failure_detail(result[:exit_code], key)
        return "failed to fetch key at #{displayed} , error was: Request failed: #{detail}"
      end

      # A TLS rejection (curl 60 - bad chain, expired cert, wrong name)
      # is fetch_url's URLError branch too: "[SSL: CERTIFICATE_VERIFY_FAILED]
      # certificate verify failed: <reason> (_ssl.c:<line>)>" - re-run
      # under the target's own python for the exact text (apt_key.cr's
      # approach, issue #1186), curl's reason line rebuilt into the same
      # shape when no python can be probed.
      if result[:exit_code] == 60
        if text = python_urlopen_error_text(key)
          return "failed to fetch key at #{displayed} , error was: Request failed: #{text}"
        end
        if reason = curl_ssl_problem_reason(result[:stderr])
          return "failed to fetch key at #{displayed} , error was: Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: #{reason} (_ssl.c:1147)>"
        end
      end

      # Connection reset / remote-close shapes (curl 56): fetch_url's
      # OSError branch reads "Connection failure: <str(ex)>" - a reset
      # peer is "[Errno 104] Connection reset by peer", a peer that
      # closed before any status line is http.client's
      # RemoteDisconnected text (FetchUrlFailure.info_msg's mapping).
      if result[:exit_code] == 56
        if msg = PluginHelpers::FetchUrlFailure.info_msg(Exception.new(result[:stderr]))
          return "failed to fetch key at #{displayed} , error was: #{msg}"
        end
      end

      "failed to fetch key at #{displayed} , error was: #{result[:stderr].strip}"
    end

    # The scheme of a `key:` URL, for the one timeout message that words
    # itself by it. curl's URL parser accepts more than URI.parse does, so a
    # URL curl fetched may still fail to parse here - and then only the
    # plaintext wording is lost.
    private def url_scheme(key : String) : String
      URI.parse(key).scheme.to_s
    rescue URI::Error
      ""
    end

    # Python's str() of the exception fetch_url's URLError branch stringifies,
    # for the curl exit codes that mean "the transport never got anywhere" -
    # nil for anything else, so the caller keeps curl's own stderr. The
    # returned text is the full urlopen-error segment including urllib's own
    # "<urlopen error ...>" wrapping (urlopen_dns_error_text ships it that
    # way). Exit 28 (a timeout) never reaches here: it is worded one branch
    # up, by FetchUrlFailure#curl_timeout_info_msg, which needs the scheme.
    private def urllib_failure_detail(exit_code : Int32, key : String) : String?
      return nil unless {6, 7}.includes?(exit_code)
      uri = URI.parse(key)
      host = uri.host
      return nil unless host
      port = uri.port || (uri.scheme == "https" ? 443 : 80)
      case exit_code
      when 6
        begin
          Socket::Addrinfo.resolve(host, port, Socket::Family::UNSPEC, Socket::Type::STREAM, Socket::Protocol::TCP)
          nil
        rescue ex : Socket::Addrinfo::Error
          PluginHelpers::SocketConnect.urlopen_dns_error_text(ex)
        rescue
          nil
        end
      else
        if errno = PluginHelpers::SocketConnect.probe_errno(host, port)
          "<urlopen error #{PluginHelpers::SocketConnect.python_error_text(errno)}>"
        else
          URLOPEN_FALLBACK_TEXT[exit_code]?
        end
      end
    end

    # The errno text apt_key.cr's url branch assumes for the same curl exit
    # codes - the fallback when the in-process probe cannot reproduce the
    # original failure (e.g. the port came back up between attempts).
    URLOPEN_FALLBACK_TEXT = {
      6 => "<urlopen error [Errno -2] Name or service not known>",
      7 => "<urlopen error [Errno 111] Connection refused>",
    }

    # Re-run the failed fetch under the target's own python and take
    # urllib's own str() verbatim (apt_key.cr's probe): the
    # (_ssl.c:<line>) suffix is a CPython build line no constant can
    # match everywhere.
    URLOPEN_PROBE_PROGRAM = <<-PYTHON
      import sys
      import urllib.request

      try:
          urllib.request.urlopen(sys.argv[1], timeout=30)
      except Exception as e:
          text = str(e)
          if text.startswith("<urlopen error "):
              sys.stdout.write(text)
              sys.exit(0)
      sys.exit(1)
      PYTHON

    private def python_urlopen_error_text(url : String) : String?
      wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(URLOPEN_PROBE_PROGRAM)}\"))"
      urlopen_probe_interpreters.each do |interpreter|
        result = remote_exec("#{interpreter} -c '#{wrapped}' #{shell_single_quote(url)}", timeout: 60)
        next unless result[:exit_code] == 0 || result[:exit_code] == 1
        text = result[:stdout].strip
        return text if text.starts_with?("<urlopen error ")
        return nil
      end
      nil
    end

    private def urlopen_probe_interpreters : Array(String)
      pinned = Krikri.interpreter_from_vars(@vars)
      (pinned ? [pinned] : [] of String) + Krikri::INTERPRETER_FALLBACK
    end

    # libcrypto's reason text out of curl's "(60) SSL certificate
    # problem: <reason>" line (apt_key.cr's helper).
    private def curl_ssl_problem_reason(stderr : String) : String?
      first = stderr.lines.first? || return nil
      first[/\Acurl: \(60\) SSL certificate problem: (.+)/, 1]?
    end

    # fingerprint: is a documented LIST param (Ansible's own
    # argument_spec types it as list) - a real YAML list arrives here as
    # a JSON-array-shaped string after task-param substitution, so parse
    # it with the same convention as unarchive.cr's parse_list_param:
    # JSON array first, then comma-split for a plain scalar (Ansible's check_type_list also accepts a comma-separated string
    # for backward compat). ONLY valid JSON - never a Python-repr repair
    # pass: a value that merely LOOKS like a container is a plain STRING
    # in ansible-core (live-verified vs ansible-playbook 2.19.11,
    # see apt.cr's parse_package_names); a whole-value `{{ list_var }}`
    # container arg arrives as the double-quoted JSON the wire
    # serialized it to (see substitute_task_params's whole-single-span
    # comment).
    private def parse_list_param(raw : String?) : Array(String)
      return [] of String unless raw
      if raw.starts_with?('[')
        (Array(String).from_json(raw) rescue nil).try { |parsed| return parsed }
      end
      raw.split(",").map(&.strip).reject(&.empty?)
    end

    # ansible interpolates both containers with %s, so the message carries each
    # one's own repr: `fingerprint:` reaches rpm_key.py as a plain set
    # (`{'A', 'B'}`) while getfingerprints returns the key material's
    # fingerprints as `frozenset(fingerprints)`, so that half keeps Python's
    # frozenset wrapper. Element order is hash-randomized upstream either way
    # (the RPM_KEY_FINGERPRINT_SET tester mask normalizes the key-material
    # half; the supplied half renders in supplied order here).
    private def python_set_repr(items : Array(String), frozenset : Bool = false) : String
      body = "{" + items.uniq.map { |item| "'#{item}'" }.join(", ") + "}"
      frozenset ? "frozenset(#{body})" : body
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::RpmKeyPlugin.new(config)
plugin.run
