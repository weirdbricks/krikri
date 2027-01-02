require "json"
require "yaml"
require "colorize"
require "../keyword_message"
require "../host"
require "../python_repr"
require "../timing_profile"
require "../oneline_output"
# The fatal/verbose status dump derives a result's missing stdout_lines/
# stderr_lines the way real's TaskResult.as_result_dict does, so it splits
# on the same Python str.splitlines() boundaries the registered copy uses.
require "../plugin_helpers/ansible_splitlines"
require "../json_surrogate_refusal"
require "../interpreter_not_found"
require "../shell_type_setting"
require "../variable_substitutor/filter_core"
require "../argspec_validator"
require "../difflib"
require "../python_yaml_time"
# copy's controller-side src-miss wording and its AnsibleActionFail wrapper
# shape are owned by NeedleLookup, like the not-found text itself.
require "../needle_lookup"
# The task-result `deprecations` entries below reuse the builder
# module_utils_deprecations already ships for a module's own deprecations -
# one shape, so the controller-side entries cannot drift from the module
# ones real files the same way.
require "../module_utils_deprecations"
# The owner:/group: setter failure wording is owned by one helper so the
# display-side matching here cannot drift from what the plugins emit.
require "../plugin_helpers/file_attrs"
require "../plugin_helpers/module_crash_wording"
require "./error_block"
require "../plugin_failure"
require "../conditional_undefined_cause"
require "../flow_sequence_source"
# The become-failure key-rejection below reads the shared become message
# constants. They live in a leaf file (plugin_manager.cr re-exports them
# under its own names) rather than here requiring plugin_manager.cr
# itself: that require closed a require cycle in which
# base_action_plugin.cr's ActionPlugin class was not yet defined when
# template_action_plugin.cr was reached, so any compile that pulled
# base_action_plugin in first died with "undefined constant ActionPlugin"
# (a single-file spec compile, or a suite shard whose first test file
# required it).
require "../become_messages"
# The deprecation hint below claims Krikri::DeprecationHint's process-wide
# once-flag; the parse-time emitters (playbook_parser, TaskExecutor)
# require it directly, but a compile whose file slice pulls only this file
# (a suite shard, the fat plugin) would otherwise die on "undefined constant".
require "../deprecation_hint"
# The debug `var:` chain match below reads DEBUG_VAR_EXPRESSION_PREFIX. It
# lives in a leaf file for the same reason: base_action_plugin.cr (which
# used to define it) reaches this file through
# inventory_parser -> python_vars_runner -> python_filter_runner, so
# requiring it from here would close a cycle.
require "../debug_messages"
# callback_dispatch_failure_text below names a warnings item via
# AsyncJobs.type_name, so a compile pulling only this file needs it.
require "../async_jobs"

