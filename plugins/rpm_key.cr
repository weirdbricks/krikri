#!/usr/bin/env crystal

require "json"
require "http/status"
require "socket"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/fetch_url_failure"
require "../src/krikri/plugin_helpers/socket_connect"

module Krikri
  # Rpm_key plugin - imports/removes a GPG key into the target's RPM
  # database via `rpm --import`/`rpm --erase`. Compatible with Ansible's
  # ansible.builtin.rpm_key module (RHEL-family only - `dnf`/`yum` hosts,
  # verified against ansible-playbook on a Rocky Linux target).
  #
  # Real rpm_key.py parses PGP packets itself via ctypes bindings into
  # librpm to derive a key's ID/fingerprint from raw key material. This
  # shells out to `gpg --with-colons` for the same purpose instead
  # (matching apt_key.cr's own approach for the identical parsing
  # problem on the apt side) rather than reimplementing PGP packet
  # parsing in Crystal - the target already has gnupg2 (a `gpg-pubkey`
  # RPM database inherently implies RPM's own gpg tooling is present).
  #
  # Supported parameters:
  # - key: required. A URL, a path to a key file already on the TARGET
  #   (never fetched from the controller - matches Ansible, which
  #   only treats `key:` as a controller-relative path when it isn't a
  #   URL and isn't a bare key ID either, and even then still needs the
  #   file to exist on the target since fetch_url/open() both run
  #   module-side, i.e. target-side, in the real Python module), or a
  #   bare key ID (8-16 hex chars, `state: absent` only really needs
  #   this form since deleting doesn't need the actual key material).
  # - state: present (default) | absent
  # - fingerprint: one fingerprint or a list of them - if given, the
  #   fetched key's own fingerprint(s) must include at least one of
  #   these, or the task fails (a supply-chain integrity check).
  # - validate_certs: default true; false skips TLS verification for a
  #   `key:` URL.
  class RpmKeyPlugin < BasePlugin
    # ansible.builtin.rpm_key's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.rpm_key). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[validate_certs]
    end

    def execute : PluginResult
      validate_bool_params!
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

      state = @params["state"]?.try(&.downcase) || "present"

      # rpm_key declares supports_check_mode=True and only skips the rpm
      # mutation itself (import_key/drop_key test module.check_mode), still
      # reporting changed=True for the key it would have imported or
      # dropped - so a --check run against a host that lacks the key is
      # "changed" on every pass. krikri used to import the key for real in
      # check mode and then report unchanged on the second pass (kpg
      # rpm_key happy, issue #1508).
      check_mode = true?(@params["_ansible_check_mode"]?)

      # RpmKey.__init__: get_bin_path('rpm', True) before anything touches the key
      unless remote_exec("command -v rpm >/dev/null 2>&1")[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("rpm"))
      end

      if state == "absent"
        remove_key(key, check_mode)
      else
        add_key(key, check_mode)
      end
    end

    # RpmKey#is_keyid's own regex, `(0x)?[0-9a-f]{8}` matched (not
    # full-matched) against the space-stripped key: 8+ leading hex chars
    # are enough, trailing junk and all, so `deadbeefXYZ` is still a key ID
    # to Ansible while a shorter `67` is not.
    private def bare_keyid?(key : String) : Bool
      stripped = key.strip.gsub(" ", "")
      stripped.matches?(/\A(?:0[xX])?[0-9a-fA-F]{8}/)
    end

    # RpmKey.__init__ resolves `key` as URL -> bare key ID -> a file that
    # exists on the target (the module reads it target-side, where this
    # plugin also runs), and anything else fails there with "Not a valid
    # key <key>" before any gpg/rpm call - so a key that simply is not a
    # key file never reaches the PGP parser and never reports its "Failed
    # to get keyid" wording (kpg rpm_key chaos, issue #938: `key: 67`).
    private def url_or_keyfile?(key : String) : Bool
      key.includes?("://") || File.file?(key)
    end

    private def normalize_keyid(key : String) : String
      stripped = key.strip.gsub(" ", "")
      stripped = stripped[2..] if stripped.starts_with?("0x") || stripped.starts_with?("0X")
      stripped.downcase
    end

    # Short (8-hex-char) key IDs of every key already imported into the
    # RPM database - the `gpg-pubkey` pseudo-package's own `%{version}`
    # field IS the short key ID in lowercase hex, the traditional way to
    # enumerate installed RPM signing keys (`rpm -q gpg-pubkey --qf
    # '%{version}\n'`) without needing to re-parse each key's own armor.
    private def installed_short_keyids : Array(String)
      result = remote_exec(%(rpm -q gpg-pubkey --qf '%{version}\\n' 2>/dev/null))
      return [] of String unless result[:exit_code] == 0
      result[:stdout].each_line.map(&.strip.downcase).reject(&.empty?).to_a
    end

    # (keyid, fingerprint) pairs for every key packet found in the
    # ASCII-armored/binary key material at *path* on the target - mirrors
    # apt_key.cr's own #key_fingerprints, but also keeps the keyid (field
    # 4 of a `pub`/`sub` colon line) since rpm keys are matched by short
    # keyid, not fingerprint, by default.
    #
    # gpg gets a throwaway --homedir: parsing key material is read-only for
    # librpm (what the real module uses), while an empty GNUPGHOME-less gpg
    # CREATES ~/.gnupg (dir + trustdb.gpg + common.conf) as a side effect
    # the module never has - a state divergence the kpg generator reports
    # even when every line of task output matches (kpg rpm_key happy,
    # issue #1508).
    private def parse_key_material(path : String) : Array({String, String})
      home = File.tempname(".krikri-rpm-key-gnupg-")
      Dir.mkdir(home, 0o700)
      begin
        result = remote_exec("gpg --homedir #{Shell.quote_arg(home)} --with-colons --import-options show-only --import #{shell_single_quote(path)} 2>/dev/null")
        pairs = [] of {String, String}
        pending_keyid = nil
        result[:stdout].each_line do |line|
          fields = line.split(':')
          case fields[0]?
          when "pub", "sub"
            pending_keyid = fields[4]?.try(&.downcase)
          when "fpr"
            if keyid = pending_keyid
              fp = fields[9]?
              pairs << {keyid, fp.upcase} if fp && !fp.empty?
              pending_keyid = nil
            end
          end
        end
        pairs
      ensure
        remote_exec("rm -rf #{Shell.quote_arg(home)}")
      end
    end

    private def add_key(key : String, check_mode : Bool) : PluginResult
      if result = bare_keyid_result(key)
        return result
      end

      unless url_or_keyfile?(key)
        return PluginResult.new(changed: false, failed: true, msg: "Not a valid key #{key}")
      end

      with_key_material(key) do |keyfile|
        pairs = parse_key_material(keyfile)
        return PluginResult.new(changed: false, failed: true, msg: "Failed to get keyid") if pairs.empty?

        if error = fingerprint_error(pairs)
          return PluginResult.new(changed: false, failed: true, msg: error)
        end

        primary_short_id = pairs.first[0][-8..]? || pairs.first[0]
        if installed_short_keyids.includes?(primary_short_id)
          # Ansible 2.19.11's four success exits are all bare
          # exit_json(changed=...) - no msg key at all (the
          # "Key already present" text was this plugin's own borrow;
          # dropped, npm-style). Live-verified changed AND unchanged
          # (key re-import): the registered result is exactly
          # {changed, failed}.
          return PluginResult.new(changed: false, failed: false, key_order: %w[changed])
        end

        unless check_mode
          result = remote_exec("rpm --import #{shell_single_quote(keyfile)}")
          unless result[:exit_code] == 0
            return PluginResult.new(changed: false, failed: true, msg: result[:stderr])
          end
        end

        PluginResult.new(changed: true, failed: false, key_order: %w[changed])
      end
    end

    # RpmKey.__init__ resolves a `key:` URL to a downloaded temp file
    # BEFORE it branches on state, so state=absent derives the key ID from
    # the fetched key exactly as state=present does (issue #1438: parsing
    # the URL itself found no key packets and reported "Failed to get
    # keyid" where ansible was ok/unchanged). Yields the target-side path
    # of the key material; a fetch failure becomes the task's failed result.
    private def with_key_material(key : String, & : String -> PluginResult) : PluginResult
      return yield key unless key.includes?("://")

      # File.tempfile (unguessable name + O_EXCL + 0600), not
      # Random.rand: the old guessable name let a local user plant a
      # symlink that curl -o then wrote through as root.
      tmp = File.tempfile(".krikri-playbook-rpm-key-", nil)
      tmp_path = tmp.path
      tmp.close
      begin
        if error = download_key(key, tmp_path)
          return PluginResult.new(changed: false, failed: true, msg: error)
        end
        yield tmp_path
      ensure
        remote_exec("rm -f #{Shell.quote_arg(tmp_path)}")
      end
    end

    private def bare_keyid_result(key : String) : PluginResult?
      return nil if !bare_keyid?(key) || key.includes?("://") || key.starts_with?('/')
      short_id = normalize_keyid(key)[-8..]? || normalize_keyid(key)
      return PluginResult.new(changed: false, failed: false, key_order: %w[changed]) if installed_short_keyids.includes?(short_id)
      PluginResult.new(changed: false, failed: true, msg: "When importing a key, a valid file must be given")
    end

    private def download_key(key : String, tmp_path : String) : String?
      insecure_flag = true?(@params["validate_certs"]?, default: true) ? "" : "--insecure "
      result = remote_exec("curl --fail --silent --show-error --location #{PluginHelpers::FetchUrlFailure.curl_timeout_args} #{insecure_flag}-w '%{http_code} #{PluginHelpers::FetchUrlFailure::CURL_TIME_CONNECT_FIELD}' -o #{Shell.quote_arg(tmp_path)} #{shell_single_quote(key)}")
      return nil if result[:exit_code] == 0
      write_out = PluginHelpers::FetchUrlFailure.parse_write_out(result[:stdout])
      # Real rpm_key fetches through fetch_url, whose HTTPError's str() is
      # urllib's "HTTP Error <code>: <reason phrase>" - NOT curl's own stderr
      # text, which is what a bare `curl: (22) The requested URL returned
      # error: 404` gave this message. -w '%{http_code}' recovers codes curl
      # exits 22 for (the same trick apt_key.cr's url branch uses).
      if result[:exit_code] == 22 && (code = write_out.code) && code >= 400
        return "failed to fetch key at #{key} , error was: HTTP Error #{code}: #{HTTP::Status.new(code).description}"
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
        return "failed to fetch key at #{key} , error was: #{msg}"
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
        return "failed to fetch key at #{key} , error was: Request failed: #{detail}"
      end
      "failed to fetch key at #{key} , error was: #{result[:stderr].strip}"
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

    private def fingerprint_error(pairs : Array({String, String})) : String?
      fingerprint_param = @params["fingerprint"]? || return nil
      wanted = parse_list_param(fingerprint_param).map(&.gsub(" ", "").upcase)
      return nil if wanted.empty?
      have = pairs.map { |(_, fp)| fp }
      return nil if wanted.any? { |wval| have.includes?(wval) }
      "The specified fingerprint, '#{python_set_repr(wanted)}', does not match any key fingerprints in '#{python_set_repr(have, frozenset: true)}'"
    end

    # ansible interpolates both containers with %s, so the message carries each
    # one's own repr: `fingerprint:` reaches rpm_key.py as a plain set
    # (`{'A', 'B'}`) while getfingerprints returns the key material's
    # fingerprints as `frozenset(fingerprints)`, so that half keeps Python's
    # frozenset wrapper. Element order is hash-randomized upstream either way.
    private def python_set_repr(items : Array(String), frozenset : Bool = false) : String
      body = "{" + items.uniq.map { |item| "'#{item}'" }.join(", ") + "}"
      frozenset ? "frozenset(#{body})" : body
    end

    private def remove_key(key : String, check_mode : Bool) : PluginResult
      unless bare_keyid?(key) || url_or_keyfile?(key)
        return PluginResult.new(changed: false, failed: true, msg: "Not a valid key #{key}")
      end

      if bare_keyid?(key)
        return erase_key_if_installed(normalize_keyid(key)[-8..]? || normalize_keyid(key), check_mode)
      end

      with_key_material(key) do |keyfile|
        pairs = parse_key_material(keyfile)
        return PluginResult.new(changed: false, failed: true, msg: "Failed to get keyid") if pairs.empty?
        erase_key_if_installed(pairs.first[0][-8..]? || pairs.first[0], check_mode)
      end
    end

    private def erase_key_if_installed(short_id : String, check_mode : Bool) : PluginResult
      unless installed_short_keyids.includes?(short_id)
        return PluginResult.new(changed: false, failed: false, key_order: %w[changed])
      end

      unless check_mode
        result = remote_exec("rpm --erase --allmatches gpg-pubkey-#{Shell.quote_arg(short_id)}")
        unless result[:exit_code] == 0
          return PluginResult.new(changed: false, failed: true, msg: result[:stderr])
        end
      end

      PluginResult.new(changed: true, failed: false, key_order: %w[changed])
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::RpmKeyPlugin.new(config)
plugin.run
