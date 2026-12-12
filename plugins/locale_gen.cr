#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/locale_gen_command"

module Krikri
  # locale_gen plugin - a native reimplementation of community.general.locale_gen
  # (read from a live collection install; Debian/Ubuntu is a supported
  # platform here, per the Ansible module's own NOTES).
  #
  # Follows the Ansible module's control flow:
  #   - mechanism selection: /etc/locale.gen present -> glibc;
  #     /var/lib/locales/supported.d/ present -> ubuntu_legacy
  #     (deprecated upstream, ported anyway since roles still hit it);
  #     neither -> the Ansible module's "Is the package 'locales'
  #     installed?" failure
  #   - assert_available: every requested locale must appear in
  #     /usr/share/i18n/SUPPORTED (or /usr/local/share/i18n/SUPPORTED)
  #     or already be compiled per `locale -a`; otherwise the real
  #     module's "locales you have entered are not available" failure
  #   - presence: `locale -a` lines compared through the Ansible module's
  #     LOCALE_NORMALIZATION case-folding (en_US.utf8 == en_US.UTF-8)
  #   - glibc apply: comment/uncomment the locale's line in
  #     /etc/locale.gen, then run locale-gen; ubuntu_legacy apply:
  #     plain locale-gen to add, or filter
  #     /var/lib/locales/supported.d/local + locale-gen --purge to
  #     remove (the Ansible module's "regenerate everything" behavior,
  #     kept as-is)
  #   - `name:` accepts the post-9.3.0 list form and the legacy single
  #     string; check mode skips the apply
  class LocaleGenPlugin < BasePlugin
    ETC_LOCALE_GEN        = "/etc/locale.gen"
    VAR_LIB_LOCALES       = "/var/lib/locales/supported.d"
    VAR_LIB_LOCALES_LOCAL = "/var/lib/locales/supported.d/local"
    SUPPORTED_LOCALES     = ["/usr/share/i18n/SUPPORTED", "/usr/local/share/i18n/SUPPORTED"]

    MECHANISM_MISSING_MESSAGE = "#{VAR_LIB_LOCALES} and #{ETC_LOCALE_GEN} are missing. Is the package \"locales\" installed?"

    def execute : PluginResult
      names = parse_names
      # A required argument counts as missing only when the key is
      # absent: Ansible's AnsibleModule accepts an explicitly empty list
      # and runs it through to an unchanged success (verified live
      # against ansible-playbook 2.19.11).
      unless @params.has_key?("name")
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: name")
      end

      state = @params["state"]? || "present"
      return PluginResult.new(changed: false, failed: true,
        msg: "value of state must be one of: absent, present, got: #{state}") unless ["present", "absent"].includes?(state)

      # The Ansible module is a community.general ModuleHelper: every
      # variable it holds is echoed back as a top-level key of the wire
      # result, and a do_raise() failure carries those keys plus an
      # `output`/`vars` copy of the whole VarDict (verified live against
      # ansible-playbook 2.19.11 - found via the kpg32 generator
      # sweep, where every locale_gen failure dropped all of them).
      mechanism = detect_mechanism
      return raise_result(MECHANISM_MISSING_MESSAGE, names, nil) unless mech = mechanism

      check_mode = true?(@params["_ansible_check_mode"]?)

      locale_a = remote_exec("locale -a")
      locale_a_output = locale_a[:exit_code] == 0 ? locale_a[:stdout] : ""

      not_present = locale_get_not_present(names, locale_a_output)

      # assert_available - against the SUPPORTED files only for the
      # locales `locale -a` doesn't already list as compiled.
      unavailable = not_present.reject do |locale|
        available = false
        SUPPORTED_LOCALES.each do |path|
          result = remote_exec("cat #{shell_single_quote(path)} 2>/dev/null")
          next unless result[:exit_code] == 0
          available ||= PluginHelpers::LocaleGenCommand.locale_available?(locale, result[:stdout].split("\n"), "")
          break if available
        end
        available
      end
      unless unavailable.empty?
        return raise_result("The following locales you have entered are not available on your system: #{unavailable.join(", ")}", names, mech)
      end

      # Ansible's StateModuleHelper only applies when the state it tracked in
      # __init_module__ differs from the requested one, and its `changed` is
      # that variable's own change-tracking: __quit_module__ re-derives
      # state_tracking from a FRESH `locale -a`, so the verdict is the
      # before/after comparison, not a pre-apply prediction (issue #2623,
      # live-verified against ansible-core 2.21.6 + community.general 12.5.0).
      # An apply that runs but leaves the aggregated presence where it was
      # therefore reports unchanged: `present` for a locale that is in
      # SUPPORTED but has no /etc/locale.gen line to uncomment (fr_FR.UTF-8
      # against a locale.gen holding only `# fr_FR ISO-8859-1`), or `absent`
      # for a compiled locale with no line to comment out (C.UTF-8). Check mode
      # skips the apply, so the re-check sees an untouched system and the
      # module reports unchanged - which is what real does too.
      all_present = not_present.empty?
      changed = false
      unless check_mode
        if PluginHelpers::LocaleGenCommand.apply_required?(state, all_present)
          apply_result = state == "present" ? apply_change_present(mech, names) : apply_change_absent(mech, names)
          return apply_result if apply_result
          changed = PluginHelpers::LocaleGenCommand.changed?(all_present, locale_present_after_apply(names, all_present))
        end
      end

      # Ansible's exit_json(changed=..., **output): the ModuleHelper's
      # visible variables only - name, ubuntu_mode and mechanism, with
      # NO msg key (the module never sets one on success). Order
      # live-verified against Ansible 2.19.11 via registered {{ r | to_json }}
      # dumps in the podman container (changed/unchanged/check all
      # identical).
      # Under --diff module_helper merges the VarDict's diff into the
      # output after every variable; locale_gen flags none of its
      # variables diff=True, so that diff is always the empty dict (real
      # 2.21.6 registers `"diff": {}` on every --diff run, changed or
      # not). Outside --diff no diff key exists at all.
      result = PluginResult.new(changed: changed, failed: false,
        name: names, mechanism: mech,
        ubuntu_mode: mech != "glibc",
        diff: empty_diff,
        key_order: ["changed", "name", "ubuntu_mode", "mechanism", "diff"])
      attach_mechanism_deprecations(result, mech)
      result
    end

    private def empty_diff : JSON::Any?
      diff_mode? ? JSON::Any.new({} of String => JSON::Any) : nil
    end

    # The wire carries a literal YAML list of scalars as comma-joined text (the
    # parser's generic list form) and a JSON array when a member is a dict or a
    # nested list; a plain scalar arrives as itself. Ansible's own coercion is
    # check_type_list: a string splits on "," VERBATIM - no trimming, empty
    # members kept - so `name: "a, b"` reaches the module as ["a", " b"] and
    # `name: ""` as [""] (an empty name that then fails the availability
    # check), while a YAML list passes through untouched (issue #2623,
    # live-verified against ansible-core 2.21.6 + community.general 12.5.0).
    private def parse_names : Array(String)
      raw = @params["name"]?
      return [] of String unless raw

      parsed = begin
        JSON.parse(raw)
      rescue
        nil
      end
      if list = parsed.try(&.as_a?)
        return list.map(&.as_s)
      end

      raw.includes?(",") ? raw.split(",", remove_empty: false) : [raw]
    end

    # __quit_module__ re-reads the compiled-locale list after the apply; that
    # is the module's second `locale -a` (the availability check ran the
    # first). A read that fails leaves the tracked state where it was, so
    # nothing is reported as changed.
    private def locale_present_after_apply(names : Array(String), before : Bool) : Bool
      recheck = remote_exec("locale -a")
      return before if recheck[:exit_code] != 0

      locale_get_not_present(names, recheck[:stdout]).empty?
    end

    # community.general's locale_gen deprecates the ubuntu_legacy mechanism in
    # __init_module__ (`module.deprecate(...)`), so every result - exit_json and
    # fail_json alike - carries the structured entry in `deprecations` and the
    # callback prints its block once per run. The printed text is the entry's
    # msg plus the "will be removed from collection ... version ..." sentence
    # real's Display.deprecated appends; krikri's controller prints a plugin's
    # console deprecations out of `_ansible_core_deprecations` (the same
    # two-key convention ModuleUtilsDeprecations uses). Live-verified against
    # ansible-core 2.21.6 + community.general 12.5.0 (issue #2623).
    UBUNTU_LEGACY_DEPRECATION = "On this machine mechanism=ubuntu_legacy is used. This mechanism is deprecated and will be removed from in community.general 13.0.0. If you see this message on a modern Debian or Ubuntu version, please create an issue in the community.general repository"

    UBUNTU_LEGACY_DEPRECATION_TEXT = "#{UBUNTU_LEGACY_DEPRECATION}. This feature will be removed from collection 'community.general' version 13.0.0."

    private def attach_mechanism_deprecations(result : PluginResult, mechanism : String) : Nil
      return unless mechanism == "ubuntu_legacy"

      result.extra["deprecations"] = JSON::Any.new([JSON::Any.new({
        "msg"             => JSON::Any.new(UBUNTU_LEGACY_DEPRECATION),
        "collection_name" => JSON::Any.new("community.general"),
        "version"         => JSON::Any.new("13.0.0"),
        "deprecator"      => JSON::Any.new({
          "resolved_name" => JSON::Any.new("community.general"),
          "type"          => JSON::Any.new(nil),
        }),
      })])
      result.extra["_ansible_core_deprecations"] = JSON::Any.new([JSON::Any.new(UBUNTU_LEGACY_DEPRECATION_TEXT)])
    end

    private def detect_mechanism : String?
      if remote_file_exists?(ETC_LOCALE_GEN)
        "glibc"
      elsif remote_file_exists?(VAR_LIB_LOCALES)
        "ubuntu_legacy"
      end
    end

    # Ansible's do_raise() path (ModuleHelperException caught by the
    # module_fails_on_exception decorator): fail_json carries msg, the
    # VarDict's visible variables BOTH as top-level keys and as the
    # `output`/`vars` copies. The mechanism-missing raise happens before
    # the mechanism/ubuntu_mode variables are ever set, so that one
    # carries `name` alone (live-verified against ansible-playbook
    # 2.19.11 through the generator sweep's missing-locales case).
    private def raise_result(msg : String, names : Array(String), mechanism : String?) : PluginResult
      name_json = JSON::Any.new(names.map { |name| JSON::Any.new(name) })
      vars = {"name" => name_json}
      if mechanism
        vars["ubuntu_mode"] = JSON::Any.new(mechanism != "glibc")
        vars["mechanism"] = JSON::Any.new(mechanism)
      end
      extras = vars.dup
      # module_helper's --diff merge lands in the output dict only (the
      # `vars` copy keeps the bare VarDict), and the fail_json decorator
      # spreads the output dict at the top level too.
      if diff = empty_diff
        extras["diff"] = diff
      end
      if mechanism
        result = PluginResult.new(changed: false, failed: true, msg: msg,
          name: names, ubuntu_mode: mechanism != "glibc", mechanism: mechanism,
          output: JSON::Any.new(extras), vars: JSON::Any.new(vars), diff: empty_diff,
          key_order: ["failed", "msg", "diff", "output", "vars", "name", "ubuntu_mode", "mechanism"])
        attach_mechanism_deprecations(result, mechanism)
        result
      else
        PluginResult.new(changed: false, failed: true, msg: msg,
          name: names, output: JSON::Any.new(extras), vars: JSON::Any.new(vars), diff: empty_diff,
          key_order: ["failed", "msg", "diff", "output", "vars", "name"])
      end
    end

    # Ansible module's locale_get_not_present: a requested locale counts
    # as present when some `locale -a` line equals it after
    # LOCALE_NORMALIZATION folding.
    private def locale_get_not_present(names : Array(String), locale_a_output : String) : Array(String)
      names.reject do |locale|
        locale_a_output.split("\n").any? do |line|
          folded = PluginHelpers::LocaleGenCommand.fix_case(line.strip)
          !folded.empty? && folded == PluginHelpers::LocaleGenCommand.fix_case(locale)
        end
      end
    end

    private def apply_change_present(mechanism : String, names : Array(String)) : PluginResult?
      if mechanism == "glibc"
        set_locale_glibc(names, enabled: true)
        run_locale_gen("")
      else
        run_locale_gen("")
      end
    end

    private def apply_change_absent(mechanism : String, names : Array(String)) : PluginResult?
      if mechanism == "glibc"
        set_locale_glibc(names, enabled: false)
        run_locale_gen("")
      else
        content = remote_exec("cat #{shell_single_quote(VAR_LIB_LOCALES_LOCAL)} 2>/dev/null")
        if content[:exit_code] == 0
          kept = content[:stdout].lines.reject do |line|
            locale = line.split(" ").first?
            locale ? names.includes?(locale) : false
          end
          write_remote_file(VAR_LIB_LOCALES_LOCAL, kept.empty? ? "" : kept.join("\n") + "\n")
        end
        run_locale_gen(" --purge")
      end
    end

    # The Ansible module's set_locale_glibc: rewrite /etc/locale.gen with
    # each requested locale's line commented in/out, charset column
    # preserved. Read/transform/write happens on the target host - the
    # plugin binary itself runs there (see BasePlugin's note on the
    # plugin filesystem being the remote filesystem).
    private def set_locale_glibc(names : Array(String), enabled : Bool) : Nil
      read = remote_exec("cat #{shell_single_quote(ETC_LOCALE_GEN)} 2>/dev/null")
      return unless read[:exit_code] == 0

      rewritten = PluginHelpers::LocaleGenCommand.rewrite_locale_gen(read[:stdout].lines, names, enabled)
      write_remote_file(ETC_LOCALE_GEN, rewritten.empty? ? "" : rewritten.join("\n") + "\n")
    end

    private def write_remote_file(path : String, content : String) : Nil
      remote_exec("printf '%s' #{shell_single_quote(content)} > #{shell_single_quote(path)}")
    end

    private def run_locale_gen(extra_args : String) : PluginResult?
      result = remote_exec("locale-gen#{extra_args}")
      unless result[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true,
          msg: "locale-gen failed: #{result[:stderr].strip}")
      end
      nil
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::LocaleGenPlugin.new(config)
plugin.run
