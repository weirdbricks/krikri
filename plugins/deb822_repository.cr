#!/usr/bin/env crystal

require "json"
require "digest/sha256"
require "http/client"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/http_download"
require "../src/krikri/plugin_helpers/deb822_repository_content"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/fetch_tempfile"

module Krikri
  # Deb822_repository plugin - adds/removes a DEB822-format (`.sources`)
  # APT repository file. Compatible with (a subset of) Ansible's
  # ansible.builtin.deb822_repository module (ansible-core 2.15+, the
  # modern replacement for a plain apt_repository: source line, now what
  # current NodeSource/Docker-style install docs tell users to write).
  #
  # Real gap found benchmarking geerlingguy.nodejs's own "Add NodeSource
  # repositories for Node.js." task, which uses exactly this module -
  # previously entirely unimplemented (already flagged in
  # KNOWN_MISSING.md from geerlingguy.docker hitting the same gap: its
  # own "Add or remove Docker repository." task skipped identically).
  # With the repo never actually added, apt-get never sees the
  # NodeSource suite at all, so "Ensure Node.js and npm are installed."
  # fails outright (`nodejs=20.x*` isn't available from any configured
  # source) - not a silent divergence, a hard failure with no
  # obvious tie back to the skipped task.
  #
  # Supported parameters (the core shape both geerlingguy.docker and
  # geerlingguy.nodejs actually write, plus every other real DEB822 key
  # Ansible's own module supports: architectures, trusted, enabled,
  # allow_insecure, allow_downgrade_to_insecure, allow_weak, pdiffs,
  # by_hash, languages, targets, check_date, check_valid_until,
  # date_max_future, exclude/include (ansible-core 2.21+), and
  # inrelease_path - closed across a proactive scope-cut audit pass and
  # a later param-coverage pass, verified against the Ansible module's own
  # source for exact field-name/value-format conversion. Note
  # inrelease_path IS written to the file by Ansible (as
  # "Inrelease-Path:" - the module never pops it from params, unlike
  # mode/state), so this plugin writes it too rather than consuming it.
  # List-typed params (uris/suites/components/types/architectures/
  # languages/targets/exclude/include) accept both a real YAML list
  # (arriving as a JSON-array-shaped string after task-param
  # substitution) and a comma-separated scalar, matching Ansible's
  # own check_type_list backward compat):
  # - name (required): base filename under /etc/apt/sources.list.d/,
  #   written as <name>.sources
  # - types: deb (default) | deb-src | "deb deb-src" - elements validated
  #   against [deb, deb-src] like Ansible's own choices check
  # - uris: the repo URL(s), space-separated if more than one (optional
  #   - Ansible accepts a name-only task and writes just the
  #   X-Repolib-Name header + the Types default)
  # - suites: distro suite/codename(s) (optional)
  # - components: repo component(s), e.g. "main"
  # - signed_by: a path to an *already-local* keyring/armored-key file,
  #   OR a URL - fetched (binary-safe, redirect-aware, matching
  #   get_url.cr's own response.body_io streaming rather than a UTF-8-
  #   decoding String read), stored as `.asc` (ASCII-armored) or `.gpg`
  #   (binary) under `/etc/apt/keyrings/<name>{.asc,.gpg}` (Ansible's
  #   own naming convention - no `gpg --dearmor` involved, the fork stores
  #   armored keys verbatim) - the *local* path is what actually lands in
  #   the rendered Signed-By: field after the key has been fetched and
  #   stored. OR inline ASCII-armored GPG key text, detected by its
  #   "-----BEGIN PGP" leading bytes and rendered as a Deb822 folded
  #   multi-line value (indented continuation lines, matching
  #   Ansible's own format_multiline). OR one or more key fingerprints,
  #   written through verbatim (commas, spacing and all - the module only
  #   special-cases a path and a URL, everything else is a plain string).
  # - state: present (default) | absent
  # - mode: applied to the resulting file (default "0644", matching
  #   Ansible's own module default) - and, like
  #   AnsibleModule.set_mode_if_different, applied on EVERY run, so a
  #   pre-existing file whose content already matches but whose mode
  #   drifted still reports changed (and gets chmodded).
  #
  # Idempotency: compares the fully-rendered file content against
  # whatever's already on disk at the target path - matching
  # Ansible's own module, which rewrites (not merges) the whole file
  # and reports changed based on a content diff.
  #
  # Dependency gate: the Ansible module is Python and imports
  # `debian.deb822` unconditionally right after its own module-arg
  # validation, and a target whose interpreter cannot import it walks a
  # ladder (see python3_debian_gate) that ends either on a respawn under a
  # system interpreter that HAS the bindings or on one of its refusals.
  # Reproducing only the ladder's last refusal (missing_required_lib) made
  # geerlingguy.rabbitmq's "Add Erlang repository" report the library
  # import failure where real reports "python3-debian is not installed,
  # and install_python_debian is False" (issue #2077). This plugin
  # previously skipped the gate entirely and happily wrote the file,
  # reporting changed=1 where Ansible reports a failed (often
  # ignore_errors'd) task - found via krikri-playbook-generator's fixed
  # generic dependency set, which does NOT preinstall python3-debian in
  # its real-ansible container.
  class Deb822RepositoryPlugin < BasePlugin
    # ansible.builtin.deb822_repository's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.deb822_repository). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[allow_downgrade_to_insecure allow_insecure allow_weak by_hash check_date
        check_valid_until enabled install_python_debian pdiffs trusted]
    end

    # Every bool option here defaults to None in Ansible's argspec, so an
    # explicit null skips type validation there (see
    # BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[allow_downgrade_to_insecure allow_insecure allow_weak by_hash check_date
        check_valid_until enabled pdiffs trusted]
    end

    SOURCES_LIST_D = "/etc/apt/sources.list.d"
    KEYRINGS_DIR   = "/etc/apt/keyrings"

    # Real deb822_repository's success dict insertion order (both exits).
    DEB822_ORDER = %w[repo changed dest key_filename]

    BOOL_PARAMS = %w[allow_downgrade_to_insecure allow_insecure allow_weak by_hash check_date
      check_valid_until enabled pdiffs trusted]
    LIST_PARAMS = %w[types uris suites components architectures languages targets exclude include]

    @slug : String = ""

    # Stand-ins for the module's /etc/apt constants, for specs that own a
    # scratch tree the way apt_repository's _sources_list/_sources_list_d
    # do - the real write path needs root.
    private def sources_list_d : String
      @params["_sources_list_d"]? || SOURCES_LIST_D
    end

    private def keyrings_dir : String
      @params["_keyrings_dir"]? || KEYRINGS_DIR
    end

    def execute : PluginResult
      validate_bool_params!
      # Ansible rejects ANY parameter outside its own argument_spec
      # at module-arg validation, before any action runs (ansible-core
      # 2.15 has no body_string/body - a body-only task fails with
      # "Unsupported parameters", it does not write the file). Found via
      # the podman-diff deb822_repository_edge_cases V5 harness case.
      # install_python_debian is core 2.20+'s python3-debian auto-install
      # toggle (the happy-path kpg fixture passes it explicitly) - it is
      # accepted like any other argspec option and popped before rendering,
      # never written into the .sources file. check_mode/diff_mode/
      # _verbosity/_environment are engine-internal
      # keys injected by the executor (see build_plugin_config), not
      # part of Ansible's argument_spec, so none are rejected. Every
      # engine-internal key carries a leading underscore - __krikri_remote_tty
      # rides with EVERY remote dispatch (see executor_run_loop.cr) - so the
      # whole prefix is exempt, the way dnf/yum/systemd already do it
      # (issue #1771).
      deb822_supported = {"allow_downgrade_to_insecure", "allow_insecure", "allow_weak", "architectures", "by_hash", "check_date", "check_valid_until", "components", "date_max_future", "enabled", "exclude", "include", "inrelease_path", "install_python_debian", "languages", "mode", "name", "pdiffs", "signed_by", "state", "suites", "targets", "trusted", "types", "uris"}
      deb822_internal = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment"}
      # Ansible collects unsupported params but reports them LAST, so a
      # missing-required or choices error beats a typo'd parameter (see
      # dnf.cr).
      unsupported = @params.keys.reject { |k| deb822_supported.includes?(k) || deb822_internal.includes?(k) || k.starts_with?("_") }
      unsupported_rejection : PluginResult? = nil
      unless unsupported.empty?
        unsupported_rejection = PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unsupported parameters for (ansible.builtin.deb822_repository) module: #{unsupported.sort.join(", ")}. " \
               "Supported parameters include: #{deb822_supported.to_a.sort.join(", ")}."
        )
      end

      name = @params["name"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: name") unless name

      # Ansible's own argument_spec validates `types` elements
      # against choices=[deb, deb-src] and FAILS the task (changed=False)
      # on anything else - it does not silently write the invalid value.
      # uris/suites are NOT required by Ansible: a name-only task
      # succeeds and writes just X-Repolib-Name + the Types: deb default.
      # This is argspec-level validation (fires for state=absent too,
      # like every choices check inside AnsibleModule's init).
      if types = @params["types"]?
        bad = parse_list_param(types).reject { |type| %w[deb deb-src].includes?(type) }
        return PluginResult.new(changed: false, failed: true, msg: "value of types must be one or more of: deb, deb-src. Got no match for: #{bad.join(", ")}") unless bad.empty?
      end

      # unsupported-params is reported only after every other spec check
      return unsupported_rejection if unsupported_rejection

      # The Ansible module's `from debian.deb822 import Deb822` runs right
      # after its own argspec validation and before ANY state handling,
      # so a python3-debian-less target fails identically for
      # state=present and state=absent (and in check mode).
      if gate = python3_debian_gate
        return gate
      end

      state = @params["state"]? || "present"
      @slug = slug_for(name)
      target = File.join(sources_list_d, "#{@slug}.sources")
      check_mode = true?(@params["_ansible_check_mode"]?)

      if state == "absent"
        return remove(target, check_mode)
      end

      add(target, check_mode)
    end

    # The Ansible module's unconditional `from debian.deb822 import Deb822`,
    # under the interpreter the module itself runs under. A failed import
    # does NOT fail the task yet: real probes /usr/bin/python3 and
    # /usr/bin/python for the bindings and respawns under the first one that
    # has them, so a target whose pinned/discovered interpreter lacks
    # python3-debian still runs the task whenever a system interpreter has
    # it. Only when none does does the ladder reach its refusals, in real's
    # order: check mode (an auto-install would itself be a change),
    # install_python_debian=False, the auto-install, and finally
    # missing_required_lib with the import error. The respawn probe is
    # the shared helper (real's probe also imports ansible.module_utils.basic
    # from its payload PYTHONPATH, which a target without Ansible cannot
    # satisfy - issue #3099).
    private def python3_debian_gate : PluginResult?
      module_python = Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python
      gate = Krikri.missing_python_library("python3-debian", "debian.deb822", module_python)
      return nil unless gate
      return nil if python3_debian_visible_from_system_python?

      if true?(@params["_ansible_check_mode"]?)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "python3-debian must be installed to use check mode. If run with install_python_debian, this module can auto-install it."
        )
      end

      unless true?(@params["install_python_debian"]?)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "python3-debian is not installed, and install_python_debian is False"
        )
      end

      if failure = auto_install_python3_debian
        return failure
      end
      return nil if python3_debian_visible_from_system_python?

      PluginResult.new(
        changed: false,
        failed: true,
        msg: gate[:msg],
        _ansible_error_detail: gate[:detail],
      )
    end

    # The two interpreters real's respawn probe hardcodes.
    SYSTEM_PYTHONS = ["/usr/bin/python3", "/usr/bin/python"]

    private def python3_debian_visible_from_system_python? : Bool
      !Krikri.respawn_interpreter_for_module(SYSTEM_PYTHONS, "debian").nil?
    end

    # deb822_repository's install_python_debian(): get_bin_path('apt',
    # required=True), then `apt update`, then `apt install python3-debian -y
    # -q`, each failure reported as fail_json with only that command's
    # stripped stderr (note real's stray space before the install's colon).
    private def auto_install_python3_debian : PluginResult?
      apt = find_required_binary("apt")
      unless apt
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("apt"))
      end

      update = remote_exec("#{Shell.quote_arg(apt)} update")
      if update[:exit_code] != 0
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed update while auto installing python3-debian due to '#{update[:stderr].strip}'"
        )
      end

      install = remote_exec("#{Shell.quote_arg(apt)} install python3-debian -y -q")
      return nil if install[:exit_code] == 0
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Failed to auto-install python3-debian due to : '#{install[:stderr].strip}'"
      )
    end

    # Ansible's own filename slug: reuses a legacy-normalized
    # <name>.sources (lowercased, [_\s]+ → '-', non-[a-z0-9-] stripped)
    # when one already exists on disk, else name with spaces → '-'.
    # Ansible never writes a filename containing a space.
    private def slug_for(name : String) : String
      legacy = name.downcase.gsub(/[_\s]+/, "-").gsub(/[^a-z0-9-]/, "")
      return legacy if File.exists?(File.join(sources_list_d, "#{legacy}.sources"))
      name.gsub(' ', "-")
    end

    # The params the module turns into Deb822 fields, in the value shapes
    # its own `for key, value in sorted(params.items())` loop produces:
    # bools become literal yes/no (real APT's deb822 parser, and this
    # codebase's own `true?`, both read yes/no and true/false
    # interchangeably), lists are space-joined, and an explicit null is
    # skipped entirely (`if value is None: continue`) - never written as
    # "no" or as an empty field.
    private def build_values(signed_by_value : String?) : Hash(String, String)
      n = @params["name"]? || raise "deb822_repository: name is required"
      values = {} of String => String

      add_bool_values(values)
      add_list_values(values)
      # date_max_future is `type: int`, so the module writes
      # str(int(value)): the wire text "007" reaches the file as "7".
      if param_given?("date_max_future") && (raw = @params["date_max_future"]?)
        values["date_max_future"] = raw.to_i64?.try(&.to_s) || raw
      end
      values["inrelease_path"] = @params["inrelease_path"] if param_given?("inrelease_path")
      values["name"] = n
      values["signed_by"] = signed_by_value if signed_by_value

      # Ansible's `if value.count('\n') > 0: value = format_multiline(value)`
      # applies to EVERY field, not just the inline key: any value with a
      # newline in it becomes a Deb822 folded continuation block.
      values.each do |param, value|
        values[param] = format_multiline(value) if value.includes?('\n')
      end

      values
    end

    private def add_bool_values(values : Hash(String, String)) : Nil
      BOOL_PARAMS.each do |param|
        values[param] = "#{true?(@params[param]?) ? "yes" : "no"}" if param_given?(param)
      end
    end

    private def add_list_values(values : Hash(String, String)) : Nil
      LIST_PARAMS.each do |param|
        default = param == "types" ? "deb" : nil
        value = param_given?(param) ? @params[param]? : default
        values[param] = parse_list_param(value).join(' ') if value
      end
    end

    # List-typed params are documented LIST types in the Ansible module's
    # own argument_spec, so a real YAML list arrives here as a
    # JSON-array-shaped string after task-param substitution - parse it
    # with the same convention as unarchive.cr/rpm_key.cr's
    # parse_list_param (JSON array first, then comma-split for a plain
    # scalar, matching Ansible's own check_type_list backward-compat
    # behavior). ONLY valid JSON - never a Python-repr repair pass: a
    # value that merely LOOKS like a container is a plain STRING in
    # ansible-core (live-verified vs ansible-playbook 2.19.11, see
    # apt.cr's parse_package_names); a whole-value `{{ list_var }}`
    # container arg arrives as the double-quoted JSON the wire
    # serialized it to (see substitute_task_params's whole-single-span
    # comment). A naive comma-split or
    # comma→space substitution mangled a real list's brackets/quotes
    # into the rendered field.
    private def parse_list_param(raw : String?) : Array(String)
      return [] of String unless raw
      if raw.starts_with?('[')
        (Array(String).from_json(raw) rescue nil).try { |parsed| return parsed }
      end
      raw.split(",").map(&.strip).reject(&.empty?)
    end

    # Ansible's own format_multiline: strips whitespace, replaces
    # empty lines with '.', indents each line with 4 spaces, then
    # prepends a leading newline so the whole block becomes a Deb822
    # folded continuation value after "Signed-By:" (or whichever field
    # carried the newline).
    private def format_multiline(raw : String) : String
      folded = raw.strip.lines.map do |line|
        stripped = line.strip
        "    #{(stripped.empty? ? "." : stripped)}"
      end
      "\n" + folded.join("\n")
    end

    # The Signed-By value plus what the module reports as key_filename,
    # following write_signed_by_key's return tuple:
    # {value, key_filename, changed, failure}.
    private def resolve_signed_by(check_mode : Bool) : {String?, String?, Bool, PluginResult?}
      raw = @params["signed_by"]?
      return {nil, nil, false, nil} if raw.nil? || explicit_null_param?("signed_by")

      # 1. Local path - os.path.isfile's branch returns the path as BOTH
      #    the value and key_filename (the module hands the caller the
      #    file it "wrote", even though it wrote nothing).
      return {raw, raw, false, nil} if File.file?(raw)

      # 2. URL - fetched (redirect-aware), stored as .asc (armored) or
      #    .gpg (binary) under /etc/apt/keyrings/<slug>{.asc,.gpg},
      #    returning the local path for Signed-By:.
      if url_signed_by?(raw)
        value, changed, failure = fetch_url_signed_by(raw, check_mode)
        return {nil, nil, false, failure} if failure
        return {value, value, changed, nil}
      end

      # 3. Not a file, not a URL: inline ASCII-armored key text, a key
      #    fingerprint or anything else the module simply passes through
      #    verbatim (write_signed_by_key's last branch) - commas and
      #    spacing are never normalized, and an empty string still
      #    renders an empty Signed-By: line.
      {raw, nil, false, nil}
    end

    private def url_signed_by?(raw : String) : Bool
      scheme = URI.parse(raw).scheme
      !scheme.nil? && %w[http https].includes?(scheme.downcase)
    end

    # write_signed_by_key's URL branch. Ansible downloads even in check
    # mode (the KEYRING WRITE is what it skips), so a broken URL fails a
    # --check run and the .asc/.gpg choice follows the payload's real
    # bytes instead of a guess.
    private def fetch_url_signed_by(url : String, check_mode : Bool) : {String?, Bool, PluginResult?}
      tmp = signed_by_temp_path
      begin
        download_binary(url, tmp)
      rescue ex
        discard_signed_by_temp(tmp)
        return {nil, false, fetch_failure(ex)}
      end

      if File.exists?(tmp) && File.size(tmp) == 0
        discard_signed_by_temp(tmp)
        return {url, false, nil}
      end

      filename = signed_by_key_filename(tmp)
      changed, failure = install_signed_by_key(tmp, filename, check_mode)
      discard_signed_by_temp(tmp)
      return {nil, false, failure} if failure
      {filename, changed, nil}
    end

    # is_armored() looks for the marker anywhere in the payload.
    private def signed_by_key_filename(tmp : String) : String
      armored = File.read(tmp).includes?("-----BEGIN PGP PUBLIC KEY BLOCK-----")
      File.join(keyrings_dir, "#{@slug}.#{armored ? "asc" : "gpg"}")
    end

    private def install_signed_by_key(tmp : String, filename : String, check_mode : Bool) : {Bool, PluginResult?}
      changed = false
      unless File.exists?(filename) && sha256_of(filename) == sha256_of(tmp)
        ensure_keyrings_dir(check_mode)
        if failure = store_signed_by_key(tmp, filename, check_mode)
          return {false, failure}
        end
        changed = true
      end
      mode_changed, mode_failure = set_mode_if_different(filename, "0644", check_mode)
      return {false, mode_failure} if mode_failure
      {changed || mode_changed, nil}
    end

    private def store_signed_by_key(tmp : String, filename : String, check_mode : Bool) : PluginResult?
      return nil if check_mode
      atomic_move_failure(tmp, filename)
    end

    private def discard_signed_by_temp(tmp : String) : Nil
      File.delete(tmp) if File.exists?(tmp)
    end

    # binary-safe download with redirect following — response.body_io
    # streamed straight to disk. Delegates to the shared HTTPDownload
    # helper (also used by get_url.cr) so the two plugins share one
    # redirect-tracking implementation and can't drift apart. Many real
    # key URLs (keys.openpgp.org, packages.*) redirect at least once, and
    # without redirect following every such key download silently fails.
    private def download_binary(url : String, dest : String) : Nil
      options = PluginHelpers::HTTPDownload::Options.new(
        follows_308_redirect: PluginHelpers::UrllibRedirect.follows_308_for(@vars))
      PluginHelpers::HTTPDownload.download(url, dest, options)
    end

    # The module stages the key with tempfile.mkstemp(dir=module.tmpdir):
    # under the remote tmp dir when it resolved, else the system temp dir
    # (and #atomic_move's EXDEV fallback covers the cross-device rename).
    private def signed_by_temp_path : String
      dir = module_remote_tmp || Dir.tempdir
      Dir.mkdir_p(dir)
      File.join(dir, "deb822-signed-by-#{Process.pid}-#{Random::Secure.hex(6)}.tmp")
    end

    # tempfile.mkstemp(dir=module.tmpdir): the executor's per-task
    # ansible-tmp dir with Python's default "tmp" prefix and 8 random
    # chars. The staged file carries 0666 & ~umask so a not-yet-existing
    # dest lands with the mode real's atomic_move creating branch gives it.
    private def stage_repo_content(content : String) : String
      dir = PluginHelpers::FetchTempfile.module_tmpdir
      stage = PluginHelpers::FetchTempfile.create("tmp", "", dir)
      begin
        File.write(stage, content, perm: 0o600)
        File.chmod(stage, 0o666 & ~creation_umask)
      rescue ex
        File.delete(stage) if File.exists?(stage)
        PluginHelpers::FetchTempfile.cleanup_module_tmpdir(dir)
        raise ex
      end
      stage
    end

    # basic.py's atomic_move crashes the module on an uncaught exception;
    # Ansible's crash wrapper joins the outer message with the chained
    # OSError cause, which is what real's fatal msg carries.
    private def atomic_move_failure(src : String, dest : String) : PluginResult?
      atomic_move(src, dest)
      nil
    rescue ex : AtomicMoveCrash
      PluginResult.module_crash(ex.detail)
    rescue ex : AtomicMoveError
      PluginResult.module_crash(ex.crash_detail)
    end

    private def sha256_of(path : String) : String?
      Digest::SHA256.hexdigest(File.read(path))
    rescue File::Error
      nil
    end

    # The RuntimeError the module raises when open_url fails. Ansible's
    # 2.21 exception chain renders it as "<RuntimeError>: <cause>", with
    # the left side's trailing period stripped - and because it is an
    # UNCAUGHT exception rather than a fail_json, the task reports it as
    # the module crash brief: "Could not fetch signed_by key: <urllib
    # text>".
    #
    # HTTPDownload's FetchError carries fetch_url's own info['msg'] text
    # ("Request failed: ..." for a urllib URLError, "Connection failure:
    # ..." for an OSError); the module uses open_url, whose exception str
    # is the bare urllib text, so that wrapper prefix comes back off.
    private def fetch_failure(ex : Exception) : PluginResult
      detail = case ex
               when PluginHelpers::HTTPDownload::FetchError
                 case ex.kind
                 when PluginHelpers::HTTPDownload::FetchError::Kind::HttpError
                   ex.info_msg
                 when PluginHelpers::HTTPDownload::FetchError::Kind::UrlError
                   ex.info_msg.sub(/\ARequest failed: /, "")
                 else
                   ex.info_msg.sub(/\AConnection failure: /, "")
                 end
               else
                 ex.message || ""
               end
      PluginResult.module_crash("Could not fetch signed_by key: #{detail}")
    end

    # Ansible's ensure_keyrings_dir: create /etc/apt/keyrings 0755 when
    # missing (never in check mode) and reconcile its attributes - both
    # count as a change.
    private def ensure_keyrings_dir(check_mode : Bool) : Bool
      dir = keyrings_dir
      changed = false
      unless Dir.exists?(dir)
        Dir.mkdir_p(dir) unless check_mode
        changed = true
      end
      if Dir.exists?(dir)
        begin
          if File.info(dir).permissions.value != 0o755
            File.chmod(dir, 0o755) unless check_mode
            changed = true
          end
        rescue File::Error
        end
      end
      changed
    end

    private def add(target : String, check_mode : Bool) : PluginResult
      signed_by_value, key_filename, key_changed, failure = resolve_signed_by(check_mode)
      return failure if failure

      new_content = PluginHelpers::Deb822RepositoryContent.render(build_values(signed_by_value))
      existing = File.exists?(target) ? File.read(target) : nil
      content_changed = existing != new_content

      if content_changed && !check_mode
        Dir.mkdir_p(sources_list_d)
        # atomic_move's fresh-dest mode is 0666 & ~umask (Crystal's
        # File.write default is 0644), which is what a task whose mode:
        # never lands - an invalid one, or an explicit null - leaves
        # behind and reports in its result's stat block.
        stage = stage_repo_content(new_content)
        begin
          if failure = atomic_move_failure(stage, target)
            return failure
          end
        ensure
          File.delete(stage) if File.exists?(stage)
          PluginHelpers::FetchTempfile.cleanup_module_tmpdir(File.dirname(stage))
        end
      end

      # set_mode_if_different runs on EVERY exit, not just when the
      # content moved: a file whose bytes already match but whose mode
      # drifted is still a change real reports (and chmods).
      mode_changed, mode_failure = set_mode_if_different(target, sources_mode, check_mode)
      return mode_failure if mode_failure

      # ansible-core 2.19.11 deb822_repository exits (both success
      # exits, present AND absent, live-verified in check mode via
      # register + to_json) with exactly:
      #   exit_json(repo=repo, changed=changed, dest=sources_filename,
      #             key_filename=signed_by_filename)
      # - no msg, and `repo` FIRST (it is the file content). key_filename
      # is the downloaded keyring path when signed_by was a URL or a
      # local file, None for an inline key or fingerprint.
      result = PluginResult.new(changed: content_changed || key_changed || mode_changed,
        failed: false, repo: new_content, dest: target,
        key_filename: key_filename, key_order: DEB822_ORDER)
      # exit_json's add_path_info graft: the dest's stat block rides the
      # result whenever the file exists at exit time.
      add_path_info(result, target)
      result
    end

    # `mode` is `type: raw` with a "0644" default; an explicit null makes
    # the module skip set_mode_if_different entirely.
    private def sources_mode : String?
      return nil if explicit_null_param?("mode")
      @params["mode"]? || "0644"
    end

    # AnsibleModule.set_mode_if_different, as the deb822 module calls it
    # (always, with the task's mode and check_mode honoured). Returns
    # {changed, failure}.
    private def set_mode_if_different(path : String, mode : String?, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless mode
      # check_file_absent_if_check_mode: a --check run against a file that
      # is not there yet is a change without ever parsing the mode.
      return {true, nil} if check_mode && !File.exists?(path)

      prev = lstat_mode_bits(path)
      return {false, nil} unless prev

      target = begin
        if numeric = python_octal_mode(mode)
          numeric
        elsif !valid_symbolic_mode?(mode)
          raise InvalidModeError.new("mode must be in octal or symbolic form")
        else
          resolve_symbolic_mode(prev, mode)
        end
      rescue InvalidModeError
        return {false, mode_failure(path, mode)}
      end

      return {false, nil} if target == prev
      return {true, nil} if check_mode

      begin
        File.chmod(path, target)
      rescue ex : File::Error
        return {false, PluginResult.module_crash(PluginHelpers::FileAttrs.os_error_text(ex, path))}
      end
      {true, nil}
    end

    # basic.py's _symbolic_mode_to_octal validation: USERS_RE ^[ugo]+$
    # (an empty user list, or "a", means all) and PERMS_RE
    # ^[rwxXstugo]*$ for each operator-separated permission section. A
    # clause with no operator still has its user list checked ("zzz"
    # fails), which resolve_symbolic_mode's narrower per-clause check
    # lets through.
    private def valid_symbolic_mode?(mode : String) : Bool
      mode.split(',').each do |clause|
        sections = clause.split(/[+=-]/, remove_empty: false)
        users = sections.shift? || ""
        users = "ugo" if users.empty? || users == "a"
        return false unless users.matches?(/\A[ugo]+\z/)
        sections.each do |perms|
          return false unless perms.matches?(/\A[rwxXstugo]*\z/)
        end
      end
      true
    end

    # basic.py's int(mode, 8): an all-octal string is that many bits,
    # leading zero or not, and a "0o"/"0O" prefix is accepted. Anything
    # else is a symbolic mode.
    private def python_octal_mode(mode : String) : Int32?
      PluginHelpers::FileAttrs.parse_mode(mode)
    end

    # fail_json(path=..., msg='mode must be in octal or symbolic form',
    # details=to_native(e)) - the ValueError's own text lands in
    # `details`, while the [ERROR] block carries the msg alone.
    private def mode_failure(path : String, mode : String) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: "mode must be in octal or symbolic form")
      result.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{mode}")
      result.extra["path"] = JSON::Any.new(path)
      add_path_info(result, path)
      result
    end

    private def remove(target : String, check_mode : Bool) : PluginResult
      changed = false

      if File.exists?(target)
        File.delete(target) unless check_mode
        changed = true
      end

      # Ansible's state=absent ALSO removes the downloaded
      # signed_by keyrings (<slug>.asc / <slug>.gpg under
      # /etc/apt/keyrings/) - independently of whether the .sources file
      # itself exists - and reports changed if either side was removed.
      {"asc", "gpg"}.each do |ext|
        keyring = File.join(keyrings_dir, "#{@slug}.#{ext}")
        next unless File.exists?(keyring)
        File.delete(keyring) unless check_mode
        changed = true
      end

      # Real absent exit (verified from module source, matching the
      # live-verified shape): repo=None, dest still reported, and
      # key_filename left at the last probed ext (.gpg) even when
      # nothing existed - the "already absent" no-op carries the SAME
      # shape, no msg.
      result = PluginResult.new(changed: changed, failed: false, repo: nil, dest: target,
        key_filename: File.join(keyrings_dir, "#{@slug}.gpg"), key_order: DEB822_ORDER)
      # A --check run exits before deleting anything, so add_path_info
      # still reports the .sources file's stats.
      add_path_info(result, target)
      result
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::Deb822RepositoryPlugin.new(config)
plugin.run
