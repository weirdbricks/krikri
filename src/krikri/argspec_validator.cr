require "json"
require "digest/sha1"
require "big"
require "./param_sentinels"
require "./py_dump"
require "./needle_lookup"
require "./plugin_helpers/module_crash_wording"
require "./plugin_helpers/pkg_mgr_fact"
require "./plugin_helpers/bool_conversion"
require "./plugin_helpers/internal_params"
require "./python_literal"
# The systemd unused-params warning below goes through
# Krikri::ResultDisplay.emit_action_warning, so require result_display
# here: without it the reference only resolves in compiles that pull it
# in through some other path (issue #891).
require "./task_executor/result_display"

# Data-driven module argument validation, matching ansible-core's
# AnsibleModule argument-spec checks word-for-word.
#
# The spec table (data/argspecs.json) is GENERATED from the installed
# ansible-core + collections by scripts/gen_argspecs.py: it captures
# the module's own AnsibleModule(argument_spec=...) call (options, aliases,
# types, required, choices, defaults, no_log, mutually_exclusive/required_together/
# required_one_of/required_if/required_by) plus live-probed facts the spec
# itself cannot tell you (which module name Ansible prints in
# "Unsupported parameters for (...) module" when an action plugin delegates
# - template runs copy, shell runs command - and which action-only
# directives validate at all).
#
# Check order mirrors ansible-core's ArgumentSpecValidator.validate() +
# AnsibleModule.__init__ error selection: only the FIRST error in that
# order is ever surfaced (errors[0]):
#   sub-spec iterability -> no_log walk -> mutually_exclusive -> required
#   -> types -> choices -> required_together -> required_one_of
#   -> required_if -> required_by -> sub-specs -> unsupported params
# (unsupported-params is collected during the walk but appended to the
# error list LAST, so a missing-required error beats a typo'd parameter -
# issue #3328 file-header note; docker_container with a typo and no name
# reports "missing required arguments: name", not the typo).
module Krikri
  module ArgspecValidator
    extend self

    record UnsupportedEntry, name : String, supported : Array(String), aliases : Array(String)

    # The fact-gathering modules whose option errors the facts gatherer
    # reproduces itself (see #validate).
    FACTS_MODULE_NAMES = %w[setup gather_facts facts ansible.builtin.setup ansible.legacy.setup ansible.builtin.gather_facts ansible.legacy.gather_facts]

    # Package-manager modules `package: use:` can name (core + common community).
    PACKAGE_MANAGERS = %w[apt apt_rpm dnf dnf5 yum yum4 dnf4 zypper pacman apk homebrew pkgng openbsd_pkg
      pkgin portage xbps slackpkg swupd urpmi opkg pkg5 rpm_ostree_pkg macports bsd_pkg]

    # The assemble-only options Ansible's action plugin consumes itself and
    # never forwards to the copy module it delegates to when
    # remote_src: is falsy (assemble.py action's clean-up loop).
    ASSEMBLE_ACTION_CONSUMED = ["remote_src", "regexp", "delimiter", "ignore_hidden", "decrypt"]

    # The assemble action's controller-side branch: remote_src is PRESENT
    # and boolean(remote_src, strict=False) is not True - falsy spellings,
    # invalid spellings ('timjjr'), explicit None and non-1 native numbers
    # all land here (see Krikri.lenient_boolean_true? for the exact
    # predicate, live-verified vs 2.21.6). An ABSENT remote_src takes the
    # module branch (the action's default is the string 'yes').
    private def assemble_action_local_path?(params : Hash(String, String)) : Bool
      return false unless params.has_key?("remote_src")
      !Krikri.lenient_boolean_true?(params["remote_src"]?)
    end

    # AnsibleModule.fail_json's no_log censor literals: remove_values
    # replaces a whole-value secret with the VALUE_SPECIFIED... sentinel
    # and any embedded occurrence with the eight-asterisk mask.
    NO_LOG_MASK        = "********"
    NO_LOG_WHOLE_VALUE = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER"

    # Ansible's _AnsibleTagged*.__name__ spellings for uri's controller-side
    # checks: the action plugin sees templated values whose Python types
    # are the tagged subclasses, so its failures name those classes.
    TAGGED_INT_CLASS   = "_AnsibleTaggedInt"
    TAGGED_FLOAT_CLASS = "_AnsibleTaggedFloat"
    TAGGED_LIST_CLASS  = "_AnsibleTaggedList"
    TAGGED_STR_CLASS   = "_AnsibleTaggedStr"

    # The param wire is strings-only; an explicit YAML null rides as
    # NONE_SENTINEL and {{ omit }} removes the key entirely upstream.

    class Failure
      getter msg : String
      # Action-only directives (debug, assert, fail, ...) fail with a
      # chain that has no "Module failed." middle segment.
      getter? action_level : Bool
      # debug's fatal dump carries ONLY msg (Ansible's callback shape for
      # its own action result) - its failure result omits "changed".
      getter? omit_changed : Bool
      # An uncaught exception inside the module's own AnsibleModule init,
      # rather than a fail_json rejection: the module API bakes its
      # "Task failed: Module failed: <detail>" wrapper into msg, and the
      # crash result never passes through fail_json's remove_values or
      # carries the bootstrap's param deprecations.
      getter? module_crash : Bool
      # An uncaught Python TypeError escaping the action plugin's own
      # ArgumentSpecValidator (its unsupported-params join over native
      # non-string keys, issue #3627): real wraps the task as
      # "Task failed: <detail>" and the [ERROR] block is one collapsed
      # segment at the task's Origin.
      getter? key_join_crash : Bool
      # Real's controller-side module-argument serialization failure for
      # a non-JSON-serializable mapping key (issue #3627), msg already the
      # bare "Failed to serialize arguments..." detail.
      getter? serialization_crash : Bool
      # An uncaught exception raised by the action plugin itself (template's
      # ensure_type ValueError on a container-typed string option, issue
      # #3909): the fatal msg carries the "Task failed: " wrapper while the
      # [ERROR] block shows the bare exception detail.
      getter? action_crash : Bool

      def initialize(@msg, @action_level = false, @omit_changed = false, @module_crash = false,
                     @key_join_crash = false, @serialization_crash = false, @action_crash = false)
      end
    end

    # The module API's wrapper around an uncaught module exception (see
    # Failure#module_crash?), spelled once in ModuleCrashWording.
    MODULE_CRASH_PREFIX = ModuleCrashWording::PREFIX

    # JSON.parse narrowed to its parse failure only: a broad rescue would
    # also swallow bugs in the parse path, and `(x rescue nil)` in Crystal
    # does not narrow the type, so it always yields nil. A parsed JSON
    # null stays a JSON::Any wrapping nil, distinct from this nil.
    private def parse_json_or_nil(raw : String) : JSON::Any?
      begin
        JSON.parse(raw)
      rescue JSON::ParseException
        nil
      end
    end

    # Params the sweep environment's collections mark removed_in_version:
    # passing one deprecates at module bootstrap (the general
    # "Param 'x' is deprecated. ... removed from collection 'C' version N"
    # wording) - but only when the module's run actually returns
    # (normally or via fail_json): see validate's deprecation gate.
    # Extended as the corpus surfaces more of them.
    private REMOVED_PARAM_DEPRECATIONS = {
      "community.crypto.openssl_pkcs12" => {"maciter_size" => "4.0.0"},
    }

    ARGSPECS_JSON = {{ read_file("#{__DIR__}/../../data/argspecs.json") }}

    # module name => {byte offset, byte size} of its entry's JSON object
    # inside ARGSPECS_JSON.
    @@entry_spans : Hash(String, {Int32, Int32})? = nil
    @@entries = Hash(String, JSON::Any).new
    @@option_orders = Hash(String, Array(String)).new

    # Per-entry memo of the two values every validation call re-derives
    # from the entry's JSON: its alias map (#alias_map) and its
    # consumed-by-action keys (#consumed_keys). One task's validate +
    # invocation_args called alias_map up to 3x and consumed_keys up to
    # 3x (both times for docker_container's 111 options), so each is
    # built once per entry object and reused - a behavior-neutral hoist
    # (issue #3423; measured on docker_container before/after).
    #
    # Keyed by the entry hash's object_id: table entries are cached in
    # @@entries (one object per module for the process), and the one
    # synthetic entry this code builds - merge_consumed_keys's shallow
    # copy with a merged consumed list - gets its own id, so the merged
    # list is never confused with the target entry's own. A hit is
    # verified against the live object (same? on the stored reference)
    # before it is trusted: a destroyed entry's id could be reused by a
    # later allocation, and the stored strong reference below keeps the
    # cached object alive meanwhile, so the check can never pass for a
    # different object. The reference also bounds the cache to the
    # entries a run actually validates (the LazyTable set), never the
    # whole table.
    private class EntryDerived
      getter entry : Hash(String, JSON::Any)
      getter alias_map : Hash(String, String)
      getter consumed : Array(String)

      def initialize(@entry : Hash(String, JSON::Any), @alias_map : Hash(String, String), @consumed : Array(String))
      end
    end

    @@derived_cache = Hash(UInt64, EntryDerived).new

    # The spec table, parsed one module at a time on first use: every
    # krikri-playbook process that runs a task consults it, and decoding
    # all ~243KB of it (twice, with the declaration-order pass) was most of
    # a short run's startup in a debug build. Only the modules a run
    # actually touches are ever JSON-parsed.
    private struct LazyTable
      def []?(module_name : String) : JSON::Any?
        ArgspecValidator.entry(module_name)
      end
    end

    private def table : LazyTable
      LazyTable.new
    end

    # :nodoc:
    def entry(module_name : String) : JSON::Any?
      if cached = @@entries[module_name]?
        return cached
      end
      span = entry_spans[module_name]? || return
      @@entries[module_name] = JSON.parse(String.new(ARGSPECS_JSON.to_unsafe + span[0], span[1]))
    end

    # Indexes data/argspecs.json without parsing it, relying on the shape
    # every writer of the file produces (json.dump(indent=1): gen_argspecs.py,
    # fix_argspec_required_by_order.py): each top-level module key sits on
    # its own line as ` "<name>": {`, and its object runs until the next such
    # line (or the closing `}`). `argspec_table_index_test.cr` checks the
    # index against a full parse, so a writer changing the layout fails
    # the suite instead of silently dropping modules.
    # :nodoc:
    def entry_spans : Hash(String, {Int32, Int32})
      @@entry_spans ||= begin
        spans = Hash(String, {Int32, Int32}).new
        text = ARGSPECS_JSON
        bytes = text.to_slice
        current = nil.as(String?)
        value_start = 0
        pos = 0
        while nl = text.byte_index('\n'.ord, pos)
          line = nl + 1
          pos = line
          next unless line + 2 < bytes.size && bytes[line] == ' '.ord && bytes[line + 1] == '"'.ord
          if name = current
            spans[name] = {value_start, value_end(bytes, line)}
          end
          close = text.byte_index('"'.ord, line + 2) || break
          current = String.new(bytes[line + 2, close - line - 2])
          value_start = close + 3 # past `": `
        end
        if name = current
          last = text.rindex('}') || bytes.size
          spans[name] = {value_start, value_end(bytes, last)}
        end
        spans.transform_values { |(start, stop)| {start, stop - start} }
      end
    end

    # The end of the value that precedes the next key line starting at
    # `limit`: back over the line break, trailing whitespace and comma.
    private def value_end(bytes : Bytes, limit : Int32) : Int32
      stop = limit
      while stop > 0 && (bytes[stop - 1] == '\n'.ord || bytes[stop - 1] == ' '.ord ||
            bytes[stop - 1] == ','.ord || bytes[stop - 1] == '\r'.ord)
        stop -= 1
      end
      stop
    end

    # Each module's option names in Ansible's argument_spec DECLARATION
    # order, read straight off the entry's JSON text with a pull parser so
    # the order is the file's own (Ansible's validation walks the spec dict
    # in declaration order, so the first failing option - not some other
    # order - decides which type/choices error wins).
    private def option_order(module_name : String) : Array(String)?
      if cached = @@option_orders[module_name]?
        return cached
      end
      span = entry_spans[module_name]? || return
      names = [] of String
      pull = JSON::PullParser.new(String.new(ARGSPECS_JSON.to_unsafe + span[0], span[1]))
      pull.read_object do |key|
        if key == "options"
          pull.read_object do |option_name|
            names << option_name
            pull.skip
          end
        else
          pull.skip
        end
      end
      @@option_orders[module_name] = names
    end

    # The options map as (name, spec) pairs in declaration order; names
    # missing from the order list (defensive) keep their relative order
    # at the end.
    private def ordered_option_pairs(options : Hash(String, JSON::Any), order : Array(String)?) : Array(Tuple(String, JSON::Any))
      pairs = options.to_a
      return pairs unless order
      pairs.sort_by! { |(name, _)| order.index(name) || order.size }
      pairs
    end

    # Whether this msg on this module is an argspec-validation failure we
    # emitted (used by ResultDisplay to pick the right error-block chain
    # shape - template's own file-not-found chain must not swallow these).
    def failure_kind?(module_name : String, msg : String) : Symbol?
      return :action if action_level_fixed_msg?(module_name, msg)
      entry = table[module_name]?
      return nil unless entry
      return nil if entry["no_validate"]?
      return nil unless validation_msg?(msg)
      entry["action_level"]?.try(&.as_bool?) ? :action : :module
    end

    # The declared type of one module option from the argspec table
    # ("raw", "str", "list", ... - AnsibleModule's implicit default is
    # str), or nil when the module or option is unknown to the table.
    # Lets non-validation callers (the parser's mode-octal rescue and its
    # scalar-container wire) ask how the real module would interpret a
    # value without duplicating the table. An option spelled through one
    # of its aliases (`file: dest:` for path:) resolves to its canonical
    # entry, since Ansible's own checker selection happens after aliasing.
    def option_type(module_name : String, option : String) : String?
      option_type(module_name, option, Set(String).new)
    end

    # `visited` breaks a fact_delegate.map cycle (a backend delegating
    # back) instead of recursing forever; a revisited module answers nil.
    private def option_type(module_name : String, option : String, visited : Set(String)) : String?
      return nil if visited.includes?(module_name)
      visited << module_name
      entry = table[module_name]?
      return nil unless entry
      if (delegate = entry["fact_delegate"]?) && (mapping = delegate["map"]?.try(&.as_h?))
        # A fact-delegated action module (package, service) declares no
        # spec of its own - the task args are validated by the BACKEND
        # module it dispatches to, from the very same table. Answering nil
        # here made every package option look untyped to the parser, so
        # `package: {state: [present]}` kept its comma-joined wire text
        # and slipped past apt's choices check as a valid "present" where
        # real fails "got: ['present']" (issue #2614). Backends that
        # declare the option at all agree on its type for the options they
        # share, so the first answer wins.
        mapping.each_value do |target|
          next unless name = target.as_s?
          if type = option_type(name, option, visited)
            return type
          end
        end
        return nil
      end
      options = entry["options"]?.try(&.as_h?)
      return nil unless options
      spec = options[option]? || options.each_value.find do |candidate|
        (candidate["aliases"]?.try(&.as_a?) || [] of JSON::Any).any? { |alias_name| alias_name.as_s? == option }
      end
      return nil unless spec
      spec["type"]?.try(&.as_s?) || "str"
    end

    # AnsibleModule._handle_aliases's console warnings for one module
    # invocation: when the task spelled BOTH an option and one of its
    # aliases, the module warns once per such pair (and the alias's value
    # overwrites the canonical one). The wording and pair order are
    # ansible-core's ("Both option <canonical> and its alias <alias> are
    # set."), live-verified vs 2.21.6. Only the module's own bootstrap
    # emits these, so callers attach them to MODULE-level failures (and
    # never to an uncaught module crash, whose result drops them).
    def alias_warnings(module_name : String, params : Hash(String, String)) : Array(String)
      entry = table[module_name]?
      return [] of String unless entry
      options = entry["options"]?.try(&.as_h?) || return [] of String
      warnings = [] of String
      collect_alias_warnings(alias_map_for(entry, options), params.keys.to_set, "", warnings)
      nested_alias_warnings(options, params, "", warnings)
      warnings
    end

    private def collect_alias_warnings(alias_map : Hash(String, String), keys : Set(String),
                                       prefix : String, warnings : Array(String))
      already_warned_canonicals = Set(String).new
      alias_map.each do |alias_name, canonical|
        present = keys.includes?(canonical) || already_warned_canonicals.includes?(canonical)
        next unless keys.includes?(alias_name)
        warnings << "Both option #{prefix}#{canonical} and its alias #{prefix}#{alias_name} are set." if present
        already_warned_canonicals << canonical
      end
    end

    private def nested_alias_warnings(options : Hash(String, JSON::Any), params : Hash(String, String),
                                      prefix : String, warnings : Array(String))
      options.each do |name, spec|
        next unless sub_spec_shaped?(spec)
        raw = params[name]?
        next unless raw
        next if raw == Krikri::NONE_SENTINEL
        value = alias_warning_nested_value(raw) || next
        sub_options = spec["options"]?.try(&.as_h?) || next
        (value.as_a? || [value]).each_with_index do |element, index|
          hash = element.as_h? || next
          segment = spec["type"]?.try(&.as_s?) == "list" ? "#{name}[#{index}]." : "#{name}."
          new_prefix = prefix + segment
          collect_alias_warnings(build_alias_map(sub_options), hash.keys.to_set, new_prefix, warnings)
          nested_alias_warnings(sub_options, alias_warning_nested_params(hash), new_prefix, warnings)
        end
      end
    end

    private def alias_warning_nested_value(raw : String) : JSON::Any?
      if native = Krikri.quoted_string_scalar(raw).try { |text| JSON::Any.new(text) }
        return native
      end
      if native = Krikri.non_string_scalar(raw) || Krikri.native_typed_scalar(raw)
        return native
      end
      text = Krikri.strip_non_string_markers_in_value(raw)
      parse_json_or_nil(text) || parsed_dict_value(text)
    end

    private def alias_warning_nested_params(hash : Hash(String, JSON::Any)) : Hash(String, String)
      hash.transform_values do |value|
        if text = value.as_s?
          text
        elsif value.as_h? || value.as_a?
          value.to_json
        else
          value.to_s
        end
      end
    end

    # The action-plugin-level failures whose text is not a spec-check
    # message (Ansible's action plugins check these before the module's own
    # AnsibleModule init runs), keyed by module; every one of these
    # modules has a table entry, so checking them before the entry
    # lookup changes nothing.
    private def action_level_fixed_msg?(module_name : String, msg : String) : Bool
      case module_name
      when "ansible.builtin.template", "ansible.builtin.assemble"
        msg == "src and dest are required"
      when "ansible.builtin.package"
        msg.starts_with?("Could not find a matching action for the")
      when "ansible.builtin.unarchive"
        {"parameters are mutually exclusive: ('copy', 'remote_src')", "src (or content) and dest are required"}.includes?(msg)
      when "ansible.builtin.uri"
        # form-multipart's body guard is uri's action plugin's own
        # AnsibleActionFail, raised before the module (and its argspec
        # validation) ever runs, so real renders the collapsed action-level
        # chain, not the generic "Module failed." one (live-verified vs
        # 2.21.6). The module's own copy of the check (truthy remote_src)
        # words it differently ("failed to parse body as form-multipart:
        # Mapping is required, ..."), so the prefix match cannot swallow it.
        msg.starts_with?("body must be mapping, cannot be type ")
      else
        false
      end
    end

    private def validation_msg?(msg : String) : Bool
      msg.starts_with?("Unsupported parameters for (") ||
        msg.starts_with?("missing required arguments:") ||
        msg.starts_with?("Invalid options for ") ||
        msg.starts_with?("value of ") || msg.starts_with?("argument '") ||
        msg.starts_with?("parameters are ") ||
        msg.starts_with?("one of the following is required:") ||
        msg.starts_with?("missing parameter(s) required by ")
    end

    # setup's option errors are the fact module's own fail_json, and the
    # facts gatherer emulates that module whole: it runs interpreter
    # discovery first (whose controller-side warning and
    # discovered_interpreter_python stamp ride the failed result) and, when
    # the gather_facts action invoked it, books the failure under
    # failed_modules (issue #2551). A controller-side spec rejection here
    # would preempt both, so setup/gather_facts stay out of this validator;
    # the gatherer reproduces Ansible's conversion messages itself.
    #
    # Validates one module invocation's params against the real spec.
    # action_name is the module spelling AS WRITTEN in the task (real
    # prints that in the Unsupported-parameters message, except for the
    # delegating action plugins with a fixed name); module_name is the
    # resolved FQCN the table is keyed by. Returns nil when nothing fails
    # (or the module has no spec to check against).
    def validate(
      action_name : String,
      module_name : String,
      params : Hash(String, String),
      vars_context : Hash(String, JSON::Any),
      task_environment : Hash(String, String)? = nil,
      user_supplied_keys : Set(String)? = nil,
      module_level_only : Bool = false,
    ) : Failure?
      entry = table[module_name]?
      return nil unless entry
      return nil if entry["no_validate"]?
      return nil if FACTS_MODULE_NAMES.includes?(module_name)

      outcome = validate_spec_entry(action_name, module_name, entry, params, vars_context, task_environment, user_supplied_keys, module_level_only)

      # A removed_in_version-marked param the task passed deprecates at
      # the Ansible module's own bootstrap (_handle_params). The warning
      # travels in the module RESULT, so whether it reaches stderr
      # mirrors how the module run ends: a module-level spec failure IS
      # Ansible's AnsibleModule fail_json exit (unsupported parameters,
      # mutually exclusive, ...) and shows the deprecation; an
      # action-plugin-level failure, a skip or an unreachable never run
      # the module, so they print nothing; and an uncaught module
      # exception drops it - Ansible's crash wrapper builds its result
      # without the collected deprecations (all live-verified vs 2.21.6
      # with openssl_pkcs12's maciter_size). Module-level failures emit
      # right here (the module has "run" - bootstrap and all - and
      # fail_json'd); a passing validation defers to the module's actual
      # outcome, which only the result's display point knows:
      # ResultDisplay.consume_pending_module_deprecations.
      removed = removed_deprecation_texts(module_name, params)
      if failure = outcome.failure
        if !failure.action_level? && !failure.module_crash? && !removed.empty?
          removed.each { |text| Krikri::ResultDisplay.emit_core_deprecation(text) }
        end
        return failure
      end
      unless outcome.deferred || removed.empty?
        Krikri::ResultDisplay.stash_pending_module_deprecations(module_name, removed)
      end
      nil
    end

    private record SpecOutcome, failure : Failure?, deferred : Bool

    # The text of the removed_in_version deprecations the task's params
    # trigger, in table order (empty when none).
    private def removed_deprecation_texts(module_name : String, params : Hash(String, String)) : Array(String)
      return [] of String unless removed = REMOVED_PARAM_DEPRECATIONS[module_name]?
      collection = module_name.split(".")[0...-1].join(".")
      removed.compact_map do |param, version|
        next nil unless params.has_key?(param)
        "Param '#{param}' is deprecated. See the module docs for more information. " \
        "This feature will be removed from collection '#{collection}' version #{version}."
      end
    end

    # The spec-check tail of validate (everything but the removed-param
    # gate): failure is the first spec error in Ansible's check order, nil
    # when the params pass. deferred is Ansible's "the action plugin settled
    # the outcome itself" exits, where the module may not run at all - a
    # passing-but-deferred validation must not pre-arm the removed-param
    # deprecation.
    private def validate_spec_entry(
      action_name : String,
      module_name : String,
      entry : JSON::Any,
      params : Hash(String, String),
      vars_context : Hash(String, JSON::Any),
      task_environment : Hash(String, String)? = nil,
      user_supplied_keys : Set(String)? = nil,
      module_level_only : Bool = false,
    ) : SpecOutcome
      if failure = action_plugin_required_params(module_name, params)
        return SpecOutcome.new(failure, false)
      end

      # A date/datetime YAML key is not JSON-serializable when the module
      # args are sent to the target, which fails before the module's own
      # argspec validation runs (issue #3627). Capture its tagged type
      # before prepare_module_params demotes the key markers.
      marked_date_type = first_marked_date_key_type(params)

      # Custom callable spec types (assert's str_or_list_of_str) reject a
      # natively-typed scalar where the demoted wire text would pass -
      # capture the markers (alias-resolved to the canonical option name)
      # BEFORE the strip below hides them.
      non_string_natives = collect_non_string_natives(entry, params)
      non_string_lists = collect_non_string_lists(entry, params)
      raw_params = params

      params = prepare_module_params(module_name, params, entry)

      outcome = action_plugin_preflight(module_name, params, entry, non_string_natives, non_string_lists, vars_context, user_supplied_keys)
      return SpecOutcome.new(outcome.failure, false) if outcome.failure
      return SpecOutcome.new(nil, true) if outcome.defer?

      # The post-action pass validates the params the action plugin rewrote
      # (template removes src and injects rendered content), so re-running
      # its original-arg option checks there would mask the module-level
      # spec checks (issue #3631).
      unless module_level_only
        if failure = action_plugin_option_failures(module_name, params, raw_params, non_string_natives, non_string_lists)
          return SpecOutcome.new(failure, false)
        end
      end

      # unarchive's action plugin checks that dest is an existing directory
      # (AnsibleActionFail) before the module ever validates its arguments;
      # a dest that is not a directory here defers to the plugin's own failure.
      return SpecOutcome.new(nil, false) if defers_to_unarchive_action?(module_name, params)

      # `use:` must still be here when the backend spec is resolved
      # (package's action plugin consumes and deletes it from the args
      # it forwards), so only the END of this method may drop it -
      # dropping earlier resolved every explicit `use:` against the host
      # fact instead (issue #1642).
      print_name, entry, spec_owner = resolve_entry(action_name, module_name, entry, params, vars_context)
      return SpecOutcome.new(nil, false) unless entry

      if !(entry["action_level"]?.try(&.as_bool?) || false) &&
         (date_type = marked_date_type)
        return SpecOutcome.new(Failure.new(
          "Failed to serialize arguments for the '#{action_name}' module: Key of type '#{date_type}' is not JSON serializable by the 'module_legacy_c2m' profile.",
          serialization_crash: true), false)
      end

      params = strip_service_unused_params(module_name, spec_owner, params)
      if module_name == "ansible.builtin.package"
        params = params.reject { |key, _| key == "use" }
      end
      SpecOutcome.new(validate_spec_entry_tail(action_name, print_name, entry, spec_owner, params, non_string_natives, non_string_lists, task_environment, user_supplied_keys), false)
    end

    # The tagged type of the first date/datetime YAML mapping key in
    # *params*, or nil (issue #3627).
    private def first_marked_date_key_type(params : Hash(String, String)) : String?
      params.each_key do |key|
        next unless key.starts_with?(Krikri::VARNAME_KEY_TYPE_PREFIX)
        if date_type = Krikri.marked_date_key_type(key)
          return date_type
        end
      end
      nil
    end

    # Controller-side action validation's unsupported-params join over a
    # native non-string key raises Python's TypeError before any spec
    # error is returned: "sequence item 0: expected str instance, X
    # found" (issue #3627). Only the action-plugin entries validate
    # controller-side; module-side validation receives JSON-stringified
    # keys instead.
    private def marked_key_join_failure(params : Hash(String, String), entry : JSON::Any) : Failure?
      key = params.each_key.find { |k| k.starts_with?(Krikri::VARNAME_KEY_TYPE_PREFIX) }
      return nil unless key
      native = Krikri.varname_key_native(key)
      type_name = native ? Krikri.key_crash_type_name(native) : "str"
      Failure.new("sequence item 0: expected str instance, #{type_name} found",
        action_level: true,
        omit_changed: result_keys_msg_only?(entry),
        key_join_crash: true)
    end

    # What the action-plugin checks that run BEFORE module argument
    # validation decided for a task: a `failure` to report, or `defer`
    # when the action plugin settled the outcome itself (a delegated
    # copy-spec result, or a check the module must not run past) and
    # there is nothing further for validate to do.
    private class ActionOutcome
      getter failure : Failure?
      getter? defer : Bool

      def initialize(@failure : Failure?, @defer : Bool = false)
      end
    end

    # copy's action plugin (copy.py:428-430) and assemble's
    # (assemble.py:103-104) both check required params BEFORE the module
    # validates anything - each with its own two messages (a failed
    # result, "Action failed." chain) - and their checks are PYTHON
    # TRUTHINESS checks, not key-presence checks: a non-string YAML
    # literal that is falsy (false, 0, 0.0 - the parser marks those, see
    # NON_STRING_PARAM_PREFIX) or an empty string counts as "not
    # provided" exactly like a missing key (live-verified vs 2.21.6:
    # `dest: false`/`dest: 0`/`dest: ""` all fail "dest is required",
    # `src: 0` with no content fails "src (or content) is required",
    # while `src: 0` WITH content runs the content path - the falsy src
    # is simply ignored). The required check's content half is a None
    # check on top of that (`not source and content is None`), so an
    # explicitly null `content:` counts as not provided too - unlike an
    # empty string, which is a legitimate whole-file value - and must
    # reach "src (or content) is required" (live-verified vs 2.21.6:
    # `content: "{{ nullvar }}"` with a null var fails while
    # `content: "{{ emptystring }}"` writes the empty file; issue #20).
    # assemble's own check is a None check instead:
    # an explicitly null param counts as absent, an empty string does
    # not.
    private def action_plugin_required_params(module_name : String, params : Hash(String, String)) : Failure?
      return nil unless module_name == "ansible.builtin.copy" || module_name == "ansible.builtin.assemble"
      if msg = Krikri.action_required_src_dest_message(module_name,
           src_present: action_required_arg_present?(module_name, params, "src"),
           dest_present: action_required_arg_present?(module_name, params, "dest"),
           content_present: provided_param?(params, "content"))
        return Failure.new(msg, true)
      end
      nil
    end

    # This module's action plugin's presence answer for one required arg:
    # copy tests Python truthiness, every other plugin a None check (see
    # Krikri.action_required_src_dest_message for the wording that follows).
    private def action_required_arg_present?(module_name : String, params : Hash(String, String), key : String) : Bool
      return provided_param?(params, key) unless module_name == "ansible.builtin.copy"
      Krikri.python_param_truthy?(params[key]?)
    end

    # The parser's non-string YAML LIST literals (a comma-joined wire with
    # NON_STRING_MEMBER_PREFIX-marked members, e.g. `status_code: [1.5]`),
    # captured under the canonical option name BEFORE the demotion strip -
    # the per-element type checks (elements=int) need the members' native
    # types, which the stripped wire text has lost.
    private def collect_non_string_lists(entry : JSON::Any, params : Hash(String, String)) : Hash(String, JSON::Any)
      lists = {} of String => JSON::Any
      each_alias_resolved_param(entry, params) do |key, value|
        if members = Krikri.non_string_list_members(value)
          lists[key] = JSON::Any.new(members)
        end
      end
      lists
    end

    # The natively-typed params captured under their canonical (alias
    # resolved) option name, before the markers below are stripped.
    private def collect_non_string_natives(entry : JSON::Any, params : Hash(String, String)) : Hash(String, JSON::Any)
      non_string_natives = {} of String => JSON::Any
      each_alias_resolved_param(entry, params) do |key, value|
        # A NATIVE_TYPED_PREFIX assert msg param (a literal dict/null
        # `fail_msg:` marked at parse time) carries its native type the
        # same way - value_kind's JSON probe would otherwise read the
        # bare `{"a":1}` text as a str and the str_or_list_of_str check
        # would pass it where real rejects the dict (live-verified vs
        # 2.21.6).
        native = Krikri.quoted_string_scalar(value).try { |text| JSON::Any.new(text) } ||
                 Krikri.non_string_scalar(value) || Krikri.native_typed_scalar(value)
        if native
          non_string_natives[key] = native
        else
          # An alias with a plain string value overwrites the canonical
          # option's native marker (issue #2553: name dict + scalar pkg);
          # dropping the stale native keeps the resolved value's type.
          non_string_natives.delete(key)
        end
      end
      non_string_natives
    end

    # Wire params under their canonical option names, in Ansible's
    # _handle_aliases order: every plain key first, then each alias
    # spelling of a CANONICAL option, in argument_spec order - so an
    # alias's value always OVERWRITES the canonical option's, no matter
    # where the two keys happen to sit in the wire params (and among
    # several aliases the last one the spec lists wins). Iterating the
    # wire as-is let its own order decide instead, so
    # `{expire-cache: true, update_cache: nope}` type-checked `nope` on
    # this engine where real checks the alias's `true` - issue #2553,
    # reproduced against ansible-core 2.21.6 (also `name: {a: b}` beside
    # a scalar `pkg:`, which real accepts). Callers that must also see
    # unknown keys (collect_provided's unsupported list) walk the wire
    # themselves and use the same alias_map; this helper is for
    # canonical-only views.
    private def each_alias_resolved_param(entry : JSON::Any, params : Hash(String, String), &block : String, String ->)
      options = entry["options"]?.try(&.as_h?) || Hash(String, JSON::Any).new
      alias_lookup = alias_map_for(entry, options)
      params.each do |key, value|
        next if PluginHelpers::InternalParams.engine_key?(key)
        next if alias_lookup.has_key?(key)
        block.call(key, value)
      end
      alias_lookup.each do |alias_name, canonical|
        next unless params.has_key?(alias_name)
        block.call(canonical, params[alias_name])
      end
    end

    # The params as the action plugin leaves them for the module: debug's
    # marked list members re-encoded as the array they are, copy's
    # action-only `content`/`decrypt` keys dropped, `follow` pre-coerced
    # to the boolean copy's action plugin hands the module, and the
    # parser's non-string-literal markers (NON_STRING_PARAM_PREFIX)
    # demoted back to the plain string form every spec check has always
    # seen (so a marked `follow: true` validates like the "true" text it
    # always was).
    private def prepare_module_params(module_name : String, params : Hash(String, String), entry : JSON::Any) : Hash(String, String)
      # debug's spec (data/argspecs.json) types two of its three options as
      # SCALARS, and a YAML list rides a comma-joined wire that no scalar
      # check could tell from a plain string - unless one of its members was
      # a non-string scalar, which the parser marks per member. Those marked
      # values are re-encoded as the JSON array they really are (before the
      # strip below drops the markers), so debug's type errors report Ansible's
      # list - and repr it with the same members. A list of strings only
      # stays indistinguishable: nothing about its wire is marked.
      if module_name == "ansible.builtin.debug"
        params = params.map { |key, value| {key, marked_list_as_json(value)} }.to_h
      end

      # copy's ACTION plugin builds the copy module's args with
      # _create_remote_copy_args, which drops the two action-only keys
      # `content` and `decrypt` (copy.py:47-49) - `decrypt` is not in the
      # copy spec at all, so a template or copy task that sets it is never
      # rejected for it (live-verified vs 2.21.6: `decrypt: notabool`
      # plus a typo'd option reports the typo, not decrypt).
      if module_name == "ansible.builtin.copy"
        params = params.reject { |key, _| key == "content" || key == "decrypt" }
      elsif module_name == "ansible.builtin.template"
        params = params.reject { |key, _| key == "decrypt" }
      end

      # copy's and template's ACTION plugins read `follow` themselves,
      # through boolean(value, strict=False), and hand the copy MODULE the
      # coerced boolean (copy.py:328-335 and :519-520; template.py does the
      # same before it even delegates) - so the copy module never sees a
      # non-boolean `follow`: an invalid spelling is simply False and can
      # never fail the task, not even when a typo'd option is present
      # alongside it (live-verified vs 2.21.6: template with
      # `follow: hcsjhk` plus `gropu` fails with copy's
      # Unsupported-parameters error, and a wrong-typed `backup:` alongside
      # a bad `follow` reports the backup bool error). copy's own action
      # plugin only takes that path when remote_src is FALSY under the very
      # same boolean(strict=False) (copy.py:422) - a truthy one hands the
      # raw args to the module, where a bad `follow` DOES fail the spec
      # (live-verified vs 2.21.6).
      if module_name == "ansible.builtin.template" ||
         (module_name == "ansible.builtin.copy" && !Krikri.lenient_boolean_true?(params["remote_src"]?))
        if follow = params["follow"]?
          params = params.merge({"follow" => (Krikri.lenient_boolean_true?(follow) ? "true" : "false")})
        end
      end

      Krikri.strip_non_string_param_markers(params, demote_keys: !(entry["action_level"]?.try(&.as_bool?) || false))
    end

    # assemble's controller-side action plugin, which either swallows the
    # task (its isdir() check fails before any module argument validation
    # runs) or hands the placement to the COPY module instead:
    #
    # A remote_src the action plugin treats as falsy
    # (boolean(strict=False) - every non-BOOLEANS_TRUE value, invalid
    # spellings included) and a src that is NOT a directory: Ansible's
    # action plugin assembles the fragments on the controller and
    # delegates the file placement to the COPY module (assemble.py
    # action: _execute_module('ansible.legacy.copy')) after stripping
    # the assemble-only options (remote_src/regexp/delimiter/
    # ignore_hidden/decrypt) - so the module-level argument validation
    # that rejects anything is COPY's spec, not assemble's: the message
    # names (ansible.legacy.copy) and lists copy's own supported
    # parameters (live-verified vs 2.21.6: a typo'd
    # ignoer_hidden/mode_bogus fails through copy's spec, not
    # assemble's). The branch predicate is NOT boolean(remote_src,
    # strict=False), not a falsy-spelling list: an INVALID spelling
    # ('timjjr') or an explicit None returns False from boolean()
    # without raising, so it delegates exactly like 'false' does - and
    # the copy module never sees remote_src at all, which is why Ansible's
    # fatal for a typo'd gorup + non-bool 'timjjr' remote_src is copy's
    # Unsupported-parameters error, not assemble's remote_src
    # bool-conversion error (the assemble module, and its strict
    # remote_src conversion with it, never runs).
    private def action_plugin_preflight(
      module_name : String,
      params : Hash(String, String),
      entry : JSON::Any,
      non_string_natives : Hash(String, JSON::Any),
      non_string_lists : Hash(String, JSON::Any),
      vars_context : Hash(String, JSON::Any),
      user_supplied_keys : Set(String)? = nil,
    ) : ActionOutcome
      # Only the assemble branch still rides here; the template/package/
      # unarchive/uri option failures moved to `action_plugin_option_failures`,
      # which the caller runs once right after this preflight.
      if module_name == "ansible.builtin.assemble" && assemble_action_local_path?(params)
        return ActionOutcome.new(nil, true) unless (src = params["src"]?) && Dir.exists?(src)
        if copy_entry = table["ansible.builtin.copy"]?
          delegated = params.reject { |key, _| ASSEMBLE_ACTION_CONSUMED.includes?(key) }
          return ActionOutcome.new(validate_delegated_spec_entry("ansible.builtin.copy", "ansible.builtin.copy", delegated,
            copy_entry, non_string_natives, non_string_lists, vars_context, nil, user_supplied_keys), true)
        end
      end
      ActionOutcome.new(nil)
    end

    # The option checks template's, package's and unarchive's own action
    # plugins run before the module validates anything, each in its own
    # order.
    private def action_plugin_option_failures(module_name : String, params : Hash(String, String), raw_params : Hash(String, String), non_string_natives : Hash(String, JSON::Any), non_string_lists : Hash(String, JSON::Any)) : Failure?
      case module_name
      when "ansible.builtin.template"
        return template_action_failure(params, raw_params)
      when "ansible.builtin.package"
        return package_action_failure(params)
      when "ansible.builtin.unarchive"
        return unarchive_arg_failure(params)
      when "ansible.builtin.uri"
        return uri_action_failure(params, non_string_natives, non_string_lists)
      end
      nil
    end

    # uri's controller-side action plugin, in its
    # own order, both before the module validates anything - which is why
    # they are action-level failures here and not module-side checks in
    # plugins/uri.cr:
    #
    #   * `src:` without a truthy remote_src: is resolved on the
    #     CONTROLLER (_find_needle) and staged to the target; a file that
    #     isn't there fails with _find_needle's own message, which is why
    #     that one - and only that one - carries a "Task failed: " prefix
    #     INSIDE msg (live-verified vs 2.21.6: the fatal dump shows
    #     {"msg": "Task failed: Could not find or access '...' on the
    #     Ansible Controller.\nIf you are using a module and expect the
    #     file to exist on the remote, see the remote_src option"}, while
    #     the multipart guard below has none). Being an action-level
    #     failure also decides its place against the module's own
    #     mutually_exclusive check: `src:` (missing) + `body:` reports the
    #     controller-side message, the same pair with an existing src
    #     reports "parameters are mutually exclusive: body|src".
    #   * body_format: form-multipart with a body that is not a mapping.
    #     Only reachable when src is absent/falsy (the action's own
    #     if/elif) - a truthy remote_src: returns from the action plugin
    #     before either branch runs, and the module's own copy of the
    #     check then produces the different, module-worded message (see
    #     plugins/uri.cr). Ansible sees the TEMPLATED args here, so every
    #     non-bool scalar/container reports its _AnsibleTagged* subclass
    #     name while a bool stays plain `bool` (live-verified vs
    #     2.21.6 across NoneType/bool/str/int/float/list).
    #
    # The staging itself stays unimplemented for a genuinely remote target
    # (and so does its transfer-failure message, which embeds the
    # controller's own tmp path); for ansible_connection=local - the
    # overwhelmingly common uri+src case - controller and target are the
    # same filesystem and the existence check is the whole story.
    private def uri_action_failure(params : Hash(String, String), non_string_natives : Hash(String, JSON::Any), non_string_lists : Hash(String, JSON::Any)) : Failure?
      # A truthy remote_src: short-circuits the whole controller-side
      # branch (Ansible's action plugin returns the module result directly),
      # so neither check below can fire.
      return nil if Krikri.lenient_boolean_true?(params["remote_src"]?)

      failure, falsy_src = uri_non_string_src_outcome(non_string_natives, non_string_lists)
      return failure if failure

      src = params["src"]?
      if !falsy_src && src && Krikri.python_param_truthy?(src)
        exists = if src.starts_with?('/') || src.starts_with?('~')
                   !Krikri::NeedleLookup.resolve([] of String, Dir.current, "files", src).resolved.nil?
                 else
                   File.exists?(src)
                 end
        unless exists
          return Failure.new("Task failed: #{Krikri::NeedleLookup.not_found_message(src, [] of String)}\n" \
                             "If you are using a module and expect the file to exist on the remote, see the remote_src option", true)
        end
      elsif params["body_format"]? == "form-multipart"
        if type_name = uri_multipart_body_type_name(params, non_string_natives, non_string_lists)
          return Failure.new("body must be mapping, cannot be type #{type_name}", true)
        end
      end
      nil
    end

    # A natively-typed src: (a YAML int/float/bool literal, or a list whose
    # members the parser marked) reaches Ansible's _find_needle unchanged:
    # path_dwim_relative_stack starts with `source_root =
    # source.split('/')[0]`, so a TRUTHY one crashes the action plugin with
    # "<PythonClass> object has no attribute 'split'" before any
    # file-existence check runs - while a FALSY one (0/0.0/false) is skipped
    # by the action's own `if src:` and reaches the module, which stringifies
    # it and fails opening the file ("Unable to open source file 0"). A
    # str-typed src: - including the marker-wrapped one a whole-span `{{ }}`
    # leaves behind, since a `{{ }}` rendering to text ("5", "[]") IS a str
    # to ansible - is neither: it takes the ordinary controller-side
    # existence check. (Live-verified vs ansible-core 2.21.6: 44/1.5/true/
    # [1, 2] all crash, 0/0.0/false report "Unable to open source file
    # <text>", a quoted "5"/"[]" reports the not-found message.)
    #
    # Returns the action-level failure (if any) plus whether this src: is a
    # FALSY non-string, which the caller must not run the existence check on.
    private def uri_non_string_src_outcome(non_string_natives : Hash(String, JSON::Any),
                                           non_string_lists : Hash(String, JSON::Any)) : {Failure?, Bool}
      return {uri_split_failure(TAGGED_LIST_CLASS), false} if non_string_lists.has_key?("src")

      case raw = non_string_natives["src"]?.try(&.raw)
      when Bool
        {raw ? uri_split_failure("bool") : nil, !raw}
      when Int64
        {raw == 0 ? nil : uri_split_failure(TAGGED_INT_CLASS), raw == 0}
      when Float64
        {raw == 0.0 ? nil : uri_split_failure(TAGGED_FLOAT_CLASS), raw == 0.0}
      when Array
        {uri_split_failure(TAGGED_LIST_CLASS), false}
      else
        # No native mark at all, or a String one: a plain str.
        {nil, false}
      end
    end

    private def uri_split_failure(class_name : String) : Failure
      Failure.new("Task failed: '#{class_name}' object has no attribute 'split'", true)
    end

    # Python class name for a uri body: that is not a mapping, spelled the
    # way Ansible's own action-plugin guard spells it. A parser-marked
    # non-string YAML literal or list literal (NON_STRING_PARAM_PREFIX /
    # the member markers) keeps its native type; every other value
    # arrives as text, where a value that parses as JSON is a container
    # (list), and text that does not parse is a plain string.
    private def uri_multipart_body_type_name(params : Hash(String, String), non_string_natives : Hash(String, JSON::Any), non_string_lists : Hash(String, JSON::Any)) : String?
      return TAGGED_LIST_CLASS if non_string_lists.has_key?("body")

      raw = params["body"]?
      return "NoneType" if raw.nil? || raw == Krikri::NONE_SENTINEL

      marked = uri_marked_body_type_name(non_string_natives)
      return marked if marked

      # JSON.parse(...).raw, NOT the JSON::Any itself: `case json when
      # Bool` against a JSON::Any subject never matches (the case tests
      # the wrapper's type), which silently turned a JSON-typed body into
      # "no failure at all".
      parsed = begin
        JSON.parse(raw).raw
      rescue JSON::ParseException
        nil
      end
      return TAGGED_STR_CLASS if parsed.nil?

      # A JSON object is a Mapping, the one shape that passes the check;
      # no `else` arm, because that is exactly the nil this returns.
      case parsed
      when Bool    then "bool"
      when Int64   then TAGGED_INT_CLASS
      when Float64 then TAGGED_FLOAT_CLASS
      when String  then TAGGED_STR_CLASS
      when Array   then TAGGED_LIST_CLASS
      end
    end

    # The class name of a body: the parser marked as a non-string YAML
    # literal, or nil when it was an ordinary string/container value.
    private def uri_marked_body_type_name(non_string_natives : Hash(String, JSON::Any)) : String?
      native = non_string_natives["body"]?
      return nil unless native
      case native.raw
      when Bool    then "bool"
      when Int64   then TAGGED_INT_CLASS
      when Float64 then TAGGED_FLOAT_CLASS
      when Array   then TAGGED_LIST_CLASS
      when Nil     then "NoneType"
      end
    end

    # template.py's ensure_type(value, 'string') option loop, in its exact
    # tuple order, before every other check.
    TEMPLATE_STRING_OPTIONS = %w[src dest state newline_sequence variable_start_string variable_end_string
      block_start_string block_end_string comment_start_string comment_end_string]

    # template.py raises ensure_type's ValueError uncaught for a native
    # container or datetime in any string-typed option (issue #3909). Runs
    # before state/src-dest because ensure_type's loop precedes them in
    # template.py; the raw wire is needed because prepare_module_params has
    # already demoted the parser's native markers to text.
    private def template_ensure_type_string_failure(raw_params : Hash(String, String)) : Failure?
      TEMPLATE_STRING_OPTIONS.each do |key|
        value = raw_params[key]? || next
        native = if members = Krikri.non_string_list_members(value)
                   JSON::Any.new(members)
                 else
                   Krikri.non_string_scalar(value)
                 end
        next unless native
        detail = case raw = native.raw
                 when String
                   if dt = Krikri.datetime_wire_info(raw)
                     "Invalid value provided for 'string': #{dt[:py_repr]}"
                   end
                 when Array, Hash
                   "Invalid value provided for 'string': #{Krikri::ResultDisplay.python_repr(native)}"
                 end
        return Failure.new(detail, action_level: true, action_crash: true) if detail
      end
      nil
    end

    # template's controller-side action plugin checks src/dest presence
    # BEFORE any module argument validation (AnsibleActionFail). The
    # check only ever sees the ORIGINAL task params: once the action has
    # run, src has been consumed into the rendered content (the copy
    # module gets a real src tempfile), so a post-action run must fall
    # through to the spec checks - that is where real surfaces the copy
    # module's rejection of the template-only leftovers the action did
    # not consume (a typo'd output_encoding etc.).
    #
    # Its own order: the string-typed option coercion, then the state
    # check, then src/dest, then newline_sequence - all before the copy
    # module ever sees the args. `state` is a None check, so a `state:`
    # with no value passes (live-verified vs 2.21.6: `state: present`
    # plus a typo'd option reports the state error, and copy's
    # unsupported-parameter error never gets to run).
    #
    # real template.py never reads `content` at all (its check is
    # `source is None or dest is None`), so any content: without src fails
    # "src and dest are required" - null or not (live-verified vs 2.21.6,
    # issue #3631); the post-action pass skips these original-arg checks
    # to reach the spec checks on the injected rendered content.
    private def template_action_failure(params : Hash(String, String), raw_params : Hash(String, String)) : Failure?
      if failure = template_ensure_type_string_failure(raw_params)
        return failure
      end
      if provided_param?(params, "state")
        return Failure.new("'state' cannot be specified on a template", true)
      end
      # `source is None or dest is None` in template.py, so an explicitly
      # null src:/dest: counts as absent (live-verified vs 2.21.6: both
      # report "src and dest are required", not a not-found/deploy path) -
      # the shared required-arg decision (see
      # Krikri.action_required_src_dest_message).
      if msg = Krikri.action_required_src_dest_message("ansible.builtin.template",
           src_present: provided_param?(params, "src"),
           dest_present: provided_param?(params, "dest"))
        return Failure.new(msg, true)
      end
      # An empty dest passes template.py's None check and is only rejected
      # by the copy action AFTER the source is found and rendered (see
      # TemplateActionPlugin#execute), so it must not be checked here.
      nil
    end

    # package's action plugin: an unknown `use:` manager fails before the
    # delegated module ever validates anything.
    private def package_action_failure(params : Hash(String, String)) : Failure?
      if (use = params["use"]?) && use != "auto" && !PACKAGE_MANAGERS.includes?(use)
        return Failure.new(%(Could not find a matching action for the "#{use}" package manager.), true)
      end
      nil
    end

    # unarchive's action plugin, in order: copy+remote_src conflict, then
    # src/dest required - all before the module validates anything.
    #
    # Its src/dest check is `source is None or dest is None`, not a
    # key-presence test: a null src: (an explicit YAML null or a
    # whole-span null template, wired as NONE_SENTINEL) is absent exactly
    # like a missing key, while an empty string is not (the shared
    # decision, see Krikri.action_required_src_dest_message). Key
    # presence alone let cloudtooling.springboot's `src: "{{
    # springboot_dist_file }}"` with the role's own null default fall
    # through to the module, which then failed "Source '' failed to
    # transfer" where real fails at the action plugin (issue #2423).
    private def unarchive_arg_failure(params : Hash(String, String)) : Failure?
      if params.has_key?("copy") && params.has_key?("remote_src")
        return Failure.new("parameters are mutually exclusive: ('copy', 'remote_src')", true)
      end
      if msg = Krikri.action_required_src_dest_message("ansible.builtin.unarchive",
           src_present: provided_param?(params, "src"),
           dest_present: provided_param?(params, "dest"))
        return Failure.new(msg, true)
      end
      nil
    end

    # Whether unarchive's own dest-is-a-directory check (below its
    # arg-shape checks) settles the task instead of the module.
    private def defers_to_unarchive_action?(module_name : String, params : Hash(String, String)) : Bool
      return false unless module_name == "ansible.builtin.unarchive"
      return true if unarchive_creates_exists?(params)
      return true if unarchive_remote_src_defers?(params)
      dest = params["dest"]?
      return false if dest.nil?
      # Controller-side stand-in for real's target-side `stat(dest)`:
      # "dest is not a dir here" skips the spec check. The probe must
      # NEVER RAISE - Dir.exists? raises File::Error on an unreadable
      # controller path instead of returning false - so an unreadable
      # dest defers like an absent one and the target-side check in
      # plugins/unarchive.cr decides (issue #3328).
      exists = begin
        Dir.exists?(dest)
      rescue File::Error
        false
      end
      !exists
    end

    # unarchive's `creates:` short-circuit: a non-empty, non-null creates
    # path that exists (with ~/ expanded against $HOME when present).
    private def unarchive_creates_exists?(params : Hash(String, String)) : Bool
      creates = params["creates"]?
      return false unless creates && creates != Krikri::NONE_SENTINEL && !creates.empty?
      expanded = creates
      if creates.starts_with?("~/")
        home = ENV["HOME"]?
        expanded = "#{home}#{creates[1..]}" if home
      end
      begin
        File.exists?(expanded) || Dir.exists?(expanded)
      rescue File::Error | IO::Error
        false
      end
    end

    # unarchive's URL-src guard: a `src:` with a scheme and no effective
    # remote_src settles in the action plugin instead of the module.
    private def unarchive_remote_src_defers?(params : Hash(String, String)) : Bool
      src = params["src"]?
      return false unless src && src != Krikri::NONE_SENTINEL && src.includes?("://")
      effective_remote_src = if params.has_key?("copy")
                               !Krikri.lenient_boolean_true?(params["copy"]?)
                             else
                               Krikri.lenient_boolean_true?(params["remote_src"]?)
                             end
      !effective_remote_src
    end

    # The spec-check tail shared by the direct path and the assemble ->
    # copy delegation above: fact-delegated/print-name resolution, then
    # the check chain and the Unsupported-parameters failure.
    private def validate_delegated_spec_entry(
      action_name : String,
      module_name : String,
      params : Hash(String, String),
      entry : JSON::Any,
      non_string_natives : Hash(String, JSON::Any),
      non_string_lists : Hash(String, JSON::Any),
      vars_context : Hash(String, JSON::Any),
      task_environment : Hash(String, String)? = nil,
      user_supplied_keys : Set(String)? = nil,
    ) : Failure?
      print_name, entry, spec_owner = resolve_entry(action_name, module_name, entry, params, vars_context)
      return nil unless entry

      params = strip_service_unused_params(module_name, spec_owner, params)
      validate_spec_entry_tail(action_name, print_name, entry, spec_owner, params, non_string_natives, non_string_lists, task_environment, user_supplied_keys)
    end

    private def validate_spec_entry_tail(
      action_name : String,
      print_name : String,
      entry : JSON::Any,
      spec_owner : String,
      params : Hash(String, String),
      non_string_natives : Hash(String, JSON::Any),
      non_string_lists : Hash(String, JSON::Any),
      task_environment : Hash(String, String)? = nil,
      user_supplied_keys : Set(String)? = nil,
    ) : Failure?
      if entry["action_level"]?.try(&.as_bool?) && (join_failure = marked_key_join_failure(params, entry))
        return join_failure
      end
      if supported = entry["supported"]?.try(&.as_a?)
        return virtual_supported_failure(print_name, entry, params, supported, user_supplied_keys)
      end
      if entry["unsupported_kind"]?.try(&.as_s?) == "invalid_options"
        valid = entry["valid"]?.try(&.as_a?.try(&.map(&.as_s))) || [] of String
        return virtual_invalid_options_failure(print_name, params, valid, user_supplied_keys)
      end

      options = entry["options"]?.try(&.as_h?) || Hash(String, JSON::Any).new
      provided, unsupported = collect_provided(params, options, consumed_keys(entry), alias_map_for(entry, options), user_supplied_keys)
      action_level = entry["action_level"]?.try(&.as_bool?) || false

      defaults = default_values(options)
      failure_msg, module_crash = run_spec_checks(spec_owner, entry, options, provided, defaults, unsupported, non_string_natives, non_string_lists, task_environment)
      if failure_msg
        # A crash msg already carries the module API's wrapper and is never
        # handed to fail_json's remove_values, so it takes no censoring.
        # run_spec_checks reports the crash kind typed, not sniffed here.
        crash = module_crash
        msg = crash ? failure_msg : mask_no_log_values(failure_msg, options, provided, non_string_natives, non_string_lists, action_level)
        return Failure.new(msg, action_level, omit_changed: result_keys_msg_only?(entry), module_crash: crash)
      end

      top_supported, top_aliases = option_support(options)
      unsupported_entries = unsupported.map { |name| UnsupportedEntry.new(name, top_supported, top_aliases) }
      unsupported_entries.concat(collect_nested_unsupported(options, provided, non_string_natives, non_string_lists))
      if unsupported_entries.empty?
        nil
      else
        Failure.new(mask_no_log_values(unsupported_params_message(print_name, unsupported_entries),
          options, provided, non_string_natives, non_string_lists, action_level), action_level,
          omit_changed: result_keys_msg_only?(entry))
      end
    end

    # AnsibleModule.fail_json runs remove_values over its whole result with
    # every PROVIDED no_log=True option's value, so a spec rejection never
    # echoes a secret. The replacement is a plain substring swap, so it also
    # censors an option's own NAME when it contains another no_log value:
    # community.mysql's mysql_user fails `password_expire_interval: bybgql`
    # with "argument 'password_expire_********' ... "'********'" cannot be
    # converted to an int" once password_expire: interval is provided (issue
    # #1622). Action-plugin-level failures never pass through an
    # AnsibleModule, so real leaves those unmasked.
    private def mask_no_log_values(msg : String, options : Hash(String, JSON::Any),
                                   provided : Hash(String, String),
                                   non_string_natives : Hash(String, JSON::Any),
                                   non_string_lists : Hash(String, JSON::Any),
                                   action_level : Bool) : String
      return msg if action_level
      secrets = [] of String
      options.each do |name, spec|
        collect_option_no_log_secrets(name, spec, provided[name]?, non_string_natives, non_string_lists, secrets)
      end
      return msg if secrets.empty?

      # remove_values sorts longest-first so a secret that is a subset of
      # another is never partially replaced first.
      secrets.uniq.sort_by! { |secret| -secret.bytesize }
      secrets.each do |secret|
        return NO_LOG_WHOLE_VALUE if msg == secret
        msg = msg.gsub(secret) { NO_LOG_MASK }
      end
      msg
    end

    # Ansible's _return_datastructure_name: every string leaf of a provided
    # no_log option is censored, bools and nulls are skipped, and numbers are
    # stringified (they can only equal/contain a secret as text). A wire value
    # with no native marker is a Python str, even when it spells "true" or a
    # number - only a list/dict's JSON text is a real container.
    private def collect_option_no_log_secrets(name : String, spec : JSON::Any, raw : String?,
                                              non_string_natives : Hash(String, JSON::Any),
                                              non_string_lists : Hash(String, JSON::Any),
                                              secrets : Array(String))
      return unless raw && raw != Krikri::NONE_SENTINEL
      if spec["no_log"]?.try(&.as_bool?)
        collect_top_no_log_value(raw, non_string_natives[name]?, secrets)
      end
      if sub_options = spec["options"]?.try(&.as_h?)
        if sub_spec_shaped?(spec)
          value = non_string_natives[name]? || non_string_lists[name]? ||
                  parse_json_or_nil(raw) || parsed_dict_value(raw) || JSON::Any.new(raw)
          collect_nested_no_log_values(sub_options, value, secrets)
        end
      end
    end

    private def collect_top_no_log_value(raw : String, native : JSON::Any?, secrets : Array(String))
      if native
        collect_no_log_json(native, secrets)
        return
      end
      collect_no_log_strings(raw, secrets)
      # A marked bigint is a Python int whose str() is its bare digits,
      # and that is the text remove_values censors - the marker itself
      # never reaches a message (issue #1980).
      if digits = Krikri.bigint_digits(raw)
        secrets << digits
      end
    end

    private def collect_no_log_strings(raw : String, into : Array(String))
      parsed = parse_json_or_nil(raw)
      if parsed && (parsed.as_a? || parsed.as_h?)
        collect_no_log_json(parsed, into)
      else
        into << raw unless raw.empty?
      end
    end

    private def collect_no_log_json(value : JSON::Any, into : Array(String))
      case inner = value.raw
      when String
        if digits = Krikri.bigint_digits(inner)
          into << digits
        else
          into << inner unless inner.empty?
        end
      when Array
        value.as_a.each { |item| collect_no_log_json(item, into) }
      when Hash
        value.as_h.each_value { |item| collect_no_log_json(item, into) }
      when Int64, Float64
        into << inner.to_s
      end
    end

    private def collect_nested_no_log_values(sub_options : Hash(String, JSON::Any), value : JSON::Any, into : Array(String))
      (value.as_a? || [value]).each do |element|
        if hash = nested_element_hash(element)
          collect_nested_no_log_hash(sub_options, hash, into)
        end
      end
    end

    private def nested_element_hash(element : JSON::Any) : Hash(String, JSON::Any)?
      if hash = element.as_h?
        return hash
      end
      text = element.as_s?
      text ? parsed_dict_value(text).try(&.as_h?) : nil
    end

    private def collect_nested_no_log_hash(sub_options : Hash(String, JSON::Any),
                                           hash : Hash(String, JSON::Any), into : Array(String))
      sub_options.each do |name, sub|
        next unless nested = hash[name]?
        collect_no_log_json(nested, into) if sub["no_log"]?.try(&.as_bool?)
        if (nested_options = sub["options"]?.try(&.as_h?)) && sub_spec_shaped?(sub)
          collect_nested_no_log_values(nested_options, nested, into)
        end
      end
    end

    # An action-only directive whose real callback result carries ONLY msg
    # (debug): its failure dump is {"msg": ...} with no changed key at
    # all, unlike a module failure's {"changed": false, "msg": ...} - the
    # task executor drops the key when this is set.
    private def result_keys_msg_only?(entry : JSON::Any) : Bool
      entry["result_keys"]?.try(&.as_a?) == ["msg"]
    end

    # The JSON array a comma-joined list wire really is, when at least one
    # of its members carried the parser's non-string-scalar member marker;
    # the value unchanged otherwise. See the debug branch in #prepare_module_params.
    private def marked_list_as_json(value : String) : String
      if members = Krikri.list_param_members(value)
        return JSON::Any.new(members).to_json
      end
      return value unless value.includes?(Krikri::NON_STRING_MEMBER_PREFIX)
      members = [] of JSON::Any
      value.split(',').each do |part|
        stripped = part.strip
        members << (Krikri.non_string_member_scalar(stripped) || JSON::Any.new(stripped))
      end
      JSON::Any.new(members).to_json
    end

    # `invocation.module_args` of a module result: every spec option under
    # its canonical name, the provided (type-converted) value or its default
    # (null when none). nil for a module without a spec or an action-plugin
    # module whose result carries no invocation.
    def invocation_args(module_name : String, params : Hash(String, String)) : Hash(String, JSON::Any)?
      entry = table[module_name]?
      return nil unless entry
      return nil if entry["no_validate"]? || entry["supported"]? || entry["unsupported_kind"]?
      # A lossless list marker must survive as its JSON array for
      # invocation.module_args (issue #3623), even though the spec checks below
      # work on the demoted legacy text.
      params = params.transform_values do |value|
        if members = Krikri.list_param_members(value)
          JSON::Any.new(members).to_json
        else
          value
        end
      end
      params = Krikri.demote_non_string_param_keys(Krikri.strip_non_string_param_markers(params))
      options = entry["options"]?.try(&.as_h?) || return nil
      return nil if options.empty?
      provided, _unsupported = collect_provided(params, options, consumed_keys(entry), alias_map_for(entry, options))
      result = Hash(String, JSON::Any).new
      # Ansible's controller sorts the caller's own args alphabetically, and
      # AnsibleModule fills spec defaults in a second pass over the argspec:
      # non-null defaults land in declaration order before the null ones, so
      # the result never reads in the spec table's own order.
      supplied = options.keys.select { |name| provided.has_key?(name) }
      unsupplied = options.keys - supplied
      # AnsibleModule resolves an alias by adding the canonical key while the
      # caller's own alias spelling stays in the params, so `dest:` on file:
      # reports both `dest` and `path`.
      alias_lookup = alias_map_for(entry, options)
      supplied.concat(spelled_alias_keys(params, options, alias_lookup, consumed_keys(entry)))
      supplied.sort!
      defaulted = unsupplied.select { |name| !options[name]["default"]?.try(&.raw).nil? }
      nulls = unsupplied - defaulted
      (supplied + defaulted + nulls).each do |name|
        canonical = options.has_key?(name) ? name : alias_lookup[name]
        result[name] = invocation_value(options[canonical], provided[canonical]?)
      end
      result
    end

    private def spelled_alias_keys(params, options, alias_lookup, consumed) : Array(String)
      params.keys.select { |key| alias_lookup.has_key?(key) && !options.has_key?(key) && !consumed.includes?(key) }
    end

    private def invocation_value(spec : JSON::Any, raw : String?) : JSON::Any
      return spec["default"]? || JSON::Any.new(nil) unless raw
      return JSON::Any.new(nil) if raw == Krikri::NONE_SENTINEL
      convert_invocation_value(raw, spec["type"]?.try(&.as_s?) || "str")
    end

    private def convert_invocation_value(raw : String, type : String) : JSON::Any
      case type
      when "bool"
        convert_invocation_bool(raw)
      when "int"
        raw.to_i64?.try { |v| JSON::Any.new(v) } || JSON::Any.new(raw)
      when "float"
        raw.to_f64?.try { |v| JSON::Any.new(v) } || JSON::Any.new(raw)
      when "list"
        convert_invocation_list(raw)
      when "dict"
        parse_json_or_nil(raw) || JSON::Any.new(raw)
      when "path"
        JSON::Any.new(raw.starts_with?("~") ? File.expand_path(raw) : raw)
      else
        JSON::Any.new(raw)
      end
    end

    # A bool-typed wire value: Ansible's own TRUE/FALSE words convert, and
    # anything else rides through as the plain string (Ansible's
    # boolean(value, strict=False) leaves an unrecognized spelling
    # alone rather than failing here).
    private def convert_invocation_bool(raw : String) : JSON::Any
      down = raw.downcase
      return JSON::Any.new(true) if PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(down)
      return JSON::Any.new(false) if PluginHelpers::BoolConversion::FALSE_STRINGS.includes?(down)
      JSON::Any.new(raw)
    end

    # A list-typed wire value: the JSON form first, then the
    # comma-joined one the demoter produces for a YAML list.
    private def convert_invocation_list(raw : String) : JSON::Any
      if members = Krikri.list_param_members(raw)
        return JSON::Any.new(members)
      end
      parsed = parse_json_or_nil(raw)
      return parsed if parsed && parsed.as_a?
      JSON::Any.new(raw.split(",").map { |part| JSON::Any.new(part.strip) })
    end

    # Wire params, alias-normalized: canonical name -> raw wire string.
    # Ansible's _handle_aliases runs before every check, so an alias
    # spelling counts exactly like its canonical name; anything that
    # maps to neither lands in the unsupported list (reported LAST).
    private def collect_provided(
      params : Hash(String, String),
      options : Hash(String, JSON::Any),
      consumed : Array(String),
      aliases : Hash(String, String)? = nil,
      user_supplied_keys : Set(String)? = nil,
    ) : {Hash(String, String), Array(String)}
      provided = Hash(String, String).new
      unsupported = [] of String
      aliases ||= alias_map(options)
      # Plain keys first, then the alias spellings in argument_spec order:
      # _handle_aliases overwrites a canonical option's value with its
      # alias's, independent of wire order (issue #2553 - see
      # each_alias_resolved_param).
      params.each do |key, value|
        next if (PluginHelpers::InternalParams.ansible_namespace?(key) && !(user_supplied_keys && user_supplied_keys.includes?(key))) || PluginHelpers::InternalParams.engine_key?(key)
        next if consumed.includes?(key)
        next if aliases.has_key?(key)
        if options.has_key?(key)
          provided[key] = value
        else
          unsupported << key
        end
      end
      aliases.each do |alias_name, canonical|
        next unless params.has_key?(alias_name)
        next if consumed.includes?(alias_name)
        provided[canonical] = params[alias_name]
      end
      {provided, unsupported}
    end

    # The entry's `consumed_by_action` keys, memoized per entry object
    # (see @@derived_cache). Callers only read the result (includes?
    # checks, a `+` concat in merge_consumed_keys); nobody mutates it.
    private def consumed_keys(entry : JSON::Any) : Array(String)
      derived_for(entry).consumed
    end

    # The entry's alias -> canonical map, memoized per entry object.
    # `entry` is the JSON::Any whose options map is `options`
    # (entry["options"].as_h) at every call site; the fallback builder
    # keeps this honest for any other pairing. Callers only read the
    # map (has_key?/each); nobody mutates it.
    private def alias_map_for(entry : JSON::Any, options : Hash(String, JSON::Any)) : Hash(String, String)
      entry_options = entry["options"]?.try(&.as_h?)
      return alias_map(options) unless entry_options && entry_options.same?(options)
      derived_for(entry).alias_map
    end

    # The memoized derived values for one entry object, built on first
    # use. Keyed by the entry hash's object_id and verified with same?
    # (see @@derived_cache), so a merged fact-delegate entry (a fresh
    # shallow copy) memoizes its own consumed list instead of reusing
    # the target entry's.
    private def derived_for(entry : JSON::Any) : EntryDerived
      hash = entry.as_h?
      return EntryDerived.new(Hash(String, JSON::Any).new, Hash(String, String).new, [] of String) unless hash
      id = hash.object_id
      if cached = @@derived_cache[id]?
        return cached if cached.entry.same?(hash)
      end
      derived = EntryDerived.new(hash, build_alias_map(hash["options"]?.try(&.as_h?)), build_consumed(hash))
      @@derived_cache[id] = derived
      derived
    end

    # Alias map for an options map (or an empty one when the entry has
    # none): the same derivation #alias_map made before memoization.
    private def build_alias_map(options : Hash(String, JSON::Any)?) : Hash(String, String)
      map = Hash(String, String).new
      return map unless options
      options.each do |name, spec|
        if aliases = spec["aliases"]?.try(&.as_a?)
          aliases.each do |a|
            map[a.as_s] = name
          end
        end
      end
      map
    end

    private def build_consumed(hash : Hash(String, JSON::Any)) : Array(String)
      hash["consumed_by_action"]?.try(&.as_a?.try(&.map(&.as_s))) || [] of String
    end

    # Ansible's action-plugin presence checks are None checks - see
    # Krikri.action_arg_given?, the shared implementation the plugin
    # binaries reach too.
    private def provided_param?(params : Hash(String, String), key : String) : Bool
      Krikri.action_arg_given?(params, key)
    end

    # The spec-check chain in Ansible's ArgumentSpecValidator order;
    # only the FIRST failing check's message is ever surfaced (Ansible's
    # AnsibleModule fails on errors[0]).
    private def run_spec_checks(
      spec_owner : String,
      entry : JSON::Any,
      options : Hash(String, JSON::Any),
      provided : Hash(String, String),
      defaults : Hash(String, JSON::Any),
      unsupported : Array(String),
      non_string_natives : Hash(String, JSON::Any),
      non_string_lists : Hash(String, JSON::Any),
      task_environment : Hash(String, String)? = nil,
    ) : {String?, Bool}
      # Ansible's ArgumentSpecValidator.validate runs its no_log value walk
      # (_list_no_log_values) immediately after alias resolution - before
      # mutually_exclusive, required, or any type conversion. A string
      # element of a dict-typed option THAT HAS suboptions (or a dict
      # option itself) which cannot be parsed as a dict raises
      # check_type_dict's bare TypeError there, and its text becomes
      # errors[0] verbatim - the "Elements value for option ..." wrapping
      # only happens later, for options WITHOUT suboptions (which the
      # walk never descends into). Specs regenerated with nested
      # "options"/"elements" keys make this check data-driven.
      order = option_order(spec_owner)
      if msg = check_sub_spec_iterability(options, provided, non_string_natives, non_string_lists, order)
        return {msg, true}
      end
      if msg = check_no_log_walk(options, provided, non_string_natives, non_string_lists, order)
        return {msg, false}
      end
      if msg = check_mutually_exclusive(spec_owner, entry, provided, task_environment)
        return {msg, false}
      end
      if msg = check_required(options, provided, defaults)
        return {msg, false}
      end
      if msg = check_types(options, provided, non_string_natives, non_string_lists, order)
        return {msg, ModuleCrashWording.crash_msg?(msg)}
      end
      if msg = check_choices(options, provided, non_string_natives, non_string_lists, order)
        return {msg, false}
      end
      if msg = check_required_together(entry, provided, defaults)
        return {msg, false}
      end
      if msg = check_required_one_of(entry, provided, defaults)
        return {msg, false}
      end
      if msg = check_required_if(entry, provided, defaults, options)
        return {msg, false}
      end
      if msg = check_required_by(entry, provided, defaults)
        return {msg, false}
      end
      # Ansible's _validate_sub_spec runs AFTER every top-level check and
      # its errors land BEFORE the trailing Unsupported-parameters one, so
      # a nested spec error beats a typo'd top-level parameter
      # (live-verified vs 2.21.6: docker_image's `build: {}` plus two
      # bogus top-level keys reports "missing required arguments: path
      # found in build", issue #1338).
      if msg = check_sub_spec(options, provided, order)
        return {msg, false}
      end
      {nil, false}
    end

    # The nested-spec validation Ansible runs over every provided option
    # that declares its own `options:` sub-spec (_validate_sub_spec): each
    # element is validated as a dict against that sub-spec, with any
    # failure suffixed "found in <option chain>". Only the first error is
    # ever surfaced (AnsibleModule fails on errors[0]); the walk follows
    # the module's declaration order like the top-level checks.
    private def check_sub_spec(options : Hash(String, JSON::Any), provided : Hash(String, String),
                               order : Array(String)?) : String?
      ordered_option_pairs(options, order).each do |name, spec|
        next unless sub_spec_shaped?(spec)
        raw = provided[name]?
        next unless raw
        next if raw == Krikri::NONE_SENTINEL
        elements = sub_spec_elements(raw, spec["type"]?.try(&.as_s?) || "str")
        return sub_spec_type_error(name) unless elements
        elements.each do |element|
          return sub_spec_type_error(name) unless element.as_h?
          if msg = sub_spec_element_error(spec, element, [name])
            return msg
          end
        end
      end
      nil
    end

    # True for the option kinds _validate_sub_spec descends into: a
    # type=dict with `options:`, or a type=list of elements=dict with
    # `options:`.
    private def sub_spec_shaped?(spec : JSON::Any) : Bool
      return false unless spec["options"]?.try(&.as_h?)
      case spec["type"]?.try(&.as_s?)
      when "dict" then true
      when "list" then spec["elements"]?.try(&.as_s?) == "dict"
      else             false
      end
    end

    private def sub_spec_type_error(name : String) : String
      "value of '#{name}' must be of type dict or list of dicts"
    end

    # The dict element(s) Ansible's _validate_sub_spec would iterate. The
    # top-level type pass has already accepted the wire text, so this is
    # the decoded container: a JSON object (or key=value/Python-literal
    # dict) for type=dict, a JSON array for the list form - and "" is the
    # empty list check_type_list makes of it. Anything else cannot be
    # iterated as dicts.
    private def sub_spec_elements(raw : String, wanted : String) : Array(JSON::Any)?
      if json = parse_json_or_nil(raw)
        case json.raw
        when Hash then return [json]
        when Array
          # The types pass converts each elements=dict member through
          # check_type_dict before the sub-spec walk sees it, so a string
          # member that parsed there (JSON object, Python literal, or
          # key=value) is a dict here too.
          return json.as_a.map { |element| (text = element.as_s?) ? (parsed_dict_value(text) || element) : element }
        end
      end
      if wanted == "dict"
        if !raw.strip.empty? && (parsed = parsed_dict_value(raw))
          return [parsed]
        end
      elsif raw.empty?
        return [] of JSON::Any
      end
      nil
    end

    # One nested dict through Ansible's _validate_sub_spec order:
    # mutually_exclusive -> required arguments -> required_one_of -> the
    # dicts nested inside it (options_context grows into
    # "build -> container_limits"). The mutually_exclusive/required_one_of
    # groups live on the PARENT option entry, not on its sub-options -
    # community.crypto.openssl_csr declares them on crl_distribution_points
    # itself, so any non-empty spec there rejects an empty element dict
    # before the module body ever runs (issue #1832).
    private def sub_spec_element_error(spec : JSON::Any, element : JSON::Any, context : Array(String)) : String?
      prepared = sub_spec_prepare_params(element, spec) || return nil
      params, sub_options = prepared
      if msg = sub_spec_mutually_exclusive_error(spec, params, context)
        return msg
      end
      sub_spec_apply_defaults(sub_options, params)
      if msg = sub_spec_required_error(spec, JSON::Any.new(params), context)
        return msg
      end
      if msg = sub_spec_validate_types(sub_options, params, context)
        return msg
      end
      if msg = sub_spec_choices_error(sub_options, params, context)
        return msg
      end
      if msg = sub_spec_group_check_error(spec, params, context)
        return msg
      end
      sub_spec_nested_error(sub_options, params, context)
    end

    private def sub_spec_prepare_params(element : JSON::Any, spec : JSON::Any) : {Hash(String, JSON::Any), Hash(String, JSON::Any)}?
      params = element.as_h?.try(&.dup) || return nil
      sub_options = spec["options"]?.try(&.as_h?) || return nil
      build_alias_map(sub_options).each do |alias_name, canonical|
        next unless params.has_key?(alias_name)
        params[canonical] = params[alias_name]
      end
      {params, sub_options}
    end

    private def sub_spec_apply_defaults(sub_options : Hash(String, JSON::Any),
                                        params : Hash(String, JSON::Any)) : Nil
      sub_options.each do |name, sub|
        next if params.has_key?(name)
        if default = sub["default"]?
          params[name] = default unless default.raw.nil?
        end
      end
    end

    private def sub_spec_validate_types(sub_options : Hash(String, JSON::Any),
                                        params : Hash(String, JSON::Any),
                                        context : Array(String)) : String?
      sub_options.each do |name, sub|
        next unless params.has_key?(name)
        value = params[name]
        default_nil = sub["default"]?.try(&.raw).nil?
        next if value.raw.nil? && !spec_flag_truthy?(sub["required"]?) && default_nil
        wanted = sub["type"]?.try(&.as_s?) || "str"
        wire = sub_value_wire(value)
        if error = type_error(name, wanted, wire, sub, value)
          return add_nested_type_context(error, context)
        end
        elements_native = value.as_a? ? value : nil
        if error = elements_type_error(name, sub, value.as_a? ? value.to_json : wire, elements_native, nil)
          return add_nested_element_context(error, context)
        end
        params[name] = sub_convert_value(value, sub)
      end
      nil
    end

    private def sub_spec_group_check_error(spec : JSON::Any, params : Hash(String, JSON::Any),
                                           context : Array(String)) : String?
      if msg = sub_spec_required_together_error(spec, params, context)
        return msg
      end
      if msg = sub_spec_required_one_of_error(spec, params, context)
        return msg
      end
      if msg = sub_spec_required_if_error(spec, params, context)
        return msg
      end
      sub_spec_required_by_error(spec, params, context)
    end

    private def spec_flag_truthy?(value : JSON::Any?) : Bool
      return false unless value
      case raw = value.raw
      when Nil                     then false
      when Bool                    then raw
      when Int64, Int32            then raw != 0
      when Float64                 then raw != 0.0
      when String                  then !raw.empty?
      when Array(JSON::Any)        then !raw.empty?
      when Hash(String, JSON::Any) then !raw.empty?
      else                              true
      end
    end

    private def sub_value_wire(value : JSON::Any) : String
      case raw = value.raw
      when Nil          then Krikri::NONE_SENTINEL
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then PyDump.py_float_str(raw)
      when String       then raw
      else                   value.to_json
      end
    end

    private def add_nested_type_context(message : String, context : Array(String)) : String
      return message if ModuleCrashWording.crash_msg?(message)
      marker = " and we were unable to "
      index = message.index(marker) || return message
      message[0...index] + " found in '#{context.join(" -> ")}'." + message[index..]
    end

    private def add_nested_element_context(message : String, context : Array(String)) : String
      return message if ModuleCrashWording.crash_msg?(message)
      marker = " is of type "
      index = message.index(marker) || return message
      message[0...index] + " found in '#{context.join(" -> ")}'" + message[index..]
    end

    private def sub_convert_value(value : JSON::Any, spec : JSON::Any) : JSON::Any
      case spec["type"]?.try(&.as_s?) || "str"
      when "str"   then sub_convert_str(value)
      when "bool"  then sub_convert_bool(value)
      when "int"   then sub_convert_int(value)
      when "float" then sub_convert_float(value)
      when "list"  then sub_convert_list(value, spec)
      when "dict"  then sub_convert_dict(value)
      else              value
      end
    end

    private def sub_convert_str(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when String       then value
      when Nil          then JSON::Any.new("")
      when Bool         then JSON::Any.new(raw ? "True" : "False")
      when Int64, Int32 then JSON::Any.new(raw.to_s)
      when Float64      then JSON::Any.new(PyDump.py_float_str(raw))
      when Array, Hash  then JSON::Any.new(python_value_repr(value, strict_quoting: true))
      else                   value
      end
    end

    private def sub_convert_bool(value : JSON::Any) : JSON::Any
      conversion = PluginHelpers::BoolConversion
      case raw = value.raw
      when Bool         then value
      when String       then JSON::Any.new(conversion.strict_string_value(raw) == true)
      when Int64, Int32 then JSON::Any.new(raw != 0)
      when Float64      then JSON::Any.new(raw != 0.0)
      else                   value
      end
    end

    private def sub_convert_int(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Int64, Int32, Bool then value
      when Float64            then sub_convert_float_to_int(value, raw)
      when String             then sub_convert_string_to_int(value, raw)
      else                         value
      end
    end

    private def sub_convert_float_to_int(value : JSON::Any, raw : Float64) : JSON::Any
      return value unless raw.finite? && raw == raw.trunc
      JSON::Any.new(raw.to_i64)
    end

    private def sub_convert_string_to_int(value : JSON::Any, raw : String) : JSON::Any
      s = Krikri.python_decimal_text(raw)
      begin
        bd = BigDecimal.new(s)
        if bd == BigDecimal.new(bd.to_big_i)
          begin
            return JSON::Any.new(bd.to_big_i.to_i64)
          rescue OverflowError
          end
        end
      rescue ArgumentError | InvalidBigDecimalException
      end
      value
    end

    private def sub_convert_float(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Float64      then value
      when Int64, Int32 then JSON::Any.new(raw.to_f64)
      when Bool         then JSON::Any.new(raw ? 1.0 : 0.0)
      when String       then (f = python_float_from_string(raw)) ? JSON::Any.new(f) : value
      else                   value
      end
    end

    private def sub_convert_list(value : JSON::Any, spec : JSON::Any) : JSON::Any
      list = sub_list_members(value) || return value
      if elements = spec["elements"]?.try(&.as_s?)
        list = list.map { |item| sub_convert_value(item, JSON::Any.new({"type" => JSON::Any.new(elements)})) }
      end
      JSON::Any.new(list)
    end

    private def sub_list_members(value : JSON::Any) : Array(JSON::Any)?
      raw = value.raw
      if raw.is_a?(Array(JSON::Any))
        raw
      elsif raw.is_a?(String)
        raw.split(",").map { |part| JSON::Any.new(part) }
      elsif raw.is_a?(Bool) || raw.is_a?(Int64) || raw.is_a?(Int32) || raw.is_a?(Float64)
        [sub_convert_str(value)]
      end
    end

    private def sub_convert_dict(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Hash   then value
      when String then parsed_dict_value(raw) || value
      else             value
      end
    end

    private def python_float_from_string(raw : String) : Float64?
      s = raw.strip
      return nil if s.empty?
      unless s.matches?(/\A[+-]?(?:(?:(?:[0-9](?:_?[0-9])*)(?:\.(?:[0-9](?:_?[0-9])*)?)?|\.(?:[0-9](?:_?[0-9])*))(?:[eE][+-]?[0-9](?:_?[0-9])*)?|inf(?:inity)?|nan)\z/i)
        return nil
      end
      s.delete('_').to_f64?
    rescue ArgumentError
      nil
    end

    private def missing_choice_members(members, allowed : Array(String)) : Array(String)
      members.map { |item| choice_member_text(item) }.reject { |item| allowed.includes?(item) }
    end

    private def choice_member_text(item) : String
      if item.is_a?(String)
        bigint_text(item)
      elsif text = item.as_s?
        bigint_text(text)
      else
        python_value_repr(item, strict_quoting: true)
      end
    end

    private def choice_scalar_text(value : JSON::Any) : String
      case raw = value.raw
      when Nil          then "None"
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then PyDump.py_float_str(raw)
      when String       then raw
      else                   python_value_repr(value, strict_quoting: true)
      end
    end

    private def sub_spec_choices_error(sub_options : Hash(String, JSON::Any),
                                       params : Hash(String, JSON::Any),
                                       context : Array(String)) : String?
      sub_options.each do |name, spec|
        choices = spec["choices"]?.try(&.as_a?) || next
        next unless params.has_key?(name)
        allowed = choices_strings(choices)
        value = params[name]
        if members = value.as_a?
          missing = members.map { |item| choice_scalar_text(item) }.reject { |item| allowed.includes?(item) }
          unless missing.empty?
            return "value of #{name} must be one or more of: #{allowed.join(", ")}. " \
                   "Got no match for: #{missing.join(", ")} found in #{context.join(" -> ")}"
          end
        else
          text_value = choice_scalar_text(value)
          unless allowed.includes?(text_value)
            if text_value == "True" || text_value == "False"
              set = text_value == "True" ? BOOL_TRUE_CHOICES : BOOL_FALSE_CHOICES
              overlap = allowed.select { |choice| set.includes?(choice) }
              if overlap.size == 1
                params[name] = JSON::Any.new(overlap.first)
                next
              end
            end
            return "value of #{name} must be one of: #{allowed.join(", ")}, got: #{text_value} found in #{context.join(" -> ")}"
          end
        end
      end
      nil
    end

    private def sub_spec_required_together_error(spec : JSON::Any, params : Hash(String, JSON::Any),
                                                 context : Array(String)) : String?
      groups = spec["required_together"]?.try(&.as_a?) || return nil
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        present = names.count { |name| params.has_key?(name) }
        if present > 0 && present < names.size
          return "parameters are required together: #{names.join(", ")} found in #{context.join(" -> ")}"
        end
      end
      nil
    end

    private def sub_spec_required_if_error(spec : JSON::Any, params : Hash(String, JSON::Any),
                                           context : Array(String)) : String?
      requirements = spec["required_if"]?.try(&.as_a?) || return nil
      sub_options = spec["options"]?.try(&.as_h?)
      requirements.each do |req|
        parts = req.as_a
        key = parts[0].as_s
        val = parts[1]
        reqs = parts[2].as_a.map(&.as_s)
        is_one_of = parts.size > 3 && parts[3].as_bool
        next unless params.has_key?(key)
        current = params[key]
        next unless sub_value_matches?(current, val, sub_options.try { |opts| opts[key]? })
        missing = reqs.reject { |needed| params.has_key?(needed) }
        max_missing = is_one_of ? reqs.size : 0
        if missing.size >= max_missing && !missing.empty?
          requires = is_one_of ? "any" : "all"
          return "#{key} is #{python_literal(val)} but #{requires} of the following are missing: #{missing.join(", ")} found in #{context.join(" -> ")}"
        end
      end
      nil
    end

    private def sub_value_matches?(current : JSON::Any, expected : JSON::Any, spec : JSON::Any?) : Bool
      case expected.raw
      when Bool         then sub_bool_matches?(current, expected, spec)
      when String       then choice_scalar_text(current) == expected.as_s
      when Int64, Int32 then sub_int_matches?(current, expected.as_i64)
      when Float64      then sub_float_matches?(current, expected.as_f)
      else                   false
      end
    end

    private def sub_bool_matches?(current : JSON::Any, expected : JSON::Any, spec : JSON::Any?) : Bool
      return false unless spec.try(&.["type"]?.try(&.as_s?)) == "bool"
      current.as_bool? == expected.as_bool
    end

    private def sub_int_matches?(current : JSON::Any, expected : Int64) : Bool
      case raw = current.raw
      when Int64, Int32 then raw.to_i64 == expected
      when Float64      then raw == expected.to_f64
      when Bool         then (raw ? 1_i64 : 0_i64) == expected
      else                   false
      end
    end

    private def sub_float_matches?(current : JSON::Any, expected : Float64) : Bool
      case raw = current.raw
      when Float64      then raw == expected
      when Int64, Int32 then raw.to_f64 == expected
      when Bool         then (raw ? 1.0 : 0.0) == expected
      else                   false
      end
    end

    private def sub_spec_required_by_error(spec : JSON::Any, params : Hash(String, JSON::Any),
                                           context : Array(String)) : String?
      requirements = spec["required_by"]?.try(&.as_h?) || return nil
      requirements.each do |key, requirement|
        next unless current = params[key]?
        next if current.raw.nil?
        reqs = requirement.as_a?.try(&.map(&.as_s)) || [requirement.as_s]
        missing = reqs.reject { |needed| (value = params[needed]?) && !value.raw.nil? }
        unless missing.empty?
          return Krikri.required_by_message(key, missing, context.join(" -> "))
        end
      end
      nil
    end

    # check_mutually_exclusive over the nested dict. Every violating group
    # is reported in one message, spec order, members joined by "|".
    private def sub_spec_mutually_exclusive_error(spec : JSON::Any,
                                                  params_h : Hash(String, JSON::Any),
                                                  context : Array(String)) : String?
      groups = spec["mutually_exclusive"]?.try(&.as_a?) || return nil
      failing = [] of String
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        failing << names.join("|") if names.count { |name| params_h.has_key?(name) } > 1
      end
      return nil if failing.empty?
      "parameters are mutually exclusive: #{failing.join(", ")} found in #{context.join(" -> ")}"
    end

    # check_required_one_of over the nested dict: bare key presence counts,
    # like count_terms (a key present with a null value still satisfies the
    # group).
    private def sub_spec_required_one_of_error(spec : JSON::Any,
                                               params_h : Hash(String, JSON::Any),
                                               context : Array(String)) : String?
      groups = spec["required_one_of"]?.try(&.as_a?) || return nil
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        unless names.any? { |name| params_h.has_key?(name) }
          return "one of the following is required: #{names.join(", ")} found in #{context.join(" -> ")}"
        end
      end
      nil
    end

    # check_required_arguments against one nested dict. Ansible's
    # _set_defaults fills a non-null default in before the check, so a
    # defaulted key is present; a null default never satisfies `required:`.
    private def sub_spec_required_error(spec : JSON::Any, params : JSON::Any, context : Array(String)) : String?
      sub_options = spec["options"]?.try(&.as_h?) || return nil
      params_h = params.as_h? || return nil
      missing = sub_spec_missing_keys(sub_options, params_h)
      return nil if missing.empty?
      "missing required arguments: #{missing.sort.join(", ")} found in #{context.join(" -> ")}"
    end

    # check_required_arguments over a sub-spec: every `required:` key the
    # nested dict omits, unless a non-null default stands in for it.
    private def sub_spec_missing_keys(sub_options : Hash(String, JSON::Any),
                                      params_h : Hash(String, JSON::Any)) : Array(String)
      sub_options.select do |name, sub|
        next false unless spec_flag_truthy?(sub["required"]?)
        next false if params_h.has_key?(name)
        default = sub["default"]?
        !(default && !default.raw.nil?)
      end.keys
    end

    # The recursive half of the nested walk: each dict element a
    # sub-spec-shaped option holds is validated against that option's own
    # sub-spec.
    private def sub_spec_nested_error(sub_options : Hash(String, JSON::Any),
                                      params_h : Hash(String, JSON::Any),
                                      context : Array(String)) : String?
      sub_options.each do |name, sub|
        next unless sub_spec_shaped?(sub)
        value = params_h[name]?
        next unless value && !value.raw.nil?
        (value.as_a? || [value]).each do |element|
          next unless element.as_h?
          if msg = sub_spec_element_error(sub, element, context + [name])
            return msg
          end
        end
      end
      nil
    end

    # Resolves fact-delegated specs (service -> systemd, package -> apt)
    # and computes the module name Ansible would print for this invocation,
    # the effective entry, and the FQCN whose declaration-ordered options the
    # spec checks walk (a fact-delegated target owns the order, not the
    # action spelling). A nil effective entry means the spec target cannot
    # be determined (no host fact), so validation is skipped, not guessed.
    private def resolve_entry(action_name : String, module_name : String, entry : JSON::Any, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : {String, JSON::Any?, String}
      if delegated = resolve_fact_delegate(action_name, module_name, entry, params, vars_context)
        return delegated
      end

      print_name = action_name
      if print_spec = entry["print"]?
        if fixed = print_spec["fixed"]?.try(&.as_s?)
          print_name = fixed
        elsif override = print_spec.as_h[action_name]?
          print_name = override.as_s
        end
      end
      {print_name, entry, module_name}
    end

    # The fact-delegating half of resolve_entry, or nil for a spec that
    # isn't fact-delegated at all.
    private def resolve_fact_delegate(action_name : String, module_name : String, entry : JSON::Any, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : {String, JSON::Any?, String}?
      fact_delegate = entry["fact_delegate"]?
      return nil unless fact_delegate

      if (use = params["use"]?.try(&.downcase)) && use != "auto"
        return resolve_fact_delegate_use(module_name, entry, use)
      end

      fact = fact_delegate["fact"].as_s
      return {action_name, nil, module_name} if pkg_mgr_remote_defer?(fact, vars_context)

      fact_value = delegating_fact(fact, vars_context)
      target = fact_delegate["map"].as_h[fact_value]?.try(&.as_s)
      if target && (target_entry = table[target]?)
        return {"ansible.legacy.#{target.split(".").last}", merge_consumed_keys(entry, target_entry), target}
      end
      if (fallback = sysvinit_fact_delegate(fact, fact_value, vars_context, entry))
        return fallback
      end
      return {action_name, nil, module_name} unless fact == "ansible_service_mgr"

      {"ansible.legacy.#{module_name.split(".").last}", entry, module_name}
    end

    # The pkg_mgr remote guard of #resolve_fact_delegate: the action runs
    # setup on the TARGET to discover pkg_mgr; the only host whose manager
    # this `delegating_fact` fallback can know is a local connection's
    # controller. On a remote fact-less host guessing from the
    # controller's /usr/bin/apt-get validated a Rocky dnf package task
    # against apt's spec.
    private def pkg_mgr_remote_defer?(fact : String, vars_context : Hash(String, JSON::Any)) : Bool
      return false unless fact == "ansible_pkg_mgr"
      explicit = vars_context["ansible_pkg_mgr"]?.try(&.as_s?)
      facts = vars_context["ansible_facts"]?.try(&.as_h?)
      has_fact = (!explicit.nil? && !explicit.empty?) || (facts && facts.has_key?("pkg_mgr"))
      return false if has_fact
      connection = vars_context["ansible_connection"]?.try(&.as_s?)
      inventory_host = vars_context["inventory_hostname"]?.try(&.as_s?)
      return true if vars_context.has_key?("ansible_host")
      return true if connection && connection != "local"
      return true if inventory_host && inventory_host != "localhost"
      false
    end

    # The sysvinit fallback of #resolve_fact_delegate: a service_mgr fact
    # of sysvinit (with service_mgr present in ansible_facts) resolves to
    # the sysvinit backend when its spec table entry exists.
    private def sysvinit_fact_delegate(fact : String, fact_value : String, vars_context : Hash(String, JSON::Any), entry : JSON::Any) : {String, JSON::Any?, String}?
      return nil unless fact == "ansible_service_mgr" && fact_value == "sysvinit" &&
                        vars_context["ansible_facts"]?.try(&.as_h?).try(&.has_key?("service_mgr"))
      return nil unless target_entry = table["ansible.builtin.sysvinit"]?
      {"ansible.legacy.sysvinit", merge_consumed_keys(entry, target_entry), "ansible.builtin.sysvinit"}
    end

    # The explicit-`use:` half of #resolve_fact_delegate: use: names the
    # backend module itself and wins over the fact in Ansible's action
    # plugin (service.py resolves `use` first and only gathers
    # ansible_service_mgr when it is "auto"). A use: value with no
    # spec-table entry of its own (openrc, upstart, ...) falls back to
    # the generic module behind the delegating action, whose spec is the
    # delegating entry's own. Live-verified vs ansible-core 2.21.6:
    # `service: {use: service, force: true}` fails with "Unsupported
    # parameters for (ansible.legacy.service) module: force. Supported
    # parameters include: arguments, enabled, name, pattern, runlevel,
    # sleep, state (args)." Ansible's has_plugin() accepts both a short
    # name and an FQCN; an empty use: names no module at all (`not
    # module`). Only the service action's manager modules have the
    # special systemd/systemd_service/sysvinit spelling rules; every
    # other fact-delegated action (package) resolves the named backend.
    private def resolve_fact_delegate_use(module_name : String, entry : JSON::Any, use : String) : {String, JSON::Any?, String}
      generic_name = module_name.split(".").last
      unless use.empty?
        short = use.split(".").last
        if generic_name == "service"
          target = case short
                   when "systemd", "systemd_service" then "ansible.builtin.systemd"
                   when "sysvinit"                   then "ansible.builtin.sysvinit"
                   when "service"                    then module_name
                   end
          if target && (target_entry = table[target]?)
            print_name = if use.includes?('.')
                           use
                         elsif short.in?("systemd", "sysvinit", "service")
                           "ansible.legacy.#{short}"
                         else
                           short
                         end
            return {print_name, merge_consumed_keys(entry, target_entry), target}
          end
        else
          target = short == generic_name ? module_name : "ansible.builtin.#{short}"
          if target_entry = table[target]?
            return {"ansible.legacy.#{short}", merge_consumed_keys(entry, target_entry), target}
          end
          # A package: use: naming a backend with no captured spec
          # (zypper redirects to community.general.zypper) must not
          # validate against the empty generic package entry; defer to
          # the plugin, which reproduces that backend's surface.
          return {"ansible.legacy.#{short}", nil, module_name}
        end
      end
      {"ansible.legacy.#{generic_name}", entry, module_name}
    end

    # A fact-delegate swap (service -> systemd) replaces the delegating
    # entry with the backend's spec, which lacks the delegating entry's
    # `consumed_by_action` list: Ansible's action plugin strips those
    # params before forwarding, so the backend spec must still see them
    # consumed. Shallow-copies; the table is cached and shared.
    private def merge_consumed_keys(original : JSON::Any, target : JSON::Any) : JSON::Any
      original_consumed = consumed_keys(original)
      return target if original_consumed.empty?
      merged = (consumed_keys(target) + original_consumed).uniq
      hash = target.as_h.dup
      hash["consumed_by_action"] = JSON::Any.new(merged.map { |k| JSON::Any.new(k) })
      JSON::Any.new(hash)
    end

    SYSTEMD_UNUSED_PARAMS = %w[pattern runlevel sleep arguments args]

    # ansible.module_utils.parsing.convert_bool.BOOLEANS_TRUE/FALSE's
    # string members - the choices a 'True'/'False' value can rewrite to
    # when exactly one of them appears in an option's choices list.
    # Python's True/False are members of those same sets (True == 1),
    # so a native-bool choice rendered as "True"/"False" (Python repr)
    # overlaps too - without them a bool-typed choices option like
    # docker_container's `pull` refuses a value real accepts.
    BOOL_TRUE_CHOICES  = {"y", "yes", "on", "1", "true", "t", "True"}
    BOOL_FALSE_CHOICES = {"n", "no", "off", "0", "false", "f", "False"}

    # Ansible's service action plugin deletes from the args it forwards,
    # beside `use` (consumed above), the params its UNUSED_PARAMS table
    # lists for the resolved manager module - for systemd:
    # pattern, runlevel, sleep, arguments, args (service.py) - warning
    # `Ignoring "X" as it is not used in "systemd"` per distinct param.
    # Those params are in the generic service module's own spec but not
    # systemd's, so they must not fail systemd's Unsupported-parameters
    # check. An explicit `use:` names the manager regardless of the
    # gathered fact; without it the fact-delegate's target does.
    private def strip_service_unused_params(module_name : String, spec_owner : String, params : Hash(String, String)) : Hash(String, String)
      return params unless module_name.split(".").last == "service"
      effective = params["use"]?.try(&.downcase) || spec_owner.split(".").last
      return params unless effective == "systemd"
      stripped = params.reject { |key, _| SYSTEMD_UNUSED_PARAMS.includes?(key) }
      SYSTEMD_UNUSED_PARAMS.each do |key|
        next unless params.has_key?(key)
        Krikri::ResultDisplay.emit_action_warning("Ignoring \"#{key}\" as it is not used in \"systemd\"")
      end
      stripped
    end

    # Facts not gathered: Ansible's action plugin runs setup for just the
    # delegating fact on demand. service: systemd only when PID 1 is
    # systemd, any other manager runs the service module ITSELF against
    # its own spec. package: the host's package manager (apt on Debian).
    # An unknown fact stays empty, which no map entry resolves.
    private def delegating_fact(fact : String, vars_context : Hash(String, JSON::Any)) : String
      if fact == "ansible_service_mgr"
        if facts = vars_context["ansible_facts"]?.try(&.as_h?)
          if facts.has_key?("service_mgr")
            raw = facts["service_mgr"]
            return raw.raw.nil? ? "" : (raw.as_s? || raw.to_s)
          end
          # ansible_facts exists but has no service_mgr: the action's
          # ansible_facts.service_mgr lookup is undefined and it gathers
          # the host's real manager; a flat ansible_service_mgr variable
          # does not populate ansible_facts.
          return host_service_mgr_fact
        end
        flat = vars_context[fact]?.try(&.as_s?)
        return flat unless flat.nil? || flat.empty?
        return host_service_mgr_fact
      end
      fact_value = vars_context[fact]?.try(&.as_s?) || ""
      return fact_value unless fact_value.empty?
      # The service_mgr arm above already returned, so only the
      # pkg_mgr host probe reaches here.
      return "" unless fact == "ansible_pkg_mgr"
      detected = PluginHelpers::PkgMgrFact.detect_host
      detected == "unknown" ? "" : detected
    end

    private def host_service_mgr_fact : String
      File.read("/proc/1/comm").strip == "systemd" ? "systemd" : "service"
    rescue File::Error | IO::Error
      "service"
    end

    # The uncached builder, kept for the alias_map_for fallback path.
    private def alias_map(options : Hash(String, JSON::Any)) : Hash(String, String)
      build_alias_map(options)
    end

    private def default_values(options : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      defaults = Hash(String, JSON::Any).new
      options.each do |name, spec|
        if d = spec["default"]?
          defaults[name] = d
        end
      end
      defaults
    end

    # Ansible's check_mutually_exclusive runs AFTER _handle_aliases and
    # set_fallbacks but BEFORE _set_defaults (arg_spec.py's validate
    # order), and count_terms intersects group names with parameter
    # KEYS - values, nulls included, never matter. Spec defaults
    # therefore never count (live-verified vs 2.21.6: git's
    # separate_git_dir: passes beside bare's 'no' default, debug's var:
    # beside msg's 'Hello world!' default - issue #2676's audit), while
    # an env_fallback that resolved DOES count: community.docker's
    # CLI-client docker_host has an env_fallback on DOCKER_HOST and no
    # default, so a task environment: (or controller env) DOCKER_HOST
    # plus cli_context: fails docker_host|cli_context exactly like an
    # explicit docker_host: does. The baked specs carry no fallback
    # column, so that one known fallback is modelled here for the
    # docker CLI-client modules; the plugin-side twin is
    # DockerCommonArgs.docker_me_view.
    private def check_mutually_exclusive(spec_owner : String, entry : JSON::Any,
                                         provided : Hash(String, String),
                                         task_environment : Hash(String, String)?) : String?
      groups = entry["mutually_exclusive"]?.try(&.as_a?) || return nil
      counted = provided.dup
      if docker_cli_env_fallback?(spec_owner) && !counted.has_key?("docker_host") &&
         (task_environment.try(&.has_key?("DOCKER_HOST")) || ENV.has_key?("DOCKER_HOST"))
        counted["docker_host"] = ""
      end
      failing = [] of String
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        count = names.count { |name| counted.has_key?(name) }
        failing << names.join("|") if count > 1
      end
      failing.empty? ? nil : "parameters are mutually exclusive: #{failing.join(", ")}"
    end

    # The modules whose merged spec is _common_cli.py's AnsibleDockerClient
    # spec - the one carrying docker_host's DOCKER_HOST env_fallback and
    # the docker_host|cli_context group. Keyed on the baked spec owner's
    # module name; the API-client modules share the fallback but have no
    # cli_context group, so scoping to the group-bearing modules changes
    # nothing for them.
    private def docker_cli_env_fallback?(spec_owner : String) : Bool
      spec_owner.starts_with?("community.docker.docker_compose_v2") ||
        spec_owner == "community.docker.docker_image_build"
    end

    # Real applies non-null defaults before the required check, so a
    # defaulted option is never missing; required+null-default stays
    # missing (the None default does not stand in for a provided value).
    private def check_required(options : Hash(String, JSON::Any), provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : String?
      missing = [] of String
      options.each do |name, spec|
        next unless spec["required"]?.try(&.as_bool?)
        next if provided.has_key?(name)
        next if defaults[name]? && !defaults[name].raw.nil?
        missing << name
      end
      missing.empty? ? nil : "missing required arguments: #{missing.sort.join(", ")}"
    end

    private def check_types(options : Hash(String, JSON::Any), provided : Hash(String, String),
                            non_string_natives : Hash(String, JSON::Any),
                            non_string_lists : Hash(String, JSON::Any), order : Array(String)?) : String?
      ordered_option_pairs(options, order).each do |name, spec|
        raw = provided[name]?
        next unless raw
        wanted = spec["type"]?.try(&.as_s?) || "str"
        error = type_error(name, wanted, raw, spec, non_string_natives[name]?)
        return error if error
        # The option's own type converted cleanly: a list typed option
        # with an elements= constraint converts each element in the same
        # walk (Ansible's check_type_list runs the element checker inline),
        # so uri's status_code element failure is part of the types pass
        # and beats any later option's type error and every choices check
        # (live-verified vs 2.21.6).
        error = elements_type_error(name, spec, raw, non_string_natives[name]?, non_string_lists[name]?)
        return error if error
      end
      nil
    end

    # Ansible's custom callable type (assert action's str_or_list_of_str): a
    # string passes, a list whose every element is a string passes, and
    # anything else raises TypeError("a string or list of strings is
    # required"), which _validate_argument_types wraps as "argument 'x' is
    # of type <native type> and we were unable to convert to
    # str_or_list_of_str: ...". The wire sees a marked non-string scalar
    # (int/float/bool) where Ansible sees the native Python value; a plain
    # string wire value IS Ansible's str case, and a JSON-encoded list is
    # Ansible's list case.
    private def str_or_list_type_error(name : String, raw : String, native : JSON::Any?) : String?
      tail = "a string or list of strings is required"
      # A NATIVE_TYPED_PREFIX wire value (parse_module_params's assert
      # branch for a list literal, the executor's whole-span structural
      # evaluation for a templated one) carries the JSON of the native
      # value Ansible validated - decode it first so a marked list is
      # Ansible's list case (`fail_msg: [1, 'a']` fails with the wrapped
      # TypeError, live-verified vs 2.21.6) and a marked scalar reports
      # its real type instead of passing as a str.
      typed = if raw.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
                begin
                  Krikri.decode_native_wire_json(raw[Krikri::NATIVE_TYPED_PREFIX.size..])
                rescue JSON::ParseException
                  nil
                end
              end
      if list = (typed || parse_json_or_nil(raw)).try(&.as_a?)
        return nil if list.all?(&.as_s?)
        return "argument '#{name}' is of type list and we were unable to convert to str_or_list_of_str: #{tail}"
      end
      # A marked bigint is a Python int, which this callable rejects too.
      kind = Krikri.bigint_digits(raw) ? "int" : python_class_name(native || typed)
      return nil if kind == "str"
      "argument '#{name}' is of type #{kind} and we were unable to convert to str_or_list_of_str: #{tail}"
    end

    # Ansible's _validate_sub_spec descends a dict-shaped option's own
    # `options:` and, before it ever looks at the value's shape, asks
    # whether a sub-option name is IN that value (set_fallbacks'
    # `param not in parameters`). A native scalar - bool, int, float - is
    # not iterable, so that membership test raises TypeError straight out
    # of ArgumentSpecValidator.validate: there is no handler around it, so
    # every collected spec error is discarded and the crash text becomes
    # the whole module failure (live-verified vs 2.21.6:
    # drwahl.grafana_containerized's `docker_image: {pull: yes}` fails
    # "argument of type 'bool' is not iterable", never the no_log walk's
    # "dictionary requested" text, issue #2192). The params wire demotes
    # the native back to its plain text, so the native type comes from the
    # parser's own marker captures.
    private def check_sub_spec_iterability(options : Hash(String, JSON::Any), provided : Hash(String, String),
                                           non_string_natives : Hash(String, JSON::Any),
                                           non_string_lists : Hash(String, JSON::Any),
                                           order : Array(String)?) : String?
      ordered_option_pairs(options, order).each do |name, spec|
        next unless sub_spec_shaped?(spec)
        sub_options = spec["options"]?.try(&.as_h?) || next
        # An empty sub-spec leaves the walk nothing to test membership
        # against, so the value's shape is a collected
        # SubParameterTypeError rather than a crash.
        next if sub_options.empty?
        raw = provided[name]?
        next unless raw
        next if raw == Krikri::NONE_SENTINEL
        value = sub_spec_walk_value(raw, non_string_natives[name]?, non_string_lists[name]?)
        if msg = sub_spec_walk_crash(value, spec, sub_options)
          return msg
        end
      end
      nil
    end

    # The decoded value _validate_sub_spec's walk iterates: the parser's
    # captured native scalar or list when the wire carried one, else the
    # dict form Ansible's type pass would have converted the text into,
    # else the text itself (a plain str stays iterable).
    private def sub_spec_walk_value(raw : String, native : JSON::Any?, native_list : JSON::Any?) : JSON::Any
      return native if native
      return native_list if native_list
      parse_json_or_nil(raw) || parsed_dict_value(raw) || JSON::Any.new(raw)
    end

    # One value the walk iterates (a list element-wise, anything else as a
    # one-element list): a dict descends into the sub-spec's own
    # dict-shaped options; a native scalar crashes the membership test, but
    # ONLY on a type=dict option - the types pass leaves a dict option's
    # value untouched when its conversion failed, while a
    # type=list/elements=dict option's non-dict members never reach the
    # walk at all (check_type_list drops them from the converted list). A
    # str stays iterable throughout: its own collected error surfaces as
    # before.
    private def sub_spec_walk_crash(value : JSON::Any, spec : JSON::Any,
                                    sub_options : Hash(String, JSON::Any)) : String?
      dict_shaped = spec["type"]?.try(&.as_s?) == "dict"
      (value.as_a? || [value]).each do |element|
        if element_hash = element.as_h?
          if msg = nested_walk_crash(element_hash, sub_options)
            return msg
          end
        elsif dict_shaped && (kind = non_iterable_kind(element))
          return "#{MODULE_CRASH_PREFIX}argument of type '#{kind}' is not iterable"
        end
      end
      nil
    end

    # The recursion Ansible's _validate_sub_spec makes into a dict
    # element's own sub-spec. The parent's types pass already converted a
    # nested string into the dict/list it spells, so the text is decoded
    # here too before the walk descends.
    private def nested_walk_crash(element_hash : Hash(String, JSON::Any),
                                  sub_options : Hash(String, JSON::Any)) : String?
      sub_options.each do |name, spec|
        next unless sub_spec_shaped?(spec)
        nested = spec["options"]?.try(&.as_h?)
        next unless nested && !nested.empty?
        nested_value = element_hash[name]? || next
        if text = nested_value.as_s?
          nested_value = sub_spec_walk_value(text, nil, nil)
        end
        next if nested_value.raw.nil?
        if msg = sub_spec_walk_crash(nested_value, spec, nested)
          return msg
        end
      end
      nil
    end

    # Python's class name for the native scalars `x in value` cannot
    # iterate. A str IS iterable (substring membership), and a None never
    # reaches the walk - Ansible skips a None sub-parameter. A
    # bigint-marked string is a Python int, so it is not iterable either
    # (live-verified vs 2.21.6: iptables tcp_flags bigint crashes).
    private def non_iterable_kind(value : JSON::Any) : String?
      case raw = value.raw
      when Bool         then "bool"
      when Int64, Int32 then "int"
      when Float64      then "float"
      when String       then Krikri.bigint_digits(raw) ? "int" : nil
      end
    end

    # Ansible's _list_no_log_values walk: for every provided option that is
    # type=dict, or type=list with elements=dict AND its own options=
    # sub-spec, each element must be a dict - a string element goes
    # through check_type_dict (bare TypeError on failure, surfaced
    # verbatim as the module failure msg) and a parsed dict descends one
    # level into the sub-spec recursively. Elements that are neither
    # strings nor dicts fail with Ansible's own (format-arg-swapped)
    # "Value 'x' in the sub parameter field 'y' must be a ..." wording.
    private def check_no_log_walk(options : Hash(String, JSON::Any), provided : Hash(String, String),
                                  non_string_natives : Hash(String, JSON::Any),
                                  non_string_lists : Hash(String, JSON::Any),
                                  order : Array(String)?) : String?
      ordered_option_pairs(options, order).each do |name, spec|
        sub_spec = spec["options"]?.try(&.as_h?) || next
        wanted = spec["type"]?.try(&.as_s?) || "str"
        next unless wanted == "dict" ||
                    (wanted == "list" && spec["elements"]?.try(&.as_s?) == "dict")
        raw = provided[name]?
        next unless raw
        next if raw == Krikri::NONE_SENTINEL
        value = non_string_natives[name]? || non_string_lists[name]? || parse_json_or_nil(raw) || JSON::Any.new(raw)
        error = no_log_walk_elements(sub_spec, value, name, wanted)
        return error if error
      end
      nil
    end

    # One option's (container-or-string) wire value against its
    # sub-spec. Ansible sees the decoded param: a list is iterated, anything
    # else is treated as a one-element list.
    private def no_log_walk_elements(sub_spec : Hash(String, JSON::Any), value : JSON::Any,
                                     arg_name : String, wanted_type : String) : String?
      elements = value.as_a? || [value]
      elements.each do |element|
        case raw = element.raw
        when String
          if error = check_type_dict_error(raw)
            return error
          end
          parsed = parsed_dict_value(raw)
          if parsed && (failure = no_log_walk_params(sub_spec, parsed))
            return failure
          end
        when Hash(String, JSON::Any)
          if failure = no_log_walk_params(sub_spec, element)
            return failure
          end
        else
          return "Value '#{python_value_repr(element)}' in the sub parameter field '#{arg_name}' " \
                 "must be a #{wanted_type}, not '#{python_class_name(element)}'"
        end
      end
      nil
    end

    # Recursion one level down: the parsed dict's values against the
    # sub-spec's own dict-shaped options (Ansible's
    # _list_no_log_values(sub_argument_spec, sub_param)).
    private def no_log_walk_params(spec : Hash(String, JSON::Any), params : JSON::Any) : String?
      return nil unless params_h = params.as_h?
      spec.each do |name, sub|
        sub_sub = sub["options"]?.try(&.as_h?) || next
        wanted = sub["type"]?.try(&.as_s?) || "str"
        next unless wanted == "dict" ||
                    (wanted == "list" && sub["elements"]?.try(&.as_s?) == "dict")
        value = params_h[name]? || next
        next if value.raw.nil?
        error = no_log_walk_elements(sub_sub, value, name, wanted)
        return error if error
      end
      nil
    end

    # check_type_dict's conversion semantics on a string: a "{"-leading
    # string must be a JSON object (Ansible also tries literal_eval - krikri
    # approximates the same way its top-level dict conversion already
    # does), a string containing "=" must be fully key=value shaped, and
    # anything else raises the bare "dictionary requested, could not
    # parse JSON or key=value" TypeError. Returns the error text, or nil
    # when the string parses.
    private def check_type_dict_error(raw : String) : String?
      if raw.starts_with?("{")
        json = parse_json_or_nil(raw)
        return nil if json && json.as_h?
        # check_type_dict's literal_eval fallback: a single-quoted Python
        # dict literal like "{'a': 'b'}" is a real dict to Ansible, so the
        # rewrite-and-JSON-parse approximation accepts it too.
        return nil if PythonLiteral.dict_json(raw).try(&.as_h?)
        return "unable to evaluate string as dictionary"
      end
      return kv_parse_error(raw) if raw.includes?("=")
      "dictionary requested, could not parse JSON or key=value"
    end

    # Ansible's key=value field splitter (quote- and escape-aware, fields
    # separated on commas/spaces): every field must carry an "=" or the
    # whole string fails with the "key=value format" wording.
    private def kv_parse_error(raw : String) : String?
      fields = kv_fields(raw)
      fields.each do |field|
        return "unable to evaluate string in the \"key=value\" format as dictionary" unless field.includes?("=")
      end
      nil
    end

    private def kv_fields(raw : String) : Array(String)
      fields = [] of String
      field_buffer = ""
      in_quote = nil
      in_escape = false
      raw.strip.each_char do |char|
        if in_escape
          field_buffer += char
          in_escape = false
        elsif char == '\\'
          in_escape = true
        elsif in_quote.nil? && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote == char
          in_quote = nil
        elsif in_quote.nil? && (char == ',' || char == ' ')
          fields << field_buffer unless field_buffer.empty?
          field_buffer = ""
        else
          field_buffer += char
        end
      end
      fields << field_buffer unless field_buffer.empty?
      fields
    end

    # The parsed dict behind a string that check_type_dict accepted, for
    # the recursive sub-spec walk (nil when only the k=v shape was
    # validated without building a dict - the recursion then simply
    # finds no sub-values).
    private def parsed_dict_value(raw : String) : JSON::Any?
      if raw.starts_with?("{")
        json = parse_json_or_nil(raw)
        return json if json && json.as_h?
        literal = PythonLiteral.dict_json(raw)
        return literal if literal && literal.as_h?
        return nil
      end
      fields = kv_fields(raw)
      return nil unless fields.all?(&.includes?("="))
      object = Hash(String, JSON::Any).new
      fields.each do |field|
        key, value = field.split("=", 2)
        object[key] = JSON::Any.new(value)
      end
      JSON::Any.new(object)
    end

    # Python repr/str of a non-string, non-dict element value, for the
    # "Value '...' in the sub parameter field ..." wording (real embeds
    # str(value) there).
    private def python_value_repr(value : JSON::Any, strict_quoting : Bool = false) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then PyDump.py_float_str(raw)
        # Strict quoting is Python repr() throughout (real's repr escapes
        # control characters); bare mode keeps the wire's unquoted members,
        # but a key still cannot carry a raw newline into the failure text.
      when String                  then strict_quoting && !Krikri.bigint_digits(raw) ? ResultDisplay.python_repr_string(raw) : bigint_text(raw)
      when Array(JSON::Any)        then "[#{raw.map { |item| python_value_repr(item, strict_quoting) }.join(", ")}]"
      when Hash(String, JSON::Any) then "{#{raw.map { |k, v| "#{ResultDisplay.python_repr_string(k)}: #{python_value_repr(v, strict_quoting)}" }.join(", ")}}"
      else                              raw.to_s
      end
    end

    # The one Python class-name helper, matching parameters.py's
    # native_type_name (type(value).__name__ over the base type):
    # dict/list/NoneType spell themselves, a bigint-marked string is a
    # Python int, and a nil JSON::Any? (no native at all) is a plain str
    # on the wire. Live-verified vs ansible-core 2.21.6 (issue #3422).
    # uri's _AnsibleTagged* names are deliberately different: ansible's
    # uri action plugin spells type(value) there, tags included.
    private def python_class_name(value : JSON::Any?) : String
      return "str" unless value
      case raw = value.raw
      when Nil                     then "NoneType"
      when Bool                    then "bool"
      when Int64, Int32            then "int"
      when Float64                 then "float"
      when String                  then Krikri.bigint_digits(raw) ? "int" : "str"
      when Array(JSON::Any)        then "list"
      when Hash(String, JSON::Any) then "dict"
      else                              "str"
      end
    end

    # One wire value -> Ansible's typed view. The wire is strings-only, so
    # the JSON container shapes a whole-span native param carries are
    # decoded here (Ansible sees the actual list/dict; krikri sees its JSON
    # text). A YAML boolean rides as exactly "true"/"false" - Ansible sees
    # a Python bool, which is an int subclass and passes int/float/list
    # checks but fails dict conversion.
    private def type_error(name : String, wanted : String, raw : String, spec : JSON::Any, native : JSON::Any? = nil) : String?
      is_null = raw == Krikri::NONE_SENTINEL
      # Ansible skips type conversion entirely for a None that is neither
      # required nor defaulted ("if value is None and not required and
      # default is None: continue").
      if is_null
        return none_type_error(name, wanted, spec)
      end

      if wanted == "str_or_list_of_str"
        return str_or_list_type_error(name, raw, native)
      end

      json = parse_json_or_nil(raw)
      kind = value_kind(raw, json, native) # one of :str | :int | :bool | :list | :dict
      # A native YAML int/float that arrived demoted to text ("5", "1.5")
      # still carries its Python type on the module wire: value_kind reads
      # the text as str, which made a dict-typed option report
      # "is of type str ... dictionary requested" for `labels: 5` where
      # real reports the int conversion failure (issue #2638's shape,
      # surfaced again once docker_volume gained a spec entry, #2661).
      # The typed checkers below already honour `native` for int/float
      # wanted-types; the dict checker only sees `kind`, so fold the
      # native scalar class in here. Strings stay :str (a quoted "5" is
      # str in Python too, and non_string_param leaves it unmarked).
      if native
        case native.raw
        when Int64, Int32 then kind = :int
        when Float64      then kind = :float
        end
      end

      conversion_type_error(name, wanted, raw, kind, native)
    end

    # The per-wanted-type dispatch (Ansible's checker selection). Keeps
    # type_error itself under the complexity limit now that the
    # int-callable branch joined the chain.
    private def conversion_type_error(name : String, wanted : String, raw : String, kind : Symbol, native : JSON::Any?) : String?
      if wanted == "bool"
        bool_type_error(name, raw, kind, native)
      elsif wanted == "int"
        int_type_error(name, raw, kind, native)
      elsif wanted == "int_callable"
        int_callable_type_error(name, raw, kind, native)
      elsif wanted == "str_no_conversion"
        str_no_conversion_type_error(name, raw, kind, native)
      elsif wanted == "float"
        float_type_error(name, raw, kind, native)
      elsif wanted == "dict"
        dict_type_error(name, raw, kind)
      elsif wanted == "list"
        list_type_error(name, kind)
      elsif wanted == "jsonarg"
        jsonarg_type_error(name, kind)
      elsif wanted == "bytes" || wanted == "bits"
        size_type_error(name, wanted, raw, kind)
      end
    end

    private def none_type_error(name : String, wanted : String, spec : JSON::Any) : String?
      required = spec["required"]?.try(&.as_bool?) || false
      has_default = spec["default"]? != nil
      return nil if !required && !has_default
      # Ansible's checker for None: str converts to "" (no error); bool/
      # float/dict/list/jsonarg raise "<class 'NoneType'> cannot be
      # converted to ..."; int goes through Decimal and reprs the
      # value ('"None" cannot be converted to an int').
      return nil if wanted == "str" || wanted == "path" || wanted == "raw" || wanted == "any"
      tail = case wanted
             when "int"     then "\"None\" cannot be converted to an int"
             when "jsonarg" then "<class 'NoneType'> cannot be converted to a json string"
             else                "<class 'NoneType'> cannot be converted to #{a_word(wanted)}"
             end
      "argument '#{name}' is of type NoneType and we were unable to convert to #{wanted}: #{tail}"
    end

    # A native int/float rides the wire demoted to text, but
    # convert_bool's boolean() sees the Python number: 0 and 1 (and
    # 0.0/1.0) convert, anything else reports its digits under its own
    # class - live-verified vs 2.21.6 via selinux's
    # update_kernel_param (issue #2572). Returns :converted when the
    # native value converts, an error string when it does not, and nil
    # when the native value is not a number (kind checks still run).
    private def native_bool_type_error(name : String, native : JSON::Any) : String | Symbol | Nil
      conversion = PluginHelpers::BoolConversion
      case native_value = native.raw
      when Int64, Int32
        native_value == 0 || native_value == 1 ? :converted : conversion.error(name, "int", conversion.detail(native_value.to_s))
      when Float64
        native_value == 0.0 || native_value == 1.0 ? :converted : conversion.error(name, "float", conversion.detail(PyDump.py_float_str(native_value)))
      end
    end

    private def bool_type_error(name : String, raw : String, kind : Symbol, native : JSON::Any? = nil) : String?
      conversion = PluginHelpers::BoolConversion
      if native
        case verdict = native_bool_type_error(name, native)
        when :converted then return nil
        when String     then return verdict
        end
      end
      if kind == :str
        return nil if conversion.convertible?(raw)
        return conversion.error(name, "str", conversion.detail(raw))
      end
      # A marked bigint is a native Python int, so convert_bool's boolean()
      # reports its digits and parameters.py names its class (issue #1980) -
      # except 0/1 themselves, which boolean() accepts like any Python int.
      if kind == :int
        digits = bigint_text(raw)
        return nil if digits == "0" || digits == "1"
        return conversion.error(name, "int", conversion.detail(digits))
      end
      if kind == :list || kind == :dict
        return conversion.error(name, kind.to_s, "<class '#{kind}'> cannot be converted to a bool")
      end
      # bool kind: already a boolean, nothing to convert.
      nil
    end

    private def int_type_error(name : String, raw : String, kind : Symbol, native : JSON::Any?) : String?
      # A marked non-string YAML literal keeps its own class, which the
      # demoted wire text alone cannot express: an int (and a bool, being
      # an int subclass) converts. A float converts when it has no
      # significant decimal part - check_type_int is Decimal-based, so
      # Decimal("3306.0") equals its own truncation and reaches the module
      # (issue #1978). A marked CONTAINER is not an int at all and falls
      # through to the kind-based wording below: check_type_int's
      # f'"{value!r}"' renders the container's Python repr
      # (`timeout: [30]` -> "[30]", `timeout: {'a': 'b'}` ->
      # "{'a': 'b'}", live-verified vs 2.21.6).
      if native
        case verdict = int_native_type_error(name, native)
        when String then return verdict
        when :ok    then return nil
        end
      end
      if kind == :str && decimal_infinity?(raw)
        return ModuleCrashWording.brief("cannot convert Infinity to integer")
      end
      case kind
      when :bool
        nil # bool IS an int in Python
      when :int
        nil # the marked value IS the Python int
      when :str
        return nil if int_like?(raw)
        "argument '#{name}' is of type str and we were unable to convert to int: " \
        "\"#{ResultDisplay.python_repr_string(raw)}\" cannot be converted to an int"
      else
        "argument '#{name}' is of type #{kind} and we were unable to convert to int: " \
        "\"#{python_repr(kind, raw, strict_quoting: true)}\" cannot be converted to an int"
      end
    end

    private def int_native_type_error(name : String, native : JSON::Any) : String | Symbol
      case native_value = native.raw
      when Int64, Int32, Bool
        :ok
      when Float64
        return ModuleCrashWording.brief("cannot convert Infinity to integer") if native_value.infinite?
        return :ok if native_value.finite? && native_value == native_value.trunc
        "argument '#{name}' is of type float and we were unable to convert to int: " \
        "\"#{python_value_repr(native)}\" cannot be converted to an int"
      else
        :none
      end
    end

    # pause's minutes/seconds ride the int CALLABLE (not the 'int' string
    # type) in the action's own spec - native floats truncate (int(1.5)
    # == 1) and bools pass (int(True) == 1), but a string goes through
    # int(str) DIRECTLY, so "1.5" fails with int()'s raw ValueError text
    # ("invalid literal for int() with base 10: '1.5'") where the 'int'
    # string type's Decimal-based checker would report the "'1.5'"-quoted
    # form instead. A container raises int()'s own TypeError wording.
    private def int_callable_type_error(name : String, raw : String, kind : Symbol, native : JSON::Any?) : String?
      case native.try(&.raw)
      when Int64, Int32, Float64, Bool
        return nil
      end
      case kind
      when :bool
        nil
      when :int
        nil
      when :str
        return nil if python_int_string?(raw)
        "argument '#{name}' is of type str and we were unable to convert to int: " \
        "invalid literal for int() with base 10: #{ResultDisplay.python_repr_string(raw)}"
      else
        # int()'s own TypeError names the value's Python class, which for a
        # marked container is the datatag wrapper the module process
        # receives (live-verified vs 2.21.6: `pause: seconds: [1]` ->
        # "not '_AnsibleTaggedList'").
        class_name = native ? Krikri.python_value_type_name(native) : kind.to_s
        "argument '#{name}' is of type #{kind} and we were unable to convert to int: " \
        "int() argument must be a string, a bytes-like object or a real number, not '#{class_name}'"
      end
    end

    # debug's `var:` rides the _check_type_str_no_conversion CALLABLE
    # (the Ansible module:44), not the 'str' type name: the checker
    # accepts a string and NOTHING else - no int()/str() coercion - so any
    # natively-typed value is rejected outright, with the checker's own
    # repr in the "we were unable to convert to <name>" slot and its
    # TypeError text behind it. A None value is skipped by the validator
    # itself (neither required nor defaulted), so a bare `var:` never
    # fails (live-verified vs 2.21.6: var: 5 / var: true / var: [a, b]).
    private def plain_string_native?(native : JSON::Any?) : Bool
      return false unless native
      raw = native.raw
      raw.is_a?(String) && !Krikri.bigint_digits(raw)
    end

    private def str_no_conversion_type_error(name : String, raw : String, kind : Symbol, native : JSON::Any?) : String?
      # An UNMARKED wire string is a Python str, even when its text happens
      # to parse as JSON: `var: "[1, 2]"` is a quoted YAML string that real
      # evaluates as a Jinja list expression, and `var: "true"` evaluates
      # to the boolean true. Only a value that arrived as a real YAML
      # container carries a native marker (scalar_option_container_wire),
      # so the JSON probe must not reclassify a plain string. A JSON object
      # keeps its dict report because a genuine `var: {a: 1}` mapping also
      # reaches the wire as bare JSON text (live-verified vs 2.21.6).
      return nil if plain_string_native?(native)
      return nil if native.nil? && kind != :dict && kind != :int
      reported =
        if native
          # A marked CONTAINER is not a str at all: check_type_str's
          # TypeError embeds repr(value), where string members/mapping
          # values stay quoted (`debug: var: [a]` ->
          # '['a']' is not a string, live-verified vs 2.21.6).
          case native.raw
          when Array then python_repr(:list, native.to_json, strict_quoting: true)
          when Hash  then python_repr(:dict, native.to_json, strict_quoting: true)
          else            python_value_repr(native, true)
          end
        elsif kind == :int
          bigint_text(raw)
        elsif kind == :dict
          python_repr(kind, raw, strict_quoting: true)
        else
          raw
        end
      "argument '#{name}' is of type #{native ? python_class_name(native) : kind} and we were unable to convert to " \
      "_check_type_str_no_conversion: '#{reported}' is not a string and conversion is not allowed"
    end

    private def float_type_error(name : String, raw : String, kind : Symbol, native : JSON::Any? = nil) : String?
      # check_type_float is float(value) for every Python number - bool
      # included, since bool is an int subclass - so a native YAML
      # bool/int/float always converts. A native Float64 reached here as
      # kind :float and fell into the generic "cannot be converted to a
      # float" branch, which rejected every non-string float literal
      # (issue #2579: user's `expires: true`, `expires: 9.3e18`).
      if native
        case native.raw
        when Bool, Int64, Int32, Float64
          return nil
        end
      end
      case kind
      when :bool
        nil
      when :int
        nil # float() of a Python int cannot fail until it overflows
      when :float
        nil
      when :str
        return nil if float_like?(raw)
        "argument '#{name}' is of type str and we were unable to convert to float: " \
        "<class 'str'> cannot be converted to a float"
      else
        "argument '#{name}' is of type #{kind} and we were unable to convert to float: " \
        "<class '#{kind}'> cannot be converted to a float"
      end
    end

    private def dict_type_error(name : String, raw : String, kind : Symbol) : String?
      case kind
      when :dict
        nil
      when :str
        # check_type_dict: JSON object, then literal_eval, then the
        # k1=v1,k2=v2 fallback - each failure has its own wording. Delegating
        # to check_type_dict_error keeps this in lockstep with the no_log
        # walk's use of the same conversion (including the k=value shape
        # check: "a=b, c" fails the field split just like real check_type_dict).
        if msg = check_type_dict_error(raw)
          "argument '#{name}' is of type str and we were unable to convert to dict: #{msg}"
        end
      else
        "argument '#{name}' is of type #{kind} and we were unable to convert to dict: " \
        "<class '#{kind}'> cannot be converted to a dict"
      end
    end

    private def list_type_error(name : String, kind : Symbol) : String?
      return nil unless kind == :dict
      "argument '#{name}' is of type dict and we were unable to convert to list: " \
      "<class 'dict'> cannot be converted to a list"
    end

    # Ansible's check_type_list runs the elements= checker on every element
    # inline; only int and dict elements are strict enough to ever fail
    # here (str/path/raw elements coerce leniently), so only those two
    # are mirrored. The first failing element's error wins, wrapped as
    # "Elements value for option ..." instead of "argument ..." (live-
    # verified vs 2.21.6: uri status_code [200, abc] / [1.5] / [null] /
    # [[1]]; openssl_csr subject_ordered [str, str] against
    # elements=dict - which beats required_together, both being
    # AnsibleModule init checks).
    private def elements_type_error(name : String, spec : JSON::Any, raw : String, native : JSON::Any?, native_list : JSON::Any?) : String?
      case spec["elements"]?.try(&.as_s?)
      when "int"
        element_values(raw, native, native_list).each do |element|
          if msg = int_element_error(name, element)
            return msg
          end
        end
      when "dict"
        element_values(raw, native, native_list).each do |element|
          if msg = dict_element_error(name, element)
            return msg
          end
        end
      end
      nil
    end

    # One element against the dict checker (Ansible's check_type_dict): a
    # dict passes, a string goes through the JSON/key=value conversion
    # (each failure its own wording), anything else fails with its
    # Python class ("<class 'int'> cannot be converted to a dict").
    private def dict_element_error(name : String, element : JSON::Any) : String?
      case raw = element.raw
      when Hash(String, JSON::Any)
        nil
      when String
        if Krikri.bigint_digits(raw)
          kind = "int"
          return "Elements value for option '#{name}' is of type #{kind} and we were unable to convert to dict: " \
                 "<class '#{kind}'> cannot be converted to a dict"
        end
        if msg = check_type_dict_error(raw)
          return "Elements value for option '#{name}' is of type str and we were unable to convert to dict: #{msg}"
        end
        nil
      else
        kind = python_class_name(element)
        "Elements value for option '#{name}' is of type #{kind} and we were unable to convert to dict: " \
        "<class '#{kind}'> cannot be converted to a dict"
      end
    end

    # The list Ansible's check_type_list would hand to the element checker:
    # a natively-typed param is its own container (or a one-element list),
    # a JSON/demoted-YAML list decodes to its members, and a plain string
    # splits on commas (or stands alone) - see the native elements probes.
    private def element_values(raw : String, native : JSON::Any?, native_list : JSON::Any?) : Array(JSON::Any)
      if native
        if arr = native.as_a?
          return arr
        end
        if native.raw.is_a?(String)
          return comma_separated_values(raw)
        end
        return [element_scalar_wire(native)]
      end
      return native_list.as_a if native_list && native_list.as_a?
      json = parse_json_or_nil(raw)
      return json.as_a if json && json.as_a?
      comma_separated_values(raw)
    end

    private def comma_separated_values(raw : String) : Array(JSON::Any)
      raw.includes?(",") ? raw.split(",").map { |part| JSON::Any.new(part) } : [JSON::Any.new(raw)]
    end

    private def element_scalar_wire(native : JSON::Any) : JSON::Any
      case raw_value = native.raw
      when Bool         then JSON::Any.new(raw_value ? "True" : "False")
      when Int64, Int32 then JSON::Any.new(raw_value.to_s)
      when Float64      then JSON::Any.new(PyDump.py_float_str(raw_value))
      else                   native
      end
    end

    # One element against the int checker: bools pass (a Python bool IS an
    # int), int-like values pass (real converts through Decimal, so "1.0"
    # and 1.0 convert and "abc"/1.5 do not), everything else fails with
    # its own Python class and repr.
    private def int_element_error(name : String, element : JSON::Any) : String?
      case raw = element.raw
      when Int64, Int32, Bool
        nil
      when Float64
        repr = python_value_repr(element)
        return nil if int_like?(repr)
        "Elements value for option '#{name}' is of type float and we were unable to convert to int: " \
        "\"#{repr}\" cannot be converted to an int"
      when String
        return ModuleCrashWording.brief("cannot convert Infinity to integer") if decimal_infinity?(raw)
        return nil if int_like?(raw)
        "Elements value for option '#{name}' is of type str and we were unable to convert to int: " \
        "\"#{ResultDisplay.python_repr_string(raw)}\" cannot be converted to an int"
      when Nil
        "Elements value for option '#{name}' is of type NoneType and we were unable to convert to int: " \
        "\"None\" cannot be converted to an int"
      else
        kind = element.as_a? ? "list" : "dict"
        "Elements value for option '#{name}' is of type #{kind} and we were unable to convert to int: " \
        "\"#{python_value_repr(element, true)}\" cannot be converted to an int"
      end
    end

    private def jsonarg_type_error(name : String, kind : Symbol) : String?
      case kind
      when :bool
        "argument '#{name}' is of type bool and we were unable to convert to jsonarg: " \
        "<class 'bool'> cannot be converted to a json string"
      when :int
        # json.dumps only accepts str/bytes/list/tuple/dict.
        "argument '#{name}' is of type int and we were unable to convert to jsonarg: " \
        "<class 'int'> cannot be converted to a json string"
      end
    end

    private def size_type_error(name : String, wanted : String, raw : String, kind : Symbol) : String?
      return nil unless kind == :str
      return nil if human_size_like?(raw)
      word = wanted == "bytes" ? "Byte value" : "Bit value"
      "argument '#{name}' is of type str and we were unable to convert to #{wanted}: " \
      "<class 'str'> cannot be converted to a #{word}"
    end

    private def value_kind(raw : String, json : JSON::Any?, native : JSON::Any? = nil) : Symbol
      # A BIGINT_SENTINEL_PREFIX-marked value is a Python int too wide for
      # Int64, not the wire string carrying it (issue #1980), so every
      # type checker sees the class real does.
      return :int if Krikri.bigint_digits(raw)
      # A parser-marked value keeps its own Python type even when its
      # demoted text looks like JSON: a quoted string '{"a":1}' is a str to
      # Ansible's type checkers (issue #3137/#3138), while native containers
      # carry Array/Hash here.
      if native && (native_kind = native_value_kind(native))
        return native_kind
      end
      return :list if json && json.as_a?
      return :dict if json && json.as_h?
      :str
    end

    private def native_value_kind(native : JSON::Any) : Symbol?
      case native.raw
      when String then :str
      when Bool   then :bool
      when Array  then :list
      when Hash   then :dict
      end
    end

    # Python repr of a list/dict wire value, for the error messages that
    # embed repr(value) (the int conversion's, debug's var conversion's).
    # String members/values are single-quoted the way Python's repr does
    # it; everything else goes through python_value_repr.
    private def python_repr(kind : Symbol, raw : String, strict_quoting : Bool = false) : String
      return raw unless kind == :list || kind == :dict
      json = parse_json_or_nil(raw)
      return raw unless json
      String.build do |io|
        io << (kind == :list ? "[" : "{")
        first = true
        if kind == :list
          json.as_a.each do |item|
            io << ", " unless first
            first = false
            io << python_repr_value(item, strict_quoting)
          end
        else
          json.as_h.each do |k, v|
            io << ", " unless first
            first = false
            # Python's repr escapes control characters in keys too, so a
            # raw newline cannot leak into the one-line failure text.
            io << ResultDisplay.python_repr_string(k) << ": " << python_repr_value(v, strict_quoting)
          end
        end
        io << (kind == :list ? "]" : "}")
      end
    end

    private def python_repr_value(value : JSON::Any, strict_quoting : Bool = false) : String
      if text = value.as_s?
        # The choices failure names a container value by Python str(),
        # where string members stay quoted (live-verified: a marked
        # ['systemd', 1] reports "['systemd', 1]", issue #2537); the
        # type-conversion error keeps the wire's bare members. A marked
        # bigint string is a Python int either way, so it stays digits.
        return ResultDisplay.python_repr_string(text) if strict_quoting && !Krikri.bigint_digits(text)
        return bigint_text(text)
      end
      python_value_repr(value, strict_quoting)
    end

    # The bare digits a BIGINT_SENTINEL_PREFIX-marked wire value stands for
    # (a Python int str()s as its own digits). Anything else is returned
    # unchanged.
    private def bigint_text(raw : String) : String
      Krikri.bigint_digits(raw) || raw
    end

    # Article for the type name in "...cannot be converted to a <wanted>".
    private def a_word(wanted : String) : String
      wanted == "jsonarg" ? "a json string" : "a #{wanted}"
    end

    # decimal.Decimal-compatible integer shape: the value must equal its
    # own integer truncation ("1.0" passes, "1.5" and "abc" fail). The
    # truncation goes through BigInt because Decimal has no width - real's
    # check_type_int accepts any magnitude, so `login_port: 99999999999999`
    # must reach the module (and its own range check) instead of failing
    # the type conversion here (issue #1977).
    private def int_like?(raw : String) : Bool
      # A BIGINT_SENTINEL_PREFIX-marked string is a YAML int too wide for
      # Int64, so it IS a Python int: real has no width and converts it
      # (issue #1979).
      return true if Krikri.bigint_digits(raw)
      s = Krikri.python_decimal_text(raw)
      return false if decimal_infinity?(s) || decimal_nan?(s)
      begin
        bd = BigDecimal.new(s)
        bd == BigDecimal.new(bd.to_big_i)
      rescue ArgumentError | InvalidBigDecimalException
        false
      end
    end

    # decimal.Decimal's non-finite spellings whose int() conversion raises
    # OverflowError, which check_type_int does NOT catch - the exception
    # escapes the validator and becomes the module's own failure text.
    private def decimal_infinity?(raw : String) : Bool
      s = Krikri.python_decimal_text(raw).downcase
      s == "inf" || s == "infinity" || s == "+inf" || s == "+infinity" || s == "-inf" || s == "-infinity"
    end

    private def decimal_nan?(raw : String) : Bool
      s = Krikri.python_decimal_text(raw).downcase
      s == "nan" || s == "snan" || s == "+nan" || s == "-nan" || s == "+snan" || s == "-snan"
    end

    # Python int(str)'s base-10 grammar (used by pause's int CALLABLE):
    # optional surrounding whitespace and sign, digits with single
    # underscores only BETWEEN digits. No decimal point, exponent, or hex.
    private def python_int_string?(raw : String) : Bool
      s = Krikri.python_int_text(raw)
      return false if s.empty?
      body = s
      if body.starts_with?('+') || body.starts_with?('-')
        body = body[1..]
      end
      body.matches?(/\A[0-9](?:_?[0-9])*\z/)
    end

    private def float_like?(raw : String) : Bool
      s = raw.strip
      return false if s.empty?
      unless s.matches?(/\A[+-]?(?:(?:(?:[0-9](?:_?[0-9])*)(?:\.(?:[0-9](?:_?[0-9])*)?)?|\.(?:[0-9](?:_?[0-9])*))(?:[eE][+-]?[0-9](?:_?[0-9])*)?|inf(?:inity)?|nan)\z/i)
        return false
      end
      begin
        s.delete('_').to_f64
        true
      rescue ArgumentError
        false
      end
    end

    # human_to_bytes accepts a bare integer or a <number><unit> size
    # (K/M/G/T/P/E, optional i and B); anything else fails conversion.
    private def human_size_like?(raw : String) : Bool
      s = raw.strip
      return true if s.matches?(/\A[0-9]+\z/)
      s.matches?(/\A[0-9]+(\.[0-9]+)?\s*[KMGTPE](i)?B?\z/i)
    end

    # The native-container branches of #check_choices: resolves the member
    # list a natively-typed value contributes (when the option is
    # list-typed), or the scalar-repr failure a native container/list
    # under a non-list (or JSON-list) option produces. Returns
    # {failure, members}: exactly one is set, or neither on the plain
    # scalar path.
    private def native_choices_outcome(name : String, spec : JSON::Any, raw : String, allowed : Array(String), native : JSON::Any?, native_list : JSON::Any?, json : JSON::Any?, members : Array(JSON::Any) | Array(String) | Nil) : {String?, Array(JSON::Any) | Array(String) | Nil}
      spec_type = spec["type"]?.try(&.as_s?)
      failure, members = native_container_choices_outcome(name, spec_type, native, allowed, members)
      return {failure, members} if failure
      native_list_choices_outcome(name, spec_type, raw, allowed, native_list, json, members)
    end

    private def native_container_choices_outcome(name : String, spec_type : String?, native : JSON::Any?, allowed : Array(String), members : Array(JSON::Any) | Array(String) | Nil) : {String?, Array(JSON::Any) | Array(String) | Nil}
      return {nil, members} unless native_container = native
      if (arr = native_container.as_a?) && spec_type == "list"
        members = arr
      elsif native_container.raw.is_a?(Hash) || native_container.raw.is_a?(Array)
        val = python_repr(native_container.raw.is_a?(Hash) ? :dict : :list, native_container.to_json, strict_quoting: true)
        return {"value of #{name} must be one of: #{allowed.join(", ")}, got: #{val}", members} unless allowed.includes?(val)
      end
      {nil, members}
    end

    private def native_list_choices_outcome(name : String, spec_type : String?, raw : String, allowed : Array(String), native_list : JSON::Any?, json : JSON::Any?, members : Array(JSON::Any) | Array(String) | Nil) : {String?, Array(JSON::Any) | Array(String) | Nil}
      if native_list
        if spec_type == "list"
          members = native_list.as_a? || members
        else
          val = python_repr(:list, native_list.to_json, strict_quoting: true)
          return {"value of #{name} must be one of: #{allowed.join(", ")}, got: #{val}", members} unless allowed.includes?(val)
        end
      elsif json.try(&.as_a?) && spec_type != "list"
        val = python_repr(:list, raw, strict_quoting: true)
        return {"value of #{name} must be one of: #{allowed.join(", ")}, got: #{val}", members} unless allowed.includes?(val)
      end
      {nil, members}
    end

    private def check_choices(options : Hash(String, JSON::Any), provided : Hash(String, String), non_string_natives : Hash(String, JSON::Any) = {} of String => JSON::Any, non_string_lists : Hash(String, JSON::Any) = {} of String => JSON::Any, order : Array(String)? = nil) : String? # ameba:disable Metrics/CyclomaticComplexity
      ordered_option_pairs(options, order).each do |name, spec|
        raw = provided[name]?
        next unless raw
        choices = spec["choices"]?.try(&.as_a?) || next
        allowed = choices_strings(choices)
        # Ansible runs _validate_argument_values on the ALREADY
        # type-converted parameters, and its list branch is guarded by
        # `isinstance(parameters[param], list)` - which every option
        # declared `type: list` satisfies, because check_type_list has
        # already comma-split a scalar by then. So a scalar given to a
        # list+choices option reports the PER-MEMBER wording (the list
        # comment in Ansible's code says as much: "Allow one or more when
        # type='list' param with choices"), not the single-value one -
        # `deb822_repository: types: <not deb|deb-src>` fails with "must
        # be one or more of: ... Got no match for: <value>".
        native = non_string_natives[name]?
        # A parser-marked plain string that happens to look like JSON is
        # still a str to check_type_str/check_type_list (issue #3138).
        json = native.try(&.raw).is_a?(String) ? nil : parse_json_or_nil(raw)
        members =
          if arr = non_string_lists[name]?.try(&.as_a?)
            arr
          elsif arr = json.try(&.as_a?)
            arr
          elsif spec["type"]?.try(&.as_s?) == "list"
            raw.split(',')
          end
        # A list-typed wire value on a NON-list option: Ansible's
        # _validate_argument_values tests the converted value against the
        # choices, and a list is never a member of a scalar choices list,
        # so the failure names the value's Python str() - the repr
        # "['present']" - never the per-member wording (live-verified vs
        # 2.21.6 on hostname use: and apt state:). krikri's wire reaches
        # here as JSON only when a member was natively typed, so a plain
        # string list falls through to the scalar branch below unchanged.
        # A native container under a str-typed choices option (hostname's
        # `use:`) reprs via Python str() in the failure; the marker only
        # reaches check_choices for the plain-string-list gap, so a marked
        # whole-value container (NON_STRING_PARAM_PREFIX, caught in
        # non_string_natives) arrives here as its JSON text - repr it.
        native_failure, members = native_choices_outcome(name, spec, raw, allowed, native, non_string_lists[name]?, json, members)
        return native_failure if native_failure
        if members
          missing = missing_choice_members(members, allowed)
          unless missing.empty?
            return "value of #{name} must be one or more of: #{allowed.join(", ")}. " \
                   "Got no match for: #{missing.join(", ")}"
          end
        else
          value = raw == Krikri::NONE_SENTINEL ? null_choice_text(spec) : bigint_text(raw)
          unless allowed.includes?(value) || rewrites_to_bool_choice?(name, value, allowed, provided)
            return "value of #{name} must be one of: #{allowed.join(", ")}, got: #{value}"
          end
        end
      end
      nil
    end

    # How a null choice value reads in the choices message. Ansible runs
    # _validate_argument_values on the TYPE-CONVERTED parameters, and
    # check_type_str turns None into "" (validation.py's "approximate
    # pre-2.19 templating None->empty str equivalency") - but only for a
    # None the type pass did not skip ("if value is None and not required
    # and default is None: continue"). So a defaulted str option reports
    # `got: ` (live-verified vs 2.21.6: community.rabbitmq.rabbitmq_plugin
    # `state:` with its `enabled` default, and ansible.posix.sysctl), while
    # one with no default reports the untouched Python repr `got: None`
    # (ansible.builtin.dnf's defaultless `state:`, issue #2538).
    private def null_choice_text(spec : JSON::Any) : String
      required = spec["required"]?.try(&.as_bool?) || false
      has_default = spec["default"]? != nil
      return "None" unless required || has_default
      ""
    end

    # Ansible's _validate_argument_values rewrites a value that
    # stringified to exactly 'True'/'False' (a YAML native bool reaching
    # a type:'str' choices option - check_type_str's to_native) to the
    # choice itself when the choices overlap BOOLEANS_TRUE/
    # BOOLEANS_FALSE in exactly ONE member, and leaves the value alone
    # (failing the check) otherwise (parameters.py). So
    # `apt: {upgrade: true}` passes - 'True' rewrites to the single
    # true-choice 'yes' - while a value with no unambiguous overlap
    # ("got: dog") still fails with the ORIGINAL text. krikri
    # stringifies both a YAML-native bool and its quoted spelling to
    # "true"/"false", so both spellings rewrite here (round 2100408,
    # aleksanderbl29.hyperhdr's `apt: {upgrade: true, update_cache:
    # true}`). The rewrite lands in `provided` so the later group
    # checks see the choice, exactly like real's in-place
    # parameters[param] mutation.
    private def rewrites_to_bool_choice?(name : String, value : String, allowed : Array(String), provided : Hash(String, String)) : Bool
      bool_choices = value == "True" ? BOOL_TRUE_CHOICES : value == "False" ? BOOL_FALSE_CHOICES : nil
      overlap = bool_choices.try { |set| allowed.select { |choice| set.includes?(choice) } }
      return false unless overlap && overlap.size == 1
      provided[name] = overlap.first
      true
    end

    private def choices_strings(choices : Array(JSON::Any)) : Array(String)
      choices.map do |choice|
        case raw = choice.raw
        when Bool   then raw ? "True" : "False"
        when Nil    then "None"
        when String then raw
        else             choice.to_s
        end
      end
    end

    # Presence for the group checks: provided, or a non-null spec default
    # (Ansible's first _set_defaults pass runs before these checks).
    private def present?(name : String, provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : Bool
      return true if provided.has_key?(name)
      if d = defaults[name]?
        return !d.raw.nil?
      end
      false
    end

    private def check_required_together(entry : JSON::Any, provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : String?
      groups = entry["required_together"]?.try(&.as_a?) || return nil
      failing = [] of Array(String)
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        present_count = names.count { |name| present?(name, provided, defaults) }
        failing << names if present_count > 0 && present_count < names.size
      end
      failing.empty? ? nil : "parameters are required together: #{failing.map(&.join(", ")).join(", ")}"
    end

    private def check_required_one_of(entry : JSON::Any, provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : String?
      groups = entry["required_one_of"]?.try(&.as_a?) || return nil
      groups.each do |group|
        names = group.as_a.map(&.as_s)
        unless names.any? { |name| present?(name, provided, defaults) }
          return "one of the following is required: #{names.join(", ")}"
        end
      end
      nil
    end

    private def check_required_if(entry : JSON::Any, provided : Hash(String, String), defaults : Hash(String, JSON::Any), options : Hash(String, JSON::Any)) : String?
      requirements = entry["required_if"]?.try(&.as_a?) || return nil
      requirements.each do |req|
        parts = req.as_a
        key = parts[0].as_s
        val = parts[1]
        reqs = parts[2].as_a.map(&.as_s)
        is_one_of = parts.size > 3 && parts[3].as_bool

        # The triggering value: provided wire value, else the spec
        # default (real compares parameters[key] == val after defaults).
        current = provided[key]?
        current = default_value_string(defaults[key]) if current.nil? && defaults[key]?
        next unless current
        next unless value_matches?(current, val, options[key]?)

        missing = reqs.reject { |needed| present?(needed, provided, defaults) }
        max_missing = is_one_of ? reqs.size : 0
        if missing.size >= max_missing && !missing.empty?
          requires = is_one_of ? "any" : "all"
          return "#{key} is #{python_literal(val)} but #{requires} of the following are missing: #{missing.join(", ")}"
        end
      end
      nil
    end

    # required_if compares parameters[key] == val AFTER Ansible's type
    # conversion, so a bool trigger matches every bool-typed spelling
    # convert_bool accepts ("yes", "1", "True", ...) - a YAML-native
    # `append: true` demotes on the wire to Python str() text "True" and
    # used to miss the lowercase-only comparison, so user's
    # append-requires-groups required_if never fired and the typo'd-param
    # Unsupported-parameters error won instead (issue #928). A
    # non-bool-typed option converts to str/int, which Python never
    # equates to a bool.
    private def value_matches?(current : String, val : JSON::Any, spec : JSON::Any?) : Bool
      case raw = val.raw
      when Bool
        return false unless spec.try(&.["type"]?.try(&.as_s?)) == "bool"
        convert_invocation_bool(current).as_bool? == raw
      when String then current == raw
      when Int    then current == raw.to_s
      when Float  then current == raw.to_s
      else             false
      end
    end

    # Python "%s"-style rendering of a required_if trigger value
    # (booleans print True/False, strings print bare).
    private def python_literal(val : JSON::Any) : String
      case raw = val.raw
      when Bool   then raw ? "True" : "False"
      when Nil    then "None"
      when String then raw
      else             val.to_s
      end
    end

    private def default_value_string(value : JSON::Any) : String
      case raw = value.raw
      when Bool   then raw ? "true" : "false"
      when Nil    then Krikri::NONE_SENTINEL
      when String then raw
      else             value.to_s
      end
    end

    # required_by is the ONE argument-spec check that reads a None value as
    # ABSENT (validation.py: `parameters[key] is None`); required_one_of/
    # required_together/required_arguments all count a bare key, so
    # #present? stays untouched for them. An explicit YAML null and a
    # whole-span null template both arrive here as NONE_SENTINEL, so
    # chameleon.docker_service's `name: "{{ service_name }}"` over a null
    # default is absent exactly like a dropped key and real fails the task
    # "missing parameter(s) required by 'state': name" (issue #2437).
    private def required_by_given?(name : String, provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : Bool
      return Krikri.action_arg_given?(provided, name) if provided.has_key?(name)
      if d = defaults[name]?
        return !d.raw.nil?
      end
      false
    end

    private def check_required_by(entry : JSON::Any, provided : Hash(String, String), defaults : Hash(String, JSON::Any)) : String?
      requirements = entry["required_by"]?.try(&.as_h?) || return nil
      table = Hash(String, Array(String)).new
      requirements.each do |key, value|
        table[key] = value.as_a?.try(&.map(&.as_s)) || [value.as_s]
      end
      Krikri.required_by_error(table, ->(name : String) { required_by_given?(name, provided, defaults) })
    end

    # Ansible's UnsupportedError wording: the offending names sorted, then
    # the supported set stored for the LAST unsupported entry, with its
    # aliases in one trailing parenthetical.
    private def unsupported_params_message(print_name : String, entries : Array(UnsupportedEntry)) : String
      names = entries.map(&.name)
      names.sort!
      last = entries.last
      supported = last.supported.join(", ")
      supported += " (#{last.aliases.join(", ")})" unless last.aliases.empty?
      "Unsupported parameters for (#{print_name}) module: #{names.join(", ")}. " \
      "Supported parameters include: #{supported}."
    end

    private def option_support(options : Hash(String, JSON::Any)) : {Array(String), Array(String)}
      names = options.keys
      names.sort!
      aliases = [] of String
      options.each_value do |spec|
        if list = spec["aliases"]?.try(&.as_a?)
          list.each { |a| aliases << a.as_s }
        end
      end
      aliases.sort!
      {names, aliases}
    end

    private def collect_nested_unsupported(options : Hash(String, JSON::Any), provided : Hash(String, String),
                                           non_string_natives : Hash(String, JSON::Any),
                                           non_string_lists : Hash(String, JSON::Any)) : Array(UnsupportedEntry)
      entries = [] of UnsupportedEntry
      options.each do |name, spec|
        next unless sub_spec_shaped?(spec)
        sub_options = spec["options"]?.try(&.as_h?) || next
        raw = provided[name]?
        next unless raw
        next if raw == Krikri::NONE_SENTINEL
        value = sub_spec_walk_value(raw, non_string_natives[name]?, non_string_lists[name]?)
        (value.as_a? || [value]).each do |element|
          if hash = element.as_h?
            collect_nested_unsupported_params(sub_options, hash, [name], entries)
          end
        end
      end
      entries
    end

    private def collect_nested_unsupported_params(sub_options : Hash(String, JSON::Any),
                                                  params_h : Hash(String, JSON::Any),
                                                  context : Array(String),
                                                  entries : Array(UnsupportedEntry))
      alias_map = build_alias_map(sub_options)
      legal = sub_options.keys + alias_map.keys
      supported, aliases = option_support(sub_options)
      params_h.each_key do |key|
        next if legal.includes?(key)
        entries << UnsupportedEntry.new((context + [key]).join("."), supported, aliases)
      end
      sub_options.each do |name, sub|
        next unless sub_spec_shaped?(sub)
        nested_options = sub["options"]?.try(&.as_h?) || next
        next unless nested = params_h[name]?
        (nested.as_a? || [nested]).each do |element|
          if hash = element.as_h?
            collect_nested_unsupported_params(nested_options, hash, context + [name], entries)
          elsif text = element.as_s?
            if parsed = parsed_dict_value(text).try(&.as_h?)
              collect_nested_unsupported_params(nested_options, parsed, context + [name], entries)
            end
          end
        end
      end
    end

    # Action-only directives with a fixed supported set (debug/pause/
    # script): same message shape, but the list is the hand-probed one.
    private def virtual_supported_failure(
      print_name : String,
      entry : JSON::Any,
      params : Hash(String, String),
      supported : Array(JSON::Any),
      user_supplied_keys : Set(String)? = nil,
    ) : Failure?
      supported_names = supported.map(&.as_s)
      unsupported = params.keys.reject do |key|
        (PluginHelpers::InternalParams.ansible_namespace?(key) && !(user_supplied_keys && user_supplied_keys.includes?(key))) || PluginHelpers::InternalParams.engine_key?(key) ||
          supported_names.includes?(key)
      end.sort!
      return nil if unsupported.empty?
      Failure.new(
        "Unsupported parameters for (#{print_name}) module: #{unsupported.join(", ")}. " \
        "Supported parameters include: #{supported_names.join(", ")}.",
        action_level: entry["action_level"]?.try(&.as_bool?) || false,
        omit_changed: entry["result_keys"]?.try(&.as_a?) == ["msg"],
      )
    end

    # fail/group_by/wait_for_connection: the action plugin's own
    # "Invalid options for <action>: <names>" check (comma, no space,
    # Ansible's ','.join of the offending set).
    private def virtual_invalid_options_failure(print_name : String, params : Hash(String, String), valid : Array(String), user_supplied_keys : Set(String)? = nil) : Failure?
      unsupported = params.keys.reject do |key|
        (PluginHelpers::InternalParams.ansible_namespace?(key) && !(user_supplied_keys && user_supplied_keys.includes?(key))) || PluginHelpers::InternalParams.engine_key?(key) || valid.includes?(key)
      end.sort!
      return nil if unsupported.empty?
      Failure.new("Invalid options for #{print_name}: #{unsupported.join(",")}", action_level: true)
    end
  end
end
