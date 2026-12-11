#!/usr/bin/env crystal

require "json"
require "http/status"
require "base64"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/apt_locale"
require "../src/krikri/plugin_helpers/fetch_url_failure"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # Apt_key plugin - imports/removes a GPG key into apt's legacy trusted
  # keyring. Compatible with Ansible's ansible.builtin.apt_key module
  # (deprecated in ansible-core in favor of signed-by:/deb822_
  # repository, but still shipped and still what plenty of real roles
  # use - verified against ansible-playbook, which still runs it
  # successfully on ansible-core 2.19.4).
  #
  # Supported parameters:
  # - url: fetch the key from this URL (fetched on the TARGET, matching
  #   Ansible - apt_key: is never delegated to the controller the
  #   way copy:'s src: implicitly is)
  # - data: the key's own ASCII-armored text, given directly
  # - state: present (default) | absent
  # - id: the key's ID/fingerprint - required for state: absent, and
  #   used to skip re-adding an already-present key for state: present
  # - validate_certs: default true; false skips TLS verification for
  #   url: (grafana's own role sets this)
  #
  # data:/file:/keyserver:/url: are mutually exclusive (real apt_key.py's
  # argument-spec check; giving more than one fails before anything runs).
  #
  # - keyserver: fetches by id: from a keyserver instead of url:/data: -
  #   verified against observed behavior:
  #   `apt-key adv --no-tty --keyserver <keyserver> --recv <id>`, and
  #   REQUIRES id: (Ansible fails with "Missing key_id, required
  #   with keyserver." otherwise - matched exactly, not silently
  #   defaulted).
  #
  # - keyring: the full path to a specific keyring file (Ansible
  #   passes this straight through as `apt-key --keyring <path> ...`,
  #   applying to every apt-key subcommand - add/del/list). Previously
  #   entirely unimplemented (every key always went into the legacy
  #   default keyring regardless), which was silently WRONG rather than
  #   just narrower whenever a role's own `apt_repository:`/deb822
  #   `signed-by=` pointed at that same specific keyring path (a very
  #   common modern idiom, since apt deprecated the shared default
  #   keyring) - apt couldn't find the key where the repo config said
  #   it should be, and every subsequent `apt-get update` failed with
  #   "NO_PUBKEY"/"is not signed" even though the key HAD been added
  #   (just to the wrong file). Found benchmarking robertdebock.
  #   tailscale's own `keyring: /usr/share/keyrings/tailscale-archive-
  #   keyring.gpg`.
  #
  # - post-add verification: `apt-key add` can exit 0 WITHOUT the key
  #   actually landing in the listed keyring - the real acandid.jenkins
  #   role (round 83166) ships an EXPIRED signing key (its
  #   pkg.jenkins.io/debian/jenkins.io.key expired 2023-03-30); the add
  #   prints "OK" and exits 0, the key genuinely is in
  #   /etc/apt/trusted.gpg, but `apt-key adv --list-public-keys` output
  #   marks it expired and Ansible.builtin.apt_key's own key
  #   parser (`parse_output_for_keys`) deliberately SKIPS pub/sub lines
  #   containing "expired" - so its post-add re-list doesn't see the
  #   key and it fails the task with "apt-key did not return an error,
  #   but failed to add the key (check that the id is correct and *not*
  #   a subkey)" (verified live against ansible-playbook on the
  #   round-83166 host: before == after, task failed). Previously the
  #   add path trusted apt-key's exit code alone and reported success -
  #   diverging both in the task result and in what ran next (Ansible stops at the failed apt_key: task; krikri continued into
  #   apt_repository: and failed later with a NO_PUBKEY apt-get update
  #   error instead). Fixed by mirroring Ansible's whole add flow:
  #   derive the key id from the staged material via `gpg --with-colons`
  #   when id: isn't given (same as its get_key_id_from_file, first
  #   parsed key wins), normalize it the way its parse_key_id does
  #   (uppercase, optional 0x, last-16-chars fingerprint), list existing
  #   keys the way its all_keys does (`apt-key adv --list-public-keys
  #   --keyid-format=long`, expired lines filtered), and re-list +
  #   verify after every add (url:/data:/file:/keyserver:) with its
  #   exact failure message.
  class AptKeyPlugin < BasePlugin
    include AptLocale
    # ansible.builtin.apt_key's import_key composes its fail_json `cmd`
    # from the get_bin_path-resolved FULL binary path - `/usr/bin/apt-key
    # adv ...`, not the bare name - so the resolved path has to survive
    # from execute()'s binary check to the keyserver failure result.
    @apt_key_bin = "apt-key"
    @curl_bin = "curl"
    @gpg_bin = "gpg"

    # ansible.builtin.apt_key's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.apt_key). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[validate_certs]
    end

    def execute : PluginResult
      validate_bool_params!
      # Ansible's argument-spec validation (mutually_exclusive=
      # (('data', 'file', 'keyserver', 'url'),)) runs before main() and
      # before any param resolution, so this is deliberately the first
      # thing here. Live-verified against ansible-core 2.19.4: the
      # message is the whole declaration-order tuple joined by |,
      # regardless of which of the four were given, and a param counts
      # as given even when its value is an empty string (real
      # check_mutually_exclusive -> count_terms intersects param KEYS
      # via set(terms).intersection(parameters), not truthy values -
      # url: "" + data: still fails).
      mutex_params = %w[data file keyserver url]
      if mutex_params.count { |param| @params[param]? } > 1
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: #{mutex_params.join('|')}")
      end

      # AnsibleModule validates the argument spec (choices included)
      # before main() runs, so a state: outside absent/present fails
      # here - ahead of find_needed_binaries - with the module
      # protocol's choices wording (live-verified vs ansible-core
      # 2.21.6 on a host with no apt-key at all: the choices error
      # beats the missing-executable one).
      if (state_param = @params["state"]?) && !state_param.in?("absent", "present")
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state_param}")
      end

      # Ansible's find_needed_binaries(module) runs next - before any
      # keyring work, key_id parsing or url/data handling - resolving
      # `apt-key` and then `gpg` through module.get_bin_path(...,
      # required=True). Note that in ansible-core 2.19 that helper does
      # NOT raise for the module author to catch: with required=True it
      # calls fail_json itself, so apt_key.py's own `except ValueError`
      # (the one whose exit_json adds "Apt-key has been deprecated. See
      # the deb822_repository as an alternative.") is dead code and the
      # module simply FAILS with the bare get_bin_path text.
      # apt-key was dropped from Debian 12 / Ubuntu 22.04+, so on any
      # current host EVERY apt_key: task ends right here - which is what
      # Ansible does. Verified against ansible-playbook 2.19.11 for the
      # url: shape and for state: absent with file:/id:.
      %w[apt-key gpg].each do |binary|
        probe = remote_exec("command -v #{binary}")
        # The probes' stdout is the resolved path every later cmd string
        # is built from (import_key's, and the download's curl too -
        # PATH-resolved the same way, so a shim curl on PATH is the one
        # that runs).
        resolved = probe[:stdout].strip
        @apt_key_bin = resolved if binary == "apt-key" && !resolved.empty?
        @gpg_bin = resolved if binary == "gpg" && !resolved.empty?
        next if probe[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message(binary))
      end
      if curl_probe = remote_exec("command -v curl")
        @curl_bin = curl_probe[:stdout].strip unless curl_probe[:stdout].strip.empty?
      end

      state = @params["state"]?.try(&.downcase) || "present"

      if state == "absent"
        return remove_key
      end

      add_key
    end

    # The keyring: value the way AnsibleModule's path-type handling leaves
    # it: a leading `~` expanded against the module process's home, and
    # an empty string collapsed to no keyring at all (its `if keyring:`
    # gates treat "" as absent). Ansible passes the result into every
    # apt-key command string unquoted, so a tilde keyring: lists a
    # DIFFERENT file than the literal "~..." path - observed live vs
    # 2.21.6, where the failure cmd names the expanded home path.
    private def keyring_path : String?
      keyring = @params["keyring"]?
      return nil if keyring.nil? || keyring.empty?
      expand_tilde(keyring)
    end

    private def keyring_flag : String
      if keyring = keyring_path
        "--keyring #{shell_single_quote(keyring)} "
      else
        ""
      end
    end

    # The `--keyring <path>` fragment for the DISPLAY cmd strings Ansible
    # composes unquoted (its all_keys/add_key/remove_key string), or ""
    # when no keyring: applies.
    private def keyring_display_flag : String
      if keyring = keyring_path
        " --keyring #{keyring}"
      else
        ""
      end
    end

    # The fail_json shapes apt_key.py builds from its r dict
    # (`fail_json(msg=..., **r)`): the r built so far rides along -
    # changed, then id once parse_key_id has run (null when no key id
    # was ever resolved, the RAW string otherwise), and short_id/fp/
    # key_id only on success parsing. Before parse_key_id runs r is
    # {'changed': False} alone, plus id when the failure is the parse
    # itself. Key order follows r's insertion order.
    private def invalid_key_id_failure(raw_id : String?) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: "Invalid key_id", id: raw_id)
      result.key_order = ["changed", "id"]
      result
    end

    # apt_key.py's all_keys failure, verbatim: fail_json(msg="Unable to
    # list public keys", cmd=..., rc=..., stdout=..., stderr=...) - the
    # cmd composed from the get_bin_path-resolved binary, the raw
    # (tilde-expanded) keyring: unquoted, exactly like import_key's.
    private def list_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Unable to list public keys",
        cmd: "#{@apt_key_bin}#{keyring_display_flag} adv --list-public-keys --keyid-format=long",
        rc: result[:exit_code],
        stdout: result[:stdout],
        stderr: result[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(result[:stderr]))
    end

    # apt_key.py's `error_no_error` verification failures ride the whole
    # r dict (id/short_id/fp/key_id/before, plus after once the re-list
    # ran) - built from apt_key_result's failure twin so the key order
    # matches the exit path's.
    private def verification_failure(
      changed : Bool, msg : String, raw_id : String,
      parsed : NamedTuple(key_id: String, fingerprint: String, short_key_id: String, short_format: Bool),
      before_keys : Array(String), after_keys : Array(String)?,
    ) : PluginResult
      result = PluginResult.new(changed: changed, failed: true, msg: msg,
        id: raw_id, short_id: parsed[:short_key_id], fp: parsed[:fingerprint],
        key_id: parsed[:key_id], before: before_keys,
        key_order: ["changed", "id", "short_id", "fp", "key_id", "before", "after"])
      result.extra["after"] = JSON.parse(after_keys.to_json) if after_keys
      result
    end

    private def add_key : PluginResult
      # apt_key.py declares supports_check_mode=True, and its add path is
      # gated on `if not module.check_mode` AFTER the membership decision:
      # in check mode it still resolves the key id and lists the keyring,
      # but neither the keyserver fetch, the apt-key add, the missing-
      # material failure nor the post-add verification ever run, and the
      # task exits changed=true with no `after` - so a dead keyserver
      # (cowops.debian-mysql's pgp.mit.edu, issue #1146) never turns a
      # check-mode run fatal.
      check_mode = true?(@params["_ansible_check_mode"]?)

      # AnsibleModule's `if not key_id:` truthiness gate, mirrored on the
      # RAW params (its empty-string normalization drives the shapes
      # below): only a given, non-empty id: skips derivation, and an
      # absent/empty id: is what r['id'] carries (null vs "") when the
      # derivation leaves it unresolved.
      raw_id_param = @params["id"]?
      key_id = (raw_id_param.nil? || raw_id_param.empty?) ? nil : raw_id_param

      url = @params["url"]?
      data = @params["data"]?
      file_raw = @params["file"]?
      file_path = file_raw ? expand_tilde(file_raw) : nil
      keyserver = @params["keyserver"]?

      # Ansible's derivation block runs before the state branches and
      # before parse_key_id - in check mode too: `if not key_id:` it
      # fails on a keyserver: without id:, downloads url: (check mode
      # included - the fetch is not gated), then derives the id from
      # file:/data:. With none of the three given it derives nothing,
      # and the parse_key_id(None) that follows fails "Invalid key_id"
      # with id: null (live-verified vs 2.21.6; the old "Missing
      # required parameter: url or data" wording never existed).
      # File.tempfile, not Random.rand(100000..999999): the old name was
      # guessable and every consumer of tmp_path (curl -o, the stdin
      # redirect into apt-key/gpg) follows a symlink planted at it.
      # O_EXCL creation makes a pre-planted path fail loudly instead.
      # Ansible keeps url:/data: bytes in memory and file: on disk; the
      # bytes staged here only feed the same stdin reads, and the
      # observable command lines are composed per-source below.
      tmp = File.tempfile(".krikri-playbook-apt-key-", nil)
      tmp_path = tmp.path
      tmp.close

      if key_id.nil?
        if keyserver
          return PluginResult.new(changed: false, failed: true, msg: "Missing key_id, required with keyserver.")
        end
        if url
          if failure = download_key_url(url, tmp_path)
            return failure
          end
          data = STAGED_URL_DATA
        end
      end
      added = false
      result_after : Array(String)? = nil
      begin
        if key_id.nil? && (file_path || data)
          if failure = stage_key_material(url, data, file_path, tmp_path, already_downloaded: data == STAGED_URL_DATA)
            return failure
          end
          derived = file_path ? get_key_id_from_file(file_path) : get_key_id_from_data(tmp_path)
          if derived[:exit_code] != 0
            return key_extraction_failure(file_path, derived)
          end
          key_id = derived[:key_id]
        end

        parsed = key_id ? parse_key_id(key_id) : nil
        return invalid_key_id_failure(key_id || raw_id_param) unless parsed
        # parse_key_id only ran on a present key_id, so the raw id the
        # result carries is that same string.
        raw_id = key_id || raise "apt_key: parsed key id without a raw id"

        lists = all_keys_list(parsed[:short_format])
        if failure = lists[:failure]
          return list_failure(failure)
        end
        before_keys = lists[:keys] || raise "apt_key: listing without keys"

        unless key_id_in_keys?(parsed, before_keys)
          return apt_key_result(true, raw_id, parsed, before_keys, nil) if check_mode
          if file_path
            if failure = add_key_from_file(file_path)
              return failure
            end
          elsif keyserver
            if failure = import_key_from_keyserver(keyserver, parsed[:key_id])
              return failure
            end
          elsif data
            if failure = stage_key_material(url, data, file_path, tmp_path, already_downloaded: data == STAGED_URL_DATA)
              return failure
            end
            if failure = add_key_from_data(keyring_path, tmp_path)
              return failure
            end
          elsif url
            # The branch Ansible reaches when an explicit id: rides
            # along with url: - the download only happens now, after
            # the listing said the key is missing.
            if failure = download_key_url(url, tmp_path)
              return failure
            end
            if failure = add_key_from_data(keyring_path, tmp_path)
              return failure
            end
          else
            return verification_failure(true, "No key to add ... how did i get here?!?!", raw_id, parsed, before_keys, nil)
          end

          # Verify it actually landed - apt-key add exits 0 even when the
          # key doesn't show up in the listing (see the class doc's
          # expired-key discussion for the real acandid.jenkins case).
          relist = all_keys_list(parsed[:short_format])
          if failure = relist[:failure]
            return list_failure(failure)
          end
          after_keys = relist[:keys] || raise "apt_key: listing without keys"

          unless key_id_in_keys?(parsed, after_keys)
            return verification_failure(true,
              "apt-key did not return an error, but failed to add the key (check that the id is correct and *not* a subkey)",
              raw_id, parsed, before_keys, after_keys)
          end

          added = true
          result_after = after_keys
        end
      ensure
        File.delete(tmp_path) rescue nil
      end

      # Real apt_key.py's r dict grows in place: {'changed'}, then id,
      # short_id, fp, key_id (parse_key_id), then before, and after ONLY
      # on a path that actually ran an add - live-verified 2.19.11 wire
      # order [changed, id, short_id, fp, key_id, before(, after)], no
      # msg key on any success exit.
      apt_key_result(added, raw_id, parsed, before_keys, result_after)
    end

    # Real apt_key.py's success-exit shape: the r dict at exit_json time
    # - id is the RAW key id as resolved (derived or given, pre-
    # normalization), short_id/fp/key_id are parse_key_id's normalized
    # values, before/after are the all_keys listings (after present only
    # when an add/remove actually ran). No msg key.
    private def apt_key_result(
      changed : Bool, raw_id : String,
      parsed : NamedTuple(key_id: String, fingerprint: String, short_key_id: String, short_format: Bool),
      before_keys : Array(String), after_keys : Array(String)?,
    ) : PluginResult
      result = PluginResult.new(changed: changed, failed: false,
        id: raw_id,
        short_id: parsed[:short_key_id],
        fp: parsed[:fingerprint],
        key_id: parsed[:key_id],
        before: before_keys,
        key_order: ["changed", "id", "short_id", "fp", "key_id", "before", "after"])
      result.extra["after"] = JSON.parse(after_keys.to_json) if after_keys
      result
    end

    # ansible.builtin.apt_key's import_key, mirrored: `apt-key adv
    # --no-tty --keyserver <keyserver> --recv <key_id>`, retried up to
    # five times (its `for retry in range(5)` loop breaks on the first
    # rc 0 - keyserver flakes are common enough that a single attempt
    # diverges from Ansible on every transient failure), every attempt
    # under lang_env's four locale vars (run_command's environ_update).
    # Returns nil once an attempt succeeds; on exhaustion it fails with
    # import_key's fail_json shape, which is what the round-29896430
    # webarchitect609.dropbox divergence was about: the msg carries the
    # KEYSERVER NAME ("...from keyserver: %s" % keyserver) - never the
    # child's stderr, which this engine used to append (ansible's gpg
    # stderr rides out in the `stderr`/`stderr_lines` keys instead) - and
    # the result carries the whole run_command context: cmd (composed
    # from the get_bin_path-resolved binary path, a raw unquoted keyring:
    # and keyserver exactly like ansible's own string), the
    # forced_environment dict lang_env built, rc/stdout/stderr, and the
    # stdout_lines/stderr_lines splits _return_formatted derives from the
    # raw output. The one special case its loop exit takes: rc 2 with
    # "not found on keyserver" in the child's stdout fails with only
    # cmd/msg/forced_environment (no rc/stdout/stderr at all).
    private def import_key_from_keyserver(keyserver : String, key_id : String) : PluginResult?
      # ansible composes the cmd string WITHOUT shell quoting (run_command
      # shlex-splits it); the exec form quotes the same pieces for the
      # shell remote_exec runs through - well-formed values stay
      # byte-identical, hostile ones only stay safe.
      keyring = keyring_path
      cmd = if keyring
              "#{@apt_key_bin} --keyring #{keyring} adv --no-tty --keyserver #{keyserver}"
            else
              "#{@apt_key_bin} adv --no-tty --keyserver #{keyserver}"
            end
      cmd_exec = if keyring
                   "#{@apt_key_bin} --keyring #{Shell.quote_if_needed(keyring)} adv --no-tty --keyserver #{Shell.quote_if_needed(keyserver)}"
                 else
                   "#{@apt_key_bin} adv --no-tty --keyserver #{Shell.quote_if_needed(keyserver)}"
                 end

      # add_http_proxy: os.environ's first non-empty proxy var in
      # HTTPS_PROXY/https_proxy/HTTP_PROXY/http_proxy order rides in the
      # command string itself, probed on the side the command runs on.
      if proxy = remote_exec(PROXY_ENV_PROBE)[:stdout].presence
        cmd += " --keyserver-options http-proxy=#{proxy}"
        cmd_exec += " --keyserver-options #{Shell.quote_arg("http-proxy=#{proxy}")}"
      end
      cmd += " --recv #{key_id}"
      cmd_exec += " --recv #{key_id}"

      locale = best_parsable_locale { |command| remote_exec(command) }
      # lang_env's dict, in its construction order - every dump sorts.
      forced_environment = {"LANG" => locale, "LC_ALL" => locale, "LC_MESSAGES" => locale, "LANGUAGE" => locale}
      env_prefix = "LANG=#{locale} LC_ALL=#{locale} LC_MESSAGES=#{locale} LANGUAGE=#{locale} "

      rc = -1
      stdout = ""
      stderr = ""
      5.times do
        result = remote_exec("#{env_prefix}#{cmd_exec}")
        rc = result[:exit_code]
        stdout = result[:stdout]
        stderr = result[:stderr]
        break if rc == 0
      end
      return nil if rc == 0

      if rc == 2 && stdout.includes?("not found on keyserver")
        return PluginResult.new(changed: false, failed: true,
          msg: "Key #{key_id} not found on keyserver #{keyserver}",
          cmd: cmd, forced_environment: forced_environment)
      end

      PluginResult.new(changed: false, failed: true,
        msg: "Error fetching key #{key_id} from keyserver: #{keyserver}",
        cmd: cmd, forced_environment: forced_environment,
        rc: rc, stdout: stdout, stderr: stderr,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr))
    end

    # add_http_proxy's env scan as one exec: the first non-empty of
    # HTTPS_PROXY/https_proxy/HTTP_PROXY/http_proxy in the executing
    # shell's environment, printed bare (empty output = none set).
    private PROXY_ENV_PROBE = "for v in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy; do eval \"v=\\${$v}\"; if [ -n \"$v\" ]; then printf '%s' \"$v\"; break; fi; done"

    # Marker for "the bytes in the staging tempfile are the already-
    # downloaded url: body" - Ansible keeps that body in a variable
    # where krikri stages it on disk, so the add path needs to know not
    # to re-stage it. A sentinel no playbook value can equal.
    STAGED_URL_DATA = "\0krikri-staged-url-body"

    # Stages the key material (from url:/data:/file:) into tmp_path.
    # Returns the failure result when fetching/reading fails, nil on
    # success. file: is copied so the derivation's stdin staging stays
    # uniform, but a file: nobody can read is NOT a staging failure:
    # Ansible hands the path itself to gpg (the parse) or to apt-key
    # (the add), and either child's own error is the task's failure
    # wording - a cp error would replace both with local noise.
    private def stage_key_material(
      url : String?, data : String?, file_path : String?, tmp_path : String, already_downloaded : Bool = false,
    ) : PluginResult?
      if url && !already_downloaded && !data
        if failure = download_key_url(url, tmp_path)
          return failure
        end
      elsif d = data
        unless already_downloaded
          File.write(tmp_path, d)
        end
      elsif fp = file_path
        result = remote_exec("cp #{shell_single_quote(fp)} #{Shell.quote_arg(tmp_path)}")
        unless result[:exit_code] == 0
          File.write(tmp_path, "")
        end
      end

      nil
    end

    # Ansible's add_key for the file: branch: `apt-key [--keyring <path>]
    # add <keyfile>` - the keyfile named RAW in the display cmd (the
    # resolved binary path, a tilde-expanded keyring: unquoted) and in
    # the fail_json's own `keyfile` key, with the child's rc/stdout/
    # stderr riding along, in fail_json's key order.
    private def add_key_from_file(file_path : String) : PluginResult?
      result = remote_exec("#{@apt_key_bin} #{keyring_flag}add #{Shell.single_quote(file_path)}")
      return nil if result[:exit_code] == 0

      failure = PluginResult.new(changed: false, failed: true,
        msg: "Unable to add a key from file #{file_path}",
        key_order: ["changed", "msg", "cmd", "rc", "keyfile", "stdout", "stderr", "stdout_lines", "stderr_lines"])
      failure.extra["cmd"] = JSON::Any.new("#{@apt_key_bin}#{keyring_display_flag} add #{file_path}")
      failure.extra["rc"] = JSON::Any.new(result[:exit_code].to_i64)
      failure.extra["keyfile"] = JSON::Any.new(file_path)
      failure.extra["stdout"] = JSON::Any.new(result[:stdout])
      failure.extra["stderr"] = JSON::Any.new(result[:stderr])
      failure.extra["stdout_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stdout]).to_json)
      failure.extra["stderr_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stderr]).to_json)
      failure
    end

    # Ansible's add_key for the data: branch (url: bodies included once
    # fetched): `apt-key [--keyring <path>] add -` with the bytes on
    # stdin, and its failure is "Unable to add a key from binary data"
    # with the run_command context but no keyfile key.
    private def add_key_from_data(keyring : String?, tmp_path : String) : PluginResult?
      display = "#{@apt_key_bin}#{keyring_display_flag} add -"
      exec_cmd = "#{@apt_key_bin} #{keyring_flag}add - < #{Shell.quote_arg(tmp_path)}"
      result = remote_exec(exec_cmd)
      return nil if result[:exit_code] == 0

      failure = PluginResult.new(changed: false, failed: true,
        msg: "Unable to add a key from binary data",
        key_order: ["changed", "msg", "cmd", "rc", "stdout", "stderr", "stdout_lines", "stderr_lines"])
      failure.extra["cmd"] = JSON::Any.new(display)
      failure.extra["rc"] = JSON::Any.new(result[:exit_code].to_i64)
      failure.extra["stdout"] = JSON::Any.new(result[:stdout])
      failure.extra["stderr"] = JSON::Any.new(result[:stderr])
      failure.extra["stdout_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stdout]).to_json)
      failure.extra["stderr_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stderr]).to_json)
      failure
    end

    # Stages the url: key material into *tmp_path*. Returns a failure
    # PluginResult, or nil once the bytes are staged.
    #
    # Fetched via curl on the TARGET rather than Crystal's own
    # HTTP::Client - a real, reproducible Crystal 1.20.3 stdlib
    # bug truncates chunked-transfer-encoded HTTPS response
    # bodies for at least this real key server (pkgs.tailscale.
    # com), silently returning a partial/corrupt body with no
    # error (fetch "succeeds", 200 OK, but 1399 of the real 2288
    # bytes) - `gpg`/`apt-key add` then correctly rejects the
    # truncated key material as invalid. Confirmed the truncation
    # is deterministic and independent of how the response is
    # consumed (direct `.body`, streaming `.body_io.gets_to_end`,
    # and the top-level `HTTP::Client.get` convenience method all
    # reproduce it identically), and confirmed real `curl` fetches
    # the same URL correctly (byte-for-byte) both from this
    # sandbox and from the live target host - so this shells out
    # to curl instead of trying to work around Crystal's own HTTP
    # client, matching how #add_key's `keyserver:` branch already
    # shells out to `apt-key adv` rather than reimplementing a
    # keyserver protocol client.
    #
    # Redirects are followed MANUALLY, in urllib's set, not curl's:
    # Ansible's download_key runs fetch_url through urllib's
    # HTTPRedirectHandler, which follows exactly 301/302/303/307 for
    # GET - a 308 falls through to the default error handler and
    # raises "HTTP Error 308: Permanent Redirect" on the Python
    # (<= 3.10) that runs the module on the benchmark hosts. curl's
    # --location DOES follow 308, which is how krikri downloaded
    # http://packages.elasticsearch.org/GPG-KEY-elasticsearch (every
    # GET to it answers 308) and reported changed for azavea.logstash's
    # "Configure Logstash APT key" where ansible dies at the download
    # (issue #427), diverging every task after it. Each hop asks curl
    # for the response code + redirect target and mirrors urllib's
    # handler, including its loop guard (max 10 distinct URLs, max 4
    # visits to one URL, and that handler's HTTPError text).
    private def download_key_url(url : String, tmp_path : String) : PluginResult?
      # The messages quote mask_url(url) - credentials included in the
      # url: are shown as **** (ansible's download_key masks before
      # interpolating; a credentialed key url must never reach the log).
      masked = masked_url(url)

      # urllib refuses two shapes before any transport, and fetch_url's
      # branches word each differently (live-verified vs ansible-core
      # 2.21.6): a url with no scheme at all dies in open_url's ValueError
      # path, failing STANDALONE with info's status:/url: keys ("unknown
      # url type: '<url>'", no "Failed to download key at" prefix); a
      # scheme urllib does not support is a URLError under that prefix;
      # and a space in the path ("a b") is caught by http.client's
      # control-character guard as an unknown error. curl's own exit-3 /
      # exit-1 wording for all three is none of those, so they are
      # decided here exactly as urllib decides them. The request url
      # itself is urllib_request_url's unwrap (see below); the guard
      # reads that same unwrapped text.
      request_url = urllib_request_url(url)
      unless request_url =~ /\A[A-Za-z][A-Za-z0-9+.-]*:/
        failure = PluginResult.new(changed: false, failed: true,
          msg: "unknown url type: '#{request_url}'",
          key_order: ["changed", "msg", "status", "url"])
        failure.extra["status"] = JSON::Any.new(-1_i64)
        failure.extra["url"] = JSON::Any.new(masked)
        return failure
      end
      scheme = url_scheme(request_url)
      unless scheme.in?("http", "https", "ftp")
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to download key at #{masked}: Request failed: <urlopen error unknown url type: #{scheme}>")
      end
      if bad_path = request_url[/\A[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\/\s]*(\/[^\?#]*)/, 1]?
        if bad_path.includes?(' ')
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed to download key at #{masked}: An unknown error occurred: URL can't contain control characters. '#{bad_path.split('?').first}' (found at least ' ')")
        end
      end

      insecure_flag = true?(@params["validate_certs"]?, default: true) ? "" : "--insecure "
      current = url
      visited = {} of String => Int32
      loop do
        result = remote_exec("#{@curl_bin} --fail --silent --show-error #{PluginHelpers::FetchUrlFailure.curl_timeout_args} #{insecure_flag}-w '%{http_code} #{PluginHelpers::FetchUrlFailure::CURL_TIME_CONNECT_FIELD} %{redirect_url}' -o #{Shell.quote_arg(tmp_path)} #{shell_single_quote(urllib_request_url(current))}")
        write_out = PluginHelpers::FetchUrlFailure.parse_write_out(result[:stdout])
        code = write_out.code
        location = write_out.rest.empty? ? nil : write_out.rest

        unless result[:exit_code] == 0
          # Ansible's fetch_url reports an HTTP failure as urllib's
          # "HTTP Error <code>: <phrase>" under "Failed to download key at".
          if result[:exit_code] == 22 && (bad = code) && bad >= 400
            return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: HTTP Error #{bad}: #{HTTP::Status.new(bad).description}")
          end
          # urlopen gives up after fetch_url's 10 seconds (see
          # FetchUrlFailure::TIMEOUT_SECONDS), which curl only does when asked
          # (its --timeout args above): exit 28 then means either a connect
          # that never completed - urllib's "<urlopen error timed out>" - or a
          # connected transfer that stalled on a read, which is the OSError
          # branch and words itself by the scheme. A key server that answers
          # after 10 seconds has to fail the task here, not fetch the key
          # (issue #2375).
          if msg = PluginHelpers::FetchUrlFailure.curl_timeout_info_msg(result[:exit_code], write_out.time_connect, url_scheme(current))
            return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: #{msg}")
          end
          # Transport failures surface in Ansible as urllib's
          # "Request failed: <urlopen error ...>" with the errno text.
          if reason = {6 => "[Errno -2] Name or service not known", 7 => "[Errno 111] Connection refused"}[result[:exit_code]]?
            return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: Request failed: <urlopen error #{reason}>")
          end
          # A TLS rejection (curl 60 - bad chain, expired cert, wrong
          # name) is where Ansible reports fetch_url's URLError branch:
          # "Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED]
          # certificate verify failed: <reason> (_ssl.c:<line>)>" (issue
          # #1186, racqspace.cert_manager's "Add helm key to apt" against
          # https://baltocdn.com/helm/signing.asc, where krikri leaked
          # curl's own multi-line stderr instead). The trailing
          # (_ssl.c:<line>) is a CPython SOURCE LINE number that varies per
          # interpreter build - the same "unable to get local issuer
          # certificate" reads (_ssl.c:1147) on round 29902240's rocky
          # host's python and (_ssl.c:1000) on round 29908330's ubuntu one
          # - so no constant can match every target: the failed fetch is
          # re-run under the target's own python and its str() rides
          # through verbatim, which is literally the text fetch_url's
          # URLError branch reports.
          if result[:exit_code] == 60
            if text = python_urlopen_error_text(current)
              return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: Request failed: #{text}")
            end
            # No python there to word it (ansible could not have run on
            # such a target either): rebuild the same shape from curl's
            # own "SSL certificate problem: <reason>" line - libcrypto's
            # X509_verify_cert_error_string, word for word the <reason>
            # CPython prints - under the line number http_download.cr
            # already pins for want of a live interpreter.
            if reason = curl_ssl_problem_reason(result[:stderr])
              return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: #{reason} (_ssl.c:1147)>")
            end
          end
          # The remaining transport deaths are fetch_url's OSError /
          # BadStatusLine branches (live-verified vs 2.21.6): a reset
          # peer reads "Connection failure: [Errno 104] Connection reset
          # by peer" - no "Request failed:" prefix - and garbage on the
          # wire reads "Connection failure: connection was closed before
          # a valid response was received: <line>". curl 56/18 carry no
          # errno, so the wording is decided by curl's own stderr shape
          # (its "(56) Recv failure: Connection reset by peer" is the
          # same libcurl errno text Python's OSError carries); anything
          # else falls to fetch_url's unknown-error branch.
          if result[:exit_code] == 56 && result[:stderr].includes?("Connection reset by peer")
            return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: Connection failure: [Errno 104] Connection reset by peer")
          end
          if result[:exit_code] == 56 && result[:stderr].includes?("Connection closed abruptely")
            return PluginResult.new(changed: false, failed: true,
              msg: "Failed to download key at #{masked}: Connection failure: connection was closed before a valid response was received: ")
          end
          if result[:exit_code] == 1 && result[:stderr].includes?("Received HTTP/0.9")
            return PluginResult.new(changed: false, failed: true,
              msg: "Failed to download key at #{masked}: Connection failure: connection was closed before a valid response was received: ")
          end
          if result[:exit_code] == 18 && (partial = curl_partial_line(result[:stderr]))
            return PluginResult.new(changed: false, failed: true,
              msg: "Failed to download key at #{masked}: Connection failure: connection was closed before a valid response was received: #{partial}")
          end
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed to download key at #{masked}: An unknown error occurred: #{result[:stderr].strip}")
        end

        # urllib's followed-redirect set, http/https/ftp targets only
        # (a redirect to any other scheme is where urllib raises
        # instead of following).
        if (hop = code) && {301, 302, 303, 307}.includes?(hop) && (target = location) &&
           (target.starts_with?("http://") || target.starts_with?("https://") || target.starts_with?("ftp://"))
          if (visited[target]? || 0) >= 4 || visited.size >= 10
            # urllib's HTTPRedirectHandler loop-break HTTPError text:
            # its inf_msg prefix, then the 3xx reason phrase.
            phrase = "The HTTP server returned a redirect error that would lead to an infinite loop.\nThe last 30x error message was:\n#{HTTP::Status.new(hop).description}"
            return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: HTTP Error #{hop}: #{phrase}")
          end
          visited[target] = (visited[target]? || 0) + 1
          current = target
          next
        end

        # Any other 3xx - the 308 this whole branch exists for first
        # and foremost - is where urllib's default error handler
        # raises HTTPError("<code>: <reason phrase>"), so the task
        # fails here instead of following it.
        if (unfollowed = code) && unfollowed >= 300 && unfollowed < 400
          return PluginResult.new(changed: false, failed: true, msg: "Failed to download key at #{masked}: HTTP Error #{unfollowed}: #{HTTP::Status.new(unfollowed).description}")
        end

        break
      end
      nil
    end

    # The url urllib would actually request: Request() runs every url
    # through urllib.parse's unwrap(), whose first step is a
    # str.strip(). A role writing the url as a YAML folded block
    # (`url: >`, iancleary.nodejs's "Nodejs - Add Nodesource apt key.")
    # therefore hands ansible a url ending in a newline that fetch_url
    # silently trims and fetches, while curl 8 refuses a URL containing
    # a control character outright ("URL rejected: Malformed input to a
    # URL function") - issue #1864. unwrap()'s '<URL:...>' /
    # 'URL:'-prefix trimming rides along for the same parity reason.
    private def urllib_request_url(url : String) : String
      unwrapped = url.strip
      if unwrapped.size >= 2 && unwrapped.starts_with?('<') && unwrapped.ends_with?('>')
        unwrapped = unwrapped[1, unwrapped.size - 2].strip
      end
      unwrapped = unwrapped[4, unwrapped.size - 4].strip if unwrapped.size >= 4 && unwrapped.starts_with?("URL:")
      unwrapped
    end

    # The "<urlopen error ...>" text Python's urllib raises when it
    # re-fetches *url* on the target, or nil when no interpreter there
    # can answer. Exactly what ansible's fetch_url catches in its URLError
    # branch ("Request failed: %s" % e), so the caller drops it into the
    # same message without guessing Python's wording - which matters most
    # for certificate rejections, where the text embeds that build's own
    # CPython source line number (see the curl-60 branch above).
    private def python_urlopen_error_text(url : String) : String?
      # base64 keeps the -c script free of quotes/metacharacters of its
      # own: it rides through remote_exec's shell path untouched (same
      # trick as DnfTransactionProbe's probe).
      wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(URLOPEN_PROBE_PROGRAM)}\"))"
      urlopen_probe_interpreters.each do |interpreter|
        result = remote_exec("#{interpreter} -c '#{wrapped}' #{shell_single_quote(url)}", timeout: 60)
        # 0 = the probe ran and the fetch raised a urlopen-shaped error
        # (its text on stdout); 1 = it ran but the fetch raised no such
        # error - that verdict is authoritative, so stop rather than
        # consult another interpreter. Anything else (127: no such
        # interpreter) is this candidate failing to run at all.
        next unless result[:exit_code] == 0 || result[:exit_code] == 1
        text = result[:stdout].strip
        return text if text.starts_with?("<urlopen error ")
        return nil
      end
      nil
    end

    # The scheme of the URL being fetched, for the one timeout message that
    # words itself by it. The hop being fetched (`current`) is what the failing
    # request went to, while the message quotes the key's original `url`: a
    # redirect from http to https stalls on the https hop and reads
    # "The read operation timed out".
    private def url_scheme(url : String) : String
      URI.parse(url).scheme.to_s
    rescue URI::Error
      ""
    end

    # Runs urlopen and prints str() of whatever it raised - urllib's own
    # "<urlopen error ...>" wrapping included - or exits 1 for anything
    # that is not one (a scheme urllib refuses before opening, a fetch
    # that even succeeded because this target's CA store differs from
    # curl's).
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

    # The interpreters to probe with: the one this task's vars pin for its
    # python modules (python_lib_gate's ansible ladder) is the interpreter
    # ansible's own fetch_url would run under, so its source line numbers
    # are the ones ansible prints; the unpinned case falls back to
    # ansible's own interpreter-discovery order.
    private def urlopen_probe_interpreters : Array(String)
      pinned = Krikri.interpreter_from_vars(@vars)
      (pinned ? [pinned] : [] of String) + Krikri::INTERPRETER_FALLBACK
    end

    # libcrypto's own reason text out of curl's "(60) SSL certificate
    # problem: <reason>" line - X509_verify_cert_error_string, which
    # CPython's ssl module prints word for word as the <reason> of its
    # "[SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed" error.
    private def curl_ssl_problem_reason(stderr : String) : String?
      first = stderr.lines.first? || return nil
      first[/\Acurl: \(60\) SSL certificate problem: (.+)/, 1]?
    end

    # mask_url's masking: a credentialed netloc's userinfo becomes
    # "****:****@" (both parts) or "****@" (user only), the rest of the
    # url untouched. Only a scheme://authority carries userinfo; a
    # schemeless string has no netloc for urlparse to mask.
    private def masked_url(url : String) : String
      match = url.match(/\A([A-Za-z][A-Za-z0-9+.-]*:\/\/)([^\/\?#]*)(.*)\z/m)
      return url unless match
      authority = match[2]
      at = authority.rindex('@')
      return url unless at
      userinfo = authority[0, at]
      masked = userinfo.includes?(':') ? "****:****@" : "****@"
      "#{match[1]}#{masked}#{authority[(at + 1)..]}#{match[3]}"
    end

    # The partial status line in curl's exit-18 stderr ("transfer closed
    # with outstanding read data remaining" carries no line; the
    # "transfer closed ... <line>" form is the one Python's
    # BadStatusLine quotes). Returns "" for the line-less form.
    private def curl_partial_line(stderr : String) : String?
      return nil unless stderr.includes?("(18)")
      stderr[/transfer closed.*?\. (.*)/, 1]? || ""
    end

    alias KeyDerivation = NamedTuple(exit_code: Int32, key_id: String?, stdout: String, stderr: String)

    # Extracts the first key id from the key material at *path* WITHOUT
    # importing it into any keyring, the way Ansible.builtin.apt_key's
    # get_key_id_from_file does: `gpg --with-colons <file>` under
    # lang_env's locale, then parse_output_for_keys on the output (its
    # "assume we only want first key?" comment).
    private def get_key_id_from_file(path : String) : KeyDerivation
      run_key_parse(path)
    end

    # ansible's get_key_id_from_data is get_key_id_from_file('-', data):
    # gpg reads the bytes from STDIN instead of a path. One call serves
    # both url: and data: material (download_key turns a fetched url into
    # a byte string first), and it is the only reason their failure
    # reports 'inline data' instead of a filename.
    private def get_key_id_from_data(path : String) : KeyDerivation
      run_key_parse("-", stdin_path: path)
    end

    # gpg's parse as ansible's run_command runs it: gpg, its --with-colons
    # listing, and lang_env's four locale vars (run_command's
    # environ_update) so a localized gpg cannot reword what ansible
    # records in English.
    #
    # Deliberately NO --homedir override and NO redirected stderr: this
    # is the one gpg call ansible's own module makes, so its side
    # effects and its output have to be ansible's. On a host with no
    # ~/.gnupg yet, GnuPG 2.1+ creates it as a side effect of ANY
    # invocation, and ansible's failure transcripts carry that
    # ("gpg: directory '/root/.gnupg' created", round29936768's
    # darkwizard242.adoptopenjdk host). A throwaway --homedir would
    # both reword those lines with its own path and suppress the
    # "no valid OpenPGP data found" diagnostics that are the whole
    # error report (issue #2214).
    private def run_key_parse(path : String, stdin_path : String? = nil) : KeyDerivation
      locale = best_parsable_locale { |command| remote_exec(command) }
      env_prefix = "LANG=#{locale} LC_ALL=#{locale} LC_MESSAGES=#{locale} LANGUAGE=#{locale} "
      command = if stdin_path
                  "#{env_prefix}#{@gpg_bin} --with-colons - < #{Shell.single_quote(stdin_path)}"
                else
                  "#{env_prefix}#{@gpg_bin} --with-colons #{Shell.single_quote(path)}"
                end
      result = remote_exec(command)
      keys = parse_output_for_keys(result[:stdout])
      {exit_code: result[:exit_code], key_id: keys.first?, stdout: result[:stdout], stderr: result[:stderr]}
    end

    # ansible's fail_json for a failed key-material parse, verbatim: the
    # message names the material's SOURCE inside its own quotes -
    # 'inline data' for url:/data: (its get_key_id_from_data passes '-'
    # as the filename and the bytes on stdin, so a path is not even
    # available), the file: path otherwise - and the parse's
    # stdout/stderr ride out under their own keys, plus the *_lines
    # splits the module protocol derives from them. Both the task's
    # [ERROR] line and its fatal: dump print the message, so ansible's
    # constants here are not cosmetic: naming krikri's staging tempfile
    # put a random path where ansible has a fixed string, and dropped
    # the "no valid OpenPGP data found" lines that are the entire
    # diagnostic (issue #2214).
    private def key_extraction_failure(file_path : String?, derived : KeyDerivation) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "Unable to extract key from '#{file_path || "inline data"}'",
        stdout: derived[:stdout], stderr: derived[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(derived[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(derived[:stderr]))
    end

    # Ansible.builtin.apt_key's parse_output_for_keys, mirrored:
    # collects key ids out of both `apt-key adv --list-public-keys`
    # output (apt's own `pub   rsa4096/<ID> ...` format, code after the
    # slash) and plain `gpg --with-colons` output (field 4), skipping
    # every pub/sub line that mentions "expired" - deliberately, so an
    # expired key never counts as installed (which is exactly why
    # Ansible's post-add verification fails for one, see the class doc).
    # Its short_format tail (shorten_key_ids) reduces EVERY id to its
    # last 8 hex chars - only on the keyring-listing path, never on the
    # get_key_id_from_file path (its default short_format=False).
    private def parse_output_for_keys(output : String, short_format : Bool = false) : Array(String)
      found = [] of String
      output.each_line do |line|
        next unless line.starts_with?("pub") || line.starts_with?("sub")
        next if line.includes?("expired")

        tokens = line.split
        code = tokens[1]?
        if code && (slash = code.index('/'))
          found << code[(slash + 1)..]
        else
          fields = line.split(':')
          found << fields[4] if fields.size > 4 && !fields[4].empty?
        end
      end
      # Ansible shortens only a non-empty list (`if found and
      # short_format`); empty stays empty either way. Its slice
      # (`key[-8:]`) is a no-op on anything shorter than 8 chars -
      # Crystal's `key[-8..]` would raise, so the guard mirrors it.
      if short_format && !found.empty?
        found = found.map { |key| key.size > 8 ? key[-8..] : key }
      end
      found
    end

    # Ansible.builtin.apt_key's parse_key_id, mirrored: uppercase,
    # optional 0x prefix, must be 8, 16, or 16+ hex chars; the id apt-key
    # subcommands take is the whole thing, the id its keyring listings
    # can be compared against is the LAST 16 chars (fingerprint), and an
    # 8-char id switches the whole module to short-format matching.
    # Returns nil when Ansible would raise ValueError (its caller
    # fails with "Invalid key_id").
    #
    # The validity gate is Python's `int(key_id, 16)`, NOT a hex regex:
    # int() accepts a leading +/- sign, surrounding whitespace, and
    # single underscores BETWEEN digits (19-char "DEAD_BEEF_CAFE_F00D"
    # and "+DEADBEEFCAFEF00" both parse in real Ansible and slice to
    # fingerprint/short parts CONTAINING the underscore/sign - verified
    # live vs 2.21.6, where both exit ok unchanged). The slices below
    # cut the uppercased, 0X-stripped string exactly as Python's
    # `key_id[-16:]`/`key_id[-8:]` do, sign and underscores included.
    private def parse_key_id(raw : String) : NamedTuple(key_id: String, fingerprint: String, short_key_id: String, short_format: Bool)?
      return nil unless python_int16_parses?(raw)

      key_id = raw.upcase
      key_id = key_id[2..] if key_id.starts_with?("0X")
      return nil unless key_id.size == 8 || key_id.size >= 16

      {
        key_id:       key_id,
        fingerprint:  key_id.size > 16 ? key_id[-16..] : key_id,
        short_key_id: key_id[-8..],
        short_format: key_id.size == 8,
      }
    end

    # Python's int(s, 16) acceptance, mirrored: optional surrounding
    # whitespace (str.strip's set), an optional sign, an optional 0x/0X
    # prefix, hex digits joined by SINGLE underscores (never leading,
    # trailing, doubled, or adjacent to the prefix/sign). Hex letters
    # are ASCII-only - int() rejects fullwidth digits even though
    # str.isdigit-class predicates would accept them.
    private def python_int16_parses?(raw : String) : Bool
      s = raw.strip(" \t\n\r\v\f")
      s = s[1..] if s.starts_with?('+') || s.starts_with?('-')
      s = s[2..] if s.size >= 2 && s[0].upcase == '0' && (s[1] == 'x' || s[1] == 'X')
      return false if s.empty?
      return false unless s.matches?(/\A[0-9A-Fa-f](?:_?[0-9A-Fa-f])*\z/)
      true
    end

    # Ansible.builtin.apt_key's all_keys, mirrored: every key id in
    # the effective keyring, via `apt-key adv --list-public-keys
    # --keyid-format=long` + parse_output_for_keys - and, like it, the
    # list is shortened to last-8 ids whenever the module runs in
    # short_format (an 8-char id: - the shortening lands in the
    # before/after arrays of every result, success or failure, which is
    # the shape ansible reports; cowops.debian-mysql's 8-char MySQL id
    # showed krikri's unshortened 16-char ids in those arrays, issue
    # #1132). Returns the {:keys, :failure} pair: :failure is set when
    # the listing itself fails (Ansible fails the task with "Unable to
    # list public keys" plus the run_command context - see
    # #list_failure), :keys otherwise. The listing runs through the
    # get_bin_path-resolved binary exactly like every other apt-key
    # call; stderr stays captured, never discarded, because the
    # failure result quotes it.
    private def all_keys_list(short_format : Bool) : NamedTuple(keys: Array(String)?, failure: NamedTuple(exit_code: Int32, stdout: String, stderr: String)?)
      result = remote_exec("#{@apt_key_bin} #{keyring_flag}adv --list-public-keys --keyid-format=long")
      return {keys: nil, failure: result} if result[:exit_code] != 0

      {keys: parse_output_for_keys(result[:stdout], short_format), failure: nil}
    end

    # Ansible.builtin.apt_key compares the wanted id against the
    # all_keys listing, which its parse_output_for_keys has already
    # shortened when the module runs in short_format (an 8-char id:) -
    # the short id is by definition the last 8 chars of the 16-char
    # long id (or 40-char fingerprint) that --keyid-format=long prints.
    # The ends-with match is the same comparison without assuming the
    # list was pre-shortened, and also covers mixed-length listings (a
    # 40-char fingerprint element beside 16-char long ids) plus a
    # hypothetical 8-char element (trivial exact match). Both sides are
    # already uppercase hex (parse_key_id uppercases; gpg prints
    # uppercase), but upcasing here costs nothing and keeps the
    # comparison case-insensitive.
    private def key_id_in_keys?(parsed : NamedTuple(key_id: String, fingerprint: String, short_key_id: String, short_format: Bool), keys : Array(String)) : Bool
      wanted = parsed[:short_format] ? parsed[:short_key_id] : parsed[:fingerprint]
      keys.any? { |key| key.upcase.ends_with?(wanted) }
    end

    private def remove_key : PluginResult
      # Same check-mode gate as add_key: apt_key.py's remove path sets
      # changed=true when the key is listed and skips the actual
      # `apt-key del` (and its after re-list) under check mode.
      check_mode = true?(@params["_ansible_check_mode"]?)

      raw_id_param = @params["id"]?
      key_id = (raw_id_param.nil? || raw_id_param.empty?) ? nil : raw_id_param

      # Real apt_key.py's main() derives the key id from url:/data:/file:
      # material BEFORE the state branches (`if not key_id: if keyserver:
      # fail "Missing key_id, required with keyserver."; if url: data =
      # download_key(...); if filename: get_key_id_from_file elif data:
      # get_key_id_from_data`), so `apt_key: {url: ..., state: absent}`
      # resolves the id from the material the url points at and removes
      # that key without any id: at all - mircomasa.filebeat's temporary
      # elasticsearch-key task is exactly that shape (live-verified vs
      # 2.19.11: it runs ok, changed=false when the key isn't in the
      # keyring). With no material either, the derivation leaves the id
      # unresolved and parse_key_id(None) fails "Invalid key_id" with
      # id: null (or the raw "" when id: was given empty) - the same
      # shape the add path takes, no "Missing required parameter" text.
      keyserver = @params["keyserver"]?
      if key_id.nil? && keyserver
        return PluginResult.new(changed: false, failed: true, msg: "Missing key_id, required with keyserver.")
      end

      url = @params["url"]?
      data = @params["data"]?
      file_raw = @params["file"]?
      file_path = file_raw ? expand_tilde(file_raw) : nil

      unless key_id
        tmp = File.tempfile(".krikri-playbook-apt-key-", nil)
        tmp_path = tmp.path
        tmp.close
        begin
          staged_result = stage_key_material(url, data, file_path, tmp_path)
          return staged_result if staged_result
          if file_path || data
            derived = file_path ? get_key_id_from_file(file_path) : get_key_id_from_data(tmp_path)
            if derived[:exit_code] != 0
              return key_extraction_failure(file_path, derived)
            end
            key_id = derived[:key_id]
          end
        ensure
          File.delete(tmp_path) rescue nil
        end
      end

      parsed = key_id ? parse_key_id(key_id) : nil
      return invalid_key_id_failure(key_id || raw_id_param) unless parsed
      # Same pairing as the add path: a parsed id only exists when the
      # raw one does.
      key_id = key_id || raise "apt_key: parsed key id without a raw id"

      # Real apt_key.py's state=absent path: before = all_keys (NOT the
      # `apt-key list` fingerprint text #key_present? used to scan - that
      # helper is only called on Ansible's add path... which never calls it
      # either), membership check via key_id_in_keys?, del by SHORT id,
      # then an after re-list only when a key was actually removed.
      lists = all_keys_list(parsed[:short_format])
      if failure = lists[:failure]
        return list_failure(failure)
      end
      before_keys = lists[:keys] || raise "apt_key: listing without keys"

      unless key_id_in_keys?(parsed, before_keys)
        return apt_key_result(false, key_id, parsed, before_keys, nil)
      end

      return apt_key_result(true, key_id, parsed, before_keys, nil) if check_mode

      # Ansible's remove_key: `apt-key [--keyring <path>] del <short_id>`
      # under the resolved binary, its failure "Unable to remove a key
      # with id <short_id>" carrying cmd/rc/stdout/stderr - and only the
      # SHORT id ever reaches the command, whatever form id: arrived in.
      result = remote_exec("#{@apt_key_bin} #{keyring_flag}del #{Shell.single_quote(parsed[:short_key_id])}")
      unless result[:exit_code] == 0
        failure = PluginResult.new(changed: false, failed: true,
          msg: "Unable to remove a key with id #{parsed[:short_key_id]}",
          key_order: ["changed", "msg", "cmd", "rc", "key_id", "stdout", "stderr", "stdout_lines", "stderr_lines"])
        failure.extra["cmd"] = JSON::Any.new("#{@apt_key_bin}#{keyring_display_flag} del #{parsed[:short_key_id]}")
        failure.extra["rc"] = JSON::Any.new(result[:exit_code].to_i64)
        failure.extra["key_id"] = JSON::Any.new(parsed[:key_id])
        failure.extra["stdout"] = JSON::Any.new(result[:stdout])
        failure.extra["stderr"] = JSON::Any.new(result[:stderr])
        failure.extra["stdout_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stdout]).to_json)
        failure.extra["stderr_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(result[:stderr]).to_json)
        return failure
      end

      relist = all_keys_list(parsed[:short_format])
      if failure = relist[:failure]
        return list_failure(failure)
      end
      after_keys = relist[:keys] || raise "apt_key: listing without keys"
      if key_id_in_keys?(parsed, after_keys)
        return verification_failure(true,
          "apt-key did not return an error, but the key was not removed (check that the id is correct and *not* a subkey)",
          key_id, parsed, before_keys, after_keys)
      end

      apt_key_result(true, key_id, parsed, before_keys, after_keys)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::AptKeyPlugin.new(config)
plugin.run
