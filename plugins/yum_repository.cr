#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/yum_repo_ini"

module Krikri
  # Yum_repository plugin - manages .repo files under /etc/yum.repos.d/.
  # Compatible with Ansible's ansible.builtin.yum_repository module.
  #
  # Supported parameters:
  # - name: repository id / INI section name (required)
  # - description: human-readable text - written as the `name =` key
  #   INSIDE the file (a real, confirmed quirk: the module's own `name`
  #   param is the id/section, `description` is what ends up as the
  #   `name=` field in yum.conf terms - verified against
  #   ansible-playbook's actual file output, not assumed)
  # - baseurl / mirrorlist / metalink: at least one required when
  #   state=present (matches Ansible's own validation). `baseurl`/
  #   `gpgkey` are comma-separated lists (Ansible's own `type: list`) -
  #   Ansible joins them with `\n` before handing the value to
  #   Python's `configparser`, which itself then renders a multi-line
  #   value as a tab-indented continuation line
  #   (`baseurl = http://a\n\thttp://b\n`, verified directly against real
  #   `configparser` output, not assumed), not a bare embedded newline -
  #   `exclude`/`includepkgs` below stay space-joined on one line instead,
  #   a real, different treatment verified against Ansible's own
  #   source (`'\n'.join(v)` vs `' '.join(v)`).
  #
  #   NOTE the module's diff payload does NOT use that writer: YumRepo.dump
  #   renders each value with a bare newline (no tab), which is why --diff
  #   shows `baseurl = a` / `b` on two unindented lines while the file on
  #   disk carries the tab. Both views live in YumRepoIni (#dump vs
  #   #content).
  # - gpgcheck / enabled / countme / enablegroups / keepalive /
  #   module_hotfixes / protect / repo_gpgcheck / s3_enabled /
  #   skip_if_unavailable / ssl_check_cert_permissions / sslverify /
  #   async: booleans, rendered as 1/0. `async` is deprecated (removed in
  #   ansible-core 2.22) but still written to the file while it exists
  #   there - real 2.21.6 output for `async: true` starts the section with
  #   `async = 1`, and `async: false` writes `async = 0`.
  # - gpgkey (see baseurl above) / exclude / includepkgs: lists,
  #   `exclude`/`includepkgs` space-joined on one line
  # - priority, bandwidth, cost, deltarpm_metadata_percentage,
  #   deltarpm_percentage, failovermethod, gpgcakey, http_caching,
  #   include, ip_resolve, metadata_expire,
  #   metadata_expire_filter, mirrorlist_expire, password, proxy,
  #   proxy_password, proxy_username, retries, sslcacert, sslclientcert,
  #   sslclientkey, throttle, timeout, ui_repoid_vars, username: plain
  #   string/int values written as-is. The argspec's `choices` lists
  #   (failovermethod, http_caching, ip_resolve, metadata_expire_filter)
  #   are enforced by the shared argspec validator before the plugin runs.
  #   Several of these (`deltarpm_metadata_percentage`, `gpgcakey`,
  #   `http_caching`, `keepalive`, `metadata_expire_filter`,
  #   `mirrorlist_expire`, `protect`, `ssl_check_cert_permissions`,
  #   `ui_repoid_vars`) are themselves deprecated in Ansible as of
  #   2.20-2.22 ("has no effect with dnf as an underlying package
  #   manager") - Ansible still *writes* them to the file while emitting a
  #   per-param module.deprecate from the state=present write path (see
  #   DEPRECATED_DNF_NOEFFECT_PARAMS below), so this plugin writes the
  #   same file content AND carries the same warnings on the result.
  # - state: present (default) | absent
  # - file: filename without the `.repo` extension (default: `name`; an
  #   explicit null falls back to `name` too - the module tests the popped
  #   param against None, so only an actual string overrides it)
  # - reposdir: directory to write into (default: /etc/yum.repos.d). The
  #   argspec's `type: path` expands `~` and `$VARS` before the module body
  #   sees it, and every message names the EXPANDED directory.
  # - mode / owner / group: applied to the resulting .repo file - including
  #   when the file's CONTENT was already correct, which is itself a
  #   changed: true in real ansible (set_fs_attributes_if_different runs on
  #   an isfile(dest) whatever the content comparison said).
  # - argument_spec aliases (excludepkgs -> exclude, ca_cert -> sslcacert,
  #   client_cert -> sslclientcert, client_key -> sslclientkey,
  #   validate_certs -> sslverify): normalized to the canonical key before
  #   rendering, so an alias spelling never lands in the file as its own
  #   `excludepkgs = ...`-style key (Ansible resolves aliases through
  #   _handle_aliases and then pops them from the params dict before the
  #   write loop). A present alias beats the canonical name when both are
  #   given - Ansible's own _handle_aliases overwrite order, verified
  #   in stat.cr against ansible-core.
  #
  # Each run regenerates the section from scratch using only the
  # parameters given THAT run - it does not merge with whatever's already
  # in the file. Verified against ansible-playbook: rerunning with a
  # different set of parameters drops keys that were present before but
  # aren't passed this time. Not a bug to "fix" - matching this exactly is
  # the point. A parameter passed as an explicit null (`gpgcheck: ~`) is
  # skipped entirely, never written as `gpgcheck = 0`/`key = ` - real's
  # add() starts with `if value is None: continue`.
  #
  # Within its own [name] section that regeneration is the whole story,
  # but the FILE is merged, not overwritten: Ansible's own module feeds the
  # entire existing .repo file through Python's configparser and writes
  # back every section it didn't touch (configparser's write drops comments
  # and normalizes spacing), so two yum_repository tasks sharing one
  # `file:` (the normal main + source repo pattern - round900982
  # jaredledvina.sensu_go_ansible writes [sensu_go] and [sensu_go-source]
  # into the same sensu_go.repo) coexist instead of whichever task runs
  # last silently clobbering the other's section and both re-reporting
  # changed: true on every rerun forever. `state: absent` removes only the
  # section and rewrites the rest; the file itself goes away only once no
  # sections are left.
  #
  # Both the "did anything change" comparison and the diff payload come
  # from configparser's SORTED view of the parsed file, not from the raw
  # bytes: a hand-edited file whose keys already hold the requested values
  # is an unchanged ok and is left exactly as written.
  #
  # Not implemented: `unsafe_writes`. SELinux options (`seuser`/`serole`/
  # `setype`/`selevel`) and `attributes:`/`attr:` are applied to the repo
  # file through basic.py's set_fs_attributes_if_different order after the
  # save, matching Ansible's changed verdict and error shapes.
  # `password:`/`proxy_password:` are `no_log` options: AnsibleModule's
  # remove_values masks their raw values throughout the result (msg,
  # details, diff, path) before it leaves the module, while warnings and
  # deprecations stay unmasked - #finalize_result reproduces that.
  #
  # Like `apt_repository.cr`, this plugin is entirely file editing - no
  # actual `dnf`/`yum` call anywhere in it - so it's fully native
  # (`File.read`/`File.write`/`File.delete` replacing `cat`/`rm -f`, plus
  # the shared FileAttrs helper for `chown`/`chgrp`/`chmod`).
  class YumRepositoryPlugin < BasePlugin
    include PluginHelpers::FileAttrs

    DEFAULT_REPOSDIR = "/etc/yum.repos.d"

    # ansible.builtin.yum_repository's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.yum_repository). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[async countme enabled enablegroups gpgcheck keepalive module_hotfixes protect
        repo_gpgcheck s3_enabled skip_if_unavailable ssl_check_cert_permissions sslverify
        unsafe_writes]
    end

    protected def bool_param_aliases : Hash(String, String)
      {
        "validate_certs" => "sslverify",
      }
    end

    # These default to None in Ansible's argspec, so an explicit null
    # skips type validation there (see BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[async countme enabled enablegroups gpgcheck keepalive module_hotfixes protect
        repo_gpgcheck s3_enabled skip_if_unavailable ssl_check_cert_permissions sslverify]
    end

    BOOL_KEYS = %w[
      async enabled gpgcheck countme enablegroups keepalive module_hotfixes protect
      repo_gpgcheck s3_enabled skip_if_unavailable ssl_check_cert_permissions sslverify
    ]
    # Space-joined on one line (exclude/includepkgs); baseurl/gpgkey are
    # newline-joined instead, see NEWLINE_LIST_KEYS below - Ansible's
    # own `' '.join(v)` vs `'\n'.join(v)`, not the same treatment.
    LIST_KEYS         = %w[exclude includepkgs]
    NEWLINE_LIST_KEYS = %w[baseurl gpgkey]
    STR_KEYS          = %w[
      mirrorlist metalink priority bandwidth cost deltarpm_metadata_percentage
      deltarpm_percentage failovermethod gpgcakey http_caching include ip_resolve
      metadata_expire metadata_expire_filter mirrorlist_expire password
      proxy proxy_password proxy_username retries sslcacert sslclientcert
      sslclientkey throttle timeout ui_repoid_vars username
    ]
    # Ansible's argument_spec aliases. Resolution happens in initialize
    # through the shared BasePlugin#resolve_param_aliases!, with the alias
    # key dropped so it can never render as its own key in the .repo file
    # - Ansible pops aliases from the params dict before its write loop
    # for exactly that reason.
    PARAM_ALIASES = {
      "exclude"       => ["excludepkgs"],
      "sslcacert"     => ["ca_cert"],
      "sslclientcert" => ["client_cert"],
      "sslclientkey"  => ["client_key"],
      "sslverify"     => ["validate_certs"],
      "attributes"    => ["attr"],
    }

    # ansible-core 2.21.6's yum_repository deprecates, inside YumRepo.add()
    # (the state=present write path, reached only AFTER the reposdir check
    # and the module bootstrap's own checks), every explicitly-passed param
    # that has no effect with dnf, plus async - one module.deprecate per
    # param, walked in the params dict's sorted key order (live-verified vs
    # 2.21.6: the one-time hint line, then one [DEPRECATION WARNING] per
    # param, e.g. http_caching/keepalive/mirrorlist_expire for a task
    # passing those three). state=absent never reaches add(), and a
    # params-dict None (param not passed, or passed as an explicit null) is
    # skipped by add()'s `if value is None: continue` before the deprecate
    # branch, so only actually-present values warn. The messages travel in
    # the module result, so a later fail_json (e.g. a chown failure) still
    # shows them - only an uncaught module crash drops them, which the
    # display layer's module_crash_result? gate already mirrors.
    DEPRECATED_DNF_NOEFFECT_PARAMS = %w[
      async deltarpm_metadata_percentage gpgcakey http_caching keepalive
      metadata_expire_filter mirrorlist_expire protect
      ssl_check_cert_permissions ui_repoid_vars
    ]

    # exit_json(changed, repo, state, diff) - the module result's own key
    # insertion order, so a registered `to_json` matches real.
    YUM_REPO_ORDER = %w[changed repo state diff]

    @alias_warnings : Array(String)

    def initialize(config : JSON::Any)
      super(config)
      @alias_warnings = ALIAS_WARNINGS.compact_map do |(canonical, alias_name)|
        next nil unless @params.has_key?(canonical) && @params.has_key?(alias_name)
        "Both option #{canonical} and its alias #{alias_name} are set."
      end
      resolve_param_aliases!(PARAM_ALIASES, drop_alias: true)
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      crash = ModuleCrashWording.crash_msg?(result.msg)
      attach_alias_warnings(result) unless crash
      mask_no_log!(result) unless crash
      result
    end

    ALIAS_WARNINGS = [
      {"exclude", "excludepkgs"},
      {"sslcacert", "ca_cert"},
      {"sslclientcert", "client_cert"},
      {"sslclientkey", "client_key"},
      {"sslverify", "validate_certs"},
      {"attributes", "attr"},
    ]

    private def attach_alias_warnings(result : PluginResult) : Nil
      return if @alias_warnings.empty?

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(
        @alias_warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
    end

    # The module's no_log passwords are removed from every string in the
    # result by AnsibleModule's remove_values before it leaves the module
    # (parameters.py), so a secret echoed into the diff, a message or
    # details never reaches the controller. _list_no_log_values walks the
    # RAW parameter values before type conversion: Python truthiness skips
    # 0/0.0/empty, bools are skipped entirely by _return_datastructure_name,
    # and classes' converter stringifies ints/floats and recurses containers.
    private def mask_no_log!(result : PluginResult) : Nil
      secrets = [] of String
      ["password", "proxy_password"].each do |key|
        next unless param_given?(key)
        if native = non_string_param(key)
          next unless python_truthy_no_log_value?(native)
          collect_no_log_json(native, secrets)
        elsif value = @params[key]?
          secrets << value unless value.empty?
        end
      end
      return if secrets.empty?

      secrets.uniq.sort_by! { |secret| -secret.bytesize }
      result.msg = mask_no_log_text(result.msg, secrets)
      if diff = result.diff
        result.diff = mask_no_log_json(diff, secrets)
      end
      if native = result.msg_native
        result.msg_native = mask_no_log_json(native, secrets)
      end
      result.extra.each do |key, value|
        next if key == "warnings" || key == "deprecations" || key.starts_with?("_ansible_")
        result.extra[key] = mask_no_log_json(value, secrets)
      end
    end

    private def python_truthy_no_log_value?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil              then false
      when Bool             then raw
      when Int64, Int32     then raw != 0
      when Float64          then raw != 0.0
      when String           then !raw.empty?
      when Array(JSON::Any) then !raw.empty?
      when Hash             then !raw.empty?
      else                       true
      end
    end

    private def collect_no_log_json(value : JSON::Any, into : Array(String)) : Nil
      case raw = value.raw
      when String
        into << raw unless raw.empty?
      when Int64, Int32, Float64
        into << raw.to_s
      when Array(JSON::Any)
        raw.each { |item| collect_no_log_json(item, into) }
      when Hash
        raw.each_value { |item| collect_no_log_json(item, into) }
      end
    end

    private def mask_no_log_text(text : String, secrets : Array(String)) : String
      return "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if secrets.includes?(text)
      secrets.each { |secret| text = text.gsub(secret, "********") }
      text
    end

    private def mask_no_log_json(value : JSON::Any, secrets : Array(String)) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(mask_no_log_text(raw, secrets))
      when Array
        JSON::Any.new(raw.map { |item| mask_no_log_json(item, secrets) })
      when Hash
        JSON::Any.new(raw.transform_values { |item| mask_no_log_json(item, secrets) })
      else
        value
      end
    end

    def execute : PluginResult
      validate_bool_params!
      check_mode = true?(@params["_ansible_check_mode"]?)
      name = @params["name"]?
      unless name
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name")
      end

      state = @params["state"]? || "present"
      reposdir = expand_tilde(expand_dollar_vars(@params["reposdir"]? || DEFAULT_REPOSDIR))
      file = explicit_null_param?("file") ? name : (@params["file"]? || name)
      path = resolve_repo_path(reposdir, file)

      # Ansible's own yum_repository refuses to create *reposdir* itself
      # (`Repo directory '/etc/yum.repos.d' does not exist.`) - confirmed
      # live against a non-RPM (Ubuntu) target, where that directory
      # genuinely doesn't exist. Previously this plugin's own write path
      # silently mkdir -p'd it into existence instead, and it fails
      # state=absent the same way.
      unless Dir.exists?(reposdir)
        return PluginResult.new(changed: false, failed: true, msg: "Repo directory '#{reposdir}' does not exist.")
      end

      state == "absent" ? run_absent(name, path, check_mode) : run_present(name, path, check_mode)
    rescue ex : PluginHelpers::YumRepoIni::Error
      # configparser's read errors are uncaught in the module, so they
      # surface as a module crash: a duplicate section/option, a line that
      # is not `key = value`, or content before any [section].
      PluginResult.module_crash(ex.message || "")
    end

    private def run_absent(name : String, path : String, check_mode : Bool) : PluginResult
      repo = read_repo(path)
      before = repo.dump
      repo.remove_section(name)
      after = repo.dump
      changed = before != after

      if changed && !check_mode
        if failure = save_repo(repo, path)
          return failure
        end
      end

      attrs_changed, attrs_failure = apply_attributes(path, check_mode)
      return attrs_failure if attrs_failure

      repo_result(changed || attrs_changed, name, "absent", before, after, path)
    end

    private def run_present(name : String, path : String, check_mode : Bool) : PluginResult
      # required_if checks PRESENCE (count_terms), so an explicit null
      # satisfies it; the module body then skips that None value.
      unless @params.has_key?("description")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: description")
      end
      unless %w[baseurl mirrorlist metalink].any? { |key| @params.has_key?(key) }
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but any of the following are missing: baseurl, mirrorlist, metalink")
      end

      description = explicit_null_param?("description") ? nil : @params["description"]?
      repo = read_repo(path)
      before = repo.dump
      repo.remove_section(name)
      repo.add_section(name)
      render_params(description).each { |key, value| repo.set(name, key, value) }
      after = repo.dump
      changed = before != after

      if changed && !check_mode
        if failure = save_repo(repo, path)
          attach_add_deprecations(failure)
          return failure
        end
      end

      attrs_changed, attrs_failure = apply_attributes(path, check_mode)
      if attrs_failure
        attach_add_deprecations(attrs_failure)
        return attrs_failure
      end

      result = repo_result(changed || attrs_changed, name, "present", before, after, path)
      attach_add_deprecations(result)
      result
    end

    # exit_json(changed=..., repo=name, state=..., diff=...) - the diff dict
    # always carries before_header/after_header set to dest (Ansible's own
    # unconditional diff build), and the callback adds the "before: "/
    # "after: " prefixes when printing.
    private def repo_result(changed : Bool, name : String, state : String, before : String, after : String,
                            path : String) : PluginResult
      PluginResult.new(changed: changed, failed: false, repo: name, state: state,
        diff: header_first_diff(before, after, path, path), key_order: YUM_REPO_ORDER)
    end

    # The module's own deprecations for the dnf-irrelevant params, attached
    # to whatever result the state=present path ends with (success or
    # fail_json alike) - Ansible emits them inside add(), which has already
    # run by the time anything after the reposdir check answers.
    private def attach_add_deprecations(result : PluginResult) : Nil
      texts = DEPRECATED_DNF_NOEFFECT_PARAMS.compact_map do |key|
        next nil unless param_given?(key)
        if key == "async"
          "'async' parameter is deprecated as it has been removed on systems supported by ansible-core"
        else
          "'#{key}' parameter is deprecated as it has no effect with dnf as an underlying package manager."
        end
      end
      return if texts.empty?

      entries = texts.map do |msg|
        JSON::Any.new({
          "msg"             => JSON::Any.new(msg),
          "collection_name" => JSON::Any.new("ansible.builtin"),
          "version"         => JSON::Any.new("2.22"),
          "deprecator"      => JSON::Any.new({
            "resolved_name" => JSON::Any.new("ansible.builtin.yum_repository"),
            "type"          => JSON::Any.new("module"),
          }),
        })
      end
      marker = result.extra["_ansible_core_deprecations"]?
      list = marker.try(&.as_a?) || [] of JSON::Any
      texts.each do |text|
        list << JSON::Any.new(deprecation_console_text(text))
      end
      result.extra["_ansible_core_deprecations"] = JSON::Any.new(list)
      existing_entries = result.extra["deprecations"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["deprecations"] = JSON::Any.new(entries + existing_entries.to_a)
    end

    private def deprecation_console_text(msg : String) : String
      base = msg.ends_with?('.') ? msg : "#{msg}."
      "#{base} This feature will be removed from module 'yum_repository' in ansible-core version 2.22."
    end

    # Python's os.path.join drops every component before an absolute
    # one, so an absolute `file:` is used as-is (plus .repo) and the
    # reposdir prefix is discarded entirely - Crystal's File.join
    # concatenates instead, which doubled the reposdir onto the
    # already-absolute path (issue #782).
    private def resolve_repo_path(reposdir : String, file : String) : String
      file.starts_with?("/") ? "#{file}.repo" : File.join(reposdir, "#{file}.repo")
    end

    # YumRepo.__init__ reads the file only `if os.path.isfile(dest)`, and
    # configparser's read() swallows an OSError - an unreadable (or
    # directory) dest parses as empty and only fails later, inside save().
    private def read_repo(path : String) : PluginHelpers::YumRepoIni
      return PluginHelpers::YumRepoIni.new(path) unless File.file?(path)

      content = begin
        File.read(path)
      rescue
        ""
      end
      PluginHelpers::YumRepoIni.parse(content, path)
    end

    # The keys the section is rebuilt from, in configparser's insertion
    # order for add(): every explicitly-given parameter, sorted by key
    # (real iterates sorted(params.items())). An explicit null is skipped
    # by add()'s `if value is None: continue`.
    private def render_params(description : String?) : Array({String, String})
      values = {} of String => String
      values["name"] = description if description

      STR_KEYS.each { |key| values[key] = string_param_value(key) if param_given?(key) }
      BOOL_KEYS.each { |key| values[key] = true?(@params[key]?) ? "1" : "0" if param_given?(key) }
      LIST_KEYS.each do |key|
        values[key] = list_param_items(key).join(" ") if param_given?(key)
      end
      NEWLINE_LIST_KEYS.each do |key|
        values[key] = list_param_items(key).join("\n") if param_given?(key)
      end

      values.keys.sort!.map { |key| {key, values[key]} }
    end

    private def string_param_value(key : String) : String
      if native = non_string_param(key)
        case native.raw
        when Hash, Array then python_repr(native)
        else                  Krikri.non_string_param_text(native)
        end
      else
        @params[key]
      end
    end

    # Ansible's check_type_list/elements=str over the param wire: a real
    # list keeps its members, while any other string is split on commas
    # verbatim (no trimming or dropping empty elements, so a folded YAML
    # scalar's trailing newline survives - issue #3006). A whole-span
    # template yielding a list reaches BasePlugin as a native JSON array;
    # splitting its JSON text instead writes `baseurl = ["..."]` into the
    # repo file and dnf rejects every mirror (issue #3198).
    private def list_param_items(key : String) : Array(String)
      if native = non_string_param(key)
        if list = native.as_a?
          return list.map { |item| list_element_text(item) }
        end
      end
      if members = non_string_member_list(key)
        return members.map { |item| list_element_text(item) }
      end
      @params[key].split(",", remove_empty: false)
    end

    private def list_element_text(item : JSON::Any) : String
      case raw = item.raw
      when String                then raw
      when Bool                  then raw ? "True" : "False"
      when Int64, Int32, Float64 then raw.to_s
      when Nil                   then ""
      else                            python_repr(item)
      end
    end

    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when String                then python_repr_string(raw)
      when Bool                  then raw ? "True" : "False"
      when Int64, Int32, Float64 then raw.to_s
      when Nil                   then "None"
      when Array
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash
        "{" + raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ") + "}"
      else
        raw.to_s
      end
    end

    private def python_repr_string(raw : String) : String
      PluginHelpers::YumRepoIni.python_repr(raw)
    end

    # YumRepo.save(): the whole file is written back unless no sections are
    # left, in which case the file is removed. Both failures are fail_json
    # with details=to_native(ex) - only the write branch passes
    # exception=ex, so only its [ERROR] block carries the OSError text.
    private def save_repo(repo : PluginHelpers::YumRepoIni, path : String) : PluginResult?
      return remove_empty_repo(path) if repo.sections.empty?

      begin
        write_file(path, repo.content)
      rescue ex : File::Error
        message = "Problems handling file #{PluginHelpers::YumRepoIni.python_repr(path)}."
        detail = python_os_error(ex, path)
        return PluginResult.new(changed: false, failed: true, msg: message, details: detail,
          _ansible_error_detail: "#{message.rstrip(". ")}: #{detail}")
      end
      nil
    end

    private def remove_empty_repo(path : String) : PluginResult?
      begin
        File.delete(path)
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "Cannot remove empty repo file #{path}.", details: python_os_error(ex, path))
      end
      nil
    end

    # Python's str(OSError) for a str path: "[Errno 13] Permission denied:
    # '<path>'".
    private def python_os_error(ex : File::Error, path : String) : String
      if errno = ex.os_error
        "[Errno #{errno.value}] #{errno.message}: #{PluginHelpers::YumRepoIni.python_repr(path)}"
      else
        ex.message || "OSError"
      end
    end

    # Real runs set_fs_attributes_if_different on an existing dest whatever
    # the content comparison said, and in check mode it still REPORTS a
    # drift as changed (without applying it). basic.py's setter order is
    # secontext, owner, group, mode, attributes.
    private def apply_attributes(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless File.file?(path)

      changed = false
      secontext_changed, failure = apply_secontext(path, check_mode)
      return {false, failure} if failure
      changed = changed || secontext_changed

      base_changed, failure = apply_file_attrs(path, check_mode, report_in_check_mode: true)
      return {false, failure} if failure
      changed = changed || base_changed

      chattr_changed, failure = apply_chattr_attributes(path, check_mode)
      return {false, failure} if failure
      changed = changed || chattr_changed

      {changed, nil}
    end

    private def apply_secontext(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless pending = pending_secontext_change(path)
      current, desired = pending
      return {true, nil} if check_mode

      if err = set_selinux_context(path, desired)
        return {false, selinux_context_failure(path, err, current, desired, secontext_input_was(path))}
      end
      {true, nil}
    end

    # basic.py's set_attributes_if_different: compare lsattr's current flags
    # with the raw requested value (operator included), only count a change
    # once chattr actually exists, and fail with msg='chattr failed' plus
    # details='Error while setting attributes: <out><err>' when chattr exits
    # nonzero or writes to stderr.
    private def apply_chattr_attributes(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} if explicit_null_param?("attributes")
      attributes = @params["attributes"]?
      return {false, nil} unless attributes

      attr_mod = '='
      if attributes.starts_with?('-') || attributes.starts_with?('+')
        attr_mod = attributes[0]
        attributes = attributes[1..]
      end
      return {false, nil} if attributes.empty?
      return {false, nil} unless attr_flags_differ?(current_attr_flags(path), attributes, attr_mod)

      chattr = chattr_binary || return {false, nil}
      return {true, nil} if check_mode

      result = remote_exec(
        "#{shell_single_quote(chattr)} #{shell_single_quote("#{attr_mod}#{attributes}")} #{shell_single_quote(path)}")
      if result[:exit_code] != 0 || !result[:stderr].empty?
        failure = PluginResult.new(changed: false, failed: true, msg: "chattr failed", path: path)
        failure.extra["details"] = JSON::Any.new(
          "Error while setting attributes: #{result[:stdout]}#{result[:stderr]}")
        add_path_info(failure, path)
        return {false, failure}
      end
      {true, nil}
    end

    # Real writes with open(dest, 'w'), so a fresh file gets 0666 & ~umask -
    # NOT Crystal's File.write default of a hard-coded 0644.
    private def write_file(path : String, content : String) : Nil
      if local_connection?
        File.write(path, content, 0o666)
      else
        tmp = File.tempname
        File.write(tmp, content)
        remote_upload(tmp, path)
        File.delete(tmp)
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::YumRepositoryPlugin.new(config)
plugin.run