module Krikri
  # A module result's "failed" flag read the way Ansible's Python
  # truthiness reads it: the wire protocol normally carries a JSON bool,
  # but ansible-core's TaskExecutor puts INTEGER 0 in the async
  # fire-and-forget launch result ("failed: 0"), and a hard as_bool cast
  # crashes the executor on it.
  def self.result_failed_flag(result : JSON::Any) : Bool
    result["failed"]?.try { |value| AsyncJobs.python_truthy?(value) } || false
  end

  # A result's "changed" verdict read with the same Python truthiness
  # (an async_status job file's native "yes"/1/"" displays and stats
  # exactly as real does instead of dying on a bool cast).
  def self.result_changed_flag(result : JSON::Any) : Bool
    result["changed"]?.try { |value| AsyncJobs.python_truthy?(value) } || false
  end

  # Whether *result* is a failure raised before the task's keywords were
  # post-validated (`when:`/loop-source resolution) - the marker
  # TaskExecutor#when_error_result stamps. Such a failure never honours a
  # templated ignore_errors: (see Task#ignore_errors_before_keyword_
  # templating?).
  def self.pre_keyword_failure_result?(result : JSON::Any) : Bool
    result.as_h?.try(&.["_ansible_pre_keyword_failure"]?).try(&.as_bool?) == true
  end

  # Whether *result* is a failure ansible books WITHOUT honouring a
  # templated ignore_errors:, because the keyword never became a real
  # boolean. Two shapes: the failure was raised BEFORE the task's
  # keywords were post-validated (see pre_keyword_failure_result?), or
  # ANY keyword post-validation failed - real's TaskContext._record_result
  # only copies ignore_errors onto a result when it is already a bool, and
  # a keyword post-validation stops at the first failure (environment,
  # become, no_log, ignore_errors itself, ...), so a templated
  # ignore_errors: was never converted and the recap books failed=1
  # ignored=0 even though the parse-time guess was true (issue #2471:
  # tcharl.kubernetes' `ignore_errors: "{{
  # kubernetes_apt_ignore_key_error }}"`, and issue #3230: environment:
  # failing ahead of an undefined ignore_errors:). A LITERAL boolean still
  # applies - it already is a bool before post-validation.
  def self.unresolved_ignore_errors_result?(result : JSON::Any) : Bool
    return true if pre_keyword_failure_result?(result)
    hash = result.as_h? || return false
    !hash["_ansible_keyword_conversion"]?.try(&.as_h?).nil?
  end

  # ResultDisplay - Handles displaying task results and diffs
  module ResultDisplay
    NO_LOG_CENSORED_MESSAGE = "the output has been hidden due to the fact that 'no_log: true' was specified for this result"

    # A literal YAML `false`/`true` condition stays a JSON bool; any other
    # written text keeps its string form.
    private def self.when_value_json(text : String) : JSON::Any
      case text
      when "false", "False" then JSON::Any.new(false)
      when "true", "True"   then JSON::Any.new(true)
      else                       JSON::Any.new(text)
      end
    end

    # Ansible's callback censors a no_log result to this fixed payload
    # before dumping it at -v and above. `changed` is preserved only when
    # the source result carried one (debug's action result does not, so
    # its censored ok/skip dump omits the key - live-verified vs 2.21.6).
    def self.no_log_censored_suffix(changed : Bool?) : String
      return "" unless RunOptions.verbosity >= 1
      dump = {"censored" => JSON::Any.new(NO_LOG_CENSORED_MESSAGE)} of String => JSON::Any
      dump["changed"] = JSON::Any.new(changed) unless changed.nil?
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(dump))}"
    end

    # ansible-playbook -v and above append a small JSON dump to every
    # "skipping:" line. A when:-false skip carries the RAW when: condition
    # under "false_condition" (a literal YAML false stays an unquoted
    # `false`, anything written as a string keeps its quotes); a looped
    # skip adds the item; a fully-skipped loop's trailing line carries
    # {"msg": "All items skipped"} (live-verified vs 2.19.11). Default
    # verbosity prints no dump at all.
    def self.skip_line_suffix(when_text : String? = nil, item : JSON::Any? = nil, all_skipped : Bool = false, no_log : Bool = false) : String
      return ResultDisplay.no_log_censored_suffix(nil) if no_log
      return "" unless RunOptions.verbosity >= 1
      dump = if all_skipped
               {"changed" => JSON::Any.new(false), "msg" => JSON::Any.new("All items skipped")} of String => JSON::Any
             else
               d = {} of String => JSON::Any
               d["false_condition"] = when_value_json(when_text) if when_text
               d["item"] = item if item
               d
             end
      return "" if dump.empty?
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(dump))}"
    end

    # A loop whose source resolved to ZERO items skips with its own dump
    # shape, distinct from both the false_condition skip and the All items
    # skipped aggregate: every module except debug carries changed: false,
    # skip_reason and skipped_reason, while real's _hide_in_debug trims a
    # debug: skip back to skipped_reason alone (live-verified vs 2.21.6).
    def self.skip_line_suffix_empty_loop(no_log : Bool = false, has_changed : Bool = true) : String
      return ResultDisplay.no_log_censored_suffix(has_changed ? false : nil) if no_log
      return "" unless RunOptions.verbosity >= 1
      dump = {"skipped_reason" => JSON::Any.new("No items in the list")} of String => JSON::Any
      if has_changed
        dump["changed"] = JSON::Any.new(false)
        dump["skip_reason"] = JSON::Any.new("No items in the list")
      end
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(dump))}"
    end

    # A fully-skipped loop's trailing line dump. Real's shape carries
    # "changed": false only when the per-item results themselves carried
    # changed (every module EXCEPT debug does - a skipped debug item's
    # displayed dump is just {false_condition, item}, live-verified vs
    # 2.19.11 across debug/fail/set_fact/assert/file/command/include_*).
    def self.skip_line_suffix_all_skipped(changed : Bool = true, no_log : Bool = false) : String
      return ResultDisplay.no_log_censored_suffix(changed ? false : nil) if no_log
      return "" unless RunOptions.verbosity >= 1
      dump = {"msg" => JSON::Any.new("All items skipped")} of String => JSON::Any
      dump["changed"] = JSON::Any.new(false) if changed
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(dump))}"
    end

    # Real's default callback dies exporting a result whose `no_log:`
    # templated to the omit sentinel, and prints no result line at all. Such
    # a result is recorded BEFORE ansible post-validates the keyword (a
    # `when:` skip, or a `when:`/loop-source failure, which all raise ahead
    # of that pass), so `Task.update_result_no_log` (playbook/base.py) stores
    # its internal `Sentinel` class in the result's `no_log` field; exporting
    # that result for the callback then raises `Type 'type' is unsupported
    # for variable storage`, and `TaskQueueManager.send_callback` reports the
    # failed dispatch instead of the line (live-verified vs ansible-core
    # 2.21.6, issue #2165 - the same crash as #852 - and #2378 for the
    # failed shape). A failure raised AFTER post-validation (a module's own
    # non-zero rc, an args-templating failure) carries a real bool in that
    # field instead and keeps its normal display, so callers must only take
    # this path for the pre-keyword shapes. The banner and the recap counters
    # are unaffected, only the result line - so this block takes its place,
    # deduplicated by full text like every other ansible warning.
    #
    # *method_name* names the callback method whose dispatch real reports:
    # v2_runner_on_skipped for a solo skip, v2_runner_item_on_skipped per
    # loop item, v2_runner_on_failed for a task-level failure.
    def self.emit_callback_dispatch_failure(method_name : String) : Nil
      ErrorBlock.emit_rendered_stderr(
        "[WARNING]: Callback dispatch '#{method_name}' failed for plugin 'default': Type 'type' is unsupported for variable storage.\n" \
        "\n" \
        "Callback dispatch '#{method_name}' failed for plugin 'default'.\n" \
        "\n" \
        "#{ErrorBlock::DIRECT_CAUSE}\n" \
        "\n" \
        "Type 'type' is unsupported for variable storage.\n" \
        "Origin: <unknown>\n" \
        "\n" \
        "<class 'ansible.module_utils.common.sentinel.Sentinel'>\n" \
        "\n"
      )
    end

    # Whether *task*'s `no_log:` is a template rendering to the omit
    # sentinel - the value that makes real's callback export crash (see
    # emit_callback_dispatch_failure), so its result line never prints. Any
    # other shape (a literal bool, or a template resolving to one) leaves
    # the result exportable. Rendered against *vars_context* when the caller
    # has the task's live vars; the minimal fallback resolves an undefined
    # name - the shape every observed case takes - to `omit` as well.
    def self.no_log_renders_omit?(task : Task?, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      expr = task.try(&.no_log_expr)
      return false unless expr
      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(false)} of String => JSON::Any
      VarSubstitutor.new(vars: vars).substitute(expr) == OMIT_SENTINEL
    end

    # Result marker recording whether real's callback dies exporting this
    # failure, decided where the task's live vars are available (the raise
    # sites) so a display reached later, without them, cannot fall back to
    # the undefined-name guess and swallow an error real prints. Always
    # written, value and all: a defined falsy no_log reaches display as an
    # ordinary failure. register: strips every `_ansible_*` key, so it
    # never reaches a registered var.
    CALLBACK_EXPORT_DROPPED_KEY = "_ansible_callback_export_dropped"

    def self.mark_callback_export(result : JSON::Any, dropped : Bool) : JSON::Any
      hash = result.as_h?.try(&.dup)
      return result unless hash
      hash[CALLBACK_EXPORT_DROPPED_KEY] = JSON::Any.new(dropped)
      JSON::Any.new(hash)
    end

    def self.callback_export_dropped?(result : JSON::Any) : Bool
      result.as_h?.try(&.[CALLBACK_EXPORT_DROPPED_KEY]?).try(&.as_bool?) == true
    end

    def self.callback_export_decided?(result : JSON::Any) : Bool
      result.as_h?.try(&.has_key?(CALLBACK_EXPORT_DROPPED_KEY)) == true
    end

    # Merge a loop item's bindings into a per-item result hash the way
    # Ansible's result export does. `UnifiedTaskResult.as_result_dict`
    # exports a field only when its value is not None, so a None item
    # keeps ansible_loop_var (a name string) in the dump while the item
    # key is omitted entirely - never `"item": null` (live-verified vs
    # 2.21.6: `with_items` over a null variable's failed item line is
    # {"ansible_loop_var": "item", "changed": false, "msg": ...}). The
    # item LABEL follows from the same drop: real's `_ansible_item_label`
    # is dropped too, its callback falls back to a missing `item`, and the
    # line still reads `(item=None)`.
    #
    # loop_control.index_var adds its own pair - the var's name under
    # `ansible_index_var` and the 0-based position under the var itself -
    # to every per-item export (live-verified vs 2.21.6: a looped
    # `command` failure under `index_var: domains_index` dumps
    # {"ansible_index_var": "domains_index", ..., "domains_index": 0}).
    # Unlike the item binding it survives a null item: real drops only
    # None-valued fields, and 0 is not None. Module results reach display
    # without any of these keys, so the caller supplies the position it
    # iterated.
    def self.merge_loop_item_bindings(hash : Hash(String, JSON::Any), item : JSON::Any, loop_var_name : String?, index_var_name : String? = nil, index : Int32? = nil) : Hash(String, JSON::Any)
      var_name = loop_var_name.try { |name| !name.empty? ? name : nil } || "item"
      hash["ansible_loop_var"] = JSON::Any.new(var_name)
      hash[var_name] = item unless item.raw.nil?
      if (index_var = index_var_name.try { |name| !name.empty? ? name : nil }) && (position = index)
        hash[index_var] = JSON::Any.new(position.to_i64)
        hash["ansible_index_var"] = JSON::Any.new(index_var)
      end
      hash
    end

    # The -v dump for a when:-false skipped item of a debug: task: real
    # shows ONLY {false_condition, item} - with the item under the CUSTOM
    # loop_var name when loop_control sets one, plus the index_var
    # binding when loop_control sets one - not the full cleaned skip
    # result every other module gets (live-verified vs 2.19.11 across
    # debug/fail/set_fact/assert/file/command/include_tasks/include_role,
    # with and without loop_control.loop_var/index_var).
    def self.skip_line_suffix_debug(when_text : String?, item : JSON::Any, idx : Int32, loop_var : String?, index_var : String?, no_log : Bool = false) : String
      return ResultDisplay.no_log_censored_suffix(nil) if no_log
      return "" unless RunOptions.verbosity >= 1
      dump = {} of String => JSON::Any
      dump["false_condition"] = when_value_json(when_text) if when_text
      # A null item is dropped by real's result export like every other
      # None-valued binding (see merge_loop_item_bindings), so this dump
      # can legitimately shrink to false_condition alone.
      dump[(loop_var && !loop_var.empty? ? loop_var : "item")] = item unless item.raw.nil?
      dump[index_var] = JSON::Any.new(idx.to_i64) if index_var
      return "" if dump.empty?
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(dump))}"
    end

    # The -v dump for a when:-false skipped item/task of a NON-debug
    # module: the full cleaned skip result - changed, skip_reason, and
    # false_condition (loop items additionally get ansible_loop_var + the
    # item via skip_result_suffix) (live-verified vs 2.19.11).
    def self.skipped_result_dump(false_condition : String?) : JSON::Any
      dump = {"changed"     => JSON::Any.new(false),
              "skip_reason" => JSON::Any.new("Conditional result was False")} of String => JSON::Any
      # Same raw-text convention as skip_line_suffix: a literal `false`
      # stays a bool, anything else keeps its string form.
      dump["false_condition"] = when_value_json(false_condition) if false_condition
      JSON::Any.new(dump)
    end

    # Single-line sorted JSON dump at -v/-vv; Ansible's pretty 4-space-indent
    # shape from -vvv up. Shared by every skip suffix helper.
    def self.dump_suffix(value : JSON::Any) : String
      RunOptions.verbosity >= 3 ? dump_pretty(value) : python_json_dump(value)
    end

    # The -v suffix for a skipped result that carries a full module payload
    # (check-mode skips, plugin-side skipped: results): real dumps the whole
    # cleaned result - the "skipped"/"failed" flags and the "invocation"
    # block are absent from the visible dump at -v/-vv (invocation only
    # shows at -vvv; live-verified vs 2.19.11). A looped skip's dump
    # additionally carries ansible_loop_var + the item, same as ok/changed
    # loop dumps, plus loop_control.index_var's pair.
    def self.skip_result_suffix(result : JSON::Any, item : JSON::Any? = nil, loop_var_name : String? = nil, index_var_name : String? = nil, index : Int32? = nil, module_name : String? = nil, no_log : Bool = false) : String
      return "" unless RunOptions.verbosity >= 1
      if no_log
        if module_name.try { |name| name.split(".").last == "debug" }
          return ResultDisplay.no_log_censored_suffix(nil)
        end
        changed = result.as_h?.try(&.has_key?("changed")) ? Krikri.result_changed_flag(result) : false
        return ResultDisplay.no_log_censored_suffix(changed)
      end
      top = result.as_h
      return "" if top.empty?
      cleaned = if module_name.try { |name| name.split(".").last == "debug" }
                  # The default callback's _clean_results runs debug's result
                  # through _hide_in_debug, which pops changed/failed/skipped
                  # (and the when:-skip `skip_reason`) but NOT debug's own
                  # `skipped_reason` - so a verbosity skip dumps only the
                  # reason at every -v level (live-verified vs 2.21.6).
                  top.reject("changed", "failed", "skipped", "skip_reason",
                    "invocation", "warnings", "deprecations",
                    "ansible_loop_var", "ansible_index_var", "ansible_loop")
                elsif RunOptions.verbosity >= 3
                  # `warnings` and `deprecations` are popped before the dump
                  # at every verbosity (2.21's _handle_warnings), so they
                  # never show even when invocation/diff are kept at -vvv.
                  top.reject("skipped", "skipped_reason", "failed", "warnings", "deprecations")
                else
                  top.reject("skipped", "skipped_reason", "failed", "invocation", "warnings", "deprecations")
                end
      if item
        cleaned = ResultDisplay.merge_loop_item_bindings(cleaned, item, loop_var_name, index_var_name, index)
      end
      return "" if cleaned.empty?
      " => #{ResultDisplay.dump_suffix(JSON::Any.new(cleaned))}"
    end

    # The implicit Gathering Facts task's fatal-line payload: the same
    # display stripping the task path's fatal dump applies (its failed/
    # skipped/exception and _ansible_* keys out at the top level, the
    # warning/deprecation lists out like _dump_results' "the stdout
    # callback should have already handled them" pops - nested
    # failed_modules payloads keep theirs, live-verified vs 2.21.6).
    def self.gather_fatal_dump(result : JSON::Any) : String
      if top = result.as_h?
        top = top.reject("deprecations", "warnings")
        top = top.reject("invocation") if Krikri::RunOptions.verbosity < 3
        result = JSON::Any.new(top)
      end
      dump_suffix(clean_for_display(result))
    end

    # The gather_facts action's failed_modules chain for the IMPLICIT
    # Gathering Facts task: the same two-segment "Action failed" chain and
    # per-module Sub-Event boxes the task path renders above (issue #3117),
    # minus the Origin the implicit task has no source position for
    # (live-verified vs 2.21.6).
    def self.emit_gather_module_failure_chain(result : JSON::Any) : Nil
      failed_modules = result["failed_modules"]?.try(&.as_h?) || return
      events = failed_modules_events(failed_modules)
      return if events.empty?
      message = "The following modules failed to execute: #{failed_modules.keys.join(", ")}."
      cause = ErrorBlock::Node.new(message, events: events)
      ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
        .with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, cause)))
    end

    # One Sub-Event per failed fact module, in failed_modules' own order -
    # real's captured-errors list is exactly that order, so two failing
    # modules print "Sub-Event 1 of 2"/"2 of 2" with each one's message
    # (live-verified vs 2.21.6).
    def self.failed_modules_events(failed_modules : Hash(String, JSON::Any)) : Array(ErrorBlock::Node)
      failed_modules.values.compact_map do |payload|
        detail = payload.as_h?.try(&.["msg"]?.try(&.as_s?))
        detail ? ErrorBlock::Node.new(detail) : nil
      end
    end

    # Warning texts already printed this run - the shared Display.warning
    # dedupe: real keys `_warns` on the FORMATTED "[WARNING]: {msg}" line
    # (utils/display.py _deduplicate, called at display time) and it is one
    # set across every warning source, so a message raised by a
    # controller-side action-plugin check and again by the module result it
    # also rides on prints ONCE (live-verified vs 2.19.11 with service's
    # "Ignoring \"pattern\" as it is not used in \"systemd\"", which krikri
    # emits from both the argspec validator and plugins/service's result
    # warnings). Keyed on the printed line, so differently-formatted
    # sources still collide exactly when real's would.
    @@warned_texts = Set(String).new

    # Ansible's format_event ends a multi-line warning with a blank line
    # (it appends "\n\n" when the message contains a newline, "\n" otherwise),
    # so a multi-line [WARNING] block is followed by one blank stderr line -
    # byte-verified against 2.19.11.
    def self.emit_display_warning(text : String) : Nil
      line = "[WARNING]: #{text.strip}"
      claim_dedupe(@@warned_texts, line) do
        emit_warning_stderr(line.colorize(:light_magenta).to_s)
        emit_warning_stderr("") if text.strip.includes?('\n')
      end
    end

    # A result's own `warnings` list, printed as `[WARNING]: <text>` on
    # stderr with each distinct text shown once per run - ansible's
    # Display.warning dedups on the message (live-verified vs 2.19.11 with
    # find's "Skipped '<path>' path due to this access issue"). EVERY
    # display path a module result can take owes this, which is why it is
    # one function: an executed result prints them ahead of its
    # ok:/changed:/fatal: line, and a result the MODULE itself reported as
    # skipped prints them ahead of its `skipping:` line (live-verified
    # against 2.21.6, issue #2526: the remote_tmp fallback warning a
    # check-mode-skipped `command:` emitted under a become_user with no
    # creatable home still reached the console, and only then the skip).
    def self.emit_result_warnings(result : JSON::Any, module_name : String? = nil) : Bool
      # The facts gatherer puts its interpreter-discovery note in the
      # result's `warnings` list bare, while the controller-side line for
      # the same note - printed from the sibling marker - carries the
      # "See https://..." help text. Real shows ONE [WARNING] line for it
      # (Display dedups the two per message), so the bare copy is skipped
      # here and the marker's fuller line is the one that prints.
      discovery_notes = result["_ansible_discovery_warning"]?.try(&.as_a?).try(&.compact_map(&.as_s?)) || [] of String
      raw_indices = result["_ansible_warning_raw_indices"]?.try(&.as_a?)
      # The marker indexes the MODULE's own warnings list, while the
      # controller may have prepended its interpreter-discovery note to
      # that list, so the position the marker names is counted over the
      # entries that are not discovery notes (the ones skipped below).
      visible_index = -1
      result["warnings"]?.try(&.as_a?).try &.each do |warning|
        # ansible-core 2.20's warnings wire form is a WarningSummary event
        # tree ({"event": {"msg": "hello"}, "__ansible_type": "WarningSummary"}),
        # which Display formats to the bare message via
        # format_event_brief_message; a plain string stays itself.
        text = warning.as_s? || warning.to_s
        if (h = warning.as_h?) && h.has_key?("event")
          if (eh = h["event"].as_h?)
            text = eh["msg"]?.try(&.as_s?) || text
          end
        end
        next if discovery_notes.any? { |note| note.starts_with?(text) }
        # debug's `var:` result now carries the real registered `warnings`
        # entries, while the console block with its Origin is printed by
        # emit_debug_template_error_warning / emit_debug_omit_warning just
        # below in display_result_measured. Skip printing those bare
        # marker duplicates here (the result keeps the list for register).
        next if debug_marker_warning?(result, module_name, text)
        visible_index += 1
        # A field-conversion warning (the async_status job-file
        # conversions) prints its full block: the one-line text, the
        # Origin line, the raw value and the help text, as ONE
        # display.warning call (trailing blank line included) -
        # live-verified vs 2.21.6. The raw value rides the sibling
        # `_ansible_conversion_obj` marker the plugin sets.
        if text.starts_with?("Value for result key '") &&
           (obj = result["_ansible_conversion_obj"]?.try(&.as_h?)) &&
           (entry = obj[text]?)
          full = conversion_block_text(text, entry)
          line = "[WARNING]: #{full}"
          claim_dedupe(@@warned_texts, line) do
            emit_warning_stderr(line.colorize(:light_magenta).to_s)
            # A multi-line warning message carries a trailing blank
            # line (Display adds it for embedded newlines).
            emit_warning_stderr("")
          end
          next
        end
        # A non-string leftover item (the deprecations conversion's
        # raw captured value) crashes the callback's .event read the
        # way real reports it - and the crash aborts that callback's
        # whole warnings walk, so the stringified tail item after it
        # never prints (live-verified vs 2.21.6: the dispatch failure
        # warning is the last line, no [WARNING]: 123 follows).
        raw_captured = raw_indices.try(&.any? { |raw_index| raw_index.as_i64? == visible_index.to_i64 }) == true
        unless !raw_captured && (warning.as_s? || warning.as_h?)
          emit_display_warning(callback_dispatch_failure_text(module_name, warning, Krikri.result_failed_flag(result)))
          return false
        end
        emit_display_warning(text)
      end
      true
    end

    # Whether *text* is one of the bare warning strings debug's action puts
    # in a var: result's registered `warnings` list and ResultDisplay's
    # own marker-driven emitters render with their Origin blocks.
    private def self.debug_marker_warning?(result : JSON::Any, module_name : String?, text : String) : Bool
      debug_result = !!(result["_ansible_debug_var_errors"]? || result["_ansible_debug_var_omitted"]?)
      if !debug_result && (name = module_name)
        debug_result = name.ends_with?("debug")
      end
      if !debug_result
        if results = result["results"]?.try(&.as_a?)
          debug_result = results.any? do |entry|
            hash = entry.as_h?
            hash ? (hash.has_key?("_ansible_debug_var_errors") || hash.has_key?("_ansible_debug_var_omitted")) : false
          end
        end
      end
      return false unless debug_result
      text.starts_with?("Encountered ") ||
        text.starts_with?("The result of the `var` expression could not be omitted")
    end

    # The full display block for one field-conversion warning: the
    # one-line text, Origin: <unknown>, the raw obj dump and the
    # help_text sentence, joined the way Display.warning renders a
    # multi-line message (one [WARNING] header, blank lines inside).
    private def self.conversion_block_text(line : String, obj : JSON::Any) : String
      key = line[/result key '([^']+)'/, 1]? || ""
      help = case key
             when "rc"                            then "int"
             when "warnings", "deprecations"      then "list"
             when "changed", "failed", "finished" then "bool"
             else
               line[/was converted to ([^.]+)\./, 1]? || (line[/of type (.+?) was/, 1]? || "")
             end
      "#{line}\nOrigin: <unknown>\n\n#{conversion_obj_dump(obj)}\n\nValues for result key '#{key}' must be of type #{help}."
    end

    private def self.conversion_obj_dump(value : JSON::Any) : String
      text = case raw = value.raw
             when Nil                                       then "None"
             when String                                    then raw
             when Hash(String, JSON::Any), Array(JSON::Any) then python_repr(value)
             when Bool                                      then raw ? "True" : "False"
             when Int64                                     then raw.to_s
             when Float64                                   then Krikri::PyDump.py_float_str(raw)
             else                                                value.to_s
             end
      shorten_event_source(text)
    end

    # The callback dispatch failure real prints when a warnings item
    # is not a WarningSummary (its .event read raises): the module
    # name is the task's, carried on the result by the display call.
    private def self.callback_dispatch_failure_text(module_name : String?, item : JSON::Any, failed : Bool = false) : String
      callback = failed ? "v2_runner_on_failed" : "v2_runner_on_ok"
      "Callback dispatch '#{callback}' failed for plugin 'default': '#{AsyncJobs.type_name(item)}' object has no attribute 'event'"
    end

    # A loop_control.label that cannot template: ansible-core 2.21's
    # TaskExecutor._populate_item_label catches every template error there
    # and only WARNS, keeping the raw loop value as that item's label, so
    # the task itself still runs and fails or not on its own merits (2.19
    # failed the item instead). The warning is Display.error_as_warning:
    # the head line folds the full exception text onto the label message,
    # then the second record (the wrapper, at the label VALUE token's
    # Origin) and, for a plugin failure that chained an underlying Python
    # cause, a third Origin-less `<<< caused by >>>` record - live-verified
    # against 2.21.6 (issue #2413: veselahouba.docker_container's
    # `label: "{{ instance.name }}"` over the {} that with_items: of the
    # empty `docker_containers: {}` produces; and the filter/test wrapper
    # forms for #3614). The formatted message is the run-wide dedupe key,
    # as Display formats and dedupes the whole multi-line warning.
    def self.emit_loop_label_failure_warning(path : String?, source_line : Int32, label : String, detail : String, cause : String? = nil) : Nil
      origin = param_value_origin(path, source_line, "label", text: label)
      wrapper, split_cause = PluginFailure.split_chain(detail)
      cause_text = split_cause || cause
      cause_text = nil if cause_text && (cause_text.empty? || cause_text == detail)
      event = ErrorBlock::Node.new("Failed to template loop_control label.", source_context: origin)
      if cause_text
        if split_cause.nil?
          if detail.ends_with?(": #{cause_text}")
            wrapper = detail[0, detail.size - cause_text.size - 2].rstrip(". ") + "."
          else
            wrapper = detail
          end
        end
        child = ErrorBlock::Node.new(wrapper)
        child.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(cause_text, source_context: ""))
        event.with_chain(ErrorBlock::DIRECT_CAUSE, true, child)
      else
        event.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(detail))
      end
      text = "[WARNING]: " + ErrorBlock.format_event(event)
      claim_dedupe(@@warned_texts, text) do
        replay_captured_warning(text.colorize(:light_magenta).to_s)
      end
    end

    # One deprecation block a capture held back instead of printing it: the
    # dedupe set its key belongs to, that key, and the exact lines it would
    # have written. The dedupe claim is applied at REPLAY time, never at
    # capture time, so a capture whose text is never replayed - a batch
    # member an earlier member's failure keeps the play from ever reaching -
    # leaves no trace in the run-wide sets and a later real read of the same
    # origin still prints (issue #979).
    #
    # `entry` is the same block in the shape ansible files on the task
    # result's own `deprecations` list: real's TaskExecutor collects every
    # controller-side deprecation raised while the task runs (a when:
    # clause reading a top-level fact, issue #1351) into the result, so a
    # `register:` of that task carries it - independent of the console
    # dedupe, which only suppresses the printed block (live-verified vs
    # 2.21.6: two tasks reading the same clause Origin both register an
    # entry while the second prints no block). nil for a block real never
    # files on the result.
    record PendingDeprecation, dedupe : Set(String), key : String, lines : Array(String), entry : JSON::Any? = nil

    # Fiber-scoped stack of active stderr captures: real prints a task's
    # warnings and deprecations at display time, i.e. only when that task is
    # actually reached, but krikri's batch-build evaluates every group
    # member's when: and prepares its action up front (a template: renders
    # on the controller there) - emitters that fire during that preparation
    # (issue #489's authorized_key jinja-constant warning, an
    # INJECT_FACTS_AS_VARS or play_hosts read in a never-reached member's
    # when: or template, issue #979) would surface ahead of earlier members'
    # output and for tasks that never run. Capturing during the build and
    # re-emitting at consumption restores real's ordering; dropping a never
    # reached member's capture restores real's silence. A stack, like the
    # substitutor's fiber-scoped stacks, so a nested capture keeps its own
    # text; with no capture active the write is byte-identical to a plain
    # STDERR.puts.
    class StderrCapture
      # Captured output in emission order: literal text a warning emitter
      # already deduped and formatted, and deprecation blocks held back for
      # replay.
      getter parts = [] of String | PendingDeprecation
    end

    @@stderr_warning_captures = {} of Fiber => Array(StderrCapture)

    # Shared stderr funnel for the warning emitters (display warnings
    # and the jinja-constant block alike): appends the exact would-be
    # stderr text, newlines included, to the innermost active capture
    # instead of writing STDERR when one is active on the current fiber.
    def self.emit_warning_stderr(text : String) : Nil
      if frames = @@stderr_warning_captures[Fiber.current]?
        frames.last.parts << "#{text}\n"
      else
        STDERR.puts text
      end
    end

    # #CapturedStderr#replay_into_current_context' two halves: an
    # already-formatted part goes back through the innermost active
    # window (a batch build's stderr capture, else the console), and a
    # held deprecation is routed the same way before falling back to the
    # claim-and-print replay. Text keeps its own newlines, so it is
    # appended verbatim rather than through the #emit_warning_stderr
    # funnel.
    def self.replay_captured_warning(text : String) : Nil
      if frames = @@stderr_warning_captures[Fiber.current]?
        frames.last.parts << text
      else
        STDERR.print text
      end
    end

    def self.replay_captured_deprecation(pending : PendingDeprecation) : Nil
      if frames = @@stderr_warning_captures[Fiber.current]?
        frames.last.parts << pending
        return
      end
      if frames = @@task_deprecation_captures[Fiber.current]?
        unless frames.empty?
          frames.last << pending
          return
        end
      end
      replay_deprecation(pending)
    end

    # Serializes "claim the dedupe key, then print" across the fibers of a
    # --forks run for every dedupe this display claims - deprecation
    # blocks, core deprecations and plain [WARNING] blocks alike - and a
    # replayed block claims late.
    DISPLAY_DEDUPE_MUTEX = Mutex.new

    # Claims one run-wide display dedupe key under DISPLAY_DEDUPE_MUTEX, so
    # no emitter can claim a key outside the critical section its print
    # takes: a bare `Set#add?` ahead of the print lets two fibers of a
    # --forks run both win one key and each print the block, where real
    # prints once (issue #1746). The block form is for a key whose block
    # prints right here, so claim and print stay one critical section; the
    # bool form is for a key whose print later claims a second key through
    # this same mutex, now or at replay - never wrap a path that takes the
    # mutex itself, Crystal's Mutex is not reentrant. The executor's other
    # warning sets (module/loop error chains, handler warnings) still claim
    # with a bare `add?`; route them here too when their races matter.
    def self.claim_dedupe(dedupe : Set(String), key : String) : Bool
      DISPLAY_DEDUPE_MUTEX.synchronize { dedupe.add?(key) }
    end

    def self.claim_dedupe(dedupe : Set(String), key : String, & : -> _) : Nil
      DISPLAY_DEDUPE_MUTEX.synchronize do
        next unless dedupe.add?(key)
        yield
      end
    end

    # The deprecation counterpart of the funnel above: with a capture active
    # the block is held back (see PendingDeprecation), otherwise it claims
    # its dedupe key and prints - unchanged for every path that never
    # batches.
    def self.emit_or_defer_deprecation(dedupe : Set(String), key : String, lines : Array(String), entry : JSON::Any? = nil) : Nil
      if frames = @@stderr_warning_captures[Fiber.current]?
        frames.last.parts << PendingDeprecation.new(dedupe, key, lines, entry)
        return
      end
      # A task `vars:` value rendering eagerly at vars-context build: real
      # templates it only at the render that consumes it, so the block
      # replays there (see #begin_eager_var_deprecation_capture).
      if capture_eager_var_deprecation(-> { emit_or_defer_deprecation(dedupe, key, lines, entry) })
        return
      end
      # DEPRECATION_WARNINGS is checked where the block would PRINT, never
      # where it is captured: the capture above still carries *entry*, so a
      # task's `register:` keeps the deprecation real also keeps.
      return unless Krikri::DeprecationHint.enabled?
      claim_dedupe(dedupe, key) do
        emit_deprecation_hint
        lines.each { |line| emit_warning_stderr(line) }
      end
    end

    # A deprecation that must keep its position relative to the fact/vars
    # reads around it: those two are held by the include-deferral scope
    # (#begin_deferred_fact_deprecations) and by the task's own deprecation
    # window (#hold_task_deprecation), so routing this block through only
    # the stderr funnel replays it AHEAD of them however early it was
    # raised. The conditional-as-template block needs that: real raises it
    # after the conditional rendered, i.e. right after the fact read's
    # block, and both replay in that order (issue #1800).
    def self.emit_or_hold_deprecation(dedupe : Set(String), key : String, lines : Array(String), entry : JSON::Any? = nil) : Nil
      if buffers = @@deferred_fact_deprecations[Fiber.current]?
        unless buffers.empty?
          buffers.last << -> { emit_or_defer_deprecation(dedupe, key, lines, entry) }
          return
        end
      end
      return if hold_task_deprecation(dedupe, key, lines, entry)
      emit_or_defer_deprecation(dedupe, key, lines, entry)
    end

    # Replays one held-back block when its task is finally reached: the
    # claim happens here, so an origin a dropped capture merely prepared is
    # still free to print for the read that really happens.
    def self.replay_deprecation(pending : PendingDeprecation) : Nil
      return unless Krikri::DeprecationHint.enabled?
      claim_dedupe(pending.dedupe, pending.key) do
        emit_deprecation_hint
        pending.lines.each { |line| emit_warning_stderr(line) }
      end
    end

    # What one capture window produced, in emission order. #emit prints it,
    # claiming each deprecation block as it goes; #text is the literal
    # warning text alone.
    record CapturedStderr, capture : StderrCapture do
      def emit : Nil
        capture.parts.each do |part|
          case part
          when PendingDeprecation then ResultDisplay.replay_deprecation(part)
          else                         STDERR.print part
          end
        end
      end

      # Issue #1138: the batch build's held deprecation blocks must display
      # AFTER the task's module warnings, where real's callback puts them -
      # so a consuming result emits only the plain warning text here and
      # hands the held blocks to the display point via
      # ResultDisplay.defer_captured_deprecations_for_display. A skipped
      # member (no result, no display) keeps #emit's full order: its blocks
      # print before its own skipping line.
      def emit_warnings_only : Nil
        capture.parts.each do |part|
          STDERR.print part unless part.is_a?(PendingDeprecation)
        end
      end

      def pending_deprecations : Array(PendingDeprecation)
        capture.parts.select(PendingDeprecation)
      end

      # Re-emits this capture into whatever window is active NOW instead
      # of printing outright: the pre-upload probe's own `when:`
      # evaluation is carried to the task's display point, where the
      # batch build's stderr capture or the task's deprecation window
      # must receive it exactly as the evaluation would have raised it
      # there (issue #1745).
      def replay_into_current_context : Nil
        capture.parts.each do |part|
          case part
          when PendingDeprecation then ResultDisplay.replay_captured_deprecation(part)
          else                         ResultDisplay.replay_captured_warning(part)
          end
        end
      end

      def text : String
        String.build do |io|
          capture.parts.each { |part| io << part if part.is_a?(String) }
        end
      end

      def empty? : Bool
        capture.parts.empty?
      end
    end

    # Runs *block* with stderr captured on the current fiber and returns what
    # it produced; the caller decides whether/when to emit it.
    def self.capture_stderr(&block : -> _) : CapturedStderr
      capture = StderrCapture.new
      fiber = Fiber.current
      (@@stderr_warning_captures[fiber] ||= Array(StderrCapture).new) << capture
      begin
        block.call
      ensure
        frames = @@stderr_warning_captures[fiber]
        frames.pop
        @@stderr_warning_captures.delete(fiber) if frames.empty?
      end
      CapturedStderr.new(capture)
    end

    # Runs *block* with warning output captured and returns exactly the text
    # that would have gone to STDERR (empty when nothing warned). A
    # deprecation block raised in the window is dropped unclaimed - a caller
    # that will replay the output wants #capture_stderr.
    def self.capture_stderr_warnings(&block : -> _) : String
      capture_stderr { block.call }.text
    end

    # Core-emitted deprecation lines already printed this run (real
    # Display._deprecated dedups on the formatted message); the one-time
    # "Deprecation warnings can be disabled" hint Ansible prints before the
    # first deprecation of a run is claimed through DeprecationHint.claim so
    # the parse-time emitters share the same single-hint-per-run flag.
    @@deprecation_texts = Set(String).new

    # One core-side param deprecation (the module bootstrap's
    # removed_in_version warning, or a result's `_ansible_core_deprecations`
    # entry) on stderr - deduped per distinct text, with the one-time
    # "can be disabled" hint before the first one. Also called directly
    # from the argspec validator (a removed param deprecates when the
    # module's run returns - see validate's deprecation gate).
    #
    # Through the capture funnel like every other deprecation block: the
    # batch build prepares its later members up front, so a core
    # deprecation such a preparation raises - a custom filter_plugins
    # file's import deprecation, issue #1565 - has to wait for its own
    # task's display point, where real's DeferredWarningContext shows it,
    # instead of printing ahead of every member that runs.
    def self.emit_core_deprecation(text : String) : Nil
      line = "[DEPRECATION WARNING]: #{text}"
      emit_or_defer_deprecation(@@deprecation_texts, line, [line.colorize(:light_magenta).to_s])
    end

    # Emit module-reported `deprecations` entries from a task result the
    # way real's CallbackBase._handle_warnings walks result.deprecations:
    # each entry is formatted to Display's console sentence (msg + the
    # removal sentence derived from deprecator/collection/version/date) and
    # routed through the shared core-deprecation emitter (disable hint,
    # run-wide dedupe, capture/defer ordering). Entries already represented
    # by the `_ansible_core_deprecations` / `_ansible_job_deprecations`
    # console markers or by the leading controller-side entries are skipped,
    # and an uncaught module crash shows nothing (Ansible's crash wrapper
    # rebuilds the result without its collected deprecations).
    private def self.emit_result_deprecation_entries(result : JSON::Any) : Nil
      return if module_crash_result?(result)
      entries = result["deprecations"]?.try(&.as_a?) || return
      # Leading controller-side entries were already rendered (with their
      # Origin blocks) by the task capture window; the `_ansible_core_*` /
      # `_ansible_job_deprecations` markers cover the module-result entries
      # their console texts were built from, in the same order. Only
      # entries beyond those counts are module-reported deprecations that
      # no console marker/message path emitted yet.
      skip = (result["_ansible_controller_deprecations"]?.try(&.as_i?) || 0).to_i32
      core_count = result["_ansible_core_deprecations"]?.try(&.as_a?).try(&.size) || 0
      job_count = result["_ansible_job_deprecations"]?.try(&.as_a?).try(&.size) || 0
      covered = skip + core_count + job_count
      entries.each_with_index do |entry, idx|
        next if idx < covered
        text = if (raw = entry.as_s?)
                 raw
               elsif (hash = entry.as_h?)
                 deprecation_entry_console_text(hash)
               else
                 entry.to_s
               end
        next if text.nil? || text.empty?
        emit_core_deprecation(text)
      end
    end

    # One result `deprecations` dict -> ansible-core 2.21's Display console
    # sentence (the same wording the module Python shim builds: msg + the
    # removal sentence naming the deprecator/collection/version/date + any
    # help_text).
    private def self.deprecation_entry_console_text(entry : Hash(String, JSON::Any)) : String
      msg = entry["msg"]?.try(&.as_s?) || entry.to_s
      version = entry["version"]?.try(&.as_s?)
      date = entry["date"]?.try(&.as_s?)
      help_text = entry["help_text"]?.try(&.as_s?)
      collection_name = entry["collection_name"]?.try(&.as_s?)
      resolved_name : String? = nil
      plugin_type : String? = nil
      if dep = entry["deprecator"]?.try(&.as_h?)
        resolved_name = dep["resolved_name"]?.try(&.as_s?)
        plugin_type = dep["type"]?.try(&.as_s?)
      elsif collection_name
        resolved_name = collection_name
      end
      plug = plugin_type
      collection = if plug.nil? || plug.empty?
                     resolved_name
                   elsif resolved_name == "ansible.builtin"
                     "ansible.builtin"
                   else
                     parts = (resolved_name || "").split('.')
                     parts.size > 2 ? parts[0, 2].join('.') : nil
                   end
      plugin_fragment = if plug.nil? || plug.empty?
                          ""
                        elsif resolved_name == "ansible.builtin"
                          type_name = plug == "module" ? "module" : "#{plug} plugin"
                          "the #{type_name} API"
                        else
                          parts = (resolved_name || "").split('.')
                          plugin_name = parts.last? || ""
                          type_name = plug == "module" ? "module" : "#{plug} plugin"
                          "#{type_name} #{python_repr_string(plugin_name)}"
                        end
      plugin_fragment = "#{plugin_fragment} in" if collection && !plugin_fragment.empty?
      collection_fragment = if collection == "ansible.builtin"
                              "ansible-core"
                            elsif collection
                              "collection #{python_repr_string(collection)}"
                            else
                              ""
                            end
      when_fragment = if collection.nil?
                        "in the future"
                      elsif date && !date.empty?
                        "in a release after #{date}"
                      elsif version && !version.empty?
                        "version #{version}"
                      else
                        "in a future release"
                      end
      from_fragment = (!plugin_fragment.empty? || !collection_fragment.empty?) ? "from" : ""
      removal = "This feature will be removed"
      [from_fragment, plugin_fragment, collection_fragment, when_fragment].each do |part|
        removal += " #{part}" unless part.empty?
      end
      removal += "."
      text = deprecation_join_sentences(msg, removal)
      if help_text && !help_text.empty?
        text = deprecation_join_sentences(text, help_text)
      end
      text
    end

    private def self.deprecation_join_sentences(first : String, second : String) : String
      left = first.strip
      right = second.strip
      left += "." unless left.empty? || left.ends_with?('!') || left.ends_with?('?') || left.ends_with?('.')
      right += "." unless right.empty? || right.ends_with?('!') || right.ends_with?('?') || right.ends_with?('.')
      return left if right.empty?
      return right if left.empty?
      "#{left} #{right}"
    end

    # A core deprecation carrying ansible-core 2.21's Origin block: the
    # warning line, then `Origin: <origin>`, then a blank line, then -
    # only when *payload* is given - the payload line and another blank
    # line. Live-captured from 2.21.6 for a deprecated callback selected
    # from the environment: the env-origin form repeats the configured
    # value as a payload, while a config-file origin prints no payload.
    # Deduped on the whole emitted shape, like emit_core_deprecation.
    def self.emit_deprecation_with_origin(text : String, origin : String, payload : String? = nil) : Nil
      return unless Krikri::DeprecationHint.enabled?
      line = "[DEPRECATION WARNING]: #{text}"
      key = payload ? "#{line}\n#{origin}\n#{payload}" : "#{line}\n#{origin}"
      claim_dedupe(@@deprecation_texts, key) do
        emit_deprecation_hint
        STDERR.puts line.colorize(:light_magenta)
        STDERR.puts "Origin: #{origin}".colorize(:light_magenta)
        STDERR.puts
        if payload
          STDERR.puts payload.colorize(:light_magenta)
          STDERR.puts
        end
      end
    end

    # A core deprecation whose Origin real renders as a whole SourceContext
    # block: the warning line, `Origin: ...`, a blank line, then the
    # annotated source excerpt (or, for an untagged value, `<unknown>` and
    # the value's own Python repr) and one closing blank line. Used by the
    # filters that hand `display.deprecated` the VALUE they ignored
    # (from_yaml/from_yaml_all's non-string input), where the Origin is the
    # value's tag rather than a templating site. Deduped on the whole
    # formatted block, like emit_deprecation_with_origin and real's
    # Display._deprecations.
    def self.emit_deprecation_with_source_block(text : String, source_block : String) : Nil
      lines = ["[DEPRECATION WARNING]: #{text}".colorize(:light_magenta).to_s]
      source_block.split('\n').each do |line|
        lines << (line.empty? ? "" : line.colorize(:light_magenta).to_s)
      end
      lines << ""
      emit_or_defer_deprecation(@@deprecation_texts, "#{text}\n#{source_block}", lines)
    end

    # The template lookup's deprecated options, as ansible-core 2.21.6's
    # lookup plugin DOCUMENTATION marks them (convert_data and
    # jinja2_native, both removed in 2.23 and both unused by the plugin
    # already). Ansible reports each one the moment the plugin's
    # set_options sees it as a DIRECT kwarg - so `convert_data=False`
    # warns even though False is the option's own default, and the warning
    # still prints when the lookup then fails to find its template
    # (live-verified 2.21.6, issue #1252: dubzland.hostname's three
    # `lookup("template", ..., convert_data=False)` calls). The message
    # body carries a newline between the reason and the alternatives, and
    # a multi-line message is followed by one blank line; Display dedups
    # the formatted block, so each option prints once per run.
    TEMPLATE_LOOKUP_DEPRECATED_OPTIONS = {
      "convert_data"  => "Jinja2 native mode is now the default and only option, which is mutually exclusive with this option.",
      "jinja2_native" => "Jinja2 native mode is now the default and only option.",
    }

    @@template_lookup_option_deprecation_texts = Set(String).new

    def self.emit_template_lookup_option_deprecations(option_names : Array(String)) : Nil
      TEMPLATE_LOOKUP_DEPRECATED_OPTIONS.each do |option, alternatives|
        next unless option_names.includes?(option)
        lines = [
          "[DEPRECATION WARNING]: #{option} option. Reason: This option is no longer used in the Ansible Core code base.".colorize(:light_magenta).to_s,
          "Alternatives: #{alternatives} This feature will be removed from lookup plugin 'template' in ansible-core version 2.23.".colorize(:light_magenta).to_s,
          "",
        ]
        key = lines.join("\n")
        next if hold_task_deprecation(@@template_lookup_option_deprecation_texts, key, lines)
        emit_or_defer_deprecation(@@template_lookup_option_deprecation_texts, key, lines)
      end
    end

    # ConfigManager reports a deprecated config definition the moment a
    # non-default value is read (base.yml's DEFAULT_MANAGED_STR: deprecated
    # in 2.23), so rendering a template with ansible_managed undefined
    # prints this block only when ansible.cfg overrides the setting.
    DEFAULT_MANAGED_STR_DEPRECATION_LINES = [
      "[DEPRECATION WARNING]: DEFAULT_MANAGED_STR option. Reason: The `ansible_managed` variable can be set just like any other variable, or a different variable can be used.",
      "Alternatives: Set the `ansible_managed` variable, or use any custom variable in templates. This feature will be removed from ansible-core version 2.23.",
      "",
    ]

    @@default_managed_str_deprecation_texts = Set(String).new

    def self.emit_default_managed_str_deprecation : Nil
      lines = DEFAULT_MANAGED_STR_DEPRECATION_LINES.map { |line| line.colorize(:light_magenta).to_s }
      key = lines.join("\n")
      return if hold_task_deprecation(@@default_managed_str_deprecation_texts, key, lines)
      emit_or_defer_deprecation(@@default_managed_str_deprecation_texts, key, lines)
    end

    # The bare-string `ignore_files:` deprecation (include_vars.py's
    # _set_dir_defaults): the console line, then - real passes the argument
    # VALUE as display.deprecated's `obj` - the value token's own Source
    # block and ansible's help line (live-verified vs 2.21.6: the Origin
    # names the `ignore_files:` value column and the block closes with
    # "Use a list of strings instead."). Deduped per distinct Origin like
    # the fact-read blocks; *origin* nil (a value krikri cannot place)
    # prints the bare line rather than mislabeling.
    IGNORE_FILES_DEPRECATION_MSG  = "Specifying 'ignore_files' as a string is deprecated."
    IGNORE_FILES_DEPRECATION_TEXT = "#{IGNORE_FILES_DEPRECATION_MSG} This feature will be removed from action plugin 'include_vars' in ansible-core version 2.24."

    @@ignore_files_deprecation_origins = Set(String).new

    def self.emit_include_vars_ignore_files_deprecation(origin : String?) : Nil
      key = origin || IGNORE_FILES_DEPRECATION_TEXT
      lines = [
        "[DEPRECATION WARNING]: #{IGNORE_FILES_DEPRECATION_TEXT}".colorize(:light_magenta).to_s,
      ]
      if origin
        lines << origin.colorize(:light_magenta).to_s
        lines << ""
      end
      lines << "Use a list of strings instead.".colorize(:light_magenta).to_s
      lines << ""
      entry = ModuleUtilsDeprecations.deprecation_result_entry(IGNORE_FILES_DEPRECATION_MSG)
      return if hold_task_deprecation(@@ignore_files_deprecation_origins, key, lines, entry)
      emit_or_defer_deprecation(@@ignore_files_deprecation_origins, key, lines, entry)
    end

    # The one-time "can be disabled" hint Ansible prints before a run's
    # first deprecation of ANY kind - shared by every deprecation emitter
    # so a later source never repeats it. Only ever printed alongside a
    # block that actually prints, so a batch member the play never reaches
    # cannot spend it (see #emit_or_defer_deprecation).
    private def self.emit_deprecation_hint : Nil
      return unless Krikri::DeprecationHint.claim
      emit_warning_stderr("[WARNING]: #{DeprecationHint::HINT_TEXT}".colorize(:light_magenta).to_s)
    end

    # The `play_hosts` magic variable's READ deprecation (ansible-core
    # 2.19.11 emits the block below each time a template resolves the
    # variable, deduplicated per distinct Origin per run - the same
    # template read by two tasks prints once, two different templates
    # print twice). *origin* is the fully formatted Origin block - the
    # template path alone for a template-file read, param_value_origin's
    # excerpt-and-caret block for a task param read; nil (a read whose
    # Origin krikri does not reproduce - a vars file, a when:) stays
    # silent rather than mis-attribute the warning. Dedup keyed on the
    # Origin string, the same per-Origin pattern the lookup dispatch's
    # Jinja-const warning uses.
    @@play_hosts_deprecation_origins = Set(String).new

    def self.emit_play_hosts_deprecation(origin : String?) : Nil
      return unless origin
      lines = [
        "[DEPRECATION WARNING]: The `play_hosts` magic variable is deprecated. This feature will be removed from ansible-core version 2.23.".colorize(:light_magenta).to_s,
        origin.colorize(:light_magenta).to_s,
        "",
        "Use `ansible_play_batch` instead.".colorize(:light_magenta).to_s,
        "",
      ]
      entry = ModuleUtilsDeprecations.deprecation_result_entry("The `play_hosts` magic variable is deprecated.", "2.23")
      return if hold_task_deprecation(@@play_hosts_deprecation_origins, origin, lines, entry)
      emit_or_defer_deprecation(@@play_hosts_deprecation_origins, origin, lines, entry)
    end

    # ansible-core 2.21 tags the `skipped_reason` a zero-item loop's
    # aggregate carries with deprecate_value (task_executor.py's
    # set_skipped('No items in the list', include_skipped_reason=True)),
    # so every templating operation that CONSUMES that value prints this
    # block, deduplicated per Origin exactly like the play_hosts read
    # above.
    # The tag rides the leaf, so it fires wherever the value survives - a
    # set_fact copy, a combine()d copy, a whole-container render, the
    # leaf itself - while the same container's other leaves stay silent
    # (live-verified against 2.21.6: `{{ r }}` and `{{ r.skipped_reason
    # }}` warn, `{{ r.results }}`, `{{ r.changed }}` and
    # `{{ r.skip_reason }}` do not). krikri has no tag to carry through
    # JSON, so the executor records the reason text the one path that
    # tags anything emits, and the value-shape checks below treat a
    # result carrying that exact text as deprecated.
    @@deprecated_skipped_reasons = Set(String).new
    @@skipped_reason_deprecation_origins = Set(String).new

    def self.mark_deprecated_skipped_reason(reason : String) : Nil
      @@deprecated_skipped_reasons.add(reason)
    end

    # A `when:`/`changed_when:`/`assert:` expression is ONE templating
    # operation in real, so only ITS OWN result is finalized - which is
    # what reveals a tagged leaf - never an operand evaluated on the way
    # there (live-verified against 2.21.6: `when: r` and `when: r or
    # false` warn because the aggregate IS the expression's result, while
    # `when: r and r.changed` and `when: not r` warn not at all). krikri
    # evaluates such an operand through a structured evaluation of its
    # own, which cannot tell "this container is the operation's result"
    # from "this container merely fed an operator", so the conditional
    # layer brackets the nested operand evaluations with this.
    @@suppressed_container_read_deprecations = {} of Fiber => Int32

    def self.suppress_container_read_deprecation(& : -> T) : T forall T
      fiber = Fiber.current
      depth = @@suppressed_container_read_deprecations[fiber]? || 0
      @@suppressed_container_read_deprecations[fiber] = depth + 1
      begin
        yield
      ensure
        if depth == 0
          @@suppressed_container_read_deprecations.delete(fiber)
        else
          @@suppressed_container_read_deprecations[fiber] = depth
        end
      end
    end

    def self.container_read_deprecation_suppressed? : Bool
      (@@suppressed_container_read_deprecations[Fiber.current]? || 0) > 0
    end

    # Whether *value* is a result whose `skipped_reason` carries a
    # deprecated reason - the whole-value read real warns for.
    def self.deprecated_skipped_reason_result?(value : JSON::Any) : Bool
      return false if @@deprecated_skipped_reasons.empty?
      hash = value.as_h? || return false
      reason = hash["skipped_reason"]?.try(&.as_s?) || return false
      @@deprecated_skipped_reasons.includes?(reason)
    end

    # Whether rendered TEXT carries a deprecated `skipped_reason`
    # key/value pair - a container stringified by a template operation
    # (Python repr in mixed text, JSON through to_json), which real
    # warns for because serializing the container reveals the tagged
    # leaf.
    def self.deprecated_skipped_reason_rendered?(text : String) : Bool
      return false if @@deprecated_skipped_reasons.empty?
      return false unless text.includes?("skipped_reason")
      @@deprecated_skipped_reasons.any? do |reason|
        text.includes?("'skipped_reason': '#{reason}'") || text.includes?(%("skipped_reason": "#{reason}"))
      end
    end

    # Whether *value* - a templating operation's result - carries the
    # deprecated `skipped_reason` leaf: either the result itself (`{{ r }}`
    # evaluated natively, `debug: var=r`) or text a container was
    # serialized into (`{{ r | to_json }}`).
    def self.deprecated_skipped_reason_read?(value : JSON::Any) : Bool
      return true if deprecated_skipped_reason_result?(value)
      text = value.as_s? || return false
      deprecated_skipped_reason_rendered?(text)
    end

    def self.emit_skipped_reason_deprecation(origin : String?) : Nil
      return unless origin
      lines = [
        "[DEPRECATION WARNING]: The 'skipped_reason' value is deprecated. This feature will be removed from ansible-core version 2.24.".colorize(:light_magenta).to_s,
        origin.colorize(:light_magenta).to_s,
        "",
        "Use 'skip_reason' instead.".colorize(:light_magenta).to_s,
        "",
      ]
      entry = ModuleUtilsDeprecations.deprecation_result_entry("The 'skipped_reason' value is deprecated.", "2.24")
      return if hold_task_deprecation(@@skipped_reason_deprecation_origins, origin, lines, entry)
      emit_or_defer_deprecation(@@skipped_reason_deprecation_origins, origin, lines, entry)
    end

    # The INJECT_FACTS_AS_VARS deprecation (ansible-core 2.21): reading a
    # gathered fact's top-level `ansible_`-prefixed spelling from any
    # template prints this block, deduplicated per distinct Origin per run
    # exactly like the play_hosts read above - two hosts, or a loop, or
    # several fact names inside one template all share one warning,
    # while a second template printing at its own Origin gets its own
    # (live-verified against 2.21.6).
    @@top_level_fact_deprecation_origins = Set(String).new
    TOP_LEVEL_FACT_DEPRECATION_MSG  = "INJECT_FACTS_AS_VARS default to `True` is deprecated, top-level facts will not be auto injected after the change."
    TOP_LEVEL_FACT_DEPRECATION_TEXT = "#{TOP_LEVEL_FACT_DEPRECATION_MSG} This feature will be removed from ansible-core version 2.24."

    # The buffer behind #begin_deferred_fact_deprecations: one entry per
    # open deferral scope on this fiber, so a nested scope pops back to its
    # caller's buffer. Each held-back READ is stored as its own replay
    # closure so it re-emits as its own block kind - a deferred `when:`
    # reading both a top-level fact and the `vars` dict replays one block
    # each, in the order they were read.
    @@deferred_fact_deprecations = {} of Fiber => Array(Array(Proc(Nil)))

    # ansible-core templates a task-level `vars:` value LAZILY, at whichever
    # render CONSUMES the value, so every deprecation that value's own
    # template raises belongs to that consuming render's position, in the
    # order the eager pre-render here (TaskExecutor#render_task_vars) raised
    # it - a fact read (issue #1022), the `vars`-dict read (issue #1028),
    # and the import-time block a `filter_plugins/*.py` scan prints when the
    # pre-render happens to be the run's first filter-bearing compile
    # (issue #2262: bodsch.mariadb's task-name render pre-rendered its
    # `params` value, printing the role's `_collections_compat` block ahead
    # of the name's own fact block). The eager pass records each block here
    # against the value's name; #flush_pending_eager_var_deprecations
    # replays them when the name next resolves.
    @@pending_eager_var_deprecations = {} of String => Array(Proc(Nil))
    # The defining position of the `vars:` declaration that recorded each
    # name's pending readings (see #declaration_owner). A later render of the
    # same name by a DIFFERENT declaration starts a fresh pending list
    # instead of appending to the earlier one: the earlier declaration's
    # leftovers were recorded
    # after its own consumer already replayed (a `include_vars:` re-rendering
    # its `params` once its loop had consumed them), so a later task's
    # consumer would replay them ahead of its own block (issue #2303).
    @@pending_eager_var_owners = {} of String => String
    @@eager_var_deprecation_captures = {} of Fiber => Array(Array(Proc(Nil)))

    def self.begin_eager_var_deprecation_capture(name : String, owner : String? = nil, & : -> T) : T forall T
      buffer = [] of Proc(Nil)
      stack = (@@eager_var_deprecation_captures[Fiber.current] ||= Array(Array(Proc(Nil))).new)
      stack.push(buffer)
      begin
        yield
      ensure
        stack.pop
        @@eager_var_deprecation_captures.delete(Fiber.current) if stack.empty?
        # A render that read nothing must not discard readings an EARLIER
        # render of the same name recorded and no render has consumed yet:
        # a dynamic include hands its rendered `vars:` values to the tasks
        # it loads, whose own render of such a value re-reads nothing (the
        # text is already resolved) - dropping the include's readings there
        # lost the block real prints when one of those tasks consumes the
        # value (issue #2177, live-verified against 2.21.6).
        # A later eager render of the same name appends to what an earlier
        # one already recorded instead of replacing it: the second pass
        # only re-reads what it actually renders again, while a block the
        # first pass earned and the second cannot repeat - a
        # filter_plugins import's deprecation, printed once per run - would
        # otherwise be dropped. Replays dedupe per Origin/text, so a read
        # both passes made still prints once.
        # Only a render by the SAME declaration appends (see
        # @@pending_eager_var_owners); another task's render replaces.
        if (existing = @@pending_eager_var_deprecations[name]?) && @@pending_eager_var_owners[name]? == owner
          existing.concat(buffer) unless buffer.empty?
        else
          @@pending_eager_var_deprecations[name] = buffer
          if owner
            @@pending_eager_var_owners[name] = owner
          else
            @@pending_eager_var_owners.delete(name)
          end
        end
      end
    end

    # Records *block* against the innermost open eager `vars:` render, so it
    # replays at that value's consuming render instead of printing now -
    # false when no eager render is open, where the caller prints as usual.
    def self.capture_eager_var_deprecation(block : -> Nil) : Bool
      return false unless stack = @@eager_var_deprecation_captures[Fiber.current]?
      return false if stack.empty?
      stack.last << -> { block.call }
      true
    end

    # Replays the blocks captured while *name*'s value rendered eagerly (see
    # #begin_eager_var_deprecation_capture), now that a render is consuming
    # the value. The pending list is consumed with them: a second use of the
    # same value reads nothing again, and real templates the value once per
    # consuming operation with the deprecate tag keeping the first access
    # only.
    #
    # While another value's eager render is still open (a capture on this
    # fiber), the blocks belong to THAT value's eventual consumer rather
    # than to this operation: real templates a value the rendering value
    # consumes inside the same operation, so `params` =
    # lookup('first_found', params_) read from a task's `when:` prints
    # `params_`'s block when the when: consumes `params` - lotusnoir
    # .apps_snoopy's include_vars showed none at all while `params_`'s
    # readings stayed pending forever (issue #1731).
    def self.flush_pending_eager_var_deprecations(name : String) : Nil
      base = name.strip.split(/[.\[]/, 2)[0]
      return if base.empty?
      readings = @@pending_eager_var_deprecations.delete(base) || return
      @@pending_eager_var_owners.delete(base)
      if stack = @@eager_var_deprecation_captures[Fiber.current]?
        unless stack.empty?
          stack.last.concat(readings)
          return
        end
      end
      readings.each(&.call)
    end

    # The ONE emitter of this message, for both shapes ansible prints it in.
    # A PLACED read passes the value token it came from as *origin* and gets
    # the plain block. A read inside a template that carries no Origin at all
    # - ansible-core's DeprecatedAccessAuditContext says so in the headline
    # and prints the template itself as the excerpt (issue #1221: the
    # loop-item label templating resolves the loop variable's NAME as a bare
    # template, which a default `item` spelling leaves untagged) - passes
    # *untagged_name* as well. Keeping both shapes in one function is what
    # stops the block body, its result entry and its per-Origin dedup from
    # drifting apart as each call site was fixed separately (issue #2451: the
    # skipped-block printer's label render was the read with no emitter).
    def self.emit_top_level_fact_deprecation(origin : String?, untagged_name : String? = nil) : Nil
      return unless origin
      if buffers = @@deferred_fact_deprecations[Fiber.current]?
        unless buffers.empty?
          buffers.last << -> { emit_top_level_fact_deprecation(origin, untagged_name) }
          return
        end
      end
      # The headline's "While processing '<template>': " prefix is part of
      # real's MESSAGE (its _datatag prepends it to the deprecation's own
      # msg), so a result entry filed from this block carries it too - the
      # loop item's deprecations list a later task echoes shows the prefixed
      # wording (issue #2376, live-verified vs 2.21.6).
      headline = untagged_name ? "While processing '#{untagged_name}': " : ""
      lines = [
        "[DEPRECATION WARNING]: #{headline}#{TOP_LEVEL_FACT_DEPRECATION_TEXT}".colorize(:light_magenta).to_s,
        origin.colorize(:light_magenta).to_s,
        "",
        "Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.".colorize(:light_magenta).to_s,
        "",
      ]
      entry = ModuleUtilsDeprecations.deprecation_result_entry("#{headline}#{TOP_LEVEL_FACT_DEPRECATION_MSG}")
      return if hold_task_deprecation(@@top_level_fact_deprecation_origins, origin, lines, entry)
      emit_or_defer_deprecation(@@top_level_fact_deprecation_origins, origin, lines, entry)
    end

    # The untagged shape's Origin: ansible-core writes its own
    # `Origin: <unknown>` line and then the template it could not place.
    def self.emit_unplaced_top_level_fact_deprecation(name : String) : Nil
      emit_top_level_fact_deprecation("Origin: <unknown>\n\n#{name}\n", name)
    end

    # The internal `vars` dictionary deprecation (ansible-core 2.21,
    # vars/manager.py's _DEPRECATE_VARS tag on the `vars` magic dict and
    # every value inside it): any template READ of the dict or one of its
    # entries prints this block, deduplicated per distinct Origin per run
    # exactly like the two reads above - the same template rendered twice,
    # or by two hosts, prints once (live-verified against 2.21.6, issue
    # #1028: ome.debug_dumpallvars' dumpall.j2 `{{ vars | ... }}`).
    @@vars_dict_deprecation_origins = Set(String).new
    VARS_DICT_DEPRECATION_MSG  = "The internal \"vars\" dictionary is deprecated."
    VARS_DICT_DEPRECATION_TEXT = "#{VARS_DICT_DEPRECATION_MSG} This feature will be removed from ansible-core version 2.24."

    def self.emit_vars_dict_deprecation(origin : String?) : Nil
      return unless origin
      if buffers = @@deferred_fact_deprecations[Fiber.current]?
        unless buffers.empty?
          buffers.last << -> { emit_vars_dict_deprecation(origin) }
          return
        end
      end
      lines = [
        "[DEPRECATION WARNING]: #{VARS_DICT_DEPRECATION_TEXT}".colorize(:light_magenta).to_s,
        origin.colorize(:light_magenta).to_s,
        "",
        "Use the `vars` and `varnames` lookups instead.".colorize(:light_magenta).to_s,
        "",
      ]
      entry = ModuleUtilsDeprecations.deprecation_result_entry(VARS_DICT_DEPRECATION_MSG)
      return if hold_task_deprecation(@@vars_dict_deprecation_origins, origin, lines, entry)
      emit_or_defer_deprecation(@@vars_dict_deprecation_origins, origin, lines, entry)
    end

    # ansible-core captures every warning and deprecation raised while a task
    # runs into that task's own result, and a DYNAMIC INCLUDE's result then
    # goes through the strategy's "included:" path, which never displays
    # them - so a `when:` clause reading a top-level fact warns when it
    # SKIPS the include and stays silent when the include RUNS
    # (live-verified against 2.21.6 for include_tasks and include_role,
    # issue #974: nycrecords.nginx's passing `when: ansible_os_family ==
    # 'RedHat'` printed nothing while its five skipping siblings each
    # printed a block). Hold the readings here until the verdict is known;
    # #finish_deferred_fact_deprecations drops them when the include runs.
    def self.begin_deferred_fact_deprecations : Nil
      (@@deferred_fact_deprecations[Fiber.current] ||= Array(Array(Proc(Nil))).new) << [] of Proc(Nil)
    end

    # Whether a deferral scope is open on this fiber, so a caller can tell
    # an emission that will actually reach the console from one that a
    # running include drops (see VarSubstitutor.emit_fact_deprecation).
    def self.deferring_fact_deprecations? : Bool
      @@deferred_fact_deprecations[Fiber.current]?.try { |buffers| !buffers.empty? } || false
    end

    # Adds a caller-built replay closure to the innermost open deferral
    # scope, so a reading that must also remember a templating-operation
    # record decides at REPLAY time whether the console gets its block (see
    # VarSubstitutor.emit_fact_deprecation). Returns false when no scope is
    # open, leaving the caller to emit directly.
    def self.hold_deferred_fact_deprecation(replay : Proc(Nil)) : Bool
      buffers = @@deferred_fact_deprecations[Fiber.current]?
      return false unless buffers && !buffers.empty?
      buffers.last << replay
      true
    end

    def self.finish_deferred_fact_deprecations(flush : Bool) : Nil
      fiber = Fiber.current
      return unless buffers = @@deferred_fact_deprecations[fiber]?
      return if buffers.empty?
      deferred = buffers.pop
      @@deferred_fact_deprecations.delete(fiber) if buffers.empty?
      return unless flush
      deferred.each(&.call)
    end

    # #finish_deferred_fact_deprecations' take-and-keep sibling: pops the
    # innermost held readings and hands back their replay closures so the
    # caller can decide later - a dynamic include's own path readings wait
    # on the include's verdict, which is only known after the file loads
    # (see executor_blocks_includes' include_tasks path render).
    def self.take_deferred_fact_deprecations : Array(Proc(Nil))
      fiber = Fiber.current
      return [] of Proc(Nil) unless buffers = @@deferred_fact_deprecations[fiber]?
      return [] of Proc(Nil) if buffers.empty?
      deferred = buffers.pop
      @@deferred_fact_deprecations.delete(fiber) if buffers.empty?
      deferred
    end

    # Replays readings #take_deferred_fact_deprecations handed out, at a
    # display point real shows them at (a failed dynamic include's result
    # - a running one's "included:" never does).
    def self.replay_deferred_fact_deprecations(deferred : Array(Proc(Nil))) : Nil
      deferred.each(&.call)
    end

    # Fiber-scoped stack of task-execution capture windows. Real's
    # TaskExecutor runs every task inside a DeferredWarningContext
    # (executor/task_executor.py's _execute), so a Display.deprecated raised
    # while a task runs - most often an INJECT_FACTS_AS_VARS read while
    # templating the task's own args - is never displayed when it happens:
    # it rides the task result and the callback displays it at the result's
    # display point, AFTER every warning the result carries (callback/
    # __init__.py's _handle_warnings prints the warnings list first, then
    # the deprecations; live-verified against 2.21.6: an `apt:` task whose
    # templated args read a fact prints the module's python3-apt [WARNING]
    # line first and the [DEPRECATION WARNING] block second - issue #1138,
    # nekeal.postgresql_db). Krikri's read-time emission put the block
    # before the module ever ran, ahead of those warnings. A window is held
    # as PendingDeprecation entries so the run-wide per-kind dedupe claims
    # at replay time, like every other held-back deprecation; windows are
    # opened only around the solo module execution path (and seeded for
    # batch members at consumption), so every path with its own placement
    # contract (skips, when: failures, includes) replays, drops or never
    # opens - their output is unchanged.
    @@task_deprecation_captures = {} of Fiber => Array(Array(PendingDeprecation))

    def self.begin_task_deprecation_capture : Nil
      (@@task_deprecation_captures[Fiber.current] ||= Array(Array(PendingDeprecation)).new) << [] of PendingDeprecation
    end

    # Routes a deprecation block into the innermost open capture window
    # instead of printing it; returns true when held. The include-deferral
    # check in the emitters runs first, so an include's held-back reads
    # keep their own drop/flush contract (issue #974).
    private def self.hold_task_deprecation(dedupe : Set(String), key : String, lines : Array(String), entry : JSON::Any? = nil) : Bool
      return false unless (frames = @@task_deprecation_captures[Fiber.current]?) && !frames.empty?
      frames.last << PendingDeprecation.new(dedupe, key, lines, entry)
      true
    end

    # The result-shaped entries of the blocks the innermost open window
    # holds so far, in the order they were raised - what real's
    # DeferredWarningContext has collected for the running task. Reading
    # leaves the window intact: the blocks still have to reach the console
    # at the display point. Empty with no window (a task that never opened
    # one, or one whose window a skip/include already closed).
    #
    # One entry per distinct block Origin: the window holds every read (its
    # dedupe claims only at replay), while real records at most one entry
    # per templating operation - a template that resolves a deprecated name
    # more than once still files ONE entry (live-verified vs 2.21.6 with
    # `msg: "{{ play_hosts }}"`). Two different Origins reading the same
    # fact stay two entries, identical dicts included: the entry carries no
    # Origin.
    def self.pending_result_deprecations : Array(JSON::Any)
      return [] of JSON::Any unless frames = @@task_deprecation_captures[Fiber.current]?
      return [] of JSON::Any if frames.empty?
      result_deprecations_in_range(frames.last, 0, frames.last.size)
    end

    # The same entries, restricted to the ones raised since *from* - the
    # per-item slice a when:-false loop item's skip result carries. Real
    # runs each iteration in its own DeferredWarningContext, so the fact
    # read a skipped item's clause made rides that item's skip dict, and a
    # later task looping over the registered results prints it (issue
    # #2360, uchida.nvidia-container-runtime: the second loop's printed
    # block was 534 bytes - the deprecations entry - short).
    def self.result_deprecations_since(from : Int32) : Array(JSON::Any)
      return [] of JSON::Any unless frames = @@task_deprecation_captures[Fiber.current]?
      return [] of JSON::Any if frames.empty?
      result_deprecations_in_range(frames.last, from, frames.last.size)
    end

    # How many reads the innermost open window holds right now. Real runs
    # every loop ITERATION in its own DeferredWarningContext, so each item
    # result carries only the entries that iteration raised; krikri shares
    # one window across a looped task's whole pass, so it marks the window's
    # size before and after each item and slices that item's own entries
    # back out (issue #1668, cameronbroe.nvm: a stat: loop's registered
    # items, printed as the NEXT loop's `item`, carried no `deprecations`
    # at all).
    def self.task_deprecation_capture_size : Int32
      return 0 unless frames = @@task_deprecation_captures[Fiber.current]?
      frames.empty? ? 0 : frames.last.size
    end

    # The result-shaped entries among *pending*[*from*...*to*], one per
    # distinct block Origin (see #pending_result_deprecations).
    def self.result_deprecations_in_range(pending : Array(PendingDeprecation), from : Int32, to : Int32) : Array(JSON::Any)
      seen = Set(String).new
      entries = [] of JSON::Any
      upper = Math.min(to, pending.size)
      lower = Math.min(from, upper)
      pending[lower...upper].each do |held|
        entry = held.entry
        next unless entry
        next unless seen.add?(held.key)
        entries << entry
      end
      entries
    end

    # Prepends *entries* to *result*'s `deprecations` list, where ansible
    # keeps them for `register:`. They go before any entry the module's own
    # payload produced: the controller raised them while it was still
    # templating the task, before the module ran.
    def self.attach_result_deprecations(result : JSON::Any, entries : Array(JSON::Any)) : JSON::Any
      return result if entries.empty?
      hash = result.as_h? || return result
      existing = hash["deprecations"]?.try(&.as_a?) || [] of JSON::Any
      hash["deprecations"] = JSON::Any.new(entries + existing)
      # Record how many LEADING entries are controller-side blocks whose
      # console form the task's capture window already displays (with their
      # Origin blocks). The result dump emitter skips these so a controller
      # deprecation is not printed a second time without its Origin.
      count = hash["_ansible_controller_deprecations"]?.try(&.as_i?) || 0
      hash["_ansible_controller_deprecations"] = JSON::Any.new((count + entries.size).to_i64)
      result
    end

    # Attaches this task's collected controller-side deprecations to
    # *result* (a fact read in a when: clause, issue #1351).
    def self.attach_pending_result_deprecations(result : JSON::Any) : JSON::Any
      attach_result_deprecations(result, pending_result_deprecations)
    end

    # Replays and clears whatever the innermost open window has held,
    # WITHOUT closing it - used where the held blocks must still land
    # before the window's own next line (a when:-false skip print, a
    # when:-failure [ERROR] chain), positions real shows them at too.
    def self.replay_open_task_deprecation_capture : Nil
      return unless frames = @@task_deprecation_captures[Fiber.current]?
      return if frames.empty?
      buffer = frames.last
      buffer.each { |pending| replay_deprecation(pending) }
      buffer.clear
    end

    # Pops and replays the innermost window's held blocks: the display
    # point's hook (called after every warning the result itself carries,
    # where real's callback shows them) and the early-output branches'
    # cleanup (UNREACHABLE reports, plugin self-skips), which must not leak
    # a window into a later task's display.
    def self.flush_task_deprecation_capture_for_display : Nil
      fiber = Fiber.current
      return unless frames = @@task_deprecation_captures[fiber]?
      return if frames.empty?
      pending = frames.pop
      @@task_deprecation_captures.delete(fiber) if frames.empty?
      pending.each { |entry| replay_deprecation(entry) }
    end

    # How many task-deprecation capture windows are open on this fiber: the
    # number a scope snapshots before it opens its own window, so its closing
    # flush can stop at exactly that depth (see
    # #flush_task_deprecation_capture_to_depth).
    def self.task_deprecation_capture_depth : Int32
      @@task_deprecation_captures[Fiber.current]?.try(&.size) || 0
    end

    # The depth-guarded closing flush: pops and replays windows until only
    # *depth* frames remain. A scope that opens a window may already have had
    # it consumed by a display point inside (ResultDisplay.display_result's
    # own flush pops the innermost window), and the closing flush must then
    # pop nothing more - a caller's outer window has to stay open. The
    # include_vars path closes its own window this way (issue #3003). nil
    # (an ensure whose scope never got to snapshot the depth) is a no-op.
    def self.flush_task_deprecation_capture_to_depth(depth : Int32?) : Nil
      return if depth.nil?
      fiber = Fiber.current
      frames = @@task_deprecation_captures[fiber]?
      return unless frames
      while frames.size > depth
        pending = frames.pop
        pending.each { |entry| replay_deprecation(entry) }
      end
      @@task_deprecation_captures.delete(fiber) if frames.empty?
    end

    # Pops the innermost window and hands its blocks back WITHOUT replaying
    # them. A loop iteration opens one per item (real runs each item in the
    # worker's own DeferredWarningContext) so the item's result can carry
    # them to its own display point; this is what takes the window between
    # the item executing and that display.
    def self.take_task_deprecation_capture : Array(PendingDeprecation)
      fiber = Fiber.current
      return [] of PendingDeprecation unless frames = @@task_deprecation_captures[fiber]?
      return [] of PendingDeprecation if frames.empty?
      pending = frames.pop
      @@task_deprecation_captures.delete(fiber) if frames.empty?
      pending
    end

    # Seeds a fresh window with deprecation blocks captured elsewhere (a
    # batch member's build-time StderrCapture entries): the member's result
    # display flushes them after its module warnings, exactly where real's
    # callback displays them. Must be immediately followed by that display
    # (or finish_single_task's early-output flush) - nothing else pops
    # these frames.
    def self.defer_captured_deprecations_for_display(pending : Array(PendingDeprecation)) : Nil
      return if pending.empty?
      (@@task_deprecation_captures[Fiber.current] ||= Array(Array(PendingDeprecation)).new) << pending.dup
    end

    # An action-plugin warning raised while validating task args (the
    # service plugin's `Ignoring "X" as it is not used in "systemd"` for
    # its UNUSED_PARAMS): one console line per distinct message per run,
    # exactly like Ansible's Display.warning dedupe - which is global
    # across sources, so this shares the same set as every other
    # [WARNING] emitter (see emit_display_warning).
    def self.emit_action_warning(text : String) : Nil
      emit_display_warning(text)
    end

    # A collection-level plugin deprecation (a community.mysql ->
    # ansible.mysql redirect, community.general.proxmox_kvm's
    # moved-content notice): one [DEPRECATION WARNING] console block per
    # distinct message per run, exactly like Ansible's Display. nil module
    # names (pseudo-tasks) and non-deprecated modules are no-ops.
    def self.emit_module_redirect_deprecation(module_name : String?, origin : String? = nil, collections : Array(String)? = nil) : Nil
      return unless module_name
      return unless Krikri::DeprecationHint.enabled?
      if text = Krikri::PlaybookParser.redirect_deprecation_text(module_name, collections)
        # Ansible's Display dedups a deprecation's console line on the
        # WHOLE formatted message, Origin block included - so a positioned
        # block makes each task occurrence distinct (issues #917/#918) and
        # prints once per occurrence, while a position-less `<unknown>`
        # block repeats verbatim and collapses onto the run's first one
        # (the bare mysql_db spelling, issue #973; the ansible.legacy.
        # apt_repository block).
        if origin
          warning = "[DEPRECATION WARNING]: #{text}".colorize(:light_magenta).to_s
          origin_line = origin.colorize(:light_magenta).to_s
          emit_or_defer_deprecation(@@deprecation_texts, "#{text}\n#{origin}", [warning, origin_line, ""])
        else
          emit_core_deprecation(text)
        end
      end
    end

    # Removed-param deprecations whose stderr printing is deferred until
    # the module's actual outcome is known (stashed by the argspec
    # validator when validation passes - see its deprecation gate): real
    # carries the deprecation in the module RESULT, so an uncaught module
    # exception drops it while a normal or fail_json return shows it.
    # Keyed by module name; consumed (or dropped) at the result's display
    # point, the one place every task outcome passes through.
    @@pending_module_deprecations = Hash(String, Array(String)).new

    def self.stash_pending_module_deprecations(module_name : String, texts : Array(String)) : Nil
      return if texts.empty?
      held = @@pending_module_deprecations[module_name]?
      if held
        texts.each { |text| held << text unless held.includes?(text) }
      else
        @@pending_module_deprecations[module_name] = texts.dup
      end
    end

    # Emits the stashed removed-param deprecations for this module unless
    # the result says the module never ran (skip, unreachable, connection
    # failure) or died with an uncaught exception (Ansible's crash wrapper
    # drops the collected deprecations - live-verified vs 2.19.11 with
    # openssl_pkcs12's maciter_size). Consumes the stash either way.
    def self.consume_pending_module_deprecations(result : JSON::Any, module_name : String?) : Nil
      return if module_name.nil?
      pending = @@pending_module_deprecations.delete(module_name)
      return unless pending
      top = result.as_h?
      return if top.nil?
      return if top["skipped"]?.try(&.as_bool?)
      return if top["unreachable"]?.try(&.as_bool?)
      return if top["_connection_failure"]?.try(&.as_bool?)
      return if module_crash_result?(result)
      pending.each { |text| emit_core_deprecation(text) }
    end

    # The result shape of an uncaught module exception (the plugins'
    # module_crash_result/unhandled_error mimicry): Ansible's module wrapper
    # builds that result WITHOUT the deprecations the module bootstrap
    # collected, so `_ansible_core_deprecations` riding on it must not be
    # displayed (live-verified vs 2.19.11 with openssl_pkcs12's
    # maciter_size: the crash shows no [DEPRECATION WARNING] while the
    # same params' fail_json and success results do).
    def self.module_crash_result?(result : JSON::Any) : Bool
      return false unless Krikri.result_failed_flag(result)
      ModuleCrashWording.crash_msg?(result["msg"]?.try(&.as_s?) || "")
    end

    private def self.status_label(failed : Bool, changed : Bool) : String
      if failed
        "failed".colorize(:red).bold.to_s
      elsif changed
        "changed".colorize(:yellow).to_s
      else
        "ok".colorize(:green).to_s
      end
    end

    # Display task result with appropriate formatting.
    # item_label is set for looped tasks, rendering `ok: [host] => (item=x)`
    # to match how Ansible annotates per-iteration output.
    # source_task carries the task's parsed source position and module
    # identity so a failed result can render ansible-core's
    # `[ERROR]: Task failed:` block (see ErrorBlock) before the fatal/
    # failed line; nil (or a task without a parsed position) suppresses
    # the block.
    # loop_index_var/loop_index are the iterated item's loop_control.index_var
    # bindings (see merge_loop_item_bindings); pass them with loop_item or
    # the dump silently loses that pair.
    def self.display_result(host : Host, result : JSON::Any, diff_mode : Bool, item_label : String? = nil, ignore_errors : Bool = false, no_log : Bool = false, module_name : String? = nil, delegate_target : String? = nil, source_task : Task? = nil, loop_item : JSON::Any? = nil, loop_var_name : String? = nil, loop_index_var : String? = nil, loop_index : Int32? = nil) : Nil
      # Ansible's task-level `diff:` keyword overrides the --diff flag for
      # that task (live-verified vs 2.19.11: `diff: true` shows the file
      # diff without --diff, `diff: false` suppresses it under --diff),
      # so the display resolves the task's own keyword first.
      if source_task && (task_diff = source_task.diff_mode_kw.value?)
        diff_mode = task_diff
      end
      TimingProfile.measure("display.result", "display") do
        display_result_measured(host, result, diff_mode, item_label, ignore_errors, no_log, module_name, delegate_target, source_task, loop_item, loop_var_name, loop_index_var, loop_index)
      end
    end

    private def self.display_result_measured(host : Host, result : JSON::Any, diff_mode : Bool, item_label : String? = nil, ignore_errors : Bool = false, no_log : Bool = false, module_name : String? = nil, delegate_target : String? = nil, source_task : Task? = nil, loop_item : JSON::Any? = nil, loop_var_name : String? = nil, loop_index_var : String? = nil, loop_index : Int32? = nil) : Nil
      # A templated action (`action: "{{ pm }} msg=hi"`) reaches display
      # through the shared original task, whose module_name is still the
      # raw template text - the resolved name only exists on the copy the
      # executor made (stashed on the result, see apply_changed_failed_
      # when). Every module-keyed display decision below (debug's
      # changed-stripping, oneline's command handling) must see the name
      # the task actually ran as, like real does.
      if (resolved = result["_ansible_templated_module_name"]?.try(&.as_s?))
        module_name = resolved
      end
      # The file diff comes FIRST, ahead of any warning this result
      # carries: ansible dispatches v2_on_file_diff from the strategy's OK
      # path, before the runner-on-ok callback that prints warnings and
      # deprecations, so a task that both diffs and deprecates renders
      # diff, then [WARNING]/[DEPRECATION WARNING], then its status line
      # (live-verified vs 2.21.6 with yum_repository's deprecated `async`).
      # The callback's v2_on_file_diff only renders a result that is
      # actually CHANGED (`result.result.get('changed', False)`), so a
      # module that carries a diff payload on an idempotent run - file:
      # state=touch always seeds one, even when nothing was applied -
      # prints an `ok:` line and no diff block (live-verified vs 2.21.6).
      # Only the OK path ever gets a diff - a failed result prints none -
      # no_log censors it along with the rest of the result, and the
      # oneline callback renders its own, so each of those keeps its own
      # later handling below.
      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)
      if diff_mode && changed && !failed && !no_log && !Krikri::Oneline.enabled? && result["diff"]?
        display_diff(result["diff"])
      end

      # The facts gatherer's interpreter-DISCOVERY warnings (controller-side
      # Display warnings in real, never result keys) ride an internal
      # marker on an explicit `setup:` task's result. Real emits the
      # discovery warning before the module's own result warnings, so
      # print it first and keep the marker in place while emit_result_warnings
      # skips the bare duplicate in result["warnings"], then strip it.
      if (top = result.as_h?) && top.has_key?("_ansible_discovery_warning")
        top["_ansible_discovery_warning"]?.try(&.as_a?).try &.each do |warning|
          emit_display_warning(warning.as_s? || warning.to_s)
        end
      end
      unless emit_result_warnings(result, module_name)
        return
      end
      if (top = result.as_h?) && top.has_key?("_ansible_discovery_warning")
        result = JSON::Any.new(top.reject("_ansible_discovery_warning"))
      end
      emit_debug_template_error_warning(source_task, result, loop_item)
      emit_debug_omit_warning(source_task, result)

      # A validation-passed removed-param deprecation waits for this
      # result to learn whether Ansible's module run would have shown it
      # (normal/fail_json return) or dropped it (uncaught crash, skip,
      # unreachable) - emit it once the result's warnings are out, with the
      # rest of its deprecations.
      consume_pending_module_deprecations(result, module_name)

      # delegate_to: renders the host line as Ansible does:
      # `ok: [source -> target]` - the task ran against the delegate
      # target even though it reports under the play host.
      host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
      # as_s? (not as_s): the debug action plugin keeps a whole-span
      # container msg natively (a real dict/list - see its own re-parse),
      # so a naive as_s cast crashes the whole display fiber on it.
      # A NON-STRING msg (fail's action puts the raw task arg in
      # result['msg'] - `fail: {msg: 50}` carries the int 50;
      # live-verified vs 2.19.11) renders through Python repr for the
      # [ERROR] block: the block is TEXT, the fatal dump below uses the
      # native result as-is.
      msg = result["msg"]?.try { |raw| (text = raw.as_s?) ? Krikri.unescape_user_markers(text) : ResultDisplay.python_repr(raw) } || ""

      # Real's callback displays a task's captured deprecations after every
      # warning the result carries (_handle_warnings prints warnings first,
      # then deprecations): flush the task-execution capture window here so
      # a read deprecation held while the task ran - issue #1138's
      # INJECT_FACTS_AS_VARS block read while the args templated - lands
      # after the module's own [WARNING] lines, where real puts it.
      flush_task_deprecation_capture_for_display

      # Core-emitted deprecations (a module's result carrying the
      # `_ansible_core_deprecations` marker - e.g. ansible.posix.mount's
      # `warnings`-in-exit_json deprecation) print on stderr AFTER the
      # module-warnings block and behind any held controller-side block:
      # real's callback (_handle_warnings) walks the result's `warnings`
      # list first and its `deprecations` list second, and the controller's
      # own templating reads sit at the head of that second list because
      # they were raised before the module ran (live-verified against
      # 2.21.6: a firewalld_info task whose ignored-zone note and its
      # `_text`/exit_json-kwarg deprecations all ride one result prints the
      # note first - issue #1627). The formatted [DEPRECATION WARNING] line
      # dedups like every Display message, and the "Deprecation warnings
      # can be disabled" hint prints once per run before the first
      # deprecation. The marker itself is engine-internal (stripped below,
      # like the `_ansible_*` register strip) - the result's real
      # `deprecations` list stays untouched for register. An uncaught
      # module exception's result is the one shape that shows nothing:
      # Ansible's crash wrapper rebuilds the result without the collected
      # deprecations (see module_crash_result?).
      unless module_crash_result?(result)
        result["_ansible_core_deprecations"]?.try(&.as_a?).try &.each do |deprecation|
          text = deprecation.as_s? || deprecation.to_s
          emit_core_deprecation(text)
        end
        # An async_status job file's converted deprecations print the
        # same way (the callback walks the result's deprecations after
        # its warnings).
        result["_ansible_job_deprecations"]?.try(&.as_a?).try &.each do |deprecation|
          text = deprecation.as_s? || deprecation.to_s
          emit_core_deprecation(text)
        end
        # Module-reported `deprecations` entries that are not already
        # represented by the console markers above (e.g. a plugin's own
        # structured entry without a marker) print here, in result order,
        # through the same disable-hint/dedupe funnel.
        emit_result_deprecation_entries(result)
      end

      # Console lines a controller-side action plugin produced ITSELF
      # rather than through the result (pause's "Pausing for N seconds"
      # and its ctrl+C hint). Ansible's action plugin writes those with
      # Display.display() while the task is still running, so they always
      # land between the task's own output and this item's status line -
      # once per loop item, in iteration order. Displaying them here (the
      # per-item display point for both the plain and the LOOPED path)
      # reproduces that placement without the action plugin having to
      # write to the shared output stream, which would put every item's
      # banner ahead of the very first item's "ok:" on the looped path.
      result["_ansible_pause_console"]?.try(&.as_a?).try &.each do |line|
        puts line.as_s? || line.to_s
      end

      # The oneline stdout callback replaces the whole per-result display
      # surface (ok:/changed:/fatal: shapes, error blocks, diffs, the
      # "...ignoring" suffix) with one line per host result - stderr
      # output above (deprecations, module warnings) is callback-
      # independent and already printed. A looped task's per-item results
      # print nothing here: the loop finisher renders the ONE aggregate
      # line the real oneline callback emits per host (see
      # Krikri::Oneline#display_result's item_label comment).
      if Krikri::Oneline.enabled?
        Krikri::Oneline.display_result(host, result, module_name: module_name, item_label: item_label, no_log: no_log)
        return
      end

      # Ansible's callback makes these top-level keys its own display
      # surface, independent of verbosity:
      #   * CallbackBase._handle_warnings pops `warnings` and `deprecations`
      #     off the result before _dump_results, so they NEVER appear in a
      #     result dump at any verbosity (the console [WARNING] /
      #     [DEPRECATION WARNING] lines are their only rendering, while
      #     `register:` keeps them). `_ansible_core_deprecations` and
      #     `_ansible_pause_console` are engine-internal mirrors, stripped
      #     here once consumed.
      #   * `invocation` is hidden unless -vvv (getent-style results carry
      #     one for `register`), and `diff` is removed only below -vvv
      #     (clean_for_display gates that on verbosity). At -vvv Ansible
      #     keeps `invocation` and `diff` in the dump.
      #
      # Ansible's become failure is a plain {changed, msg} dump; the
      # `_connection_failure` marker only exists to keep failed_when: from
      # reinterpreting it.
      if (top = result.as_h?) && top.has_key?("_connection_failure") &&
         (top["msg"]?.try(&.as_s?).to_s.starts_with?("Task failed: #{BecomeMessages::PREMATURE_END}") ||
         top["msg"]?.try(&.as_s?) == "Task failed: #{BecomeMessages::CHOWN_FAILURE}")
        result = JSON::Any.new(top.reject("_connection_failure"))
      end
      if (top = result.as_h?) && (top.has_key?("deprecations") || top.has_key?("warnings"))
        result = JSON::Any.new(top.reject("deprecations", "warnings"))
      end
      if Krikri::RunOptions.verbosity < 3 && (top = result.as_h?) && (top.has_key?("invocation") || top.has_key?("_ansible_core_deprecations") || top.has_key?("_ansible_pause_console"))
        result = JSON::Any.new(top.reject("invocation", "_ansible_core_deprecations", "_ansible_pause_console"))
      end

      # no_log: the result dump is censored before any other branch below
      # can print part of it. Successful results print the status line bare
      # at default verbosity and the censored payload at -v and above
      # (live-verified vs 2.21.6, issue #2926).
      if no_log
        # A failed no_log task still gets its `[ERROR]: Task failed:` block
        # above the censored fatal line: ansible's no_log censors the
        # RESULT, never the error summary built from the raw message
        # (live-verified vs 2.21.6, issue #2414's podman_image pull
        # failure among them). A solo failure prints the censored fatal
        # dump plus "...ignoring" when ignore_errors: caught it; a failed
        # loop item prints the block above its censored per-item line,
        # deduped across identical items by ErrorBlock.
        if failed && item_label.nil?
          # Issue #317: the failure comes from the no_log KEYWORD's own
          # undefined template (the task failed before any module ran -
          # ansible-core 2.19's pre-module keyword failure), which ansible
          # displays with the raw message safe here: it renames only the
          # unresolvable variable, text ansible composed itself (and the
          # playbook source the Origin excerpts show anyway). The fatal
          # dump carries ONLY the censored payload - the pre-mask result
          # never had a "changed" key to keep, unlike the masked module
          # failure below.
          if result["_ansible_no_log_keyword_failure"]?.try(&.as_h?)
            emit_no_log_keyword_blocks(source_task, result, msg, loop_item)
            # Every result but debug:'s keeps a "changed" key here
            # (live-verified vs 2.21.6, issues #2922 and #2970).
            censored = Hash(String, JSON::Any).new
            censored["censored"] = JSON::Any.new(NO_LOG_CENSORED_MESSAGE)
            changed_field = keyword_failure_changed_field(source_task)
            censored["changed"] = JSON::Any.new(false) unless changed_field.empty?
            puts "fatal: [#{host_label}]: FAILED! => #{dump_suffix(JSON::Any.new(censored))}".colorize(:red)
            puts "...ignoring".colorize(:red) if ignore_errors
            return
          end
          emit_task_error_block(source_task, result, msg, loop_item)
          # A censored result has no msg, so debug:'s clean drops "changed".
          debug_task = (module_name || source_task.try(&.module_name)).try(&.ends_with?("debug")) == true
          censored = Hash(String, JSON::Any).new
          censored["censored"] = JSON::Any.new(NO_LOG_CENSORED_MESSAGE)
          censored["changed"] = JSON::Any.new(changed) unless debug_task
          puts "fatal: [#{host_label}]: FAILED! => #{dump_suffix(JSON::Any.new(censored))}".colorize(:red)
          puts "...ignoring".colorize(:red) if ignore_errors
          return
        end
        status_only = status_label(failed, changed)
        # Ansible censors the loop item too under no_log - the item
        # value can itself be a secret (e.g. `loop: "{{ keepass_attrs }}"`
        # on a credential-reading task), so `(item=<value>)` must never
        # print verbatim.
        if failed && item_label
          # A failed loop item is printed in Ansible's loop-failure shape: item before the `=>`, then the censored result dict.
          # Real prints the error block BEFORE those per-item lines too, as
          # the solo branch above does; ErrorBlock dedups the identical
          # repeats into the one block real shows. A no_log: keyword
          # failure stops each item before any module ran, so its warning
          # prints here too and its payload has no "changed" (issue #2922,
          # live-verified vs 2.21.6).
          keyword_failure = !result["_ansible_no_log_keyword_failure"]?.try(&.as_h?).nil?
          if keyword_failure
            emit_no_log_keyword_blocks(source_task, result, msg, loop_item)
          else
            emit_task_error_block(source_task, result, msg, loop_item)
          end
          changed_field = keyword_failure ? keyword_failure_changed_field(source_task) : ", \"changed\": #{changed}"
          # A censored result has no msg, so debug:'s clean drops "changed".
          changed_field = "" if module_name.try(&.ends_with?("debug"))
          censored = Hash(String, JSON::Any).new
          censored["censored"] = JSON::Any.new(NO_LOG_CENSORED_MESSAGE)
          censored["changed"] = JSON::Any.new(changed) unless changed_field.empty?
          puts "failed: [#{host_label}] (item=(censored due to no_log)) => #{dump_suffix(JSON::Any.new(censored))}".colorize(:red)
          return
        end
        suffix_only = item_label ? " => (item=(censored due to no_log))" : ""
        debug_task = (module_name || source_task.try(&.module_name)).try { |name| name.split(".").last == "debug" } == true
        puts "#{status_only}: [#{host_label}]#{suffix_only}#{ResultDisplay.no_log_censored_suffix(debug_task ? nil : changed)}"
        return
      end

      # Status indicator
      status = status_label(failed, changed)

      suffix = item_label ? " => (item=#{item_label})" : ""

      # A failed (non-loop) task's display is ONE line:
      # `fatal: [host]: FAILED! => {json}` with the whole result JSON
      # dumped sorted. Loop-item failures use the per-item shape below.
      if failed && item_label.nil?
        # A failure raised before the task's keywords were post-validated
        # (a `when:`/loop-source raise) whose `no_log:` templated to omit
        # hits the export crash emit_callback_dispatch_failure documents, so
        # real prints neither the [ERROR] block, the FAILED! dump, nor the
        # "...ignoring" suffix - only the dispatch-failure warning (the
        # session_timeout task of stylers.ansible-gitlab-runner, issue
        # #2378). Its recap counters and register still land. The raise
        # sites decide with the task's live vars and mark the result; the
        # expr fallback covers a path that reached display without them.
        if Krikri.pre_keyword_failure_result?(result) && !Krikri::Oneline.enabled? &&
           (callback_export_decided?(result) ? callback_export_dropped?(result) : no_log_renders_omit?(source_task))
          emit_callback_dispatch_failure("v2_runner_on_failed")
          return
        end
        # Ansible's stdout callbacks strip failed/skipped/_ansible_* before
        # dumping (as_callback_task_result), so the FAILED! dump carries
        # neither "failed": true nor any _ansible_* key.
        emit_task_error_block(source_task, result, msg, loop_item)
        # Ansible 2.19.11's fatal dump has three shapes:
        # - a task-level when:/loop-source failure is MODULE-KEYED: a
        #   debug: task is tagged msg-only and dumps ONLY the msg
        #   ({"msg": "Task failed: ..."} - no changed key, live-verified
        #   with and without register:/ignore_errors:); every other
        #   module class rides untagged and keeps changed (see
        #   when_error_result).
        # - an action failure that tagged its result
        #   _ansible_verbose_always (assert: does, unless quiet:) dumps
        #   the whole result pretty-printed, 4-space indent, sorted keys
        #   (live-verified: assert: failure).
        # - every other failure dumps the whole result single-line.
        if result["_ansible_task_error_msg_only"]?.try(&.as_bool) == true
          dump = ResultDisplay.dump_suffix(JSON::Any.new({"msg" => JSON::Any.new(msg)}))
          puts "fatal: [#{host_label}]: FAILED! => #{dump}".colorize(:red)
        elsif result["_ansible_verbose_always"]?.try(&.as_bool) == true
          # A debug task's own failed result (failed_when:) dumps msg-ONLY
          # pretty (Ansible 2.19.11: {"msg": "fw"} - the verbose-always path
          # with debug's msg-only clean; live-verified) - the generic
          # clean kept changed/failed_when_result in the dump.
          cleaned = module_name.try(&.ends_with?("debug")) ? debug_clean_result(result) : clean_for_display(result)
          puts "fatal: [#{host_label}]: FAILED! => #{dump_pretty(cleaned)}".colorize(:red)
        else
          # Ansible's _dump_results flips to pretty (indent=4) for every dump
          # at -vvv, fatal lines included - not just the ok/changed ones.
          # The default callback also runs _clean_results() before EVERY
          # dump, and for a debug task that reduces the result to msg
          # alone, so debug's failed dump is {"msg": ...} where
          # assert/template/... keep "changed" (live-verified vs 2.21.6,
          # issue #2790); the verbose-always branch above already applies
          # the same clean for debug's own results.
          cleaned = module_name.try(&.ends_with?("debug")) ? debug_clean_result(result) : clean_for_display(result)
          puts "fatal: [#{host_label}]: FAILED! => #{ResultDisplay.dump_suffix(cleaned)}".colorize(:red)
        end
        # ansible-playbook prints a bare "...ignoring" line right
        # after a failed task's output when ignore_errors: caught it.
        puts "...ignoring".colorize(:red) if ignore_errors
        return
      end

      # Loop-item failures: one line per failed item,
      # `failed: [host] (item=X) => {json}` (item before the `=>`, the whole
      # result dumped inline sorted), with `...ignoring` printed once after
      # the whole loop rather than per item (finish_looped_task owns that).
      if failed && !item_label.nil?
        # Ansible's default callback runs its exception handling (the error
        # block) once per failed ITEM result, before that item's line;
        # ErrorBlock's Display-level dedup collapses identical repeats.
        emit_task_error_block(source_task, result, msg, loop_item)
        if result["_ansible_task_error_msg_only"]?.try(&.as_bool) == true
          # A when:-failed LOOP item on a DEBUG task is a task-level
          # failure: real dumps the msg alone, with no changed key and no
          # loop-item keys (live-verified: a looped when: failure shows
          # `failed: [host] (item=N) => {"msg": "Task failed: ..."}`).
          # Other modules arrive untagged here (when_error_result keys
          # this on debug) and keep changed plus the loop bindings in the
          # generic per-item dump below - also live-verified vs 2.19.11.
          puts "failed: [#{host_label}] (item=#{item_label}) => {\"msg\": #{msg.to_json}}".colorize(:red)
          return
        end
        # The callback's _clean_results runs before an item's dump too, so a
        # debug: item is its msg alone: no loop bindings, no conditional
        # verdict (live-verified vs 2.21.6, issue #2968).
        if module_name.try(&.ends_with?("debug"))
          cleaned = debug_clean_result(result)
          dumped = result["_ansible_verbose_always"]?.try(&.as_bool) == true ? dump_pretty(cleaned) : ResultDisplay.python_json_dump(cleaned)
          puts "failed: [#{host_label}] (item=#{item_label}) => #{dumped}".colorize(:red)
          return
        end
        dumped = clean_for_display(result)
        # Ansible's strategy merges the loop item itself into every per-item
        # result before the callback dumps it, so a failed item's dump
        # carries "ansible_loop_var" plus the item under the loop var's
        # name (live-verified: a looped fail: item shows
        # {"ansible_loop_var": "item", "changed": false, "item": "x",
        # "msg": ...}). Module results reach display without those keys,
        # so restore them here - loop_control.index_var's pair included.
        if item = loop_item
          h = dumped.as_h.try(&.dup) || Hash(String, JSON::Any).new
          dumped = JSON::Any.new(ResultDisplay.merge_loop_item_bindings(h, item, loop_var_name, loop_index_var, loop_index))
        end
        if result["_ansible_verbose_always"]?.try(&.as_bool) == true
          puts "failed: [#{host_label}] (item=#{item_label}) => #{dump_pretty(dumped)}".colorize(:red)
        else
          puts "failed: [#{host_label}] (item=#{item_label}) => #{ResultDisplay.python_json_dump(dumped)}".colorize(:red)
        end
        return
      end

      # Ansible appends the full result JSON (pretty, 4-space indent,
      # sorted keys) to the status line when the run is verbose OR the
      # result carries _ansible_verbose_always (the debug and assert
      # action plugins tag their results that way). At default verbosity
      # without the tag, Ansible prints only the status line.
      verbose_always = !failed &&
                       result["_ansible_verbose_always"]?.try(&.as_bool) == true &&
                       result["_ansible_verbose_override"]?.try(&.as_bool) != true

      if verbose_always
        cleaned = module_name.try(&.ends_with?("debug")) ? debug_clean_result(result) : clean_for_display(result)
        # Ansible's strategy merges the loop item into EVERY per-item result
        # before the callback dumps it, so a non-debug module's dump carries
        # "ansible_loop_var" plus the item under the loop var's name
        # (live-verified vs 2.19.11: a looped assert task's ok line shows
        # {"ansible_loop_var": "v", "changed": false, "msg": ..., "v": "a"}).
        # Only debug's own _clean_results strips them - it drops everything
        # outside its kept set unless privately `_ansible_`-prefixed (already
        # removed by clean_for_display), so a msg: result carries no loop
        # bindings at all while a var: result keeps the loop var under its
        # own name (live-verified vs 2.21.6; 2.19 kept any underscore key).
        # Module results reach display without the loop bindings, so restore
        # the keys Ansible's strategy added.
        if item = loop_item
          var_name = loop_var_name.try { |name| !name.empty? ? name : nil } || "item"
          if module_name.try(&.ends_with?("debug"))
            # A var:-form debug task carries no msg key, and its dump keeps
            # the loop var under ANY name - including the default "item" -
            # while the msg:-form keeps only its msg (live-verified vs
            # 2.21.6: a looped var: "{{ item }}" dumps
            # {"item": ..., "<var>": ...} with no ansible_loop_var).
            if !result["msg"]? && !item.raw.nil?
              h = cleaned.as_h.try(&.dup) || Hash(String, JSON::Any).new
              h[var_name] = item
              cleaned = JSON::Any.new(h)
            end
          else
            h = cleaned.as_h.try(&.dup) || Hash(String, JSON::Any).new
            cleaned = JSON::Any.new(ResultDisplay.merge_loop_item_bindings(h, item, loop_var_name, loop_index_var, loop_index))
          end
        end
        puts "#{status}: [#{host_label}]#{suffix} => #{dump_pretty(cleaned)}"
      elsif Krikri::RunOptions.verbosity >= 1
        # Real -v/-vv appends the whole (cleaned) result as a single-line
        # sorted JSON dump to every ok/changed status line; at -vvv and
        # above the dump flips to Ansible's pretty 4-space-indented shape.
        # A looped item's dump carries the merged loop keys
        # (ansible_loop_var + the item under the loop var's name), same
        # as the failed-item path below.
        cleaned = clean_for_display(result)
        if item_label && (item = loop_item)
          h = cleaned.as_h.try(&.dup) || Hash(String, JSON::Any).new
          cleaned = JSON::Any.new(ResultDisplay.merge_loop_item_bindings(h, item, loop_var_name, loop_index_var, loop_index))
        end
        dump = Krikri::RunOptions.verbosity >= 3 ? dump_pretty(cleaned) : ResultDisplay.python_json_dump(cleaned)
        puts "#{status}: [#{host_label}]#{suffix} => #{dump}"
      else
        puts "#{status}: [#{host_label}]#{suffix}"
      end
    end

    # Builds and prints ansible-core's `[ERROR]: Task failed:` block for a
    # failed task result, labeled with the task's parsed playbook origin.
    # No-op when the task has no parsed position, or the failure is a
    # conditional-evaluation failure (whose two-level chain is emitted by
    # TaskExecutor's own emit_when_error_chain, including the `when:`
    # value's own Origin).
    #
    # no_log does NOT gate this block: ansible's no_log censors only the
    # RESULT dump, while this summary is built from the raw message and
    # printed for every failed task, no_log or not (live-verified vs
    # 2.21.6 on a no_log `fail: msg: "secret is <rendered secret>"`,
    # whose block prints that rendered value in full). One rule for every
    # message: print what real prints, and let the censored result dump
    # carry the secrecy (issue #2414).
    private def self.emit_task_error_block(source_task : Task?, result : JSON::Any, msg : String, loop_item : JSON::Any? = nil) : Nil
      return unless source_task
      # A loop-source typing/lookup failure ("The `loop` value must
      # resolve to a 'list', not 'X'." / a lookup plugin's type refusal)
      # gets its own block from the executor's
      # emit_loop_source_error_block - a bare one-line [ERROR] with the
      # loop keyword's own Origin, not this "Task failed."/"Module
      # failed." chain shape (live-verified vs 2.19.11).
      return if result["_ansible_loop_source_error"]?.try(&.as_bool?) == true
      # An until:/retries: loop that ran out on a module which SUCCEEDED
      # projects no controller exception in 2.21, so real prints no [ERROR]
      # block for it - only the "FAILED - RETRYING" lines and the fatal
      # line (live-verified vs 2.21.6; 2.19 printed "Task failed: Action
      # failed." there). The retry loop marks exactly that shape
      # (_ansible_no_exception_backfill); when the module itself failed the
      # marker is absent and the ordinary "Module failed:" block still
      # prints, as real does.
      return if result["_ansible_no_exception_backfill"]?.try(&.as_bool?) == true
      # Task-arg finalization failures ("Task failed: Finalization of task
      # args for ...") get their own multi-level block from the executor
      # (emit_finalization_error_block) before the fatal line; the
      # environment: keyword failure ("Task failed: Error processing
      # keyword 'environment': ...") rides the same stash and gets its own
      # keyword chain the same way (issue #625) - not this generic shape.
      return if msg.starts_with?("Task failed: Finalization of task args for") ||
                msg.starts_with?(KeywordMessage.brief_prefix("environment"))
      # Loop-source / loop-item templating failures get their chain block
      # straight from the executor (emit_loop_error_chain), whose cause
      # stanza points at the failing value's own defining site - not a
      # shape this generic display path can rebuild.
      return if result["_ansible_loop_error_emitted"]?.try(&.as_bool?) == true
      # The validate-args spec-failure block likewise comes straight from
      # the executor (emit_validate_args_spec_failure_block /
      # emit_validate_args_inline_failure_block) - real's single-level
      # AnsibleActionFail chain, not this generic two-segment shape.
      return if result["_ansible_validate_args_error_emitted"]?.try(&.as_bool?) == true
      # The unresolvable directive-module chain (issues #666, #2836)
      # likewise comes straight from the executor
      # (emit_unresolvable_directive_error_block) - its "caused by" Origin
      # points at the directive's module-name token, not a shape this
      # generic path can rebuild.
      return if result["_ansible_unresolvable_module_emitted"]?.try(&.as_bool?) == true
      # An import_playbook: task's raw-params refusal (issue #2782) is
      # emitted by the executor (emit_import_playbook_raw_params_block):
      # its caused-by Origin points at the module KEY, which this generic
      # action-level path would replace with the task's own Origin.
      return if result["_ansible_import_playbook_raw_params_emitted"]?.try(&.as_bool?) == true
      # A task `timeout:` deadline kill (the executor's task_timeout_
      # result) or an out-of-range timeout value (its
      # task_timeout_invalid_result): real's chain is the COLLAPSED
      # single-segment shape - the TaskTimeoutError / bare ValueError
      # carry no obj/origin of their own, so "Task failed." + the
      # message collapse into the one header line with the task's own
      # Origin and no middle "Module failed." segment (live-verified vs
      # 2.19.11 for both).
      if result["timedout"]? || msg.starts_with?("Task failed: Timeout ")
        if origin = error_origin_context(source_task)
          inner = msg.starts_with?("Task failed: ") ? msg["Task failed: ".size..] : msg
          if result["_ansible_action_stage_timeout"]?.try(&.as_bool?)
            # The alarm fired inside the ACTION plugin stage itself
            # (pause's deadline-aware sleep): real's exception unwinds
            # through the action-plugin call and renders the TWO-SEGMENT
            # block - "Task failed." headline, the task's own Origin,
            # "<<< caused by >>>" and the bare timeout message
            # (live-verified vs 2.19.11 for `pause: seconds: 30,
            # timeout: 2`, solo and looped). A module-dispatch kill
            # collapses into the single segment below instead. The cause
            # carries a non-following dummy chain under a different
            # reason purely to keep the collapse from folding the two
            # segments together (it is never rendered - chain_follow is
            # false).
            cause = ErrorBlock::Node.new(inner).with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(""))
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
              .with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
          else
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
              .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(inner)))
          end
        end
        return
      end
      # A become failure on a local connection (sudo wants a password):
      # the connection plugin's AnsibleConnectionFailure carries no obj/
      # origin of its own, so real collapses to the single "Task failed."
      # segment holding the whole message (live-verified vs 2.19.11).
      if msg.starts_with?("Task failed: #{BecomeMessages::PREMATURE_END}")
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # ansible's _fixup_perms2 raises this AnsibleError from the action
      # plugin, so real collapses it to the single "Task failed." segment
      # with no "Module failed." middle (action/__init__.py:706-710).
      if msg.starts_with?("Task failed: #{BecomeMessages::CHOWN_FAILURE}")
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # A become METHOD that resolved to None/empty (a role-exported
      # ansible_become_method templating to None on a task that runs before
      # the register it references exists - issue #395): real's
      # become_loader raises the bare ValueError in the task executor
      # itself, so the chain collapses to the single "Task failed."
      # segment with the task's own Origin and no "Module failed." middle
      # (no module ever ran; live-verified vs 2.19.11 on both a play-level
      # task and the implicit Gathering Facts task).
      if msg == "Task failed: #{BecomeMessages::METHOD_EMPTY}"
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # A shell type no shell plugin resolves (see ShellTypeSetting) is
      # raised by get_shell_plugin, which carries no obj/origin of its own,
      # so the chain collapses into the one "[ERROR]: Task failed: <message>"
      # line over the task's Origin, exactly like become_loader's bare
      # ValueError above (live-verified vs 2.21.6, issue #2879).
      if ShellTypeSetting.refusal_message?(msg)
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # An un-spawnable ssh command line (ansible_ssh_executable's binary
      # missing or not executable - issue #1683): the ssh plugin's
      # `raise AnsibleError(...) from OSError` builds a three-link chain -
      # "Task failed." at the task's Origin, the bare "Unable to execute
      # ssh command line on a controller." brief, then the OSError repr -
      # but real 2.21.6 COLLAPSES it into one segment (issue #2691): the
      # chained OSError event carries no source context or help text of
      # its own, so `format_event_verbose_message`'s own collapse (not a
      # `<<< caused by >>>` split) folds every message together, printing
      # only "[ERROR]: Task failed: <brief>: <errno>" over the Origin. The
      # errno leaf must stay a plain node - an empty events list is a
      # collapse barrier, which is what wrongly split this into the
      # 2.19-era brief line plus a caused-by section.
      if msg.starts_with?("Task failed: Unable to execute ssh command line on a controller: ")
        if origin = error_origin_context(source_task)
          brief = "Unable to execute ssh command line on a controller."
          errno_detail = msg["Task failed: Unable to execute ssh command line on a controller: ".size..]
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true,
              ErrorBlock::Node.new(brief).with_chain(ErrorBlock::DIRECT_CAUSE, true,
                ErrorBlock::Node.new(errno_detail))))
        end
        return
      end
      # A file transfer that failed with a non-255 status (ansible's
      # ssh.py _file_transport_command raises a plain AnsibleError from
      # inside the connection plugin, not a module fail_json): real's
      # block is the single collapsed "Task failed: failed to transfer
      # file to <in> <out>:..." segment over the task's Origin, with no
      # "Module failed:" middle (issue #3595).
      if msg.starts_with?("Task failed: failed to transfer file to ")
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # The ssh plugin's own controller-side AnsibleErrors (a password with
      # strict host-key checking, an ssh rejecting ControlPersist, or the
      # ControlPersist broken-pipe condition) are raised inside _bare_run
      # and collapse to one "Task failed: <message>" segment over the task
      # Origin - no "Module failed." middle.
      if msg.starts_with?("Task failed: Using a SSH password instead of a key is not possible") ||
         msg.starts_with?("Task failed: using -c ssh on certain older ssh versions") ||
         msg.starts_with?("Task failed: Data could not be sent because of ControlPersist broken pipe: ")
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        end
        return
      end
      # A templated `timeout:` that resolved to a non-integer (the
      # executor's task_timeout_conversion_failure): the brief is real's
      # exact wording; the chain is a best-effort two-link approximation
      # (real's innermost link points at the source VARIABLE's own
      # definition site - see the executor's own comment).
      if conversion = result["_ansible_timeout_conversion"]?.try(&.as_h?)
        if origin = error_origin_context(source_task)
          keyword = ErrorBlock.keyword_chain("timeout", conversion["conversion"]?.try(&.as_s?) || "",
            conversion["origin"]?.try(&.as_s?), nil)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, keyword))
        end
        return
      end
      # A connection/become plugin SETTING real refuses while loading the
      # plugin (issue #2877). Both are controller-side AnsibleErrors raised
      # below the task, so the block starts at the task's Origin; a setting
      # carrying a help_text (ssh_transfer_method's choices) keeps its own
      # caused-by segment with the help appended, a bare one
      # (become_method's plugin lookup) collapses into the header segment.
      if spec = result["_ansible_connection_plugin_option"]?.try(&.as_h?)
        if origin = error_origin_context(source_task)
          detail = spec["detail"]?.try(&.as_s?) || msg.sub(/\ATask failed: /, "")
          cause = ErrorBlock::Node.new(detail)
          if help = spec["help"]?.try(&.as_s?)
            cause = ErrorBlock::Node.new(detail, help_text: help)
          end
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
        end
        return
      end
      # A KEYWORD conversion failure (a templated `become:` that rendered
      # to a non-boolean - issue #143) is not an action-plugin failure:
      # real's chain is the three-link keyword shape - "Task failed." at
      # the task's Origin, then "Error processing keyword 'X'." at the
      # keyword's value and the bare conversion message at the value's
      # lineage origin (its defining site when one is traceable, the
      # keyword value itself otherwise - see the executor's
      # bool_keyword_lineage_origin) - never the "Action failed." segment
      # the generic routing below would give a debug:/fail:/assert: task.
      if kw = result["_ansible_keyword_conversion"]?.try(&.as_h?)
        if origin = error_origin_context(source_task)
          origin_text = kw["origin"]?.try(&.as_s?)
          conversion = kw["conversion"]?.try(&.as_s?) || ""
          # A keyword template failing on a DIRECT reference to an
          # undefined variable has no separate definition site for the
          # innermost link to point at, and ansible-core 2.19.11 then
          # COLLAPSES the chain to two links, folding the bare message
          # into the middle segment ("Error processing keyword
          # 'become_user': 'nope_var' is undefined", live-captured on
          # direct-undefined probes next to issue #420's role). Only the
          # routed case - a variable whose OWN value fails, Origin'd at
          # its definition line (issue #209 / #420's role-default shape,
          # conversion_origin set and different) - keeps the three-link
          # chain with the bare middle.
          keyword_name = kw["keyword"]?.try(&.as_s?) || ""
          conversion_origin = kw["conversion_origin"]?.try(&.as_s?)
          if kw["plugin_failure"]?.try(&.as_bool?) ||
             (conversion.ends_with?(" is undefined") && (conversion_origin.nil? || conversion_origin == origin_text))
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
              .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                ErrorBlock.keyword_brief_node(keyword_name, conversion, origin_text)))
            return
          end
          # become_user's innermost link points at the variable definition
          # that failed, not at the keyword value (see keyword_failure_json).
          keyword = ErrorBlock.keyword_chain(keyword_name, conversion, origin_text, conversion_origin || origin_text)
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, keyword))
        end
        return
      end
      # assert:'s that: conditional failure: two-level chain, the second
      # Origin pointing at the failing that: item (index carried in the
      # internal _ansible_that_index key; when: failures are emitted by
      # TaskExecutor's own emit_when_error_chain instead). The non-bool
      # "Conditional result" class additionally carries the
      # ALLOW_BROKEN_CONDITIONALS hint after the block, and the templar
      # trust failure its own help paragraph - but only when the chain
      # itself printed (live-verified vs 2.19.11/2.21.6: the other
      # wording classes end the block at the Origin, no hint).
      if (idx = result["_ansible_that_index"]?.try(&.as_i64?)) &&
         (msg.starts_with?("Task failed: Error while evaluating conditional") ||
         msg.starts_with?("Task failed: Syntax error in expression") ||
         msg.starts_with?("Task failed: Error rendering expression") ||
         msg.starts_with?("Task failed: The test plugin ") ||
         msg.starts_with?("Task failed: The filter plugin ") ||
         msg.starts_with?("Task failed: The lookup plugin ") ||
         msg == "Task failed: Encountered untrusted template or expression." ||
         msg.starts_with?("Task failed: Conditional result") ||
         msg.starts_with?("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}") ||
         msg.starts_with?("Task failed: Conditional expressions must be strings."))
        if emit_assert_that_chain(source_task, msg["Task failed: ".size..], idx.to_i, loop_item,
             result["_ansible_that_cause_origin"]?.try(&.as_s?),
             result["_ansible_that_cause_override"]?.try(&.as_s?),
             result["_ansible_that_nil"]?.try(&.as_bool?) == true) &&
           msg.starts_with?("Task failed: Conditional result")
          puts "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."
          puts ""
        end
        return
      end
      return if msg.includes?("Error while evaluating conditional")
      # Non-boolean conditional failures are likewise emitted by
      # emit_when_error_chain (with the when: value's own Origin); a
      # second block here would duplicate it wrapped in a bogus
      # "Module failed:" segment. The compile-time filter/test-name
      # wording is the same story (conditional_evaluation_failure?
      # now recognizes it there), as is the filter/test plugin RUNTIME
      # failure class (issue #247) - marked on the result because the
      # same wording raised from a TASK ARG (not a when:) keeps its own
      # generic block here.
      return if result["_ansible_when_error_emitted"]?.try(&.as_bool?) == true
      # A raising changed_when:/failed_when: already printed its
      # clause-labelled chain (emit_conditional_clause_error_block).
      return if result["_ansible_conditional_clause_emitted"]?.try(&.as_bool?) == true
      # A debug `var:` EXPRESSION compile failure also says "Syntax error
      # in expression" but is not a when: failure: it keeps the two-segment
      # action chain its own branch below builds (live-verified vs 2.21.6).
      return if msg.includes?("Conditional result") ||
                (msg.includes?("Syntax error in expression") &&
                !msg.includes?(DEBUG_VAR_EXPRESSION_PREFIX))

      origin = error_origin_context(source_task)
      return unless origin

      # A fail_json(exception=ex) result (Ansible 2.19 composes its error
      # header as "<msg>: <exception str>" from the ErrorSummary chain,
      # while the dumped result keeps the bare msg and drops the
      # exception key entirely). Krikri plugins signal this with a
      # real exception text under the `exception` key - the
      # "(traceback unavailable)" placeholder base_plugin injects when
      # no exception was passed is NOT part of the chain in real
      # (fail_json only builds an ErrorSummary for an actual
      # exception), so it is ignored here. A module-side
      # fail_json(exception=...) hands the same text over as the
      # _ansible_error_exception internal key instead (py_module forwards
      # _ansible_* keys; the shim run_command's Popen OSError is the live
      # case, issue #384) - the real result's dumped shape stays clean.
      exc = result["exception"]?.try(&.as_s?)
      # The placeholder is injected into every failed result that carries no
      # real traceback, so it must not shadow the module's own cause text.
      if exc.nil? || exc == "(traceback unavailable)"
        exc = result["_ansible_error_exception"]?.try(&.as_s?) || exc
      end
      if exc && !exc.empty? && exc != "(traceback unavailable)"
        # Ansible's own _text_utils.concat_message (ported on ErrorBlock)
        # strips a trailing ". " from the left side - "Error, could not
        # touch target." + "[Errno 20] ..." collapses to "...target: [Errno 20] ...".
        msg = ErrorBlock.concat_message(msg, exc)
      end
      # A plugin whose block text differs from the fatal msg (fetch's slurp
      # failure) hands the block its own text via _ansible_error_detail.
      msg = result["_ansible_error_detail"]?.try(&.as_s?) || msg
      # An async_status job-file failure hands the block its bare detail
      # (the module's own msg, or "Unknown error." when it carried none
      # usable) via _ansible_error_detail_plain: the generic chain below
      # wraps it in the Module failed. segment, exactly as real's
      # is_module=false-but-result-failed path does (live-verified vs
      # 2.21.6 - the fatal dump keeps the file's msg, the block reads
      # "Module failed: <detail>").
      if (plain = result["_ansible_error_detail_plain"]?.try(&.as_s?)) && plain
        msg = plain
      end
      # TaskExecutor._get_connection's own AnsibleError ("the connection
      # plugin 'X' was not found") is raised on the CONTROLLER before any
      # module/action exists, so real's block is the single task-level
      # segment at the task's Origin - no "Module failed." middle segment.
      # The executor's fatal msg is already that collapsed brief (issue
      # #2878: the generic module chain printed it twice).
      if msg.starts_with?(CONNECTION_NOT_FOUND_PREFIX) && msg.ends_with?(CONNECTION_NOT_FOUND_SUFFIX)
        if origin = error_origin_context(source_task)
          ErrorBlock.emit(ErrorBlock::Node.new(msg, source_context: origin))
        end
        return
      end
      # failed_when: turned an otherwise successful module result into a
      # failure: real replaces the result's exception with a fixed event, so
      # the block is the action-level chain carrying that wording whatever
      # the task contributed (live-verified vs 2.21.6, issue #1517: a
      # `debug:` under a True failed_when prints its own msg in the dump but
      # this text in the block). A module that FAILED keeps the
      # module-failure chain instead, and the executor marks only the
      # surviving-module case.
      if result["_ansible_failed_when_true"]?.try(&.as_bool?) == true
        root = ErrorBlock::Node.new("Task failed.", source_context: origin)
        ErrorBlock.emit(root.with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))))
        return
      end
      # A failed result carrying _ansible_fail_param names the task param
      # whose VALUE Ansible's action plugin attached as the raise's obj
      # (add_host's "Groups must be specified as a list." AnsibleActionFail):
      # the chain cannot collapse - Ansible's cause event carries the param
      # value's own Origin, producing the two-segment block with the
      # brief "Task failed: <msg>." header line.
      if (fail_param = result["_ansible_fail_param"]?.try(&.as_s?)) &&
         (param_origin = result["_ansible_fail_param_origin"]?.try(&.as_s?) || task_param_value_origin(source_task, fail_param))
        root = ErrorBlock::Node.new("Task failed.", source_context: origin)
        cause = ErrorBlock::Node.new(msg, source_context: param_origin)
        ErrorBlock.emit(root.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
        return
      end
      # A module dispatched under a `connection: local` override whose
      # resolved interpreter (the host's ansible_python_interpreter var
      # or its gathered discovered_interpreter_python fact) is missing
      # on the CONTROLLER: real's action raises the module-
      # deserialization AnsibleError WITH help_text, so the chain is the
      # three-link action shape - "Task failed." at the task's Origin,
      # the bare "Action failed." middle, then the message + help_text
      # leaf (issue #374, 2kloc.trellis-monit's `find:` task; shape
      # live-captured vs 2.19.11). The generic _ansible_action_level
      # routing below would fold it into one segment and lose both the
      # middle link and the help text.
      if interp = result["_ansible_interpreter_missing"]?.try(&.as_s?)
        unless interp.empty?
          mid = ErrorBlock::Node.new("Action failed.")
          mid.with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new(Krikri::InterpreterNotFound.message(interp),
              help_text: Krikri::InterpreterNotFound.help_text))
          ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
            .with_chain(ErrorBlock::DIRECT_CAUSE, true, mid))
          return
        end
      end
      # A gathered fact module that failed on its own (gather_facts with an
      # option setup's argument spec rejects, issue #933): the action
      # reports it as "The following modules failed to execute: ..." and
      # hangs each failed module's own error off that message as a
      # sub-event, so the chain is the two-segment action shape - "Task
      # failed." at the task's Origin, the bare "Action failed." middle,
      # then the failed_modules message with its Sub-Event box. The
      # generic routing below would fold the three messages into one
      # collapsed segment and drop the box entirely.
      if (failed_modules = result["failed_modules"]?.try(&.as_h?)) &&
         !(events = failed_modules_events(failed_modules)).empty?
        message = "The following modules failed to execute: #{failed_modules.keys.join(", ")}."
        cause = ErrorBlock::Node.new(message, events: events)
        ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, cause)))
        return
      end
      # debug:'s `var:` expression failures carry their own cause origin -
      # the `var:` VALUE token - because ansible's action plugin raises the
      # evaluation error with that tagged origin (live-verified vs 2.21.6).
      # When the executor's var-definition scan reproduced the inner failure
      # from a variable's own templated value, real chains one segment
      # deeper to that DEFINITION and shortens this one to the bare
      # "Error while resolving `var` expression." stanza.
      if msg.starts_with?(DEBUG_VAR_EXPRESSION_PREFIX) &&
         source_task.module_name.try { |name| name.split(".").last == "debug" }
        inner = result["_ansible_var_chain_inner"]?.try(&.as_s?)
        chain_origin = result["_ansible_var_chain_origin"]?.try(&.as_s?)
        mid_origin = if inner == UNTRUSTED_EXPRESSION_MESSAGE && chain_origin
                       # A trust refusal points both records at the value whose
                       # own template built the untrusted string.
                       chain_origin
                     else
                       task_param_value_origin(source_task, "var")
                     end
        plugin_wrapper = result["_ansible_debug_var_plugin_wrapper"]?.try(&.as_s?)
        plugin_cause = result["_ansible_debug_var_plugin_cause"]?.try(&.as_s?)
        cause = if plugin_cause && plugin_wrapper && inner.nil?
                  # A chained plugin cause is its own Origin-less stanza;
                  # an empty source_context keeps ErrorBlock from folding
                  # it into the wrapper line (the trailing blank is stripped
                  # by format_event, so no Origin line is printed).
                  ErrorBlock::Node.new("#{DEBUG_VAR_EXPRESSION_PREFIX}#{plugin_wrapper}",
                    source_context: mid_origin).with_chain(ErrorBlock::DIRECT_CAUSE, true,
                    ErrorBlock::Node.new(plugin_cause, source_context: chain_origin || ""))
                else
                  ErrorBlock::Node.new(inner ? "Error while resolving `var` expression." : msg,
                    source_context: mid_origin)
                end
        if inner
          leaf = ErrorBlock::Node.new(inner, source_context: chain_origin)
          # TemplateTrustCheckFailedError carries this help paragraph, which
          # real prints after the chain block (live-verified vs 2.21.6).
          leaf.help_text = UNTRUSTED_EXPRESSION_HELP if inner == UNTRUSTED_EXPRESSION_MESSAGE
          cause = cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, leaf)
        end
        ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
        return
      end
      # A controller-side ACTION plugin that RETURNED a failed result instead
      # of raising (fetch's directory src, stat failure, checksum mismatch):
      # real's executor wraps it in an AnsibleActionFail, so the block keeps
      # the "Action failed." middle segment - unlike a raised, bare
      # AnsibleActionFail or a module's own fail_json (live-verified vs
      # 2.21.6).
      if result["_ansible_action_failed_result"]?.try(&.as_bool?) == true
        ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))))
        return
      end
      # A plugin flagging _ansible_action_level failed in Ansible's controller-
      # side ACTION plugin (a bare AnsibleActionFail: no "Module failed."
      # middle segment), e.g. assemble's remote_src: false isdir() check.
      # _ansible_error_origin additionally points the CAUSE segment at the
      # file the crash happened in (Ansible's event source context comes
      # from the offending value's own origin tag): template:'s
      # `#jinja2:` directive TypeError reports against the TEMPLATE file,
      # with no line/column (live-verified vs 2.19.11).
      if result["_ansible_action_level"]?.try(&.as_bool?) == true && !result["_ansible_varname_key"]?
        root = ErrorBlock::Node.new("Task failed.", source_context: origin)
        cause = ErrorBlock::Node.new(msg)
        # An action plugin that fails the controller-side src lookup
        # (assemble's remote_src: false) chains the loader's
        # AnsibleFileNotFound as its cause: real prints that event's help
        # text as a paragraph of its own, which also keeps the block from
        # collapsing into the single header segment.
        if NeedleLookup.not_found_message?(msg)
          cause.help_text = CONTROLLER_FILE_NOT_FOUND_HELP
        end
        # The template action's undefined-chain marker (the executor
        # resolved the failing VALUE's own DEFINITION - `server_ip: "{{
        # bind_addr }}"` - and carries its rendered Origin block): real
        # 2.19.11 replaces the template-file fallback with it, live-
        # captured. Plain crash failures keep the file-path-only Origin,
        # except a compile error tagged with its template line, which real
        # renders like any line-only origin: excerpt plus caret run
        # (issue #1988).
        if (undef_origin = result["_ansible_undef_chain_origin"]?.try(&.as_s?)) && !undef_origin.empty?
          cause.source_context = undef_origin
        elsif (crash_path = result["_ansible_error_origin"]?.try(&.as_s?)) && !crash_path.empty?
          cause.source_context = if (crash_line = result["_ansible_error_origin_line"]?.try(&.as_i?)) && crash_line > 0
                                   ErrorBlock.line_origin_context(crash_path, crash_line)
                                 else
                                   "Origin: #{crash_path}"
                                 end
        elsif arg_origin = include_vars_arg_cause_origin(source_task, msg)
          # include_vars' argument validation raises with the offending
          # value as the exception's obj (include_vars.py), so real's
          # caused-by event carries that value's own Origin and the chain
          # does NOT collapse into the header (see the helper).
          cause.source_context = arg_origin
        end
        if result["_ansible_action_crash_context"]?.try(&.as_bool?) == true
          # An uncaught exception that Python chained onto an earlier one
          # (the plugin's own `except:` masking the original error): the
          # leaf carries an implicit non-following "while handling" link,
          # so real's block does not collapse - the brief names the crash,
          # then the task's own "Task failed." segment and the crash text
          # under a caused-by section (live-verified vs 2.21.6, issue
          # #1575: amtega.gitlab_projects_fact's plugin minimises
          # AnsibleUndefinedVariable into an UnboundLocalError).
          cause.with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(""))
        end
        if (cause_text = result["_ansible_error_cause"]?.try(&.as_s?)) && !cause_text.empty?
          # A crash whose exception was raised from inside the failing
          # plugin's own `except` block: real's Display walks the chain one
          # link further, so the plugin wrapper's cause prints as its own
          # record after the wrapper stanza, with no Origin of its own
          # (live-verified vs 2.21.6: the version test's "Version
          # comparison failed: ...", issues #1365 and #2511). The leaf's
          # non-following placeholder link stops the collapse from folding
          # the wrapper and its cause into one "... failed: <cause>" line.
          leaf = ErrorBlock::Node.new(cause_text)
          if (cause_help = result["_ansible_error_cause_help"]?.try(&.as_s?)) && !cause_help.empty?
            leaf.help_text = cause_help
          end
          # A cause raised with the offending VALUE as its obj carries that
          # value's Origin block (a bound method's repr under a position-less
          # `Origin: <unknown>`, issue #2806); the block prints it under the
          # cause's own message instead of folding it into the brief.
          if (cause_origin = result["_ansible_error_cause_origin"]?.try(&.as_s?)) && !cause_origin.empty?
            leaf.source_context = cause_origin
          end
          leaf.with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(""))
          cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, leaf)
        end
        ErrorBlock.emit(root.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
        return
      end
      # set_fact's (and set_stats' `data` keys') validate_variable_name
      # failure: Ansible's cause carries the invalid key's own Origin
      # (the mapping key inside the task) plus a fixed help_text
      # paragraph, so the chain cannot collapse. A non-string YAML key
      # (issue #2673) arrives marked - `_ansible_varname_key` on the
      # result names its type class: "origin" for the loader-tagged
      # types (int/float/date/datetime - the key's Origin, located by
      # the key's own text), "unknown" for a bool key (real's loader
      # passes bool singletons untagged, so the cause prints
      # `Origin: <unknown>` plus the key's text), and "none" for a None
      # key (no Origin block at all; the help text joins the cause line
      # - ErrorBlock renders a Node with help_text and no
      # source_context exactly that way). The inner text is the msg's
      # own validate text, which already carries the type name.
      # The msg reaching here may be the bare detail ("Invalid variable
      # name ...", handed over via _ansible_error_detail by set_stats'
      # executor-side failure) rather than the fatal msg's
      # "Task failed: "-prefixed form - accept both.
      if msg.match(/\A(?:Task failed: )?Invalid variable name /) &&
         (short = source_task.module_name.try { |name| name.split(".").last }) &&
         (short == "set_fact" || short == "set_stats")
        inner = msg.sub(/\ATask failed: /, "")
        root = ErrorBlock::Node.new("Task failed.", source_context: origin)
        help = "Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores."
        key_kind = result["_ansible_varname_key"]?.try(&.as_s?)
        key_text = result["_ansible_varname_text"]?.try(&.as_s?)
        key_written = result["_ansible_varname_written"]?.try(&.as_s?)
        cause = case key_kind
                when "unknown"
                  ErrorBlock::Node.new(inner, source_context: "Origin: <unknown>\n\n#{key_text}", help_text: help)
                when "none"
                  ErrorBlock::Node.new(inner, help_text: help)
                else
                  # The scan text is the key's AS-WRITTEN spelling, never
                  # its rendered value: a rendered "1" would match an
                  # earlier literal {1: 2} task's key line and point the
                  # cause at the wrong task (issue #2673 - the templated
                  # "{{ 1 }}" key's Origin is its own template text).
                  # A marker-keyed failure carries no such spelling (the
                  # plugin rendered it), so the quoted display name is
                  # the scan fallback - exact for literal keys, and for
                  # templated ones the scan's needle set includes the
                  # rendered text inside the template braces.
                  quoted = inner.match(/Invalid variable name '(.*)'(?: of type .*)?\.\z/)
                  scan_text = key_written || key_text || (quoted ? quoted[1] : inner)
                  if (key_origin = mapping_key_origin(source_task, scan_text))
                    ErrorBlock::Node.new(inner, source_context: key_origin, help_text: help)
                  else
                    # An unlocated key still keeps Ansible's fixed help
                    # paragraph on the cause segment (issue #3626): a Node
                    # with help_text and no source_context joins it to the
                    # cause line rather than dropping it.
                    ErrorBlock::Node.new(inner, help_text: help)
                  end
                end
        ErrorBlock.emit(root.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
        return
      end
      # A non-string stdout/stderr with no *_lines companion dies in the
      # controller's own splitlines derivation (UnifiedTaskResult.
      # as_result_dict's txt.splitlines()) - an action-level exception whose
      # block is the single collapsed "Task failed: '<type>' object has no
      # attribute 'splitlines'" segment at the task's Origin.
      if msg =~ /\A(?:Task failed: )?'[^']+' object has no attribute 'splitlines'\z/
        inner = msg.sub(/\ATask failed: /, "")
        ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new(inner)))
        return
      end
      # An uncaught exception from a raw-run Python module (py_module's crash
      # result) renders through the generic chain below: real ansible's
      # AnsiballZ loader catches the Exception and fails the task with the
      # collapsed one-segment block ("Task failed: Module failed: <msg>" at
      # the task's Origin, no "<<< caused by >>>" section and no second
      # paragraph), the same shape a plain fail_json gets - live-verified vs
      # ansible-playbook 2.19 (issue #523). The msg reaching the chain is the
      # bare exception detail via _ansible_error_detail, so the generic
      # "Module failed." middle segment reproduces the brief exactly.
      # A crash whose exception was raised inside an `except` block carries
      # Python's implicit __context__; the module API serializes that link,
      # and ansible-core 2.21 does not collapse it into the flat block (see
      # task_error_chain's crash_context argument).
      ErrorBlock.emit(task_error_chain(source_task.module_name, msg, origin,
        crash_context: result["_ansible_crash_context"]?.try(&.as_bool?) == true,
        handling_context: result["_ansible_error_handling_context"]?.try(&.as_s?)))
    end

    # `debug: var: undefined_name` renders the error inline ("<< error 1 - ...
    # >>", see DebugActionPlugin) and real ALSO prints a "[WARNING]:
    # Encountered 1 template error." block on stderr naming the var: value's
    # Origin (live-verified 2.19.11); deduped like every Display.warning.
    # When the failing value is a loop item, real points the Origin at the
    # item's own YAML list element - the var: keyword is only the render
    # site, the undefined name is the item literal itself - falling back to
    # the var: line only when no matching element line exists.
    private def self.emit_debug_template_error_warning(task : Task?, result : JSON::Any, loop_item : JSON::Any? = nil) : Nil
      return unless task && (hash = result.as_h?)
      # The executor captured the finalized value's own Origin when the raw
      # argument was a bare reference to a trusted variable (`var: "{{ foo }}"`
      # evaluates bar and blames foo's declaration); real's marker uses that,
      # not the var: render site.
      preferred_origin = hash["_ansible_debug_var_origin"]?.try(&.as_s?)
      # A marked evaluation (the expression's containers, or a looked-up
      # value's leaves) carries every replaced undefined with its own
      # Origin, because the numbering and the per-Origin grouping real
      # prints cannot be recovered from the marker text alone.
      if errors = hash["_ansible_debug_var_errors"]?.try(&.as_a?)
        emit_debug_marker_warnings(task, errors, preferred_origin, loop_item)
        return
      end
      hash.each_value do |value|
        next unless (text = value.as_s?) && text.valid_encoding? &&
                    (m = text.match(/\A<< error (\d+) - (.*) >>\z/))
        next unless origin = debug_var_warning_origin(task, preferred_origin, loop_item)
        warning = "[WARNING]: Encountered #{m[1]} template error.\nerror #{m[1]} - #{m[2]}\n#{origin}\n\n"
        claim_dedupe(@@warned_texts, warning) { STDERR.puts warning }
      end
    end

    # Real debug's Omit placeholder result: the `var:` expression finalized to
    # the Omit singleton, so the result carries Python's repr of Omit and
    # real warned that it could not be omitted (action/debug.py,
    # live-verified vs 2.21.6, issue #2858). Like every Display.warning it
    # is deduped on the whole rendered block, and its Origin is the `var:`
    # argument's own value token.
    private def self.emit_debug_omit_warning(task : Task?, result : JSON::Any) : Nil
      return unless task && (hash = result.as_h?)
      return unless hash["_ansible_debug_var_omitted"]?.try(&.as_bool?)
      origin = hash["_ansible_debug_var_omit_origin"]?.try(&.as_s?) ||
               debug_var_warning_origin(task, nil, nil)
      return unless origin
      warning = "[WARNING]: The result of the `var` expression could not be omitted; a placeholder was used instead.\n#{origin}\n\n"
      claim_dedupe(@@warned_texts, warning) { STDERR.puts warning }
    end

    # The Origin block one debug `var:` marker is blamed on: the executor's
    # captured value Origin, else the loop item's own list element, else
    # the `var:` argument's value token.
    private def self.debug_var_warning_origin(task : Task, preferred_origin : String?, loop_item : JSON::Any?) : String?
      if task.adhoc_cli?
        return preferred_origin || task_param_value_origin(task, "var")
      end
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)
      lines = File.read_lines(path)
      origin = preferred_origin
      if !origin && (item_text = loop_item.try(&.as_s?))
        origin = loop_item_origin(path, lines, task.source_line - 1, item_text)
      end
      unless origin
        # The var: argument is also spelled as free-form `var=name`, whose
        # Origin real places on the module directive's argument scalar (the
        # `var` token) just like any other free-form param; share the
        # general param scan so both spellings resolve to that token.
        origin = param_value_origin(path, task.source_line, "var")
      end
      origin
    end

    # One block per consecutive run of same-Origin replaced undefineds,
    # with the error numbering running across the whole result - real's
    # own grouping (live-verified vs 2.21.6: two leaves defined on
    # different lines print two "Encountered 1 template error." blocks
    # that still share the numbering, while two markers from one
    # expression share the var: token and collapse into one
    # "Encountered 2 template errors." block).
    private def self.emit_debug_marker_warnings(task : Task, errors : Array(JSON::Any), preferred_origin : String?, loop_item : JSON::Any?) : Nil
      fallback : String? = nil
      fallback_resolved = false
      resolved = errors.map do |entry|
        fields = entry.as_h?
        message = fields.try(&.["msg"]?.try(&.as_s?)) || ""
        origin = fields.try(&.["origin"]?.try(&.as_s?))
        if origin.nil?
          unless fallback_resolved
            fallback = debug_var_warning_origin(task, preferred_origin, loop_item)
            fallback_resolved = true
          end
          origin = fallback
        end
        {message, origin}
      end

      group_start = 0
      while group_start < resolved.size
        group_end = group_start
        while group_end + 1 < resolved.size && resolved[group_end + 1][1] == resolved[group_start][1]
          group_end += 1
        end
        block = String.build do |io|
          count = group_end - group_start + 1
          io << "[WARNING]: Encountered " << count << " template error" << (count == 1 ? "" : "s") << ".\n"
          (group_start..group_end).each do |index|
            io << "error " << (index + 1) << " - " << resolved[index][0] << "\n"
          end
          if origin = resolved[group_start][1]
            io << origin << "\n"
          end
          io << "\n"
        end
        claim_dedupe(@@warned_texts, block) { STDERR.puts block }
        group_start = group_end + 1
      end
    end

    # Origin context of a looped debug var: error: the loop item's own list
    # element line, found by scanning forward from the task for a loop:/
    # with_*: key and the first element line whose text is the item
    # (optionally quoted); the parser tracks per-task, not per-list-item,
    # positions. Column is the 1-based index of the item text.
    private def self.loop_item_origin(path : String, lines : Array(String), start_idx : Int32, item_text : String) : String?
      seen_loop_key = false
      (start_idx...Math.min(lines.size, start_idx + 41)).each do |idx|
        line = lines[idx]
        seen_loop_key = true if line.match(/^\s*(?:loop|with_\w+):/)
        next unless seen_loop_key && (m = line.match(/^\s*-\s+(\S.*)$/))
        body = m[1]
        if body.size >= 2 && ((body.starts_with?('"') && body.ends_with?('"')) || (body.starts_with?('\'') && body.ends_with?('\'')))
          body = body[1..-2]
        end
        next unless body == item_text && (at = line.index(item_text))
        return ErrorBlock.origin_context(path, idx + 1, at + 1)
      end
      nil
    end

    # The Origin of the loop source ELEMENT whose own scalar IS *item_text*.
    # A template that passed an element's value through (debug's
    # `var: "{{ item }}"` resolving a fact NAME it then reads) makes real
    # blame that stored value's defining position, and a list element's is
    # its own start - the opening quote of a quoted one (issue #1904,
    # eendroroy.rbenv, live-verified against 2.21.6). A loop source written
    # as a template (`loop: "{{ names }}"`) anchors its reads at whatever
    # the template resolved from, so it stays unplaced here rather than
    # mislabeled.
    def self.loop_item_scalar_origin(path : String?, source_line : Int32, item_text : String) : String?
      return nil unless path && source_line > 0 && File.file?(path)
      lines = File.read_lines(path)
      return nil if lines.size < source_line || item_text.empty?
      task_indent = lines[source_line - 1].size - lines[source_line - 1].lstrip.size
      ((source_line - 1)...Math.min(lines.size, source_line + 40)).each do |idx|
        line = lines[idx]
        if idx > source_line - 1
          indent = line.size - line.lstrip.size
          break if indent <= task_indent && line.lstrip.starts_with?("- ")
        end
        next unless (m = line.match(/^\s*(?:-\s+)?(loop|with_\w+):(.*)$/))
        rest = m[2].strip
        if rest.starts_with?('[')
          col = flow_item_scalar_column(line, item_text)
          return col ? ErrorBlock.origin_context(path, idx + 1, col) : nil
        end
        next unless rest.empty? || rest.starts_with?('#')
        return conditional_value_origin(path, source_line, m[1], nil, item_text, item_text)
      end
      nil
    end

    # The 1-based column of the flow-sequence element whose scalar IS
    # *item_text* - the element's own start, its opening quote when quoted
    # (live-verified against 2.21.6, one element of several included). nil
    # when the line holds no such element, so no Origin is invented.
    private def self.flow_item_scalar_column(line : String, item_text : String) : Int32?
      return nil unless (open = line.index('['))
      return nil unless (match = line[(open + 1)..].match(/(?<![A-Za-z0-9_.])#{Regex.escape(item_text)}(?![A-Za-z0-9_])/))
      at = open + 1 + match.begin(0)
      quote = at > 0 ? line[at - 1]? : nil
      ((quote == '"' || quote == '\'') ? at - 1 : at) + 1
    end

    # A LITERAL value boolean() refused (issue #2922) has real's three-link
    # warning and the ordinary keyword [ERROR] block; an undefined template
    # (issue #317) has the two-link pair built together.
    private def self.emit_no_log_keyword_blocks(task : Task?, result : JSON::Any, msg : String, loop_item : JSON::Any?) : Nil
      if result["_ansible_keyword_conversion"]?.try(&.as_h?)
        emit_no_log_invalid_warning(result)
        emit_task_error_block(task, result, msg, loop_item)
      else
        emit_no_log_keyword_failure(task, result)
      end
    end

    # A templated no_log: whose variable is undefined (issue #317):
    # ansible-core 2.19 prints the keyword failure through BOTH channels -
    # the "[WARNING]: Invalid no_log value for task, output will be
    # masked: <brief>" block on stderr (a Display.warning over the same
    # event tree, top record carrying no Origin - the warning is raised at
    # keyword-templating time, not by a task-failure event) and the
    # task-failure chain on stdout: "Task failed." at the task's own
    # Origin, "<<< caused by >>>" and the collapsed keyword message at the
    # no_log value token. Safe because the message names only the
    # unresolvable variable, text ansible composed itself - values never
    # render into a strict-undefined error.
    private def self.emit_no_log_keyword_failure(task : Task?, result : JSON::Any) : Nil
      marker = result["_ansible_no_log_keyword_failure"].as_h
      value_origin = marker["origin"]?.try(&.as_s?)
      cause_msg = emit_no_log_undefined_warning(value_origin, marker["undefined"]?.try(&.as_s?) || "")

      return unless task
      return unless task_origin = error_origin_context(task)
      cause = ErrorBlock::Node.new(cause_msg, source_context: value_origin)
      ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: task_origin)
        .with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
    end

    # The warning alone, for a result that does not fail on the keyword.
    def self.emit_no_log_keyword_warning(error : TaskKeywordError, value_origin : String?) : Nil
      if error.is_a?(NoLogKeywordError)
        emit_no_log_invalid_warning(value_origin, error.conversion)
      else
        emit_no_log_undefined_warning(value_origin, error.conversion)
      end
    end

    # Returns the keyword message the warning's cause link carries.
    def self.emit_no_log_undefined_warning(value_origin : String?, undefined : String) : String
      cause_msg = KeywordMessage.bare("no_log", undefined)
      collapsed = "Invalid no_log value for task, output will be masked."
      warning = String.build do |io|
        io << "[WARNING]: " << ErrorBlock.concat_message(collapsed, cause_msg) << "\n\n"
        io << collapsed << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << cause_msg << "\n"
        io << value_origin << "\n" if value_origin
      end
      claim_dedupe(@@warned_texts, warning) do
        STDERR.puts warning.colorize(:light_magenta)
      end
      cause_msg
    end

    # A LITERAL no_log: value boolean() refuses (issue #2922): real's
    # update_result_no_log fails that one attribute's post-validation while
    # the result is recorded, which Display prints as its own warning - the
    # collapsed "Invalid no_log value ..." line, then the keyword and the
    # conversion, each Origin'd at the no_log value - and the result is
    # masked (the caller prints the censored fatal line). Only the warning
    # is built here: the [ERROR] block is the ordinary keyword chain.
    private def self.emit_no_log_invalid_warning(result : JSON::Any) : Nil
      marker = result["_ansible_no_log_keyword_failure"].as_h
      keyword = result["_ansible_keyword_conversion"]?.try(&.as_h?)
      emit_no_log_invalid_warning(keyword.try(&.["origin"]?.try(&.as_s?)),
        marker["conversion"]?.try(&.as_s?) || "")
    end

    def self.emit_no_log_invalid_warning(value_origin : String?, conversion : String) : Nil
      collapsed = "Invalid no_log value for task, output will be masked."
      cause_msg = KeywordMessage.middle("no_log")
      detail = ErrorBlock.concat_message(cause_msg, conversion)
      warning = String.build do |io|
        io << "[WARNING]: " << ErrorBlock.concat_message(collapsed, detail) << "\n\n"
        io << collapsed << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << cause_msg << "\n"
        io << value_origin << "\n" if value_origin
        io << "\n<<< caused by >>>\n\n"
        io << conversion << "\n"
        io << value_origin << "\n" if value_origin
      end
      claim_dedupe(@@warned_texts, warning) do
        STDERR.puts warning.colorize(:light_magenta)
      end
    end

    # A keyword failure stops a module task before it could set "changed",
    # but real's include_tasks:/include_role:/include_vars: results do keep
    # the key (live-verified vs 2.21.6, issues #2922 and #2962).
    private def self.keyword_failure_changed_field(task : Task?) : String
      return "" unless task && task.module_name.split('.').last != "debug"
      ", \"changed\": false"
    end

    private def self.emit_assert_that_chain(task : Task, inner : String, index : Int32, loop_item : JSON::Any? = nil,
                                            value_cause_origin : String? = nil, cause_override : String? = nil,
                                            nil_cause : Bool = false) : Bool
      task_origin = error_origin_context(task)
      item_origin = assert_that_origin(task, index)
      return false unless task_origin && (item_origin || cause_override || nil_cause)

      # A missing name the condition's own source text does NOT spell out
      # was reached through a failing VALUE (bcoca.tidy's `that:
      # "{{item}}"` reading a literal with_items entry, probe-verified vs
      # 2.19.11): real 2.19's chain gains a third record - the middle link
      # collapses to the bare period form at the failing that: item and
      # the bare missing-name cause follows at the value's defining site,
      # the same "reached through a var value" shape the when: chain
      # prints. A name the condition itself references keeps the
      # two-record chain (live-verified: `that: "(x|length) > 0"`, looped
      # or not). The site is either a literal loop item's own entry
      # (locatable from the source here) or a variable's definition, which
      # only the executor can resolve - it renders that Origin into
      # _ansible_that_cause_origin (issue #2417).
      mid_msg = inner
      leaf = nil
      # A test/filter plugin that wrapped an underlying Python exception
      # chains one more Origin-less record after the wrapper stanza (hash's
      # hashlib ValueError, version's comparison failure, ...), the same
      # split the when:/arg-finalization/template surfaces share through
      # PluginFailure.
      wrapper, plugin_cause = PluginFailure.split_chain(inner)
      if plugin_cause
        mid_msg = wrapper
        leaf = ErrorBlock::Node.new(plugin_cause, source_context: "")
      elsif (raw_that = assert_that_raw_text(task, index)) &&
            (missing = ConditionalUndefinedCause.missing_name(inner, raw_that)) &&
            (leaf_origin = failing_loop_item_origin(task, missing, loop_item) || value_cause_origin)
        mid_msg = ConditionalUndefinedCause::BARE_MIDDLE
        leaf = ErrorBlock::Node.new(ConditionalUndefinedCause.record(missing), source_context: leaf_origin)
      end

      root = ErrorBlock::Node.new("Task failed.", source_context: task_origin)
      cause_origin = if nil_cause
                       nil
                     else
                       cause_override || item_origin
                     end
      cause = ErrorBlock::Node.new(mid_msg, source_context: cause_origin,
        help_text: inner == UNTRUSTED_EXPRESSION_MESSAGE ? UNTRUSTED_EXPRESSION_HELP : nil)
      # The empty-conditional and must-be-strings classes carry the
      # ALLOW_BROKEN_CONDITIONALS hint as the cause record's help text:
      # real folds it onto the caused-by stanza's own line (live-verified
      # vs 2.21.6: "Empty conditional expressions are not allowed. Broken
      # conditionals can be temporarily allowed ..."), where the
      # non-bool class prints it after the block instead.
      if inner.starts_with?(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE) ||
         inner.starts_with?("Conditional expressions must be strings.")
        cause.help_text = "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."
      end
      cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, leaf) if leaf
      ErrorBlock.emit(root.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
    end

    # The failing that: item's raw source text, from the position
    # assert_that_origin locates to the end of its line: the gate for the
    # third chain record - a missing name spelled out in the condition's
    # own source is a direct reference, one that only arrives through the
    # rendered value (a loop item, `that: "{{item}}"`) is a value-lineage
    # failure. Public because TaskExecutor resolves that record's defining
    # site against this same text (attach_assert_that_cause_origin).
    def self.assert_that_raw_text(task : Task, index : Int32) : String?
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      if pos = assert_that_position(lines, task.source_line - 1, index)
        lines[pos[0] - 1][(pos[1] - 1)..]
      end
    end

    # The failing loop item's own position in the task's literal inline
    # loop list - the defining site of the value the templated `that:`
    # read, where real 2.19 pins the assert-that chain's third record
    # (live-verified vs 2.19.11 on bcoca.tidy's with_items preflight:
    # `that: "{{item}}"` failing on `'(tidy_expected|length) > 0'` points
    # the cause at that item's own line/column). The failing item is
    # matched by VALUE first - the missing name often appears in several
    # items (bcoca.tidy's own `'tidy_expected is defined'` and
    # `'(tidy_expected|length) > 0'`) and only the failing ITERATION's
    # line is real's Origin - falling back to the first item spelling the
    # name. Best-effort like the other locators: a templated loop source,
    # a flow list, or a flattening with_items returns nil and the chain
    # keeps its two-record shape rather than guessing.
    private def self.failing_loop_item_origin(task : Task, missing : String, loop_item : JSON::Any?) : String?
      kind = task.loop_kw.literal_kind || return nil
      return nil unless kind == "loop" || kind == "with_items"
      items = task.loop_kw.items
      return nil unless items && !items.empty?
      return nil if kind == "with_items" && items.any?(&.as_a?)
      item_index = if loop_item && (text = loop_item.as_s?)
                     items.index { |item| item.as_s? == text }
                   end
      item_index ||= items.index { |item| (text = item.as_s?) && text.match(/\b#{Regex.escape(missing)}\b/) }
      return nil unless item_index

      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)
      lines = File.read_lines(path)
      if pos = literal_loop_item_position(lines, task.source_line - 1, kind, item_index)
        ErrorBlock.origin_context(path, pos[0], pos[1])
      end
    end

    # Position (1-based line, 1-based column) of a literal inline loop
    # list's item number `item_index` (0-based): the `loop:`/`with_items:`
    # key line at the task's own indent, then that index'th "- " entry at
    # a uniform deeper indent, its value's first character (the same
    # column the assert that: item scan pins - real's caret lands on the
    # item's opening quote). Same scan shape as the executor's
    # loop_item_value_position minus the mapping-key narrowing.
    private def self.literal_loop_item_position(lines : Array(String), start_idx : Int32, kind : String, item_index : Int32) : {Int32, Int32}?
      anchor = lines[start_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      loop_idx = nil
      ((start_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if stripped.starts_with?("- ") && (line.size - line.lstrip.size) <= task_key_indent - 2
        next unless stripped.starts_with?("#{kind}:") &&
                    (line.size - line.lstrip.size) == task_key_indent
        loop_idx = idx
        break
      end
      return nil unless loop_idx

      loop_indent = lines[loop_idx].size - lines[loop_idx].lstrip.size
      item_indent = nil
      item_seen = 0
      ((loop_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?('#')
        indent = line.size - line.lstrip.size
        break if indent <= loop_indent
        next unless stripped.starts_with?("- ")
        next if item_indent && indent != item_indent
        item_indent ||= indent
        if item_seen == item_index
          dash = line.index!("- ")
          item_rest = line[(dash + 2)..]
          column = dash + 2 + (item_rest.size - item_rest.lstrip.size) + 1
          return {idx + 1, column}
        end
        item_seen += 1
      end
      nil
    end

    # Origin context of assert's that: item number `index` (0-based): the
    # scalar's own line/column, found by scanning the task's source lines
    # (the parser tracks per-task, not per-list-item, positions).
    private def self.assert_that_origin(task : Task, index : Int32) : String?
      if task.adhoc_cli?
        args = task.adhoc_args
        return nil unless args
        that = args["that"]?
        return nil unless that
        item = if arr = that.as_a?
                 arr[index]?
               elsif index == 0
                 that
               end
        return nil unless item
        return description_origin_context("<CLI option '-a'>", adhoc_value_text(item))
      end
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      if pos = assert_that_position(lines, task.source_line - 1, index)
        ErrorBlock.origin_context(path, pos[0], pos[1])
      end
    end

    # Position (1-based line, 1-based column) of assert's that: item
    # number `index` (0-based) within the source, scanned from start_idx.
    # Public so the templating-delimiters deprecation emitter can point
    # assert's per-item Origin without going through the ErrorBlock
    # text form.
    def self.assert_that_position(lines : Array(String), start_idx : Int32, index : Int32) : {Int32, Int32}?
      (start_idx...lines.size).each do |idx|
        line = lines[idx]
        found = line.match(/(?:"that"|'that'|that)[ \t]*:/)
        next unless found
        key_at = found.begin(0)
        key_end = found.end(0)
        unless line[0...key_at].strip.empty?
          next unless line[0...key_at].includes?('{')
          if pos = flow_assert_that_position(lines, idx, index)
            return pos
          end
          next
        end
        rest = line[key_end..]
        unless rest.strip.empty?
          value_start = key_end + (rest.size - rest.lstrip.size)
          # A FLOW sequence (`that: ["a", false]`) is ONE node, while real
          # labels the failing ITEM's own token - the value token is the
          # `[` one column left of it (live-verified vs 2.21.6, issue
          # #2901).
          if rest.lstrip.starts_with?('[')
            items = FlowSequenceSource.items(lines, idx, value_start)
            return {items[index][0] + 1, items[index][1]} if index < items.size
          end
          column = value_start + 1
          return {idx + 1, column}
        end

        key_indent = line.size - line.lstrip.size
        count = 0
        ((idx + 1)...lines.size).each do |item_idx|
          item_line = lines[item_idx]
          stripped = item_line.strip
          next if stripped.empty? || stripped.starts_with?('#')
          indent = item_line.size - item_line.lstrip.size
          # A folded multi-line item's continuation lines sit deeper than
          # the `that:` key without starting with "- " - they belong to
          # the item just passed, so skipping them (not ending the scan)
          # is what lets later items still get their positions. Indented
          # no deeper than the key, they end the `that:` value instead:
          # crossing that boundary walked into the NEXT task's `- name:`
          # line, which is how a folded scalar's Origin came out as the
          # following task (issue #2273, metno.chrony's preflight assert).
          unless stripped.starts_with?("- ")
            break if indent <= key_indent
            # A flow sequence opening on a CONTINUATION line (`that:` then
            # `  ["a", false]`) is still located by item index - real
            # labels that item's own token, not the `[`.
            if stripped.starts_with?('[')
              items = FlowSequenceSource.items(lines, item_idx, indent)
              return {items[index][0] + 1, items[index][1]} if index < items.size
            end
            # No "- " item at all: the whole `that:` value is ONE folded
            # plain scalar, so its first line IS item 0's own position -
            # real pins the caret on that line's first character
            # (live-verified vs 2.21.6).
            return {item_idx + 1, indent + 1} if index == 0 && count == 0
            next
          end
          # Same-indent list form (`that:` with its items undented to the
          # key's own column) is still this task's value; anything shallower
          # is the next task or block.
          break if indent < key_indent
          if count == index
            dash = item_line.index!("- ")
            item_rest = item_line[(dash + 2)..]
            column = dash + 2 + (item_rest.size - item_rest.lstrip.size) + 1
            return {item_idx + 1, column}
          end
          count += 1
        end
        return nil
      end
      assert_that_kv_position(lines, start_idx, index)
    end

    # A `that` key written inside a flow mapping, which only the parser's
    # own marks can place.
    private def self.flow_assert_that_position(lines : Array(String), idx : Int32, index : Int32) : {Int32, Int32}?
      map = YamlSourceMap.scan(lines.join('\n'))
      path = map.all_nodes.map(&.[0]).find { |node| node.ends_with?("/that") && map.key_at?(node).try(&.[0]) == idx + 1 }
      return nil unless path
      map.at?("#{path}/#{index}") || map.at?(path)
    end

    # A free-form `assert: that=...` module-args string carries its one
    # condition after a `that=` token instead of under a `that:` key, and a
    # bare-string task arg is always exactly one condition in ansible (its
    # assert action wraps a non-list `that` as one) - so only index 0 can
    # be located. Real pins that item's Origin at the TOKEN itself
    # (live-verified vs 2.21.6: `- ansible.builtin.assert: that="{{ 1 == 1
    # }}"` reports column 31, the `t` of `that=`), which is also what makes
    # the k=v form's delimiters deprecation and failing-chain Origin match.
    private def self.assert_that_kv_position(lines : Array(String), start_idx : Int32, index : Int32) : {Int32, Int32}?
      return nil unless index == 0
      return nil unless start_idx >= 0 && start_idx < lines.size
      start_indent = lines[start_idx].size - lines[start_idx].lstrip.size
      (start_idx...lines.size).each do |idx|
        line = lines[idx]
        # The scan stays inside this task: the next task's dash sits at the
        # anchor's own indent.
        break if idx > start_idx && line.strip.starts_with?("- ") &&
                 (line.size - line.lstrip.size) <= start_indent
        if token = assert_that_kv_token_at(line)
          return {idx + 1, token + 1}
        end
      end
      nil
    end

    # Offset of a free-form `that=` token: it must follow the module key's
    # colon, so a `that=` inside a task NAME or another argument's value
    # never reads as the token.
    private def self.assert_that_kv_token_at(line : String) : Int32?
      offset = 0
      while at = line.index("that=", offset)
        return at if at > 0 && line[at - 1].whitespace? && line[0...at].rstrip.ends_with?(':')
        offset = at + 5
      end
      nil
    end

    # Origin context of a mapping key named `key` inside a task (set_fact's
    # variable name, include_vars' option): the key's own line/column
    # inside the task, found by scanning the task's source lines for the
    # key followed by ':' (a quoted key points at the opening quote, like
    # Ansible's per-key Origin).
    # Public so TaskExecutor's set_fact reserved-name warning (issued from
    # merge_ansible_facts, outside this result-dump path) can reuse the same
    # per-key Origin scan.
    def self.mapping_key_origin(task : Task, key : String) : String?
      if task.adhoc_cli?
        return description_origin_context("<unknown>", key)
      end
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      # A QUOTED key carries its colon AFTER the closing quote
      # (`"bad-name": 1`), so a bare "<key>:" needle never matches it -
      # Ansible still points its per-key Origin at the opening quote, and at
      # the same column as the bare form (live-verified vs 2.19.11: both
      # `bad-name: 1` and `"bad-name": 1` give column 9 on an
      # 8-space-indented line). Match whichever spelling occurs first.
      source_forms = [key]
      source_forms.concat(Krikri.yaml_escape_source_forms(key))
      needles = source_forms.flat_map { |form| ["\"#{form}\":", "'#{form}':", "#{form}:"] }
      ((task.source_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        at = needles.compact_map { |needle| line.index(needle) }.min?
        next unless at
        before = line[0...at]
        # Only a mapping key: nothing but whitespace before it (block
        # style), or a flow-mapping opener/separator (issue #2673:
        # `set_fact: {1: 2}` / `{10: 1, 2: 2}` - real's per-key Origin
        # points at the key inside the flow mapping).
        next unless before.strip.empty? || before.rstrip.ends_with?('{') || before.rstrip.ends_with?(',')
        return ErrorBlock.origin_context(path, idx + 1, at + 1)
      end
      # A YAML date/datetime key's wire text is Python's normalized
      # str()/iso form ("2026-03-10", "2026-03-10 05:00:00"), which can
      # differ from the source spelling (`2026-03-10T05:00:00:`) - and a
      # set_stats :iso key is the 'T' form even for a space-separated
      # source token (issue #3626). Fall back to a date/time-aware scan
      # when the key itself is date-shaped.
      if key.matches?(/\A\d{4}-\d{2}-\d{2}/)
        return date_mapping_key_origin(path, lines, task.source_line - 1, key)
      end
      nil
    end

    # Best-effort date/datetime mapping-key Origin scan (issue #3626):
    # locate a date/datetime-like token at a valid key position (same
    # whitespace/flow-mapping rule as the exact scan above), normalize it
    # by parsing YAML, and accept it only when it names the same Time as
    # *key*. A token that does not parse or does not match is skipped, so
    # a wrong position is never returned.
    private def self.date_mapping_key_origin(path : String, lines : Array(String), start_idx : Int32, key : String) : String?
      token_re = /\d{4}-\d{2}-\d{2}(?:[Tt ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?/
      key_time = parse_yaml_time_token(key)
      ((start_idx)...lines.size).each do |idx|
        line = lines[idx]
        offset = 0
        while offset < line.size
          match = token_re.match(line, offset) || break
          at = match.begin(0)
          token = match[0]
          offset = match.end(0)
          after = line[match.end(0)..]
          # A mapping key is followed by ':'; a quoted date key puts the
          # colon after its closing quote. Require that same shape here.
          after = after[1..] if after.starts_with?('"') || after.starts_with?('\'')
          next unless after.starts_with?(':') || after.lstrip.starts_with?(':')
          before = line[0...at]
          # A quoted key's Origin points at its opening quote (same as the
          # exact scan above); strip it from the before-text used for the
          # key-position check and remember it for the returned column.
          origin_at = at
          if before.ends_with?('"') || before.ends_with?('\'')
            origin_at = before.size - 1
            before = before[0...-1]
          end
          next unless before.strip.empty? || before.rstrip.ends_with?('{') || before.rstrip.ends_with?(',')
          candidate = parse_yaml_time_token(token)
          next unless candidate
          if Krikri.python_yaml_time_text(candidate) == key ||
             Krikri.python_yaml_time_iso_text(candidate) == key ||
             (key_time && Krikri.python_yaml_time_text(candidate) == Krikri.python_yaml_time_text(key_time))
            return ErrorBlock.origin_context(path, idx + 1, origin_at + 1)
          end
        end
      end
      nil
    end

    # Parse one YAML timestamp candidate into a Time for comparing normalized
    # spellings (nil for anything that does not parse as a YAML timestamp).
    private def self.parse_yaml_time_token(text : String) : Time?
      parsed = YAML.parse("k: #{text}")
      parsed["k"]?.try(&.raw).as?(Time)
    rescue
      nil
    end

    # The caused-by Origin of an include_vars argument-validation failure.
    # Ansible raises those with the OFFENDING VALUE as the exception's obj
    # (include_vars.py), so its event carries that value's own source
    # context and the chain stays two-segment instead of collapsing into
    # the header. Two shapes pass an obj: the unknown-option loop tags the
    # KEY (`obj=arg` - "<key> is not a valid option in include_vars",
    # caret on the key) and _set_args' non-list check tags the VALUE
    # (`obj=self.valid_extensions` - "The 'extensions' option must be a
    # list.", caret on the value). The file/dir mixing error passes the
    # whole args mapping (obj=self._task.args), which yields no usable
    # origin, so its block stays collapsed. Live-verified against
    # ansible-playbook 2.21.6; best-effort like the scans above, so an
    # option written inline (`include_vars: {flie: x}`) keeps the
    # collapsed shape rather than pointing at a wrong position.
    def self.include_vars_arg_cause_origin(task : Task, msg : String) : String?
      short = task.module_name.try { |name| name.split(".").last }
      return nil unless short && [Task::INCLUDE_VARS_MODULE, "include_vars"].includes?(short)
      if match = msg.match(/\A(.+) is not a valid option in include_vars\z/)
        return mapping_key_origin(task, match[1])
      end
      return task_param_value_origin(task, "extensions") if msg == "The 'extensions' option must be a list."
      nil
    end

    # The Origin of a task param's VALUE (the position Ansible's
    # AnsibleActionFail obj= attaches as the failing event's source
    # context - e.g. add_host's `groups: 5` points at the 5, column of
    # the value, not the key). Same best-effort text scan as
    # mapping_key_origin above, but the caret lands on the first
    # non-space character after `key:`.
    # Public (same reason as mapping_key_origin) so the lookup dispatch's
    # Jinja-const embedded-template warning - emitted from inside the
    # expression evaluator while THIS param is being finalized, and the
    # evaluator otherwise has no route to the task (issue #259) - can
    # produce the same value-position Origin real's warning carries.
    # When the caller already carries just the param's source position
    # (the evaluator, which can't name Task at all - see
    # VarSubstitutor#current_task_param), use param_value_origin.
    def self.task_param_value_origin(task : Task, key : String) : String?
      if task.adhoc_cli?
        if value = task.adhoc_args.try(&.[key]?)
          return description_origin_context("<CLI option '-a'>", adhoc_value_text(value))
        end
        return nil
      end
      param_value_origin(task.source_file, task.source_line, key)
    end

    # The Origin of a variable's own `name:` declaration. Real attributes a
    # trust refusal to the value that built the untrusted string, so a bare
    # `var: "{{ tmpl }}"` whose target value is itself a template points here
    # rather than at the var: line (live-verified vs 2.21.6).
    def self.variable_definition_origin(path : String?, name : String) : String?
      return nil unless path && File.file?(path)
      File.read_lines(path).each_with_index do |line, idx|
        next unless match = line.match(/^\s*#{Regex.escape(name)}:\s*(\S.*)$/)
        return ErrorBlock.origin_context(path, idx + 1, match.begin(1) + 1)
      end
      nil
    end

    # The Origin of a param supplied by `module_defaults:` rather than by the
    # task itself. A `var: "{{ 'foo' }}"` default is still module args to
    # ansible, so the trust refusal's chain points at the default's value
    # token in the playbook, not at the task that consumed it (live-verified
    # vs 2.21.6). Best-effort source scan like the other Origin helpers.
    def self.module_defaults_param_value_origin(task : Task, module_name : String, key : String) : String?
      path = task.source_file
      return nil unless path && File.file?(path)
      lines = File.read_lines(path)
      short = module_name.split(".").last
      names = [short, "ansible.builtin.#{short}", "ansible.legacy.#{short}"]
      best = nil.as(Tuple(Int32, Int32)?)
      idx = 0
      while idx < lines.size
        header = lines[idx].match(/^(\s*)module_defaults:\s*$/)
        unless header
          idx += 1
          next
        end
        md_indent = header[1].size
        j = idx + 1
        while j < lines.size
          line = lines[j]
          indent = line.size - line.lstrip.size
          break if !line.strip.empty? && indent <= md_indent
          mod = line.match(/^\s*([A-Za-z0-9_.]+):\s*$/)
          if mod && names.includes?(mod[1])
            mod_indent = indent
            k = j + 1
            while k < lines.size
              param_line = lines[k]
              param_indent = param_line.size - param_line.lstrip.size
              break if !param_line.strip.empty? && param_indent <= mod_indent
              if positions = mapping_key_positions(param_line, key)
                col = positions[1]
                while col < param_line.size && param_line[col] == ' '
                  col += 1
                end
                candidate = {k, col}
                # The nearest declaration above the task is the one ansible
                # folded in; a later play's defaults must not win.
                if k < task.source_line - 1
                  if (current = best).nil? || k > current[0]
                    best = candidate
                  end
                elsif best.nil?
                  best = candidate
                end
              end
              k += 1
            end
          end
          j += 1
        end
        idx = j
      end
      return nil unless best
      ErrorBlock.origin_context(path, best[0] + 1, best[1] + 1)
    end

    # *text* is the raw value being rendered when the caller knows it: a
    # task's own `name:` and a module's own `name:` param are both
    # "name:" keys near the task's line, and only the rendered text picks
    # the right one (e.g. the user module's name: read points at the
    # param's own value token, never at the task name's token above it).
    def self.param_value_origin(path : String?, source_line : Int32, key : String, text : String? = nil) : String?
      return nil unless path && source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      return free_form_param_origin(path, lines, source_line, key) unless idx = param_key_line_index(lines, source_line, key, text)
      line = lines[idx]
      col = mapping_key_positions(line, key).try(&.[1]) || (line.index!("#{key}:") + key.size + 1)
      while col < line.size && line[col] == ' '
        col += 1
      end
      ErrorBlock.origin_context(path, idx + 1, col + 1)
    end

    # The `<key>:` token in *line*, as {index of the key text, index just
    # past the colon}. A QUOTED mapping key (`"{{ item }}":`, which
    # set_fact's own dynamically-named facts use) carries YAML's closing
    # quote between the key's text and its colon, so a plain `<key>:`
    # search finds nothing and the read had no Origin at all - real still
    # tags that value at its own token (issue #1825: kaos2oak.
    # oracle_java's `"{{ item[8:] }}": "{{ vars[...] }}"`).
    private def self.mapping_key_positions(line : String, key : String) : Tuple(Int32, Int32)?
      needle = "#{key}:"
      if at = line.index(needle)
        return {at, at + needle.size}
      end
      search = 0
      while at = line.index(key, search)
        after = at + key.size
        if (quote = line[after]?) && (quote == '"' || quote == '\'') && line[after + 1]? == ':'
          return {at, after + 2}
        end
        search = after
      end
      nil
    end

    # The command-family modules whose free-form task arg is one raw
    # command line instead of `key=value` params. PlaybookParser's own
    # RAW_COMMAND_MODULES is the parser's authority, but plugin, fuzz and
    # single-file spec compiles pull this file WITHOUT the parser, so the
    # short names are repeated here rather than required.
    RAW_COMMAND_FREE_FORM_MODULES = {"command", "shell", "script", "raw"}

    # A module called in its free-form form (`fail: msg="..."`,
    # `debug: msg="..."`) writes its params inside the action directive's
    # own scalar, where the `<key>:` line scan finds nothing. Ansible
    # templates that scalar as ONE YAML node, so a read inside ANY of its
    # params carries the NODE's own start mark - the first param's token,
    # whichever param spells the read (fabiohbarbosa.synapse's failing
    # `fail: msg="... {{ ansible_distribution }} ..."` reported 9:9, the
    # `msg=` that opens the scalar; issue #1089, live-verified against
    # 2.21.6). CSCfi.389-ds' `lineinfile: dest=... regexp="^{{ ... }}"
    # line="{{ ... }}"` reported that same opening `dest=` column for the
    # read in the SECOND param (issue #2475, live-verified against 2.21.6).
    # A command-family directive is the same node: its whole value is
    # Ansible's single `_raw_params` argument, so every read inside it -
    # the `cmd=` spelling included - is tagged at the value's first token
    # (issue #1201: softasap.sa-mailhog's `shell: |` block reading
    # `ansible_service_mgr` reported 3:12, the `|`, with no `<key>=`
    # anywhere on that line). An `action:`/`local_action:` directive
    # naming one of those modules inline anchors at the module token
    # instead, the value `_normalize_old_style_args` turns into
    # `_raw_params` (live-verified against 2.21.6: `action: shell echo {{ x }}`
    # reports the `shell` token).
    private def self.free_form_param_origin(path : String, lines : Array(String), source_line : Int32, key : String) : String?
      return nil unless token = free_form_key_token(lines, source_line, key)
      ErrorBlock.origin_context(path, token[0] + 1, token[1] + 1)
    end

    # The line and 0-based column of the free-form args scalar a module
    # directive of THIS task's block spells, which is where real anchors a
    # read inside any of that scalar's params. nil when no such directive
    # spells *key* as `<key>=` (a mapping-form args block has no such
    # token, and its own `<key>:` line is what places the read).
    private def self.free_form_key_token(lines : Array(String), source_line : Int32, key : String) : Tuple(Int32, Int32)?
      needle = "#{key}="
      task_indent = source_line > 0 && source_line <= lines.size ? lines[source_line - 1].size - lines[source_line - 1].lstrip.size : 0
      ((source_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        # Stop at the next task: a free-form directive belongs to THIS
        # task's own mapping block.
        if idx > source_line - 1
          indent = line.size - line.lstrip.size
          break if indent <= task_indent && line.lstrip.starts_with?("- ")
        end
        colon = line.index(':')
        next unless colon
        directive = line[0...colon].strip
        # Only a module/action directive, never an arbitrary value that
        # happens to contain "<key>=" somewhere in the scalar. A task's
        # own `- name:` opens its mapping rather than calling a module, so
        # a name whose text spells "<key>=" (issue #1201's
        # `- name: G free-form cmd=`) must not be mistaken for the call.
        next unless directive.matches?(/\A(?:-\s+)?(?:[A-Za-z0-9_]+\.)*[A-Za-z0-9_]+\z/)
        short = directive.sub(/\A-\s+/, "").split('.').last?
        next if short == "name"
        rest = line[(colon + 1)..]
        # The value token's own 0-based column: just past the colon and
        # the whitespace that follows it.
        value_col = colon + 1 + (rest.size - rest.lstrip.size)
        if key == "cmd" && short && RAW_COMMAND_FREE_FORM_MODULES.includes?(short)
          return nil if rest.strip.empty?
          return {idx, value_col}
        end
        if key == "cmd" && (short == "action" || short == "local_action") && !rest.strip.empty?
          token = rest.lstrip.split(/\s+/, 2).first?
          if token && RAW_COMMAND_FREE_FORM_MODULES.includes?(token.split('.').last)
            return {idx, value_col}
          end
        end
        at = line.index(needle)
        next unless at && colon < at
        # The node's start mark, never the `<key>=` token that spells the
        # read: real templates the whole `key=value` scalar as one
        # operation. The two coincide only when the read sits in the FIRST
        # param, which is every earlier case here (see the comment above).
        return {idx, value_col}
      end
      nil
    end

    # The Origin of a top-level fact read inside a LOOP SOURCE. Ansible
    # renders a loop's items in order and pins the deprecation at the
    # list ELEMENT that named the fact - its own scalar token
    # (`- "{{ ansible_os_family }}.yml"`), never at the `<key>:` line -
    # live-verified vs 2.21.6 on mullholland.ntp's with_first_found, whose
    # candidates are block-sequence elements (issue #956). *name* is the
    # fact being read, so the element that actually named it wins; nil
    # when no element of the source names it.
    def self.loop_source_origin(path : String?, source_line : Int32, key : String, name : String? = nil) : String?
      return nil unless path && source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      return nil unless idx = param_key_line_index(lines, source_line, key)
      key_line = lines[idx]
      needle = "#{key}:"
      rest = key_line[(key_line.index!(needle) + needle.size)..]
      key_indent = key_line.size - key_line.lstrip.size
      # A loop source written on the key line itself (`loop: "{{ x }}"`,
      # `with_items: [a, b]`) keeps the plain param-VALUE position.
      unless rest.strip.empty?
        # A block scalar loop source (`with_items: >`) writes its template
        # on the indented lines BELOW the key, but real tags that whole
        # scalar at its START - the indicator itself - and renders it as
        # one templating operation, so a fact read anywhere inside reports
        # the indicator's column (issue #2091,
        # openmicroscopy.network-cloud-interfaces; live-verified against
        # 2.21.6).
        if block_scalar_indicator?(rest.strip)
          return param_value_origin(path, source_line, key) unless name
          return nil unless loop_item_continuation_names?(lines, idx, key_indent, name)
          return param_value_origin(path, source_line, key)
        end
        return nil if name && !key_line.includes?(name)
        return param_value_origin(path, source_line, key)
      end
      # A block-sequence loop source: ansible tags every stored YAML scalar
      # with its defining position and renders each item through the templar,
      # so a fact read belongs to the VALUE scalar that named it - a mapping
      # item's value token (`- name: net...{{ ansible_default_ipv4 }}`), a
      # quoted scalar's opening quote, a nested leaf, or a block scalar's
      # indicator (issues #956, #1602, #1871, #3049; live-verified against
      # 2.21.6). Resolve that leaf through the source map before the line
      # scan, whose `- ` column is only the item's container start.
      if name
        if origin = loop_source_leaf_origin(path, idx, key, name)
          return origin
        end
      end
      ((idx + 1)...lines.size).each do |val_idx|
        val_line = lines[val_idx]
        val_stripped = val_line.strip
        next if val_stripped.empty? || val_stripped.starts_with?("#")
        val_indent = val_line.size - val_line.lstrip.size
        break if val_indent < key_indent
        next unless val_stripped.starts_with?("- ")
        # A folded/literal block scalar item (`- >-`, iancleary.nodejs's
        # NodeSource repo entries) writes its template on the indented
        # lines BELOW the dash, while real anchors a read there at the
        # scalar's own start - the block indicator itself - so the name
        # match has to look through the item's continuation lines
        # (issue #1871, live-verified against 2.21.6).
        if name
          names_item = val_line.includes?(name) ||
                       (block_scalar_item?(val_stripped) && loop_item_continuation_names?(lines, val_idx, val_indent, name))
          next unless names_item
        end
        # The element's own scalar start - a quoted scalar's opening quote,
        # which is where ansible anchors it.
        return ErrorBlock.origin_context(path, val_idx + 1, val_indent + 3)
      end
      nil
    end

    # `- >-`, `- |`, `- >+2` - a block scalar indicator as the item's whole
    # value.
    private def self.block_scalar_item?(item_text : String) : Bool
      item_text.matches?(/\A-\s+[>|][0-9+-]*\z/)
    end

    # `>`, `|`, `>-`, `|+2` - a block scalar indicator as a mapping key's
    # whole value (`with_items: >`), whose text sits on the indented lines
    # below it.
    private def self.block_scalar_indicator?(rest : String) : Bool
      rest.matches?(/\A[>|][0-9+-]*\z/)
    end

    # Whether a block scalar item's indented continuation lines name
    # *name*: stops at the first line back at the item's own indent (the
    # next element, or the enclosing block).
    private def self.loop_item_continuation_names?(lines : Array(String), item_idx : Int32, item_indent : Int32, name : String) : Bool
      ((item_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        next if line.strip.empty?
        return false if (line.size - line.lstrip.size) <= item_indent
        return true if line.includes?(name)
      end
      false
    end

    # The Origin of a fact read inside a block-sequence loop source item that
    # named it: the first (document-order) stored YAML scalar under the loop
    # key whose own value text includes *name*, exactly where ansible tags it.
    private def self.loop_source_leaf_origin(path : String, key_line_idx : Int32, key : String, name : String) : String?
      map = YamlSourceMap.scan(File.read(path))
      base = map.key_value_after(key, key_line_idx + 1).try(&.[0]) || return nil
      pos = map.leaf_naming(base, name) || return nil
      ErrorBlock.origin_context(path, pos[0], pos[1])
    rescue
      nil
    end

    # The Origin of a top-level fact read inside a CONDITIONAL clause
    # (`when:`/`until:`/...). Ansible tags every YAML scalar with its own
    # position and evaluates a conditional's list ITEM as one templating
    # operation, so a fact read inside a block-sequence clause reports that
    # item's scalar token (`- ansible_distribution == "CentOS"`), never the
    # `when:` key line (live-verified vs 2.21.6 on jetune.docker's
    # initialize.yml, which is the shape issue #990 caught at the key
    # line). A clause written on the key line itself (`when: x == 'y'`)
    # keeps the plain param-VALUE position. *name* is the fact being read,
    # so the item that actually named it wins; a lone item is taken as-is
    # (a wrapped scalar can name the fact on a continuation line), and a
    # multi-item list with no naming item falls back to the key-line value
    # position rather than guessing which item real was evaluating.
    # *clause* is the item text real was actually templating, so it beats
    # the name match: two items can name the SAME fact
    # (dtoch56.prepare_host's `'"systemd-timesyncd.service" in services'`
    # pair, issue #1021) and real pins each read at ITS OWN item's scalar
    # token - only the evaluated clause disambiguates them.
    def self.conditional_value_origin(path : String?, source_line : Int32, key : String, name : String? = nil, clause : String? = nil, text : String? = nil) : String?
      return nil unless path && source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      # No `<key>:` line at all: a free-form key=value action directive
      # (`fail: msg="..."`), which param_value_origin can place at its
      # `<key>=` token.
      return param_value_origin(path, source_line, key, text: text) unless idx = param_key_line_index(lines, source_line, key, text)
      key_line = lines[idx]
      value_start = mapping_key_positions(key_line, key).try(&.[1]) || (key_line.index!("#{key}:") + key.size + 1)
      return param_value_origin(path, source_line, key, text: text) unless key_line[value_start..].strip.empty?

      key_indent = key_line.size - key_line.lstrip.size
      items = [] of {Int32, Int32}
      plain_start = nil
      name_hit = nil
      clause_hit = nil
      ((idx + 1)...lines.size).each do |val_idx|
        val_line = lines[val_idx]
        val_stripped = val_line.strip
        next if val_stripped.empty? || val_stripped.starts_with?("#")
        val_indent = val_line.size - val_line.lstrip.size
        # The clause list ends at the first line LESS indented than the key
        # (the next task), and at the key's own indent unless it opens a
        # list item: YAML allows a block sequence's items to sit at their
        # parent key's own indent (Ansible-Security-Compliance's
        # rhel7-role-C2S writes `when:` lists this way), and real anchors
        # such an item's own scalar token exactly like a deeper-indented
        # one (tasks/main.yml:19:7 live-captured vs ansible-playbook 2.21,
        # issue #1017 - stopping at the key's indent reported the `when:`
        # key line's value position instead). Only DEEPER non-item lines
        # are a wrapped item's continuation.
        break if val_indent < key_indent
        break if val_indent == key_indent && !val_stripped.starts_with?("- ")
        unless val_stripped.starts_with?("- ")
          # A clause written as a PLAIN multi-line scalar (`when:` with
          # nothing after the colon and the expression on the lines below,
          # veselahouba.docker's `(ansible_distribution == 'Debian' and
          # ... or <second line>`, issue #2372): YAML makes the whole thing
          # ONE node whose start mark is the FIRST content line's own first
          # character, and real tags every read inside it there - the fact
          # named on a later continuation line included (live-verified
          # against 2.21.6).
          plain_start ||= {val_idx, val_indent}
          next
        end
        # YAML folds a wrapped item's continuation lines into ONE scalar,
        # and real templates that whole value as the item's own operation,
        # anchoring the Origin at the item's first line - a wrap-split
        # clause never equals its first line alone, and a fact named only
        # on a continuation line was invisible to the name match, so both
        # fell through to the `when:` key line (issue #1965:
        # RedHatOfficial.rhel8_anssi_bp28_high's multi-line bullet).
        item_text = folded_list_item_text(lines, val_idx, val_indent)
        clause_hit ||= {val_idx, val_indent} if clause && item_scalar_equals?(item_text, clause)
        name_hit ||= {val_idx, val_indent} if name && item_text.includes?(name)
        items << {val_idx, val_indent}
      end
      if hit = clause_hit || name_hit
        return ErrorBlock.origin_context(path, hit[0] + 1, hit[1] + 3)
      end
      return ErrorBlock.origin_context(path, items.first[0] + 1, items.first[1] + 3) if items.size == 1
      if (first = plain_start) && items.empty?
        return ErrorBlock.origin_context(path, first[0] + 1, first[1] + 1)
      end
      param_value_origin(path, source_line, key, text: text)
    end

    # The Origin block of the nested LEAF inside a container argument value
    # whose own text names *name*. ansible-core tags every YAML scalar with
    # its defining position and templates a container argument leaf by
    # leaf, so a fact read inside `set_fact: tmpmon: [{name: "{{ fact }}"}]`
    # belongs to that leaf's value token - real printed the leaf line and
    # column where this engine named the list item it sat under (issue
    # #2034, criecm.nginx). nil when the argument has no nested scalar
    # naming the read, so the caller keeps its own (key/item level)
    # attribution rather than mislabeling the warning.
    def self.param_container_leaf_origin(path : String?, source_line : Int32, key : String, name : String) : String?
      return nil unless path && source_line > 0 && File.file?(path)

      map = YamlSourceMap.scan(File.read(path))
      value_node = map.key_value_after(key, source_line) || return nil
      pos = map.leaf_naming(value_node[0], name) || return nil
      ErrorBlock.origin_context(path, pos[0], pos[1])
    rescue
      nil
    end

    # The scalar a block-sequence item carries as YAML reads it: the `- `
    # line's own text plus every continuation line indented deeper than the
    # item's dash, joined the way YAML folds a plain scalar. A one-line item
    # comes back unchanged.
    def self.folded_list_item_text(lines : Array(String), item_idx : Int32, item_indent : Int32) : String
      pieces = [strip_yaml_comment(lines[item_idx].strip[2..].strip)]
      ((item_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        # Anything at the item's own indent or shallower ends its scalar (a
        # blank line sits at indent 0); a comment line is not content.
        break if (line.size - line.lstrip.size) <= item_indent
        break if stripped.starts_with?("#")
        pieces << strip_yaml_comment(stripped)
      end
      pieces.join(" ")
    end

    # A line's text with its trailing `# ...` COMMENT removed. YAML ends a
    # plain scalar at an unquoted `#` that starts the line or follows
    # whitespace (and never inside a quoted scalar), so the clause real
    # templated never carries it. Keeping it made the evaluated-clause match
    # fail and left the by-name fallback pinning a later item at the FIRST
    # item naming the same fact: both then reported one Origin, whose
    # second block the per-Origin dedupe dropped (issue #2137: a when: list
    # reading ansible_virtualization_type twice, only one warning printed).
    private def self.strip_yaml_comment(line : String) : String
      quote : Char? = nil
      escaped = false
      chars = line.chars
      i = 0
      while i < chars.size
        char = chars[i]
        if open = quote
          if escaped
            escaped = false
          elsif char == '\\' && open == '"'
            escaped = true
          elsif char == open
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '#' && (i == 0 || chars[i - 1].whitespace?)
          return line[0...i].rstrip
        end
        i += 1
      end
      line
    end

    # Whether a block-sequence ITEM's own scalar - already folded across
    # its wrapped lines - is exactly *clause*, the text real templated
    # while the read fired. YAML quoting is stripped from the item (a
    # single-quoted scalar doubles its internal quotes);
    private def self.item_scalar_equals?(item_text : String, clause : String) : Bool
      scalar = item_text.strip
      if scalar.size >= 2 && scalar.starts_with?('\'') && scalar.ends_with?('\'')
        scalar = scalar[1...-1].gsub("''", "'")
      elsif scalar.size >= 2 && scalar.starts_with?('"') && scalar.ends_with?('"')
        scalar = scalar[1...-1]
      end
      scalar == clause
    end

    # The line index of a task param's `<key>:` mapping key at or after
    # *source_line*: nothing but whitespace/quotes (or the list dash opening
    # the task's own mapping) may precede the key.
    private def self.param_key_line_index(lines : Array(String), source_line : Int32, key : String, text : String? = nil) : Int32?
      want = text ? strip_yaml_scalar_quotes(text.strip) : nil
      fallback = nil
      block_hit = nil
      continuation_hit = nil
      block_scalar_hit = nil
      deferred_scalar_hit = nil
      # A param belongs to THIS task's own mapping. Without the stop, a
      # free-form directive (`debug: var=x`) finds no `var:` on its own
      # lines and picks a LATER task's keyed `var:` instead, reporting
      # that task's Origin (issue #1424: stancel.restore_db_and_files
      # mixes both spellings).
      task_indent = source_line > 0 && source_line <= lines.size ? lines[source_line - 1].size - lines[source_line - 1].lstrip.size : 0
      ((source_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        if idx > source_line - 1
          indent = line.size - line.lstrip.size
          break if indent <= task_indent && line.lstrip.starts_with?("- ")
        end
        positions = mapping_key_positions(line, key)
        next unless positions
        at = positions[0]
        value_start = positions[1]
        prefix = line[0...at]
        # only a mapping key: nothing but whitespace/quotes before it, or the
        # list dash that opens the task's own mapping (`- include_vars:
        # "{{ansible_os_family}}-vars.yml"` - real pins the fact read on
        # that directive's value, issue #1202, and an unnamed task writes
        # its action on the dash line far more often than `name:` does).
        # A FREE-FORM action directive is its own key line and may carry the
        # module's namespace (`ansible.builtin.
        # include_vars: "{{ ansible_os_family }}.yml"`, dtoch56.prepare_host's
        # tasks/ntp.yml - real pins the read on that directive's value,
        # issue #1021), so a dotted namespace before the key matches too.
        stripped = prefix.strip
        # A QUOTED key's own opening quote is the only thing before it
        # (`"{{ item }}":` - see #mapping_key_positions; issue #1825).
        # A FLOW-mapping argument (`- debug: {var: 1/0}`) puts the key
        # inside the brace, so its prefix ends with `{` (first entry) or a
        # comma separating entries; real still tags the value token there.
        next unless stripped.empty? || stripped == "\"" || stripped == "'" ||
                    stripped == "-" ||
                    stripped.matches?(/\A(?:-\s+)?(?:[A-Za-z0-9_]+\.)+\z/) ||
                    (stripped.ends_with?('{') || stripped.ends_with?(','))
        # The rendered-text match wins when several `key:` lines qualify:
        # a task's own `name:` opens the mapping while a module's `name:`
        # param sits deeper in it, and each read belongs to the one whose
        # value is the text being rendered.
        return idx if want && strip_yaml_scalar_quotes(line[value_start..].strip) == want
        # A param whose value is a block SEQUENCE keeps its scalars on the
        # item lines BELOW the key, so its key line can never match *want*
        # itself - real tags each item, and the container text being
        # rendered names them (issue #1267, alexpdp7.ansible_puppet's
        # `yum: name:` list; without this the task's own `name:` line wins
        # as the first fallback).
        if want && block_hit.nil? && line[value_start..].strip.empty? &&
           block_sequence_names?(lines, idx, want)
          block_hit = idx
        end
        # A scalar that CONTINUES on the following lines (a module's
        # multi-line `name: "{{ ... }}" if ... else ...` arg) never equals
        # *want* on its own line, so the exact-text check above misses it
        # and the task's own `name:` - the first key line that qualifies -
        # won the fallback. Real pins the read on the line OPENING the
        # value, whose text the parsed value starts with (yaml folds the
        # continuation into it). The deepest such line wins the same way an
        # exact match does: the task's `name:` above it is shallower
        # (issue #1667, antmelekhin.postgres_exporter).
        if want && scalar_continues?(line[value_start..], want) &&
           (continuation_hit.nil? || line.size - line.lstrip.size > lines[continuation_hit].size - lines[continuation_hit].lstrip.size)
          continuation_hit = idx
        end
        # A param whose value is a block SCALAR (`name: |`, `cmd: >-`) keeps
        # its text on the indented lines BELOW the indicator, so its key
        # line's own inline text never equals *want* and the task's own
        # `name:` - the first qualifying key line - won the fallback. Real
        # tags the scalar's VALUE NODE, whose start mark is that indicator
        # (issue #2428: davidalger.repo_ius' `yum: name: |` URL reported
        # 8:9, the task name's value token, where real reported 10:11, the
        # `|`).
        if want && block_scalar_hit.nil? && block_scalar_holds?(lines, idx, value_start, want)
          block_scalar_hit = idx
        end
        # A key whose value OPENS ON THE LINES BELOW as one quoted or plain
        # scalar (`name:` with its template starting on the next line) keeps
        # nothing but whitespace after the colon, so the inline-text checks
        # above all miss it and the task's own `name:` - the first key line
        # that qualifies - won the fallback. Real tags the scalar's VALUE
        # NODE, whose start mark is that first content line's opening quote
        # (issue #2523: koichirok.google_chrome's multi-line `package: name:`
        # template reported the task name's token where real reported the
        # template's own line).
        if want && deferred_scalar_hit.nil? && line[value_start..].strip.empty? &&
           deferred_scalar_holds?(lines, idx, want)
          deferred_scalar_hit = idx
        end
        fallback ||= idx
      end
      return block_hit if block_hit
      return continuation_hit if continuation_hit
      return deferred_scalar_hit if deferred_scalar_hit
      return block_scalar_hit if block_scalar_hit
      # With no key line holding the text being rendered, the fallback is
      # just the first key line that looks like one - and a task's own
      # `- name:` opens its mapping, so a free-form module's `name=`
      # param sits in the directive's scalar instead and real anchors the
      # read at that scalar (issue #1993: anarcher.docker's
      # `apt: name="linux-image-extra-{{ ansible_kernel }}"` reported
      # 3:8, the scalar opened by the first param there, while the task's
      # `name:` above it won the fallback here).
      return nil if want && free_form_key_token(lines, source_line, key)
      fallback
    end

    # Whether *rest* - a `<key>:` line's inline text - opens a scalar that
    # *want*, the value actually being rendered, carries on past. YAML
    # folds a quoted scalar's continuation lines into the value with single
    # spaces, so the first line's own text is a prefix of it.
    private def self.scalar_continues?(rest : String, want : String) : Bool
      head = rest.strip
      double_quoted = head.starts_with?('"')
      head = head.size > 1 ? head[1..] : "" if double_quoted || head.starts_with?('\'')
      head = head.strip
      # A double-quoted scalar escaped across the line break
      # (`"https://.../el/\` newline `{{ fact }}/..."`) joins its
      # continuation with NO space and keeps the escaping backslash out of
      # the parsed value, so the first line's text only prefixes *want*
      # once that backslash is dropped - real tags
      # transitiv.nodesource's `yum: name:` URL at the argument's own
      # opening quote, not at the task's `name:` token above it (issue
      # #2403). A single-quoted or plain scalar takes the backslash
      # literally and has no such continuation.
      head = head.chomp("\\") if double_quoted
      !head.empty? && want.size > head.size && want.starts_with?(head)
    end

    # Whether the `<key>:` line at *key_idx* opens its value on the lines
    # BELOW as ONE scalar carrying *want* - the multi-line spelling no
    # inline-text check can reach. The first content line opens the node,
    # so its own text (with YAML's opening quote dropped) is what *want*
    # starts with, a folded scalar joining the continuation with a single
    # space. A block SEQUENCE below the key is #block_sequence_names?'s case
    # and a block scalar's indicator sits on the key line itself.
    private def self.deferred_scalar_holds?(lines : Array(String), key_idx : Int32, want : String) : Bool
      key_indent = lines[key_idx].size - lines[key_idx].lstrip.size
      ((key_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?("#")
        break if line.size - line.lstrip.size <= key_indent
        return false if stripped.starts_with?("- ")
        head = stripped
        head = head[1..] if head.size > 1 && (head.starts_with?('\'') || head.starts_with?('"'))
        head = head.strip
        return false if head.empty?
        return want == head || want.starts_with?("#{head} ")
      end
      false
    end

    # Whether the block scalar opened by the `<key>:` line at *key_idx* holds
    # *want*, the text being rendered for that param. Its content sits on the
    # indented lines below the indicator, which is where real's value node
    # starts (see #param_key_line_index's block-scalar branch). A literal
    # (`|`) keeps its newlines where a folded scalar (`>`) joins lines with
    # spaces, so the comparison collapses whitespace on both sides.
    private def self.block_scalar_holds?(lines : Array(String), key_idx : Int32, value_start : Int32, want : String) : Bool
      return false if want.empty?
      indicator = lines[key_idx][value_start..].strip.split(/\s+/).first?
      return false unless indicator && block_scalar_indicator?(indicator)
      key_indent = lines[key_idx].size - lines[key_idx].lstrip.size
      content = [] of String
      ((key_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        next if line.strip.empty?
        break if (line.size - line.lstrip.size) <= key_indent
        content << line.strip
      end
      return false if content.empty?
      content.join("\n").gsub(/\s+/, " ") == want.gsub(/\s+/, " ")
    end

    # Whether the block sequence opened by the `<key>:` line at *key_idx*
    # holds an item whose own scalar appears in *want* - the text being
    # rendered for that param. Best-effort, like the scans above: a shape
    # the scan cannot read just leaves the caller's usual fallback.
    private def self.block_sequence_names?(lines : Array(String), key_idx : Int32, want : String) : Bool
      key_indent = lines[key_idx].size - lines[key_idx].lstrip.size
      ((key_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?("#")
        indent = line.size - line.lstrip.size
        break if indent < key_indent
        break if indent == key_indent && !stripped.starts_with?("- ")
        next unless stripped.starts_with?("- ")
        item = strip_yaml_scalar_quotes(stripped[2..].strip)
        return true if !item.empty? && want.includes?(item)
      end
      false
    end

    private def self.strip_yaml_scalar_quotes(text : String) : String
      if text.size >= 2 && ((text.starts_with?('"') && text.ends_with?('"')) ||
         (text.starts_with?('\'') && text.ends_with?('\'')))
        return text[1..-2]
      end
      text
    end

    # Public so TaskExecutor's own unreachable report (report_unreachable)
    # can emit the same `[ERROR]: Task failed:` block ansible-playbook
    # prints before an unreachable host's fatal line - that report lives
    # outside ResultDisplay's result-dump path.
    def self.error_origin_context(task : Task) : String?
      if spelling = task.adhoc_module_spelling
        return description_origin_context("<adhoc #{python_repr_string(spelling)} task>", task.adhoc_task_repr)
      end
      path = task.source_file
      return nil unless path && task.source_line > 0
      ErrorBlock.origin_context(path, task.source_line, task.source_col > 0 ? task.source_col : nil)
    end

    # Ansible's SourceContext.from_value for a value with an Origin but no
    # source path (ad-hoc CLI task/option values): `Origin: <description>`, a
    # blank line, then the value's str() shortened to 120 columns.
    def self.description_origin_context(description : String, value : String? = nil) : String
      return "Origin: #{description}" if value.nil?
      "Origin: #{description}\n\n#{shorten_event_source(value)}"
    end

    # Python str() of a JSON value for an Origin body (SourceContext.from_value
    # calls str(value), not repr: strings print unquoted).
    def self.adhoc_value_text(value : JSON::Any) : String
      case raw = value.raw
      when String       then raw
      when Nil          then "None"
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then Krikri::PyDump.py_float_str(raw)
      else                   python_repr(value)
      end
    end

    # The controller's invalid-UTF8 refusal text (ansible-core 2.21's
    # profile JSON deserializer) and the help paragraph its
    # AnsibleRuntimeError carries; slurp's armor=false reports the former as
    # the block text through _ansible_error_detail. The wording lives in
    # Krikri::JsonSurrogateRefusal, shared with the from_json filter's own
    # refusal (issue #3801).
    UTF8_REFUSAL_PREFIX = Krikri::JsonSurrogateRefusal::PREFIX
    UTF8_REFUSAL_HELP   = Krikri::JsonSurrogateRefusal::HELP

    # TemplateTrustCheckFailedError's _default_help_text, printed after
    # the assert-that chain's Origin block (see emit_assert_that_chain).
    UNTRUSTED_EXPRESSION_MESSAGE = "Encountered untrusted template or expression."
    UNTRUSTED_EXPRESSION_HELP    = "Templates and expressions must be defined by trusted sources such as playbooks or roles, " \
                                   "not untrusted sources such as module results."

    # The module API's own segment for a module-level failure
    # (ansible-core's fail_json wrapper). Every shape #task_error_chain
    # builds passes through this one factory, so no branch can drift from
    # the others - the divergence corpus compares the block byte for byte.
    MODULE_FAILED_SEGMENT = "Module failed."

    # TaskExecutor._get_connection's controller-side failure wording (see
    # the emit branch): its fatal msg is the whole collapsed brief.
    CONNECTION_NOT_FOUND_PREFIX = "Task failed: the connection plugin '"
    CONNECTION_NOT_FOUND_SUFFIX = "' was not found"

    private def self.module_failed_node : ErrorBlock::Node
      ErrorBlock::Node.new(MODULE_FAILED_SEGMENT)
    end

    # The whole chain a module-side fail_json produces: the "Task failed."
    # root over "Module failed." over the module's own message. Every branch
    # of #task_error_chain only decides WHETHER a failure came from the
    # module rather than from a controller-side action plugin; the chain
    # itself is built here once, so no branch can drift from real's own
    # wrapper shape (the divergence corpus compares the block byte for byte).
    private def self.module_failure_chain(root : ErrorBlock::Node, msg : String) : ErrorBlock::Node
      module_failure_chain(root, ErrorBlock::Node.new(msg))
    end

    # Same chain for a caller that already built the module's own segment (a
    # crash whose message carries a handling link under it).
    private def self.module_failure_chain(root : ErrorBlock::Node, detail : ErrorBlock::Node) : ErrorBlock::Node
      root.with_chain(ErrorBlock::DIRECT_CAUSE, true,
        module_failed_node.with_chain(ErrorBlock::DIRECT_CAUSE, true, detail))
    end

    # The cause chain ansible-core 2.19 builds for each failure
    # class, as an ErrorBlock event tree rooted at the task-level
    # AnsibleTaskError ("Task failed."):
    #
    # - template (its action plugin re-raises the loader's file-not-found
    #   inside `except` without `raise ... from`): the two-segment
    #   handling chain - live-verified against 2.19.11.
    # - fail/assert (action-level failures): "Action failed." + the
    #   result message.
    # - copy's controller-side src miss (its action raises
    #   `AnsibleActionFail(result=result) from ex` with an empty message,
    #   so the type name becomes the middle segment): collapsed chain
    #   carrying Ansible's exact wording.
    # - every other module-level failure: "Module failed." + the result
    #   message (the module API's own wrapper), collapsed.
    # Public (not private) only so the unit suite can pin each module's
    # chain shape directly, the way the other display helpers here are.
    def self.task_error_chain(module_name : String?, msg : String, origin : String, crash_context : Bool = false, handling_context : String? = nil) : ErrorBlock::Node
      root = ErrorBlock::Node.new("Task failed.", source_context: origin)

      # The controller's refusal of a module result string that cannot be
      # encoded as UTF-8 (slurp's armor=false on a binary file) is raised
      # while DESERIALIZING the result, not by the module: real's
      # AnsibleRuntimeError carries the MODULE_STRICT_UTF8_RESPONSE
      # help_text, which differs from the wrapping AnsibleTaskError's (none),
      # so the two segments never collapse and the block prints the help
      # text inline after the cause (live-verified vs 2.21.6, issue #1801).
      if msg.starts_with?(UTF8_REFUSAL_PREFIX)
        return root.with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new(msg, help_text: UTF8_REFUSAL_HELP))
      end

      # An uncaught module exception raised inside an `except` block carries
      # Python's implicit __context__, which the module API serializes as a
      # NON-FOLLOWING "<<< while handling >>>" link. ansible-core 2.21
      # renders that link as a separate "Task failed." + "Module failed."
      # segment with a "<<< caused by >>>" section whose leaf is the crash
      # message (blank for a message-less exception), instead of the flat
      # collapsed block a crash without a __context__ gets (live-verified vs
      # 2.21.6: a bare `raise ValueError()` vs one raised from inside
      # `except`). The context event itself never prints - the link does not
      # follow.
      if crash_context
        detail = ModuleCrashWording.detail(msg)
        return module_failure_chain(root,
          ErrorBlock::Node.new(detail).with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new("")))
      end

      # A module's uncaught-exception crash reaches the wire with the module
      # API's wrapper prefix already baked into the msg ("Task failed:
      # Module failed: <detail>", the exact text real ansible's fatal msg
      # carries for e.g. lineinfile/blockinfile/replace's unknown-codec
      # crash, live-verified vs 2.21.6). That msg IS the collapsed brief, so
      # strip the prefix back to the bare detail before rebuilding the
      # generic "Module failed." chain - otherwise the block renders the
      # prefix twice (issue #949).
      if ModuleCrashWording.crash_msg?(msg)
        detail = ModuleCrashWording.detail(msg)
        return module_failure_chain(root, detail)
      end

      # A crash with NO message at all (the exception's str() is empty)
      # reaches the wire as the bare "Task failed: Module failed." - and
      # 2.21.6 prints it twice: the brief, then the captured module error
      # under an (empty) caused-by section, at the task's own Origin
      # (live-verified on the nsupdate run in issue #1381, where dnspython's
      # bare ValueError kills the module). The detail-carrying crash above
      # collapses instead, so this shape needs its own chain; the empty
      # source context on the child keeps the fold from swallowing it.
      if msg == ModuleCrashWording::BARE
        return ErrorBlock::Node.new(msg, source_context: origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("", source_context: ""))
      end

      # set_fact's strict cacheable: and gather_facts' strict parallel:
      # conversion failure (a plain convert_bool TypeError raised inside the
      # action plugin - no result contribution, no handling chain): the
      # fatal msg is the whole collapsed-chain brief and the block is the
      # single collapsed segment carrying the raw error.
      if msg.starts_with?("Task failed: The value '") &&
         msg.includes?(" is not a valid boolean. Valid booleans include: ") &&
         module_name.try { |name| ["set_fact", "gather_facts"].includes?(name.split(".").last) }
        return root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..]))
      end

      # uri's controller-side action plugin hands a truthy non-string src:
      # to _find_needle's path_dwim_relative_stack, which crashes on
      # `source.split('/')` with a bare AttributeError - no obj, no cause
      # contribution - so real collapses the block to the single
      # "Task failed: '<PythonClass>' object has no attribute 'split'"
      # segment at the task's Origin (live-verified vs 2.21.6:
      # src 44/1.5/true/[1, 2]). The "Module failed." middle segment the
      # generic chain would add never appears.
      if msg.starts_with?("Task failed: '") && msg.ends_with?("object has no attribute 'split'") &&
         module_name.try { |name| name.split(".").last == "uri" }
        return root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..]))
      end

      # An argspec-validation failure we emitted has Ansible's own chain
      # shape, which differs from every other failure class: module-level
      # validation (the generated spec table) is the generic collapsed
      # "Module failed." chain - this matters for template:, whose usual
      # two-segment handling chain would wrongly duplicate the message -
      # while action-only directives (debug/assert/fail/...) fail with
      # NO middle segment at all.
      if kind = module_name.try { |name| ArgspecValidator.failure_kind?(name, msg) }
        case kind
        when :action
          return root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))
        else
          return module_failure_chain(root, msg)
        end
      end

      # real's atomic_move "failed final rename" crash (raise
      # AnsibleModuleError whose detail was the "Unable to make %s into to
      # %s, failed final rename from %s" message pre-joined to the rename's
      # own OSError with _text_utils.concat_message's ": " join - observed
      # on the EBUSY replacing a bind-mounted /etc/hosts, issue #304): the
      # OSError rides the module's crash as its underlying exception, so
      # the block splits it out under "<<< caused by >>>" while the
      # collapsed brief keeps the whole pre-joined text. Keyed on the
      # detail's own shape, not a module: every module riding atomic_move
      # (copy:, template: - the copy module - etc.) can produce it, and the
      # task's module name is "template" while the crash belongs to copy.
      if split = failed_final_rename_split(msg)
        inner, errno_text = split
        errno_node = ErrorBlock::Node.new(errno_text, events: [] of ErrorBlock::Node)
        detail_node = ErrorBlock::Node.new(inner + ".").with_chain(ErrorBlock::DIRECT_CAUSE, true, errno_node)
        return module_failure_chain(root, detail_node)
      end

      # ActionBase.run's async refusal is an UNCAUGHT AnsibleActionFail for
      # ANY action plugin that never set _supports_async, so real renders
      # it for every such action as the collapsed "Task failed: <msg>"
      # segment at the task's Origin - no "Action failed." middle and no
      # caused-by section (live-verified vs 2.21.6 on debug/assert/
      # template/set_fact/fail/add_host/pause and ansible.posix's
      # synchronize, issue #2790). Keyed on the message alone, so raw:
      # (whose action_name is raw while module_name resolved to the shell
      # alias) renders it the same way (issue #2795).
      if msg.starts_with?("This action (") && msg.ends_with?(") does not support async.")
        return root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))
      end

      short = module_name.try { |name| name.split(".").last }
      case short
      when "template"
        # Ansible's template action plugin raises AnsibleActionFail
        # directly for every arg-validation failure (state/src+dest/
        # newline_sequence) - a bare raise, no exception context, so
        # Ansible's renderer COLLAPSES the chain into one segment. Only the
        # _find_needle failure is re-raised inside `except` (its
        # AnsibleFileNotFound becomes the __context__), producing the
        # two-segment handling chain (live-verified against 2.19.11:
        # newline_sequence: 15 collapses, a missing relative src does
        # not).
        if NeedleLookup.not_found_message_prefix?(msg)
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg).with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(msg)))
        elsif msg == "failed to validate"
          # The validate: check runs inside the copy MODULE that template's
          # action plugin delegates to, and its fail_json is what produces
          # this bare message - so real renders the generic "Module failed:"
          # middle segment, not a bare action failure (live-verified against
          # 2.19.11 with `validate: cupsd -t -c %s`, issue #615).
          module_failure_chain(root, msg)
        elsif msg.starts_with?("validate must contain %s: ")
          # The validate gate's "must contain %s" refusal is also a
          # fail_json inside the copy MODULE template's action plugin
          # delegates to, so real renders the same generic "Module failed."
          # chain as the "failed to validate" result (live-verified against
          # ansible-core 2.21.6 with `validate: 68`, issue #939).
          module_failure_chain(root, msg)
        elsif msg.starts_with?("Error executing command")
          # A validate: binary that never started fails inside that same
          # copy MODULE via run_command's OSError fail_json (msg "Error
          # executing command." plus the exception text), so real renders
          # the generic "Module failed." middle segment rather than the
          # bare template action chain (live-verified vs 2.21.6, issue #3001).
          module_failure_chain(root, msg)
        elsif PluginHelpers::FileAttrs.syscall_failure?(msg)
          # The owner/group application runs inside the copy MODULE that
          # template's action delegates to (live-verified vs ansible 2.19,
          # issue #514), so real renders the generic "Module failed."
          # middle segment, not a bare action failure.
          module_failure_chain(root, msg)
        elsif msg.starts_with?("Destination directory ") && msg.ends_with?(" does not exist")
          # The missing-parent check runs inside the copy MODULE that
          # template's action plugin delegates to, so real renders the
          # generic "Module failed:" chain, not a bare action failure.
          module_failure_chain(root, msg)
        elsif msg == "dest is required" || msg == "src and content are mutually exclusive"
          # An empty dest passes template's own None check but fails in the
          # copy ACTION plugin it delegates to, which RETURNS a failed result
          # instead of raising - so real wraps it with the "Action failed."
          # middle segment, like copy's own required-param failures
          # (live-verified vs 2.21.6, issue #2098). A task carrying both src
          # and content: reaches the copy action's same returned-result mutex
          # check after the template renders (issue #3730).
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
        else
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))
        end
      when "set_fact"
        # Ansible's set_fact action plugin raises AnsibleActionFail
        # directly (no key/value pairs) - bare action-level failure,
        # collapsed chain, no middle segment.
        root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg))
      when "set_stats"
        # set_stats' whole implementation lives in its controller-side
        # ACTION plugin, and an unusable data: makes it RETURN a failed
        # result instead of raising - which real's task executor then wraps
        # in an AnsibleActionFail, giving the block the "Action failed."
        # middle segment (live-verified against 2.21.6). Its Invalid-options
        # argspec refusal is handled above as a bare collapsed segment.
        if msg == "The 'data' option needs to be a dictionary/hash"
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
        else
          module_failure_chain(root, msg)
        end
      when "unarchive"
        # Ansible's unarchive action raises a non-contributing AnsibleError
        # for a controller-side src miss: the fatal msg carries the
        # "Task failed: " brief prefix itself and its chained
        # AnsibleFileNotFound contributes the not-found event with the
        # remote_src help paragraph, which splits the block (the
        # caused-by section disappears without that help text, since
        # everything else collapses into the header).
        if msg.starts_with?("Failed to find handler for ") || msg.starts_with?("Failure downloading ") ||
           msg.starts_with?("failed to unpack ") ||
           msg.starts_with?("Unexpected error when accessing exploded file") ||
           PluginHelpers::FileAttrs.syscall_failure?(msg) ||
           (msg.starts_with?("Source '") && (msg.ends_with?("' does not exist") || msg.ends_with?("' not readable") ||
           msg.includes?("' not readable, "))) ||
           (msg.starts_with?("Destination '") && msg.ends_with?("' is not a directory")) ||
           (msg.starts_with?("Invalid archive '") && msg.ends_with?("', the file is 0 bytes")) ||
           msg == "mode must be in octal or symbolic form" ||
           msg.starts_with?("bad symbolic permission for mode: ") ||
           msg.starts_with?("Cannot change ownership of ") ||
           msg.starts_with?("Cannot change group ownership of ")
          # pick_handler's and fetch_file's failures are raised by the MODULE
          # itself (AnsibleModule.fail_json in unarchive.py), not the
          # controller-side action plugin - real renders the generic
          # module-failure chain ("Task failed: Module failed: <msg>",
          # live-verified vs 2.19.11), unlike the src-miss failure below.
          # So is the src-existence gate once remote_src: is truthy: the
          # action plugin hands the whole task to the module there, which
          # fails it with its own "Source '<src>' does not exist" - and so
          # is main()'s own dest check ("Destination '<dest>' is not a
          # directory", reachable when the action's _remote_expand_user
          # dest gate and the module's os.path.expanduser dest disagree,
          # #3106).
          # "Unexpected error when accessing exploded file." is main()'s
          # own fail_json around the attribute pass' OSError
          # (unarchive.py:1154/1169), so it keeps that same chain -
          # live-verified vs 2.21.6 on a task whose requested mode strips
          # a directory member's search bit (issue #1818).
          # basic.py's set_owner_if_different/set_group_if_different
          # fail_json an unresolvable owner:/group: name from inside the
          # module too, so a `chown failed: failed to look up user ...` /
          # `chgrp failed: failed to look up group ...` keeps the same
          # chain (live-verified vs 2.21.6, issue #2061).
          module_failure_chain(root, msg)
        else
          inner = msg.starts_with?("Task failed: ") ? msg["Task failed: ".size..] : msg
          if NeedleLookup.not_found_message?(inner)
            root.with_chain(ErrorBlock::DIRECT_CAUSE, true, controller_file_not_found_node(inner))
          else
            root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(inner))
          end
        end
      when "script"
        if NeedleLookup.not_found_message_prefix?(msg)
          # script:'s controller-side src miss: real re-raises the
          # loader's file-not-found inside `except` - the same two-segment
          # handling chain as template's (live-verified against 2.19.11).
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg).with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(msg)))
        else
          module_failure_chain(root, msg)
        end
      when "synchronize"
        # ansible.posix.synchronize's src/dest guard is the ACTION plugin's
        # own AnsibleActionFail, raised before the module (and its argspec
        # validation) ever runs, so real renders the action-level
        # "Action failed." middle segment (live-verified vs 2.19.11, issue
        # #746) - while the module's own AnsibleModule-setup failures (the
        # bool conversion) keep the generic "Module failed." chain.
        if msg == "synchronize requires both src and dest parameters are set"
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
        else
          module_failure_chain(root, msg)
        end
      when "wait_for_connection"
        # An exception escaping the action plugin's run() - int()'s own
        # ValueError/TypeError, time.sleep's negative-length ValueError,
        # or the UnboundLocalError a non-positive `timeout:` hits - is
        # reported by the task executor with a "Task failed: <inner>"
        # msg, and the [ERROR] block is that single collapsed line at the
        # task's Origin with no middle segment (live-verified vs 2.21.6:
        # every such failure registers
        # {changed, failed, exception: "(traceback unavailable)", msg}).
        # The plugin emits that prefixed string; strip it for the block.
        if handling_context
          # An exception raised INSIDE the action plugin's except handler
          # (time.sleep refusing a negative sleep once a probe had already
          # failed): the task executor wraps it CAUSED BY the action's own
          # error event, whose own context link is non-following - so the
          # block is "Task failed." + Origin, a "<<< caused by >>>"
          # section, and the exception text, while the header brief still
          # folds the exception text in (live-verified vs 2.21.6: the
          # "by" reason and the folded brief both come from the direct
          # cause link, and the inner non-following link is what stops the
          # first segment from collapsing).
          wrapped = ErrorBlock::Node.new(handling_context).with_chain(ErrorBlock::HANDLING, false, ErrorBlock::Node.new(""))
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, wrapped)
        elsif msg.starts_with?("Task failed: ")
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..]))
        else
          # A TimedOutException is CAUGHT by the action plugin and turned
          # into a failed ACTION result, which real's error chain renders
          # with an "Action failed." middle segment (the fatal msg itself
          # has no prefix) - not the generic "Module failed." chain, since
          # no module ever ran on this path.
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
        end
      when "fail", "assert", "debug", "reboot"
        # An assert empty fail_msg refills to the full brief at plugin
        # level; the block keeps one "Action failed." segment
        # (live-verified vs 2.21.6).
        if msg == "Task failed: Action failed: Unknown error."
          return root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed: Unknown error."))
        end
        # debug's failed_when rejection is an ACTION-level failure in real
        # ("Task failed: Action failed: fw", live-verified vs 2.19.11) -
        # the action plugin owns the whole result. Reboot's local-connection
        # refusal is raised by its controller-side action plugin the same
        # way (issue #919).
        root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
      else
        # A controller-side src miss no module-specific case above routed.
        # copy's action plugin re-raises the loader's AnsibleFileNotFound
        # as an empty-message AnsibleActionFail (`raise
        # AnsibleActionFail(result=result) from ex`), so its chain keeps
        # the "Unexpected AnsibleActionFail error." middle segment. The
        # not-found event carries AnsibleFileNotFound's help text, which
        # prints as its own paragraph and stops the event collapsing into
        # the header - so the "<<< caused by >>>" section exists at all
        # (Ansible's message_lines puts the sentence on the not-found line
        # for an absolute src, below the Searched-in list otherwise).
        # NeedleLookup owns that shape; the no_log gate asks it the same
        # question.
        if (not_found = NeedleLookup.action_fail_not_found(msg))
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Unexpected AnsibleActionFail error.").with_chain(ErrorBlock::DIRECT_CAUSE, true, controller_file_not_found_node(not_found)))
        elsif (inner = NeedleLookup.task_failed_not_found_inner(msg))
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, controller_file_not_found_node(inner))
        elsif NeedleLookup.task_failed_not_found_prefix?(msg)
          # uri's action still spells the remote_src sentence inside msg
          # (the pre-2.21 shape); adding the help text there would repeat
          # it, so that spelling keeps the collapsed chain.
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Unexpected AnsibleActionFail error.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..])))
        elsif module_name.try(&.ends_with?(".copy")) &&
              {"src and content are mutually exclusive", "src (or content) is required", "dest is required",
               "can not use content with a dir as dest"}.includes?(msg)
          # copy's action-level src/content conflict and its content-with-
          # a-directory-dest refusal (both returned as a failed result by
          # the controller-side action plugin, before or instead of the
          # module): Ansible's chain is the action-level "Action failed."
          # shape, not the module's own "Module failed." wrapper
          # (live-verified vs 2.21.6).
          root.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("Action failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg)))
        else
          module_failure_chain(root, msg)
        end
      end
    end

    # Ansible's AnsibleFileNotFound class-level help text. Real prints it as
    # the chained not-found event's help paragraph - and an event with help
    # text never collapses into the header segment, which is what produces
    # the block's multi-segment shape (live-verified vs 2.21.6: copy's src
    # miss and unarchive's controller-side miss both print it).
    CONTROLLER_FILE_NOT_FOUND_HELP = "If you are using a module and expect the file to exist on the remote, see the remote_src option."

    private def self.controller_file_not_found_node(msg : String) : ErrorBlock::Node
      ErrorBlock::Node.new(msg, help_text: CONTROLLER_FILE_NOT_FOUND_HELP)
    end

    # The atomic_move crash details whose chained OSError real renders as its
    # own "<<< caused by >>>" segment. Each is a `raise ... from ex` in
    # module_utils/basic.py, so the outer message and the OSError stay two
    # chain events (the outer one carrying the task's source context, which
    # is what stops real's formatter from collapsing them - live-verified vs
    # 2.21.6: the "failed final rename" detail of issue #304/#1171 and the
    # "destination directory" one of issue #1769's /etc/hosts repro).
    # "Could not replace"/"Failed to replace" are deliberately absent: real
    # prints those joined onto one collapsed segment (live-verified vs
    # 2.21.6 on assemble's missing-parent-dir crash).
    ATOMIC_MOVE_CAUSE_SPLIT_PREFIXES = [
      "Unable to make b'",
      "Unable to make b\"",
      "Unable to make '",
      "Unable to make \"",
      "The destination directory '",
      "The destination directory \"",
    ]

    # The failed-atomic_move detail's one safe split: the atoms neither the
    # src nor the stage path can carry ("Errno" inside a bracketed errno
    # segment text) decide where ": [Errno N] ..." begins - rindex because
    # the errno text itself can contain further ": b'...'" colons.
    # Returns {segment sans errno, errno text}; nil when msg is not this
    # shape (including a detail whose errno could not be derived, which
    # renders plain - the same split would be a no-op anyway).
    # Both src spellings ride real's atomic_move: the copy module's crash
    # echoes its staged source as Python bytes (b'...'), while authorized_key
    # echoes its /tmp mkstemp source as a plain repr ('...' - issue #819).
    # Public only so the unit suite can pin the split directly, the same
    # reason task_error_chain is.
    def self.failed_final_rename_split(msg : String) : {String, String}?
      return nil unless ATOMIC_MOVE_CAUSE_SPLIT_PREFIXES.any? { |prefix| msg.starts_with?(prefix) }
      idx = msg.rindex(": [Errno ")
      return nil unless idx
      {msg[0...idx].rstrip(". "), msg[(idx + 2)..]}
    end

    # The [ERROR] block that precedes a LOOPED task's per-item
    # ssh-unreachable `failed:` line (issue #275), whose shape:
    # - a DELEGATED item: real prints the collapsed single segment - just
    #   the "Task failed: <brief>" msg carrying the task's Origin - no
    #   second segment, no cause section, whatever the ORIGIN host's own
    #   connection is (issue #1688, live-verified vs 2.21.6 on a local
    #   origin delegating to an ssh host; same rule the non-looped
    #   report_unreachable path follows, issue #650).
    # - a non-delegated item on a local origin: the two-segment chain -
    #   "Task failed." with the task Origin, then the bare ssh failure
    #   under "<<< caused by >>>".
    # The bare ssh failure keeps its own empty events list in the chained
    # form so collapse never folds the two segments back into one (it
    # mirrors the ssh connection plugin's own exception event).
    # Public only so the unit suite can pin both shapes directly (same
    # reason task_error_chain is).
    def self.loop_unreachable_error_node(msg : String, origin : String?, local_origin : Bool) : ErrorBlock::Node
      return ErrorBlock::Node.new(msg, source_context: origin) unless local_origin
      ErrorBlock::Node.new("Task failed.", source_context: origin)
        .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(msg["Task failed: ".size..], events: [] of ErrorBlock::Node))
    end

    # Display an ad-hoc `ansible` command's result, matching
    # ansible's own default ("minimal") callback: `host | STATUS | rc=N >>`
    # followed by raw stdout for command-shaped modules (rc + stdout
    # present - command/shell/script/raw), or `host | STATUS => {...}`
    # pretty-printed JSON for every other module. Deliberately NOT
    # ResultDisplay.display_result - that one renders ansible-playbook's
    # own "ok: [host]" TASK-recap style, a different output convention
    # ansible's ad-hoc CLI has never used.
    # Ad-hoc-only output modifiers, set by krikri.cr (the `ansible`
    # counterpart binary) from its own CLI flags:
    #
    # -o/--one-line switches to Ansible's deprecated `oneline`
    # callback shape - everything on ONE line: command-shaped results
    # render as `host | STATUS | rc=N | (stdout) ...` with newlines
    # escaped (verified against ansible-core 2.19.4's
    # plugins/callback/oneline.py), everything else renders the result
    # JSON compact (indent=0, newlines stripped) instead of pretty.
    # There is no krikri-playbook equivalent to mirror - the playbook CLI
    # has no -o.
    class_property? adhoc_oneline : Bool = false

    # -t/--tree DIR: additionally log each result as pretty JSON in
    # DIR/<hostname>, like Ansible's tree callback plugin.
    class_property adhoc_tree_dir : String? = nil

    # Ansible's ad-hoc ("minimal" and "oneline") callbacks pass the
    # ENTIRE multi-line result buffer to `Display.display(msg, color=...)`,
    # whose `stringc()` wraps EACH line of the buffer individually with
    # one shared SGR code (`\e[<code>m<line>\e[0m`, joined by "\n") after
    # stripping one trailing newline - so the whole block gets the same
    # color, not just the status word. Codes come from ansible.constants'
    # COLOR_CODES (verified byte-for-byte against ansible-core 2.19.4 via
    # `ANSIBLE_FORCE_COLOR=1 ansible ... | xxd`): yellow=0;33 (changed),
    # green=0;32 (ok), red=0;31 (failed), and bright red=1;31 (unreachable)
    # - a distinct bold variant, NOT plain red.
    private ADHOC_COLOR_CODES = {
      changed:     "0;33",
      ok:          "0;32",
      failed:      "0;31",
      unreachable: "1;31",
    }

    # Replicates ansible's `Display.display(buffer, color=...)` byte-for-
    # byte for a fixed color: strips one trailing newline, wraps each
    # remaining line in the SGR sequence, re-adds the newline. With color
    # disabled (non-tty unless ANSIBLE_FORCE_COLOR=1) the buffer passes
    # through untouched, matching ansible's own nocolor path.
    private def self.adhoc_display(buffer : String, color_code : String) : Nil
      unless Colorize.enabled?
        print(buffer.ends_with?('\n') ? buffer : "#{buffer}\n")
        return
      end
      body = buffer.ends_with?('\n') ? buffer.chomp('\n') : buffer
      wrapped = body.split('\n').map { |line| "\e[#{color_code}m#{line}\e[0m" }.join("\n")
      print wrapped + "\n"
    end

    # ansible's C.MODULE_NO_JSON (the command family), which the minimal
    # callback renders through `_command_generic_msg` instead of a JSON dump.
    private def self.adhoc_command_action?(module_name : String?) : Bool
      short = module_name.try(&.split('.').last)
      return false unless short
      {"command", "raw", "shell", "script", "win_command", "win_shell"}.includes?(short)
    end

    # Returns {state word, SGR color code} for an ad-hoc result, mirroring
    # Ansible's minimal/oneline callbacks: unreachable wins over
    # failed, failed over changed. Public so the state-to-color mapping
    # (especially unreachable's distinct bright red, not plain red) can
    # be regression-tested without a live host.
    def self.adhoc_state_and_color(changed : Bool, failed : Bool, unreachable : Bool) : {String, String}
      if unreachable
        {"UNREACHABLE!", ADHOC_COLOR_CODES[:unreachable]}
      elsif failed
        {"FAILED!", ADHOC_COLOR_CODES[:failed]}
      elsif changed
        {"CHANGED", ADHOC_COLOR_CODES[:changed]}
      else
        {"SUCCESS", ADHOC_COLOR_CODES[:ok]}
      end
    end

    def self.display_adhoc_result(host : Host, result : JSON::Any, diff_mode : Bool = false, module_name : String? = nil, source_task : Task? = nil) : Nil
      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)
      unreachable = result["unreachable"]?.try(&.as_bool) || false

      if task = source_task
        emit_debug_template_error_warning(task, result)
        emit_debug_omit_warning(task, result)
        emit_result_warnings(result, module_name)
        if failed && !unreachable && !adhoc_oneline? && !Krikri::Oneline.enabled?
          msg = result["msg"]?.try { |raw| raw.as_s? || python_repr(raw) } || ""
          emit_task_error_block(task, result, msg)
        end
        if (top = result.as_h?) && (top.has_key?("deprecations") || top.has_key?("warnings"))
          result = JSON::Any.new(top.reject("deprecations", "warnings"))
        end
      end

      state, color_code = adhoc_state_and_color(changed, failed, unreachable)

      connection_host = host.name

      rc = result["rc"]?.try(&.as_i?)
      stdout = result["stdout"]?.try(&.as_s?)
      command_shape = adhoc_command_action?(module_name) &&
                      result.as_h?.try(&.has_key?("module_stderr")) != true
      if adhoc_oneline?
        Krikri::Oneline.display_result(host, result, module_name: module_name)
      elsif command_shape && !(failed && result.as_h?.try(&.has_key?("ansible_job_id")) == true)
        # ansible minimal.py `_command_generic_msg`: header, raw stdout,
        # stderr and msg in one colored buffer, with "FAILED" (no bang) as
        # the failed caption (issue #3624).
        caption = if failed
                    "FAILED"
                  elsif changed
                    "CHANGED"
                  else
                    "SUCCESS"
                  end
        buffer = String.build do |str|
          str << "#{connection_host} | #{caption} | rc=#{rc || -1} >>\n"
          str << (stdout || "")
          str << (result["stderr"]?.try(&.as_s?) || "")
          str << (result["msg"]?.try(&.as_s?) || "")
          str << "\n"
        end
        adhoc_display(buffer, color_code)
      else
        adhoc_display("#{connection_host} | #{state} => #{adhoc_result_json(result, module_name)}", color_code)
      end

      if diff_mode && result["diff"]?
        display_diff(result["diff"])
      end

      if tree_dir = adhoc_tree_dir
        # Real tree.py writes _dump_results(result.result) with no indent
        # override - normally a single compact, sorted line with Python's
        # default (", "/": ") separators and no trailing newline (raw
        # fd.write); a _ansible_verbose_always-tagged result (debug) still
        # flips indent_conditions to indent=4, so that one dumps pretty.
        # No debug _clean_results pop here - tree.py never calls it
        # (verified live: the tree file keeps "changed": false for debug).
        Dir.mkdir_p(tree_dir)
        cleaned = clean_for_display(result)
        tree_dump = if result["_ansible_verbose_always"]?.try(&.as_bool)
                      dump_pretty(cleaned)
                    else
                      dump_compact(cleaned, ", ")
                    end
        # Same sanitization as the fact cache: a host name with "/" (or
        # "." / "..") from a dynamic inventory must not turn --tree into
        # an arbitrary-path write.
        safe_name = host.name.gsub('/', '_')
        safe_name = "_dot_" if safe_name.empty? || safe_name == "." || safe_name == ".."
        File.write(File.join(tree_dir, safe_name), tree_dump)
      end
    end

    # The exact JSON string Ansible's ad-hoc stdout callbacks dump
    # after the `host | STATUS => ` prefix. The result dict the callbacks
    # see has already been through Ansible's cleaning pipeline by
    # the time it is dumped: executor/task_result.py's
    # as_callback_task_result strips `failed`/`skipped` for EVERY stdout
    # callback (a real FAILED! => dump does not contain "failed": true -
    # live-verified against 2.19.4), and _dump_results strips the private
    # `_ansible_*` keys and dumps with sort_keys=True. A debug task
    # additionally goes through _clean_results - but ONLY in the minimal
    # (pretty) path: oneline.py never calls it, so an `-o` debug dump
    # keeps its other keys (verified live). Status derivation stays with
    # the caller - stripping here is display-only.
    def self.adhoc_result_json(result : JSON::Any, module_name : String? = nil, oneline : Bool = false) : String
      failed = Krikri.result_failed_flag(result)
      unreachable = result["unreachable"]?.try(&.as_bool) || false
      verbose_always = result["_ansible_verbose_always"]?.try(&.as_bool) || false
      cleaned = clean_for_display(result)
      if failed && (h = cleaned.as_h?) && !h.has_key?("changed") &&
         (changed = result["_ansible_register_changed"]?)
        h["changed"] = changed
        cleaned = JSON::Any.new(h)
      end

      if oneline
        # Real oneline.py dumps with indent=0: Python's json.dumps then
        # uses (",", ": ") separators - no space after commas. A result
        # tagged _ansible_verbose_always (debug) flips _dump_results'
        # indent_conditions to indent=4, and the callback's own
        # .replace('\n', '') then just strips the newlines, leaving the
        # 4-space indents in the line verbatim.
        verbose_always ? dump_pretty(cleaned).gsub('\n', "") : dump_compact(cleaned, ",")
      else
        # Real minimal.py dumps with indent=4 (both the SUCCESS and the
        # FAILED! branches), not Crystal's 2-space default - and applies
        # its debug _clean_results for a successful debug task (issue
        # #3624: the no-msg/var: shape keeps only the var key, the
        # null-msg shape dumps `{}`).
        if !failed && !unreachable && module_name.try(&.ends_with?("debug"))
          cleaned = debug_clean_result(result)
        end
        dump_pretty(cleaned)
      end
    end

    # Ansible strips `failed`/`skipped` and every private `_ansible_*`
    # key from the callback-visible result, recursively
    # (executor/task_result.py's _IGNORE + vars/clean.py's
    # strip_internal_keys).
    private def self.clean_for_display(value : JSON::Any, top_level : Bool = true) : JSON::Any
      case raw = value.raw
      when Hash
        # The pause result opts out of the *_lines derivation real applies
        # below (its module has stdout/stderr that real never derives a
        # pair from - see the pause action plugin); read the marker before
        # the loop strips every `_ansible_*` key.
        omit_command_lines = top_level && raw.has_key?("_ansible_omit_command_lines")
        cleaned = Hash(String, JSON::Any).new
        raw.each do |key, v|
          # `failed`/`skipped` only leave the TOP-level result (a registered
          # skipped result printed via debug var: keeps its nested `skipped`)
          next if top_level && (key == "failed" || key == "skipped" || key == "exception")
          # Ansible's callback _dump_results removes `diff` below -vvv
          # (it renders as the diff section only, and only in diff mode);
          # at -vvv and above the dump KEEPS the diff key (live-verified
          # vs 2.21.6). Registered variables keep their `diff` regardless.
          next if top_level && key == "diff" && Krikri::RunOptions.verbosity < 3
          next if key.starts_with?("_ansible_")
          cleaned[key] = clean_for_display(v, false)
        end
        # real's TaskResult.as_result_dict derives a stdout_lines/stderr_lines
        # companion for every result carrying raw stdout/stderr BEFORE the
        # callback dumps it, so even a module that never set them itself
        # prints them on a fatal line - flatpak's "Could not match any
        # installed flatpaks" fail_json carries only the last flatpak
        # command's stdout/stderr (issue #2653). The registered copy gets
        # the same derivation in TaskExecutor#with_command_lines_augmented.
        derive_command_lines(cleaned) if top_level && !omit_command_lines
        JSON::Any.new(cleaned)
      when Array
        JSON::Any.new(raw.map { |item| clean_for_display(item, false) })
      else
        value
      end
    end

    # as_result_dict's splitlines derivation. A string splits on Python's
    # str.splitlines() boundaries (AnsibleSplitlines), a falsy value reads as
    # the empty list (`result.get('stdout', None) or ''`), and a truthy
    # non-string one derives nothing (real crashes building it, which no
    # module result reaches).
    private def self.derive_command_lines(cleaned : Hash(String, JSON::Any)) : Nil
      {"stdout" => "stdout_lines", "stderr" => "stderr_lines"}.each do |source, lines|
        next if cleaned.has_key?(lines)
        value = cleaned[source]? || next
        text = if (string = value.as_s?)
                 string
               elsif value.raw.nil? || value.as_bool? == false || value.as_i64? == 0 || value.as_f? == 0.0
                 ""
               end
        next unless text
        cleaned[lines] = JSON::Any.new(
          Krikri::PluginHelpers::AnsibleSplitlines.split(text).map { |line| JSON::Any.new(line) })
      end
    end

    # Ansible's CallbackBase._clean_results for a debug action, run
    # before the verbose dump: a msg: result keeps ONLY the allowed keys
    # plus private `_ansible_*` ones (clean_for_display already stripped
    # those, and every other underscore-prefixed key - a custom loop_var
    # included - goes too, live-verified vs 2.21.6), a var: result
    # additionally drops the _hide_in_debug bookkeeping keys.
    # clean_for_display must run first - it strips exactly the keys
    # _dump_results would.
    private def self.debug_clean_result(result : JSON::Any) : JSON::Any
      cleaned = clean_for_display(result)
      if h = cleaned.as_h?
        if result["msg"]?
          h.select! { |key, _| {"msg", "exception", "warnings", "deprecations"}.includes?(key) || key.starts_with?("_ansible_") }
        else
          ["changed", "failed", "skipped", "invocation", "skip_reason",
           "ansible_loop_var", "ansible_index_var", "ansible_loop"].each { |key| h.delete(key) }
        end
      end
      cleaned
    end

    # _dump_results(indent=4, sort_keys=True) - real minimal-callback JSON
    # dump shape.
    private def self.dump_pretty(result : JSON::Any) : String
      # A bigint marker prints bare, and json.dumps stringifies a non-string
      # dict key, so a marked int/bool/None/float key prints quoted
      # (issues #2770, #2801).
      #
      # A float has to leave the serializer as Python's repr, which the
      # JSON writer cannot produce: Crystal's Float64#to_s spells "1e15" as
      # "1.0e+15" and "1e-5" as "1.0e-5" where json.dumps writes
      # repr(float) - "1000000000000000.0" and "1e-05" (issue #2857). The
      # value is swapped for a marked string before the dump and unquoted
      # back to bare digits afterwards, the same convention the bigint
      # marker uses for an integer JSON::Any cannot hold.
      text = VariableSubstitutor::FilterCore.sort_json_keys(mark_float_texts(result), display_keys: true).to_pretty_json("    ")
      text = Krikri::OutputRouting.scrub_undecodable(text)
      Krikri.unescape_user_markers(Krikri.wire_json(text, "None").gsub(FLOAT_TEXT_PATTERN) { $1 })
    end

    FLOAT_TEXT_PREFIX = "\u{E000}float:"
    # PCRE2's regex literals reject \u escapes, so the marker character
    # rides an interpolated pattern instead.
    FLOAT_TEXT_PATTERN = Regex.new("\"#{FLOAT_TEXT_PREFIX}([^\"\\\\]*)\"")

    # Swaps every float in *value* for its FLOAT_TEXT_PREFIX-marked
    # Python repr, so dump_pretty's unquote pass can put that text back
    # out unquoted (see its own comment).
    private def self.mark_float_texts(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Float64
        JSON::Any.new("#{FLOAT_TEXT_PREFIX}#{Krikri::PyDump.py_float_repr(raw)}")
      when Array
        JSON::Any.new(raw.map { |item| mark_float_texts(item) })
      when Hash
        JSON::Any.new(raw.transform_values { |item| mark_float_texts(item) })
      else
        value
      end
    end

    # Python json.dumps' compact shapes: separators (", "/": ") when no
    # indent is given (tree callback), (", "/": " -> ",", ": ") with
    # indent=0 (oneline callback).
    private def self.dump_compact(result : JSON::Any, item_sep : String) : String
      text = String.build { |io| dump_compact_io(VariableSubstitutor::FilterCore.sort_json_keys(result, display_keys: true), io, item_sep) }
      Krikri.unescape_user_markers(text)
    end

    # Public shape of the oneline callback's own dump (indent=0, so
    # separators (",", ": ")): keys sorted, no space after commas, `": "`
    # between key and value. Used by Krikri::Oneline for the censored
    # no_log shape; module results go through adhoc_result_json instead
    # (which adds the _ansible_verbose_always indent flip on top).
    def self.dump_oneline_json(result : JSON::Any) : String
      dump_compact(result, ",")
    end

    private def self.dump_compact_io(value : JSON::Any, io : IO, item_sep : String) : Nil
      case raw = value.raw
      when Nil
        io << "null"
      when Bool
        io << raw
      when String
        if digits = Krikri.bigint_digits(raw)
          io << digits
        else
          raw.to_json(io)
        end
      when Float64
        # json.dumps writes repr(float), not Crystal's exponent spelling
        # (issue #2857).
        io << Krikri::PyDump.py_float_repr(raw)
      when Int64, Int32
        io << raw
      when Array
        io << '['
        raw.each_with_index do |item, index|
          io << item_sep if index > 0
          dump_compact_io(item, io, item_sep)
        end
        io << ']'
      when Hash
        io << '{'
        raw.each_with_index do |(key, item), index|
          io << item_sep if index > 0
          (Krikri.key_marker_display_str(key) || key).to_json(io)
          io << ": "
          dump_compact_io(item, io, item_sep)
        end
        io << '}'
      else
        raw.to_s.to_json(io)
      end
    end

    # Display diff (delegates to specific diff types). Ansible's callback
    # prints a file diff BEFORE the task's status line - the diff block,
    # one blank line, then `changed: [host]` (live-verified 2.19.11) -
    # and starts it immediately after the TASK banner with no leading
    # blank of its own.
    def self.display_diff(diff : JSON::Any) : Nil
      # lineinfile's diff is a LIST of diff dicts (content entry + a file
      # attributes entry); an empty list (a no-change run) renders
      # nothing, like Ansible's callback skipping the empty diff.
      if (arr = diff.as_a?)
        arr.each { |entry| display_diff_entry(entry) }
      else
        display_diff_entry(diff)
      end
    end

    def self.display_diff_entry(diff : JSON::Any) : Nil
      # Ansible's callback _get_diff prints one "diff skipped: ..." line
      # per skip marker (dst_binary, src_binary, dst_larger, src_larger -
      # in that order) BEFORE any content diff, and a side carrying a
      # marker has no content to diff at all (live-verified vs 2.21.6:
      # copying a binary file with --diff prints just the skip line and
      # still copies - issue #1064).
      puts "diff skipped: destination file appears to be binary" if diff["dst_binary"]?
      puts "diff skipped: source file appears to be binary" if diff["src_binary"]?
      if (larger = diff["dst_larger"]?.try(&.as_i64?))
        puts "diff skipped: destination file size is greater than #{larger}"
      end
      if (larger = diff["src_larger"]?.try(&.as_i64?))
        puts "diff skipped: source file size is greater than #{larger}"
      end
      # Content/attribute diff: _get_diff normalizes each side
      # independently - None becomes the empty string, a Mapping is
      # pretty-serialized, a string stays itself - and renders the unified
      # diff whenever BOTH keys exist, even if one side was null or the
      # two sides have different JSON shapes.
      if (hash = diff.as_h?) && hash.has_key?("before") && hash.has_key?("after")
        before = diff_side_text(hash["before"])
        after = diff_side_text(hash["after"])
        display_content_sides(before, after, diff)
      end
      # A module that builds its own diff text (apt, sefcontext) hands it
      # back under "prepared"; Ansible's callback appends that string
      # verbatim - no ---/+++ headers, no separating blank line - and
      # Display.display only rewrites CRLF and guarantees the final
      # newline. An empty payload is skipped by the callback's own
      # falsy-diff guard.
      if prepared = diff["prepared"]?.try(&.as_s?)
        unless prepared.empty?
          text = Krikri::OutputRouting.normalize_for_display(prepared)
          print text
          puts "" unless text.ends_with?('\n')
        end
      end
    end

    # One side of _get_diff's before/after pair: None -> "", Mapping ->
    # json.dumps(sort_keys=True, indent=4)+newline, String unchanged.
    private def self.diff_side_text(value : JSON::Any) : String
      case raw = value.raw
      when Nil                     then ""
      when Hash(String, JSON::Any) then python_pretty_json(value)
      when String                  then raw
      else                              value.to_s
      end
    end

    # Display content/attribute diff from already-normalized sides. The
    # ---/+++ headers come from the dict's header keys when PRESENT (even a
    # null header stringifies as None, like Python's "%s" % None); absent
    # keys fall back to the bare words.
    private def self.display_content_sides(before : String, after : String, diff : JSON::Any) : Nil
      # difflib's unified_diff yields no lines when the two sides are
      # identical - an empty diff payload (e.g. lineinfile's state=absent
      # no-match wire result, whose content entry carries headers but
      # empty before/after) renders nothing, headers included.
      return if before == after
      hash = diff.as_h?
      before_header = header_text(diff, hash, "before_header")
      after_header = header_text(diff, hash, "after_header")
      puts "--- #{before_header ? "before: #{before_header}" : "before"}".colorize(:red).bold
      puts "+++ #{after_header ? "after: #{after_header}" : "after"}".colorize(:green).bold
      show_unified_diff(before, after)
      puts ""
    end

    private def self.header_text(diff : JSON::Any, hash : Hash(String, JSON::Any)?, key : String) : String?
      return nil unless hash && hash.has_key?(key)
      value = diff[key]?
      return "None" if value.nil? || value.raw.nil?
      value.as_s? || python_repr(value)
    end

    # Display content diff (for file content changes)
    def self.display_content_diff(diff : JSON::Any) : Nil
      display_content_sides(diff_side_text(diff["before"]), diff_side_text(diff["after"]), diff)
    end

    # Display attribute diff (for file attributes like mode, owner): the
    # mapping sides are pretty-serialized by diff_side_text just like
    # _get_diff's _serialize_diff does, then rendered through the same
    # unified differ.
    def self.display_attribute_diff(diff : JSON::Any) : Nil
      display_content_sides(diff_side_text(diff["before"]), diff_side_text(diff["after"]), diff)
    end

    # Python's json.dumps(obj, sort_keys=True, indent=4) plus the
    # trailing "\n" the callback appends when it serializes dict diffs
    # (callback/__init__.py _serialize_diff). The trailing newline is
    # what keeps the unified differ from ever emitting a
    # "\ No newline at end of file" marker for a dict diff (issue #687).
    def self.python_pretty_json(value : JSON::Any) : String
      String.build do |io|
        pretty_json_write(value, io, 0)
        io << "\n"
      end
    end

    private def self.pretty_json_write(value : JSON::Any, io : IO, depth : Int32) : Nil
      pad = "    " * (depth + 1)
      close_pad = "    " * depth
      case raw = value.raw
      when Hash
        # json.dumps({}, indent=4) keeps an empty container on one line.
        # alternatives' diff starts from `before=dict()` on a fresh host,
        # so rendering that as "{\n\n}" produced a `@@ -1,3 ...` hunk
        # header where Ansible printed `@@ -1 ...`.
        if raw.empty?
          io << "{}"
          return
        end
        io << "{\n"
        raw.keys.sort.each_with_index do |key, idx|
          io << pad << (Krikri.key_marker_str(key) || key).to_json << ": "
          pretty_json_write(raw[key], io, depth + 1)
          io << ",\n" if idx < raw.size - 1
        end
        io << "\n" << close_pad << "}"
      when Array
        if raw.empty?
          io << "[]"
          return
        end
        io << "[\n"
        raw.each_with_index do |item, idx|
          io << pad
          pretty_json_write(item, io, depth + 1)
          io << ",\n" if idx < raw.size - 1
        end
        io << "\n" << close_pad << "]"
      when Nil
        io << "null"
      when Bool
        io << raw.to_s
      when Float64
        # json.dumps writes repr(float), not Crystal's exponent spelling
        # (issue #2857).
        io << Krikri::PyDump.py_float_repr(raw)
      when String
        io << (Krikri.bigint_digits(raw) || raw.to_json)
      else
        io << raw.to_s
      end
    end

    # Show the body of a content diff, built by the same algorithm ansible's
    # callback uses (difflib, not the system `diff` command): the two pick
    # different matching blocks for some inputs, so only difflib's hunk
    # layout matches ansible's stdout byte for byte (issue #736 -
    # martin-micimo.haproxy's haproxy.cfg was the first role where the same
    # 34->35 line pair rendered differently).
    def self.show_unified_diff(before : String, after : String) : Nil
      lines = Difflib.unified_diff(Difflib.match_lines(before), Difflib.match_lines(after))
      # The two ---/+++ headers are printed by the callers themselves.
      return if lines.size < 3

      lines[2..].each do |line|
        body, terminator = split_diff_line_terminator(line)
        colored = case body[0]?
                  when '-'
                    body.colorize(:red)
                  when '+'
                    body.colorize(:green)
                  when '@'
                    body.colorize(:cyan).bold
                  else
                    body
                  end
        if terminator == "\n"
          puts colored
        else
          print colored
          print terminator
        end
      end
    end

    private def self.split_diff_line_terminator(line : String) : {String, String}
      if line.ends_with?("\r\n")
        return {line.byte_slice(0, line.bytesize - 2), "\n"}
      end
      if (last = line.chars.last?) && Difflib::LINE_BREAKS.includes?(last)
        terminator = last.to_s
        return {line.byte_slice(0, line.bytesize - terminator.bytesize), terminator}
      end
      {line, ""}
    end

    # Update stats based on task result. A failure with ignore_errors: yes
    # still displays as failed (see display_result) but doesn't count
    # toward the host's failure tally - matching Ansible, where an
    # ignored failure doesn't fail the play or the process exit code.
    def self.update_stats(stats : Hash(String, Int32), result : JSON::Any, ignore_errors : Bool = false) : Nil
      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)

      if failed && !ignore_errors
        stats["failed"] += 1
      else
        # Ansible's own recap counters overlap, not mutually
        # exclusive: "ok" counts every successful task (changed or not),
        # and "changed" is a separate tally on top of that - verified
        # against a ansible-playbook run (ok=3, changed=2 for 2
        # changed + 1 unchanged successful tasks), not assumed.
        stats["ok"] += 1
        stats["changed"] += 1 if changed

        # A task that failed but was caught by ignore_errors: still
        # increments "ok" (and "changed") above - Ansible's own
        # strategy/__init__.py does the exact same `increment('ok', ...)`
        # + `increment('ignored', ...)` pair - and increments the separate
        # "ignored" counter alongside.
        stats["ignored"] += 1 if failed && ignore_errors
      end
    end

    # Show recap of all host results, matching ansible-playbook's
    # v2_playbook_on_stats byte-for-byte: host column padded to 26 plain
    # (37 when colorized, padding applied AROUND the ANSI-wrapped name
    # the way Ansible's `%-37s` does), then " : ", then the seven counters
    # each shaped `lead=%-4s` and joined with single spaces - so every
    # counter carries trailing padding, including the last one.
    def self.show_recap(hosts : Array(Host), results : Hash(String, Hash(String, Int32))) : Nil
      # Sorted by host name, matching ansible-playbook.
      hosts.sort_by(&.name).each do |host|
        # A host can reach the recap before any task ran on it (a play with
        # no tasks, or none matching --tags); zeroes are the honest recap,
        # and the all-zero check below leaves such a host off the printout
        # like ansible-playbook.
        stats = results[host.name]? || {
          "ok" => 0, "changed" => 0, "unreachable" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0, "ignored" => 0,
        }

        unreachable = stats["unreachable"]? || 0
        skipped = stats["skipped"]? || 0
        rescued = stats["rescued"]? || 0
        ignored = stats["ignored"]? || 0

        # Ansible only lists a host once some counter for it is non-zero: a play
        # with no tasks, a --tags filter that matches nothing, or nothing but
        # meta tasks (which record no stats) leaves the recap without that
        # host's line, while a `when: false` task (skipped=1) still prints one.
        next if [stats["ok"]? || 0, stats["changed"]? || 0, unreachable, stats["failed"]? || 0, skipped, rescued, ignored].all?(&.zero?)

        # Ansible's colorize(lead, num, color) shapes `lead=%-4s` and colors
        # the WHOLE field only when num != 0 (zero counters stay plain
        # even on a tty). rescued shares ok's green, ignored shares
        # changed's warning color - both per Ansible's own v2_playbook_on_stats.
        counters = [
          {"ok", stats["ok"], :green},
          {"changed", stats["changed"], :yellow},
          {"unreachable", unreachable, :red},
          {"failed", stats["failed"], :red},
          {"skipped", skipped, :cyan},
          {"rescued", rescued, :green},
          {"ignored", ignored, :yellow},
        ] of {String, Int32, Symbol}

        parts = counters.map do |label, num, color|
          field = "#{label}=#{num}".ljust(label.size + 5)
          if num != 0 && Colorize.enabled?
            field.colorize(color).to_s
          else
            field
          end
        end

        host_field = if Colorize.enabled?
                       # Ansible's hostcolor colored branch pads the ANSI-wrapped name to
                       # 37 (26 visible + 11 for the escape bytes); failure or
                       # unreachability wins over changed, which wins over plain ok.
                       color = if stats["failed"] != 0 || unreachable != 0
                                 :red
                               elsif stats["changed"] != 0
                                 :yellow
                               else
                                 :green
                               end
                       host.name.colorize(color).to_s.ljust(37)
                     else
                       host.name.ljust(26)
                     end

        puts "#{host_field} : #{parts.join(" ")}"
      end
    end

    # Serializes *result* the way Ansible dumps a failed task's JSON:
    # keys sorted alphabetically at every level, single line, Python's
    # json.dumps default separators (", " between items, ": " after keys).
    def self.python_json_dump(result : JSON::Any) : String
      python_json_value(result)
    end

    # Python's repr() of a value, matching how Ansible renders a loop
    # item in its `failed:`/`changed:` display (`True`/`False`/`None`,
    # single-quoted strings/dict-keys, insertion-order dict `{k: v}`, `[..]`
    # lists) - distinct from the JSON dump used for the result object, which
    # stays lower-case true/false.
    def self.python_repr(value : JSON::Any) : String
      if raw = value.raw.as?(Hash(String, JSON::Any))
        if rendered = plugin_info_marker_repr(raw)
          return rendered
        end
      end
      PythonRepr.repr(value)
    end

    private def self.plugin_info_marker_repr(raw : Hash(String, JSON::Any)) : String?
      return nil unless raw.size == 1 && (marker = raw["__krikri_plugin_info__"]?)
      info = marker.as_h? || return nil
      resolved = info["resolved_name"]?
      type_repr = if (type = info["type"]?) && !type.raw.nil?
                    "PluginType.#{type.as_s? || type.to_s}"
                  else
                    "None"
                  end
      "PluginInfo(resolved_name=#{resolved ? python_repr(resolved) : "None"}, type=#{type_repr})"
    end

    # textwrap.shorten(value, width=120): Ansible's truncation for every
    # Origin-less segment body - a SourceContext built from a VALUE rather
    # than a source position (ansible-core's _error_utils.SourceContext.
    # from_value) prints the value's str() collapsed to single spaces and
    # cut back to whole words so the ' [...]' placeholder still fits the
    # 120-column width. Every such segment (a failed task's args, an
    # environment: keyword's raw value, a filter's non-string input) goes
    # through this, so a long value truncates identically wherever it
    # surfaces.
    def self.shorten_event_source(value : String, width : Int32 = 120, placeholder : String = " [...]") : String
      words = value.split
      return "" if words.empty?
      text = words.join(' ')
      return text if text.size <= width
      while !words.empty? && words.join(' ').size + placeholder.size > width
        words.pop
      end
      return placeholder.lstrip if words.empty?
      "#{words.join(' ')}#{placeholder}"
    end

    # The same truncation over a value's Python repr, for an Origin-less
    # segment whose body IS a container/scalar dump.
    def self.shorten_event_repr(value : JSON::Any, width : Int32 = 120) : String
      shorten_event_source(python_repr(value), width)
    end

    # Same truncation for an already-formatted Python repr (loaded tags keep
    # types JSON::Any cannot carry, such as date/datetime).
    def self.shorten_event_text(value : String, width : Int32 = 120) : String
      shorten_event_source(value, width)
    end

    # Ansible's loop-item label is Python's repr() of the item, so a string
    # item holding terminal color codes (ssh-audit output) prints as
    # `\x1b[0;36m`, never as the raw ESC byte. The role-not-found message
    # and the `register:` refusal build their text from the same repr
    # (issue #1218, #2837), so the implementation lives in PythonRepr.
    def self.python_repr_string(raw : String) : String
      PythonRepr.string(raw)
    end

    private def self.python_json_value(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        # json.dumps stringifies a non-string dict key before sorting, so a
        # marked key orders and prints by its Python text (issue #2801).
        pairs = raw.to_a.sort_by { |(k, _)| Krikri.key_marker_display_str(k) || k }
        "{#{pairs.map { |k, v| "#{Krikri.unescape_user_markers(Krikri.key_marker_display_str(k) || k).to_json}: #{python_json_value(v)}" }.join(", ")}}"
      when Array(JSON::Any)
        "[#{raw.map { |item| python_json_value(item) }.join(", ")}]"
      when Nil
        "null"
      when Bool
        raw ? "true" : "false"
      when Float64
        # json.dumps writes repr(float): "1e-05", not Crystal's "1.0e-5"
        # (issue #2857).
        Krikri::PyDump.py_float_repr(raw)
      when Int64
        raw.to_s
      when String
        if digits = Krikri.bigint_digits(raw)
          digits
        else
          Krikri.unescape_user_markers(raw).to_json
        end
      else
        value.to_s.to_json
      end
    end
  end
end

module Krikri
  # The per-result rendering half of the oneline stdout callback
  # emulation (see src/krikri/oneline_output.cr for the shape contract
  # and the state/line-core half). Lives here because it reuses this
  # file's ad-hoc dump machinery (adhoc_result_json's oneline branch and
  # the clean_for_display strip are exactly what the real oneline.py
  # callback feeds its results through).
  module Oneline
    # *configured_name* is the value exactly as the user wrote it - both
    # `oneline` and `ansible.builtin.oneline` name themselves in the
    # message - and *origin_env* the environment variable the callback
    # was selected from, which earns 2.21's Origin block (see
    # emit_deprecation_with_origin). krikri's own -o / --one-line /
    # --krikri-oneline flags have no upstream counterpart (real
    # ansible-playbook rejects them), so they pass no origin and print
    # the bare deprecation line.
    def self.emit_startup_deprecation(configured_name : String, origin_env : String? = nil, origin_cfg_path : String? = nil) : Nil
      text = deprecation_text(configured_name)
      if origin_env
        ResultDisplay.emit_deprecation_with_origin(text, "<Config env: #{origin_env}>", payload: configured_name)
      elsif origin_cfg_path
        ResultDisplay.emit_deprecation_with_origin(text, "#{origin_cfg_path} (section 'defaults' option 'stdout_callback')")
      else
        ResultDisplay.emit_core_deprecation(text)
      end
    end

    # Called from ResultDisplay.display_result's entrypoint for every
    # non-loop-item result when enabled. Loop items (item_label set)
    # print nothing here - the loop finisher renders the ONE aggregate
    # line the real oneline callback emits per host.
    def self.censored_result(result : JSON::Any, exception : Bool) : JSON::Any
      censored = {
        "censored" => JSON::Any.new(ResultDisplay::NO_LOG_CENSORED_MESSAGE),
        "changed"  => JSON::Any.new(Krikri.result_changed_flag(result)),
      } of String => JSON::Any
      censored["exception"] = JSON::Any.new("(traceback unavailable)") if exception
      JSON::Any.new(censored)
    end

    def self.display_result(host : Host, result : JSON::Any, module_name : String? = nil,
                            item_label : String? = nil, no_log : Bool = false) : Nil
      # A looped task's per-item result: the aggregate line printed by the
      # loop finisher carries every item, so per-item lines drop silently
      # (the real callback never renders the per-item events - it only
      # implements the aggregate handlers).
      return if item_label

      # Same top-level strip the default display applies before any dump:
      # warnings/deprecations are always popped (their console lines are
      # the only rendering), while invocation is hidden unless -vvv.
      if (top = result.as_h?) && (top.has_key?("warnings") || top.has_key?("deprecations"))
        result = JSON::Any.new(top.reject("warnings", "deprecations"))
      end
      if Krikri::RunOptions.verbosity < 3 && (top = result.as_h?) && (top.has_key?("invocation") || top.has_key?("_ansible_core_deprecations") || top.has_key?("_ansible_pause_console"))
        result = JSON::Any.new(top.reject("invocation", "_ansible_core_deprecations", "_ansible_pause_console"))
      end

      # no_log is a display-layer security control here too: the raw
      # result still carries the secrets, the censored shape is what
      # prints (same shape the default callback's no_log branch builds).
      if no_log
        # Issue #317: the no_log-keyword failure never produced a module
        # result, so like the default callback its oneline dump carries
        # only the censored payload - no "changed" key behind it.
        if Krikri.result_failed_flag(result) && result["_ansible_no_log_keyword_failure"]?.try(&.as_h?)
          censored = JSON::Any.new({"censored" => JSON::Any.new(ResultDisplay::NO_LOG_CENSORED_MESSAGE)})
          puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(censored)}".colorize(:red)
          return
        end
        censored = censored_result(result, exception: false)
        # A loop's aggregate keeps one censored entry per item
        # (live-verified vs 2.21.6, issue #2970).
        if entries = result["results"]?.try(&.as_a?)
          censored.as_h["results"] = JSON::Any.new(entries.map { |entry| censored_result(entry, exception: Krikri.result_failed_flag(entry)) })
        end
        changed = Krikri.result_changed_flag(result)
        if Krikri.result_failed_flag(result)
          puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(censored)}".colorize(:red)
        else
          puts "#{host.name} | #{changed ? "CHANGED" : "SUCCESS"} => #{ResultDisplay.dump_oneline_json(censored)}".colorize(changed ? :yellow : :green)
        end
        return
      end

      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)

      if result["skipped"]?.try(&.as_bool) && !failed
        puts "#{host.name} | SKIPPED".colorize(:cyan)
        return
      end

      if result["unreachable"]?.try(&.as_bool)
        msg = result["msg"]?.try(&.as_s?) || ""
        puts "#{host.name} | UNREACHABLE!: #{msg}".colorize(:red)
        return
      end

      if failed
        # 2.19 tags every module-failure result with an exception (a
        # `(traceback unavailable)` placeholder when there is no real
        # traceback); the "An exception occurred" line is the callback's
        # exception branch, kept in all its captured shapes - the
        # command-family shape renders the command line instead of the
        # exception text (oneline.py's MODULE_NO_JSON branch, live-
        # verified both ways).
        exception_text = result["exception"]?.try(&.as_s?)
        exception_text = exception_text && !exception_text.empty? ? exception_text : "(traceback unavailable)"
        if command_module?(module_name) && !result.as_h?.try(&.has_key?("module_stderr"))
          puts command_msg(host.name, "FAILED", result).colorize(:red)
        else
          puts exception_line(exception_text).colorize(:red)
        end
        puts "#{host.name} | FAILED! => #{ResultDisplay.adhoc_result_json(result, module_name, oneline: true)}".colorize(:red)
        return
      end

      state = changed ? "CHANGED" : "SUCCESS"
      color = changed ? :yellow : :green
      if command_module?(module_name) && !result.as_h?.try(&.has_key?("ansible_job_id"))
        puts command_msg(host.name, state, result).colorize(color)
      else
        puts "#{host.name} | #{state} => #{ResultDisplay.adhoc_result_json(result, module_name, oneline: true)}".colorize(color)
      end
    end
  end
end
