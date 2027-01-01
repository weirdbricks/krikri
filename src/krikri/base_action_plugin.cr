require "json"
require "./inventory_parser"
require "./debug_messages"
require "./param_sentinels"

module Krikri
  # The REGISTERED key order for a FAILED action-level result's non-lead
  # keys, live-verified per action with `{{ r | to_json }}` under
  # `ignore_errors: true` (each action's own insertion order differs, so
  # each builder picks its own). The order travels with the result as the
  # private `_ansible_key_order` marker key (stripped at register, like
  # every other `_ansible_*` key) and is applied by TaskExecutor#register_result
  # ahead of 2.21's ResultShape lead-field normalization; it is what orders
  # action extras such as assert's evaluated_to/assertion and timeout's
  # timedout.
  FAILED_KEY_ORDER_DEFAULT = ["failed", "msg", "changed", "exception"]
  # A task EXCEPTION raised out of an action plugin before any module ran
  # (gather_facts' unresolvable fact module): real's registered dict keeps
  # `changed` first and the controller-added `exception` before `msg`
  # (live-verified vs 2.21.6, issue #2898).
  FAILED_KEY_ORDER_CHANGED_FIRST = ["changed", "failed", "exception", "msg"]
  # copy/template (a missing controller-side src) and add_host's own
  # AnsibleActionFail: exception sits between msg and changed.
  FAILED_KEY_ORDER_MSG_FIRST = ["failed", "msg", "exception", "changed"]
  # unarchive, set_fact and the task-arg finalization failure: exception
  # leads, right after failed.
  FAILED_KEY_ORDER_EXCEPTION_FIRST = ["failed", "exception", "msg", "changed"]
  # assert: its own condition keys sit between failed and msg.
  FAILED_KEY_ORDER_ASSERT = ["failed", "evaluated_to", "assertion", "msg", "changed", "exception"]
  # include_vars: the action's own keys lead, and the wrapped msg comes
  # last (Ansible keeps it after changed/exception).
  FAILED_KEY_ORDER_INCLUDE_VARS = ["failed", "message", "ansible_included_var_files", "ansible_facts", "changed", "exception", "msg"]
  # the task `timeout:` deadline failure: TaskTimeoutError's
  # ContributesToTaskResult payload (the `timedout` dict) leads the merged
  # registered dict, ahead of failed/exception/msg/changed (live-verified
  # against 2.19.11 via `{{ r | to_json }}` - Atlantic round 3100000's
  # KEYORDER probe).
  FAILED_KEY_ORDER_TIMEOUT = ["timedout", "failed", "exception", "msg", "changed"]

  # DEBUG_VAR_EXPRESSION_PREFIX lives in debug_messages.cr, a leaf file
  # result_display can require without a cycle.

  # Tags *result* with the real key order its registered FAILED form must
  # carry; see FAILED_KEY_ORDER_DEFAULT.
  def self.mark_failed_key_order(result : JSON::Any, order : Array(String)) : JSON::Any
    result.as_h["_ansible_key_order"] = JSON::Any.new(order.map { |key| JSON::Any.new(key) })
    result
  end

  # Real evaluates changed_when:/failed_when: only for a result its action
  # handler RETURNED. task_executor.py runs that evaluation after the
  # `with UnifiedTaskResult.create_and_record(self._handler.run(...))`
  # body, and the code's own comment there reads "FUTURE: exceptions raised
  # anywhere here bypass failed_when, `until` retries, intra-loop
  # register/register-projections": an AnsibleActionFail (or any other
  # controller-side exception) escapes _execute_internal before the
  # evaluation block, so the fatal result carries NO
  # changed_when_result/failed_when_result and `failed_when: false` cannot
  # rescue it (live-verified vs 2.21.6 on copy's controller-side src miss,
  # unarchive's, template's, script's, uri's, include_vars' own argument
  # validation and debug's invalid option: every one still fails the play
  # under failed_when: false, and its register holds only
  # changed/failed/exception/msg).
  #
  # Every result krikri builds to mirror such a raise carries this private
  # marker, which apply_changed_failed_when reads to skip both clauses.
  # NOT the same thing as "_ansible_action_level", which several RETURNED
  # failed results also set for their [ERROR] block shape (group_by's
  # missing key, raw's non-zero rc) and which therefore stays evaluated.
  RAISED_ACTION_EXCEPTION_KEY = "_ansible_raised_action_exception"

  def self.mark_raised_action_exception(result : JSON::Any) : JSON::Any
    result.as_h[RAISED_ACTION_EXCEPTION_KEY] = JSON::Any.new(true)
    result
  end

  def self.raised_action_exception?(result : JSON::Any) : Bool
    result.as_h?.try(&.[RAISED_ACTION_EXCEPTION_KEY]?.try(&.as_bool?)) == true
  end

  COPY_INTERNAL_PARAMS = ["_original_basename", "_diff_peek"]

  # Ansible's copy action plugin refuses these internal parameters with a
  # raised AnsibleActionFail before its required/mutual-exclusion checks;
  # only an explicit Python None (the wire's NONE_SENTINEL) escapes, since
  # real tests `is not None`.
  def self.copy_internal_param_name(params : Hash(String, String)) : String?
    COPY_INTERNAL_PARAMS.each do |name|
      value = params[name]?
      return name if !value.nil? && value != NONE_SENTINEL
    end
    nil
  end

  # The task failure Ansible's INVENTORY layer produces when an action
  # plugin hands it an unusable name - add_host's empty host name
  # (InventoryData.add_host) and its empty group name
  # (InventoryData.add_group: "Invalid empty/false group name
  # provided: %s"), group_by's empty key. Real raises an AnsibleError out
  # of the action's inventory call, which the controller reports as a
  # plain task failure whose msg ALREADY carries the "Task failed: "
  # prefix (a single collapsed [ERROR] segment, no "Module failed."
  # middle) - unlike an AnsibleActionFail raised by the action plugin
  # itself. *bare* is the AnsibleError text (live-verified vs 2.21.6,
  # issue #2630: an `add_host: {name: x, groups: [ok, ""]}` registers
  # `{"changed": false, "failed": true, "exception": "(traceback
  # unavailable)", "msg": "Task failed: Invalid empty/false group name
  # provided:"}` - and does so after the host is already in 'all' with
  # its vars merged).
  def self.add_host_inventory_failure(bare : String) : JSON::Any
    mark_raised_action_exception(JSON.parse({
      "changed"               => false,
      "failed"                => true,
      "msg"                   => "Task failed: #{bare}",
      "_ansible_error_detail" => bare,
      "_ansible_action_level" => true,
    }.to_json))
  end

  # Base class for Action Plugins
  # Action plugins run on the CONTROLLER (local machine) before the module runs on remote
  # They process inputs, read files, render templates, etc.
  #
  # Examples of action plugins:
  # - template: Reads template file locally, renders it, sends rendered content to remote
  # - copy: Can read source file locally and send content to remote
  # - fetch: Retrieves files from remote to controller

  abstract class ActionPlugin
    property params : Hash(String, String)
    property vars : Hash(String, JSON::Any)
    property host : Host

    # The task's OWN host (the play's hosts: entry) when the task carries
    # delegate_to: - nil when it doesn't (and always nil-equal to @host
    # then, since resolve_delegate_host falls back to the original host).
    # Only synchronize reads it: Ansible runs its rsync on the
    # delegate but qualifies the OTHER rsync end from the ORIGINAL host's
    # connection details, which the delegate-resolved @host alone can't
    # reconstruct.
    property task_host : Host?

    # The run's ONE shared Inventory instance (nil only in contexts that
    # never had one) - only meaningful for plugins that mutate controller-
    # side state across plays (add_host:). Passed through execute_action's
    # own optional parameter; most action plugins ignore it entirely.
    getter inventory : Inventory?

    # The task's own `timeout:` wall-clock limit as an absolute instant
    # (nil when the task carries none). Real's TASK_TIMEOUT alarm wraps
    # all of handler.run - the action plugin included - so a long-running
    # action can honor the same deadline the executor guards the whole
    # dispatch with (only pause: reads it today; its sleep truncates to
    # the deadline so its console lines survive onto the timed-out
    # result, see PauseActionPlugin).
    getter deadline : Time::Instant?

    # The module spelling AS WRITTEN in the task - the ArgspecValidator
    # prints it in the Unsupported-parameters message exactly like real
    # (a bare `synchronize:` must not dress up as the resolved FQCN);
    # nil only for direct test construction.
    getter action_name : String?

    # The task's resolved become:/become_user:, handed over by the
    # executor's own dispatch sites. Ansible's action plugin sees both on
    # play_context, and ansible.posix's synchronize derives the remote
    # rsync's `--rsync-path` from them (see
    # SynchronizeActionPlugin#apply_become_rsync_path!); no other
    # controller-side action consults them today.
    getter? become : Bool
    getter become_user : String?

    # The task's EFFECTIVE diff mode (task-level `diff:` keyword over
    # --diff), handed over by the executor's dispatch; only synchronize
    # reads it (its module-side `module._diff` result branch).
    getter? diff_mode : Bool

    # Engine metadata handed over out-of-band from ActionPluginManager so
    # it never collides with user task args: only the `_ansible_` prefix is
    # reserved by real Ansible, while `_verbosity`/`_krikri_*` are ordinary
    # user-supplied fact/host-var names.
    getter verbosity : Int32
    getter source_file : String?
    getter source_line : Int32

    def initialize(@params : Hash(String, String), @vars : Hash(String, JSON::Any), @host : Host, @inventory : Inventory? = nil, @task_host : Host? = nil, @deadline : Time::Instant? = nil, @action_name : String? = nil, @become : Bool = false, @become_user : String? = nil, @diff_mode : Bool = false, @verbosity : Int32 = 0, @source_file : String? = nil, @source_line : Int32 = 0)
    end

    # Execute action on controller
    # Returns: modified params to send to remote plugin, or nil if action failed
    abstract def execute : ActionResult

    # Check if this plugin should run
    # Some action plugins only run under certain conditions
    def should_run? : Bool
      true
    end

    # ansible-core's ActionBase.run refuses `async:` for any action plugin
    # that never set _supports_async ("This action (%s) does not support
    # async.", action/__init__.py) - the flag defaults to False and only
    # command/uri/service/package/dnf/normal opt in. Every controller-side
    # action this engine dispatches through ActionPluginManager leaves it
    # unset in ansible-core 2.21.6 and ansible.posix 2.2.2 (debug, assert,
    # fail, set_fact, pause, add_host, template, synchronize), so the
    # default here is false; an action that genuinely supports async
    # overrides it (issue #2790).
    def self.supports_async? : Bool
      false
    end
  end

  # Result from action plugin execution
  class ActionResult
    property? success : Bool
    property modified_params : Hash(String, String)?
    property error_message : String?
    property? changed : Bool

    # Set only by an action plugin that computes the task's ENTIRE result
    # on the controller and needs no module invocation at all (debug:/
    # assert:/fail:/set_fact:/pause: - see their own action-plugin files
    # under action_plugins/). When present, the caller (prepare_batch_step
    # / execute_task_once / the handler path) skips plugin upload/dispatch
    # entirely and uses this JSON as the task's result verbatim (still
    # passed through apply_changed_failed_when, same as any other
    # result) - distinct from modified_params, which still expects a real
    # module (local or remote) to run afterward with the substituted
    # params (template:'s own use).
    property final_result : JSON::Any?

    # Set when the failure was raised by the controller-side ACTION
    # plugin itself (a bare AnsibleActionFail): the [ERROR] block is the
    # plain "Task failed: <msg>" chain with no "Module failed." middle
    # segment and the fatal dump's msg stays un-prefixed, unlike a
    # module-side failure. The executor's action-failure result builders
    # turn this into the result's _ansible_action_level key (see
    # ResultDisplay's own branch).
    property? action_level : Bool

    # The [ERROR] block's own text when it differs from the result's msg.
    # Ansible's task executor wraps an UNCAUGHT Python exception raised inside
    # an action plugin itself ("Task failed: %s" % to_native(e)), so such a
    # failure's fatal msg carries that prefix while the block still shows
    # the bare message - which is what this carries. A deliberate
    # AnsibleActionFail has no prefix in either place, so it stays nil.
    property? error_detail : String?

    # The file whose Origin the [ERROR] block's CAUSE segment carries when
    # the crash happened while parsing/rendering THAT file rather than in
    # the task's own YAML - ansible's event source context comes from the
    # offending value's own origin tag, so template:'s `#jinja2:`
    # directive TypeError is reported against the TEMPLATE file (round
    # 1500121, apolloclark.packetbeat). nil = the cause carries no
    # Origin, the shape every other crash_failure has today.
    property? error_origin : String?

    # The line within #error_origin the crash was tagged with, when real
    # kept one: a template compile error replaces its file origin's line_num
    # with the failing tag's line and clears col_num, so the [ERROR] block
    # prints the excerpt plus a full-line caret run instead of the bodyless
    # file origin every other template crash carries (live-verified vs
    # 2.21.6, issue #1988).
    property? error_origin_line : Int32?

    # The [ERROR] block's innermost cause record, when real's Display walks
    # one more link past the crash text: a test plugin's own underlying
    # exception (the version test's "Version comparison failed: ...") is
    # raised from inside the plugin's Python `except` block, so it prints
    # as a caused-by stanza of its own after the plugin wrapper
    # (live-verified vs 2.21.6, issues #1365 and #2511). nil = the crash
    # text is the chain's last record.
    property? error_cause : String?

    # The Origin block real's innermost cause record carries, printed under
    # its message when the failure's exception was raised with the offending
    # value as its obj - a bound method's repr is the `Origin: <unknown>`
    # value ansible's SourceContext renders (issue #2806, live-verified vs
    # 2.21.6). nil keeps the cause's usual message-only record.
    property? error_cause_origin : String?

    # The help_text paragraph real's innermost cause record carries (set
    # alongside error_cause, e.g. the comment filter's Available styles list).
    property? error_cause_help : String?

    # template:'s undefined-variable render failure (see TemplateAction
    # Plugin): the crash shape PLUS a request for the executor's chained
    # var-origin lookup. When the missing name is reached through a
    # VARIABLE whose stored value is itself an unrendered `{{ }}`
    # (`server_ip: "{{ bind_addr }}"`), real 2.19.11 points the [ERROR]
    # chain's variable-templating link at that DEFINITION's file:line:col
    # with a code frame (live-captured) - the executor owns the layers
    # that carry those origins, so the plugin only asks for the scan (it
    # falls back to the crash-shape default, the template file, when the
    # scan finds no unique answer).
    property? undef_chain : Bool

    # A failure that mirrors a RAISED controller-side exception rather than
    # a returned failed result (see Krikri::RAISED_ACTION_EXCEPTION_KEY).
    # action_level? already implies one; this flag exists for the failures
    # whose [ERROR] block keeps a returned-result shape while the exception
    # itself is real (template's re-raised _find_needle AnsibleFileNotFound,
    # the one the display renders with its "while handling" chain).
    property? raised_exception : Bool

    def initialize(@success : Bool, @modified_params : Hash(String, String)? = nil,
                   @error_message : String? = nil, @changed : Bool = false,
                   @final_result : JSON::Any? = nil, @action_level : Bool = false,
                   @error_detail : String? = nil, @error_origin : String? = nil,
                   @error_origin_line : Int32? = nil,
                   @error_cause : String? = nil,
                   @error_cause_origin : String? = nil,
                   @error_cause_help : String? = nil,
                   @undef_chain : Bool = false,
                   @raised_exception : Bool = false)
    end

    # Create success result
    def self.success?(modified_params : Hash(String, String), changed : Bool = false) : ActionResult
      new(success: true, modified_params: modified_params, changed: changed)
    end

    # Create failure result
    def self.failure(error_message : String, raised_exception : Bool = false) : ActionResult
      new(success: false, error_message: error_message, raised_exception: raised_exception)
    end

    # Create a failure result raised by the ACTION plugin itself (a bare
    # AnsibleActionFail - add_host's "name, host or hostname needs to be
    # provided"): rendered action-level, not module-level (see
    # #action_level).
    def self.action_failure(error_message : String) : ActionResult
      new(success: false, error_message: error_message, action_level: true, raised_exception: true)
    end

    # Create a failure raised by an UNCAUGHT Python exception inside the
    # action plugin - the codec-stack crash Ansible's template action plugin
    # dies with on a non-string output_encoding ("encode() argument
    # 'encoding' must be str, not _AnsibleTaggedInt"), its
    # unknown-codec LookupError, and the `#jinja2:` directive TypeError
    # (whose crash *origin* is the template file - see #error_origin).
    # Ansible's task executor wraps such an exception itself, so the
    # fatal dump's msg keeps the "Task failed: " prefix while the [ERROR]
    # block shows the bare message (see #error_detail). *undef_chain* (see
    # #undef_chain) additionally asks the executor for the failing VALUE's
    # own chained Origin - its var-definition layers. *origin_line* (see
    # #error_origin_line) additionally asks the display layer for the
    # excerpt-and-caret-run Origin block instead of the bodyless file form.
    def self.crash_failure(error_message : String, origin : String? = nil,
                           undef_chain : Bool = false, origin_line : Int32? = nil) : ActionResult
      new(success: false,
        error_message: "Task failed: #{error_message}",
        action_level: true, error_detail: error_message, error_origin: origin,
        error_origin_line: origin_line, undef_chain: undef_chain,
        raised_exception: true)
    end

    # Create pass-through result (no modifications)
    def self.pass_through : ActionResult
      new(success: true, modified_params: nil)
    end

    # Create a final, controller-computed result - no module ever runs.
    def self.final(result : JSON::Any) : ActionResult
      new(success: true, final_result: result)
    end

    # Shared builder for the flat result hash PluginResult#to_json
    # produces (changed/failed/msg + extra fields at the top level, no
    # nesting) - used by every final-result action plugin
    # (action_plugins/*.cr) so each one only needs to name its own extra
    # fields, not re-derive this shape.
    def self.plugin_result_json(changed : Bool, failed : Bool, msg : String | JSON::Any, extra : Hash(String, JSON::Any) = Hash(String, JSON::Any).new, key_order : Array(String)? = nil, include_empty_msg : Bool = false) : JSON::Any
      h = Hash(String, JSON::Any).new
      h["changed"] = JSON::Any.new(changed)
      # Unlike a module's own wire result (PluginResult#to_json), these
      # controller-computed results are already in Ansible's
      # post-normalization shape - the executor's failed/changed-if-absent
      # pass has no second look at them - so failed/changed are carried
      # unconditionally, exactly like a registered var sees. msg follows
      # the module rule: only present when the action actually passed one
      # (real set_fact/add_host results carry no msg at all). The
      # include_empty_msg opt-out mirrors the module wire's
      # include_empty_msg (real fail_json/exit_json always emit the msg
      # key when the caller passed one, even as "") for the actions whose
      # Ansible module did exactly that (synchronize). A NATIVE-typed msg
      # (assert's list-valued fail_msg/success_msg, which Ansible assigns
      # into result['msg'] verbatim) carries its own type and is always
      # present; only the string form follows the empty rule.
      h["failed"] = JSON::Any.new(failed)
      if msg.is_a?(JSON::Any)
        h["msg"] = msg
      else
        h["msg"] = JSON::Any.new(msg) unless msg.empty? && !include_empty_msg
      end
      extra.each { |k, v| h[k] = v }
      # Same wire-key reorder PluginResult#key_order gives module results
      # (see its comment): when *key_order* is set, the listed keys emit
      # first in that order (absent ones skipped) and every unlisted key
      # follows in its current order - Ansible's registered action-result
      # dict order (e.g. debug's msg/failed/changed, set_fact's
      # ansible_facts/failed/changed, assert's changed/msg/failed),
      # live-verified via `{{ r | to_json }}` on registered tasks.
      if order = key_order
        ordered = Hash(String, JSON::Any).new
        order.each { |k| ordered[k] = h[k] if h.has_key?(k) }
        h.each { |k, v| ordered[k] = v unless ordered.has_key?(k) }
        h = ordered
      end
      JSON::Any.new(h)
    end

    # The result shape for a CONDITIONAL-EVALUATION failure (assert:'s
    # that: hitting an undefined reference or a non-bool result):
    # changed=false+failed=true+msg, dumped as {"changed": false, "msg":
    # "Task failed: ..."} - the same shape as when_error_result. An ordinary
    # failing assertion still registers changed: false alongside via
    # plugin_result_json.
    def self.conditional_error_result_json(msg : String) : JSON::Any
      h = Hash(String, JSON::Any).new
      h["changed"] = JSON::Any.new(false)
      h["failed"] = JSON::Any.new(true)
      h["msg"] = JSON::Any.new(msg)
      JSON::Any.new(h)
    end
  end
end
