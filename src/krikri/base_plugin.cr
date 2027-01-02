require "json"
require "file_utils"
require "system/user"
require "system/group"
require "openssl/digest"
require "./host"
require "./shell"
require "./ssh_manager"
require "./connection_settings"
require "./local_executor"
require "./surrogate_escape"
require "./param_sentinels"
require "./needle_lookup"
require "./collection_index"
require "./module_utils_deprecations"
require "./plugin_helpers/bool_conversion"
require "./plugin_helpers/strict_bool_params"
require "./plugin_helpers/stat_fields"
require "./plugin_helpers/file_attrs"
require "./plugin_helpers/invocation_serial"
require "./plugin_helpers/controlling_tty"
require "./plugin_helpers/ansible_splitlines"
require "./plugin_helpers/module_crash_wording"
require "./plugin_helpers/get_bin_path"

# Every plugin binary writes its result JSON to stdout once; keep a closed
# pipe a catchable IO::Error on Crystal 1.22+ (see the file for why).
require "./stdio_pipe_guard"
require "./plugin_stdio"
# The same ETXTBSY fork/exec race retry the controller uses, for every
# Process spawn a plugin makes on the target (see the file).
require "./process_spawn_retry"
# Ansible's command children start with SIGPIPE/SIGXFSZ at their defaults (see the file).
require "./child_signal_defaults"
# Keep a harmless Boehm GC finalization-cycle warning out of plugin stderr
# (see the file for why).
require "./gc_warning_guard"

module Krikri
  # LibC::Stat's timestamp fields are named differently per libc: glibc
  # (Linux) uses st_atim/st_mtim/st_ctim, while Darwin's BSD-derived libc
  # uses st_atimespec/st_mtimespec/st_ctimespec for the same `Timespec`
  # struct. Only matters for compiling a macOS controller binary - the
  # plugin binaries this stats normally run on the (Linux) target host,
  # but ansible_connection=local and the controller's own bookkeeping
  # exercise this on whatever host krikri-playbook itself runs on.
  # Float-seconds variants matching Python's own os.stat_result
  # st_atime/st_mtime/st_ctime, which are tv_sec + tv_nsec / 1e9 computed
  # as float64 (CPython combines the two halves the same way) -
  # Ansible's stat and find results carry that float straight through
  # (e.g. "atime": 1789308974.764945), so truncating to whole seconds
  # broke sub-second timestamp comparisons against real-Ansible output.
  def self.stat_atime_f(stat : LibC::Stat) : Float64
    {% if flag?(:darwin) %}
      stat.st_atimespec.tv_sec.to_f + stat.st_atimespec.tv_nsec / 1e9
    {% else %}
      stat.st_atim.tv_sec.to_f + stat.st_atim.tv_nsec / 1e9
    {% end %}
  end

  def self.stat_mtime_f(stat : LibC::Stat) : Float64
    {% if flag?(:darwin) %}
      stat.st_mtimespec.tv_sec.to_f + stat.st_mtimespec.tv_nsec / 1e9
    {% else %}
      stat.st_mtim.tv_sec.to_f + stat.st_mtim.tv_nsec / 1e9
    {% end %}
  end

  def self.stat_ctime_f(stat : LibC::Stat) : Float64
    {% if flag?(:darwin) %}
      stat.st_ctimespec.tv_sec.to_f + stat.st_ctimespec.tv_nsec / 1e9
    {% else %}
      stat.st_ctim.tv_sec.to_f + stat.st_ctim.tv_nsec / 1e9
    {% end %}
  end

  # Plugin result structure with diff support
  class PluginResult
    property? changed : Bool
    property? failed : Bool
    property msg : String
    property diff : JSON::Any?
    property extra : Hash(String, JSON::Any)
    property? omit_changed : Bool
    # A failure the controller-side ACTION plugin returns from its own
    # pre-run validation (copy's content-with-a-directory-dest) never
    # reaches the code that seeds the module result's always-present
    # `diff` list, so real's registered dict has no diff key at all -
    # unlike every module-level copy failure.
    property? omit_diff : Bool
    property? include_empty_msg : Bool
    # A NATIVE-typed msg override (JSON::Any): Ansible modules that pass a
    # non-string value to fail_json/exit_json keep its Python type in the
    # wire result (fail's action puts the raw task arg in result['msg'],
    # so `fail: {msg: 50}` registers and dumps the INT 50, not "50") -
    # the strings-only @msg cannot carry that. When set it replaces @msg
    # in the serialized result entirely; @msg stays "" (the display layer
    # re-renders a non-string msg through Python repr for its error
    # blocks).
    property msg_native : JSON::Any?
    # Optional wire-key order for the serialized result. Ansible's
    # registered result is the module's own dict in ITS insertion order
    # (exit_json's msg/status_code kwargs first, then the module's result
    # dict, then add_path_info's stat block) - every module has its own,
    # while PluginResult's fixed leading keys (changed/exception/failed/
    # msg/diff) impose one engine-wide shape. When set, #to_json emits the
    # listed keys first, in the listed order (absent ones skipped), then
    # every remaining key in its current order; nil keeps the historical
    # order on SUCCESS results, while a FAILED result without a key_order
    # takes Ansible's plain fail_json order (failed, msg, then extras, then
    # changed, then exception - see #to_json). Observed programmatically
    # (e.g. `{{ r | to_json }}`,
    # `{{ r }}` in a debug msg) rather than in the -v dump, which real
    # sorts alphabetically via _dump_results(sort_keys=True).
    property key_order : Array(String)?

    def initialize(
      changed : Bool,
      failed : Bool,
      msg : String = "",
      diff : JSON::Any? = nil,
      omit_changed : Bool = false,
      omit_diff : Bool = false,
      include_empty_msg : Bool = false,
      native_msg : JSON::Any? = nil,
      key_order : Array(String)? = nil,
      **kwargs,
    )
      @changed = changed
      @failed = failed
      @msg = msg
      @diff = diff
      @omit_changed = omit_changed
      @omit_diff = omit_diff
      @include_empty_msg = include_empty_msg
      @msg_native = native_msg
      @key_order = key_order
      @extra = Hash(String, JSON::Any).new
      kwargs.each do |key, value|
        # A JSON::Any the plugin built itself is kept as-is: round-tripping
        # it through to_json/JSON.parse re-parses every number as Int64 and
        # raised "Arithmetic overflow" on a legitimate unsigned value (a
        # MySQL global variable of 18446744073709551615). A String (or a
        # list of them) taken from a raw command capture can hold bytes
        # that are not UTF-8, which that same round trip would silently
        # turn into U+FFFD (the parser's slow path decodes through a
        # Char::Reader); twin-encoding them first keeps each byte one
        # character the JSON wire can carry, and the display layer renders
        # it as ansible's "?" (issue #1811).
        @extra[key.to_s] = if value.is_a?(JSON::Any)
                             value
                           else
                             json = value.to_json
                             unless json.valid_encoding?
                               json = Krikri::SurrogateEscape.decode(json.to_slice)
                             end
                             JSON.parse(json)
                           end
      end
    end

    # AnsibleModule's top-level exception handler is real ansible's ONE
    # place that turns an uncaught module exception into a task result; the
    # wording lives in ModuleCrashWording so the controller-side consumers
    # can share it. Every plugin that reports a crash builds its result
    # here, so the msg cannot drift site by site. `detail` is also handed
    # over as the internal `_ansible_error_detail` twin the [ERROR] block
    # renders from, exactly as a fail_json(exception=...) does.
    def self.module_crash(detail : String, changed : Bool = false, key_order : Array(String)? = nil,
                          crash_context : Bool = false, include_detail : Bool = true) : PluginResult
      detail = detail.rstrip
      result = PluginResult.new(
        changed: changed,
        failed: true,
        msg: ModuleCrashWording.brief(detail),
        key_order: key_order,
      )
      # The `_ansible_error_detail` twin is how the [ERROR] block gets its
      # own text where that differs from msg; a crash whose block is the
      # msg itself (file's attribute crash, npm/pip's Controller-side
      # literal) leaves it off, as it did before this was centralised.
      result.extra["_ansible_error_detail"] = JSON::Any.new(detail) if include_detail
      result.extra["_ansible_crash_context"] = JSON::Any.new(true) if crash_context
      result
    end

    def to_json(io : IO) : Nil
      result = Hash(String, JSON::Any::Type).new
      # omit_changed reproduces Ansible's CONTROLLER-SIDE failure
      # shape (an uncaught AnsibleError from an action plugin, e.g.
      # fetch's makedirs_safe blowing up on a file-parent dest): the
      # executor's exception handling produces {failed, msg} with no
      # `changed` key at all - unlike a module fail_json result, which
      # _return_formatted always backfills with changed: false. A
      # registered variable from such a failure has `changed`
      # UNDEFINED, and `when: r.changed` on it raises the same
      # "has no attribute" error Ansible raises.
      result["changed"] = @changed unless @omit_changed
      # fail_json adds exception: "(traceback unavailable)" in 2.19 (seen only
      # through a registered result - the display drops it). Every failed
      # result carries it, controller-side action failures included - their
      # registered key ORDER differs, which PluginResult#key_order (or the
      # _ansible_key_order marker TaskExecutor#register_result applies)
      # covers, not its presence.
      #
      # A plugin that caught an exception (fail_json(exception=ex)) sets the
      # `exception` kwarg to ex's text, which overwrites this placeholder in
      # the wire result; PluginManager.normalize_module_result then projects
      # the placeholder back and routes the text to the display-only
      # `_ansible_error_exception` key, so the registered result and the
      # [ERROR] block both match ansible-core 2.21 (issue #2671).
      result["exception"] = "(traceback unavailable)" if @failed
      # Ansible's module protocol only adds
      # `failed`/`msg` to the result dict on a fail_json exit - a
      # successful module's wire result never carries either key at all
      # (not a display-layer strip; callbacks pass the dict through).
      # Exception: a module that passes msg='' to exit_json EXPLICITLY
      # (e.g. git_config's already-converged no-op) still gets the empty
      # key - include_empty_msg opts into that.
      result["failed"] = @failed if @failed
      add_msg(result)

      # Add diff if present
      if diff = @diff
        result["diff"] = diff.raw # Extract the raw value from JSON::Any
      end

      # Add extra fields
      @extra.each do |key, value|
        next if key == "failed_flag"
        result[key] = value.raw # Extract the raw value from JSON::Any
      end
      # command.py-style modules report `failed: false` explicitly on success
      result["failed"] = false if @extra.has_key?("failed_flag") && !@failed

      if order = @key_order
        emit_reordered(result, order, io)
      elsif @failed
        emit_reordered(result, failed_default_order(result), io)
      else
        write_result_json(result, io)
      end
    end

    # Default FAILED order - Ansible's fail_json shape, live-verified across
    # seven plugins' plain failures (slurp missing file, stat unsupported
    # parameter, file bad state, fail:, service missing service, getent
    # unknown database, mount unmkdirable path - all register exactly
    # failed, msg, changed, exception). Modules that pass extra kwargs to
    # fail_json keep them positioned by the kwargs-first rule (rc/elapsed/
    # cmd lead), which needs per-plugin key_order; the default here only
    # covers the plain shape.
    private def failed_default_order(result : Hash(String, JSON::Any::Type)) : Array(String)
      # A module CRASH result (AnsibleModule's top-level handler emits
      # failed+exception, then the controller adds changed/msg) registers
      # failed, changed, exception, msg in real ansible 2.19.11, unlike a
      # module's own fail_json (failed, msg, changed, exception) - the
      # controller-side keys were never positioned by the module.
      # Live-verified vs 2.19.11 (e.g. replace with an unknown encoding);
      # loop items' item/ansible_loop_var come after msg, which the
      # extras scan below keeps in place.
      if ModuleCrashWording.crash_msg?(@msg)
        order = ["failed", "changed", "exception", "msg"]
        result.each_key do |key|
          next if key.in?("failed", "msg", "diff", "changed", "exception", "deprecations", "warnings", "_ansible_core_deprecations")
          order << key
        end
        order << "warnings" if result.has_key?("warnings")
        order << "_ansible_core_deprecations" if result.has_key?("_ansible_core_deprecations")
        order << "deprecations" if result.has_key?("deprecations")
        return order
      end
      order = ["failed", "msg", "diff"]
      result.each_key do |key|
        next if key.in?("failed", "msg", "diff", "changed", "exception", "deprecations", "warnings", "_ansible_core_deprecations")
        order << key
      end
      order << "changed"
      order << "exception"
      # Ansible's AnsibleModule collects self.warn() texts into the
      # result's `warnings` list, and the controller appends that list
      # to the module's own dict LAST - after `exception`, before the
      # `deprecations` it appends after it (live-verified vs 2.19.11
      # with community.postgresql's no-database warning on a failing
      # task).
      order << "warnings" if result.has_key?("warnings")
      # Ansible's controller appends the deprecations it collected to the
      # module's result dict LAST, whatever the module itself exited
      # with (live-verified vs 2.19.11 with community.postgresql's
      # deprecated-alias warnings on both a failing and a passing task).
      # The engine-internal console marker rides just in front of them:
      # it is not a key real ever emits (register strips every
      # `_ansible_*` key), so only the plugin wire order sees it, and
      # `deprecations` keeps the last slot real gives it.
      order << "_ansible_core_deprecations" if result.has_key?("_ansible_core_deprecations")
      order << "deprecations" if result.has_key?("deprecations")
      order
    end

    # Serializes *result* with the keys named in *order* first (absent ones
    # skipped), then every unlisted key in its existing insertion order -
    # Ansible's module-dict wire shape (see @key_order's comment).
    private def emit_reordered(result : Hash(String, JSON::Any::Type), order : Array(String), io : IO) : Nil
      ordered = Hash(String, JSON::Any::Type).new
      order.each do |key|
        ordered[key] = result[key] if result.has_key?(key)
      end
      result.each do |key, value|
        ordered[key] = value unless ordered.has_key?(key)
      end
      write_result_json(ordered, io)
    end

    # JSON output that keeps Python's bare Infinity/-Infinity/NaN tokens for
    # non-finite floats (json.dumps allow_nan); Crystal's JSON::Any#to_json
    # raises "Infinity not allowed in JSON" on them. The controller parses
    # this wire with Krikri::BigJson, which restores those tokens to Float64.
    private def write_result_json(result : Hash(String, JSON::Any::Type), io : IO) : Nil
      io << '{'
      result.each_with_index do |(key, value), idx|
        io << ',' if idx > 0
        JSON::Any.new(key).to_json(io)
        io << ':'
        write_result_json_value(value, io)
      end
      io << '}'
    end

    private def write_result_json_value(value : JSON::Any::Type, io : IO) : Nil
      case raw = value
      when Float64
        if raw.nan?
          io << "NaN"
        elsif raw.infinite? == 1
          io << "Infinity"
        elsif raw.infinite? == -1
          io << "-Infinity"
        else
          raw.to_json(io)
        end
      when Array(JSON::Any)
        io << '['
        raw.each_with_index do |item, idx|
          io << ',' if idx > 0
          write_result_json_value(item.raw, io)
        end
        io << ']'
      when Hash(String, JSON::Any)
        io << '{'
        raw.each_with_index do |(key, item), idx|
          io << ',' if idx > 0
          JSON::Any.new(key).to_json(io)
          io << ':'
          write_result_json_value(item.raw, io)
        end
        io << '}'
      else
        value.to_json(io)
      end
    end

    # A non-string `msg` (a YAML list/dict/bool) has to reach the wire
    # with its own type, not stringified; an absent one is omitted
    # unless the module explicitly passed an empty msg.
    private def add_msg(result : Hash(String, JSON::Any::Type)) : Nil
      if native = @msg_native
        result["msg"] = native.raw
      elsif !@msg.empty? || @include_empty_msg
        result["msg"] = @msg
      end
    end
  end

  # Raised by the shared owner/group resolvers when a PRESENT owner:/
  # group: value doesn't resolve to a real system user/group.
  # Ansible's basic.py set_owner_if_different/set_group_if_different
  # only skip the chown/chgrp when the param is None - an explicit empty
  # string is still looked up and fails the task with exactly
  # "chown failed: failed to look up user <name>" (basic.py:789) or
  # "chgrp failed: failed to look up group <name>" (basic.py:830),
  # trailing space included when <name> is empty.
  class OwnerLookupFailure < Exception
    getter path : String?

    def initialize(message : String, @path : String? = nil)
      super(message)
    end
  end

  # Raises InvalidModeError for a mode: string that is neither octal
  # nor a well-formed symbolic mode (see #validate_symbolic_mode).
  # Lives here like OwnerLookupFailure because several plugins
  # resolve symbolic modes.
  class InvalidModeError < Exception; end

  # Raised by BasePlugin#apply_owner_group_mode when basic.py's
  # set_owner_if_different/set_group_if_different os.lchown is refused: the
  # plugin runner turns it into fail_json(path=..., msg='chown failed'|
  # 'chgrp failed', exception=ex) - chown carries the OSError, chgrp does not.
  class FileAttrSyscallFailure < Exception
    getter attr : PluginHelpers::FileAttrs::Attr
    getter path : String
    getter original : File::Error

    def initialize(@attr : PluginHelpers::FileAttrs::Attr, @path : String, @original : File::Error)
      super(PluginHelpers::FileAttrs.syscall_msg(@attr))
    end
  end

  # basic.py's set_mode_if_different fail_json when a mode string is neither
  # octal nor a valid symbolic clause.
  class FileAttrInvalidModeFailure < Exception
    getter path : String
    getter clause : String

    def initialize(@path : String, @clause : String)
      super("mode must be in octal or symbolic form")
    end
  end

  # basic.py re-raises a chmod OSError that is not a symlink/broken-link
  # case, so the module dies with an uncaught exception instead of fail_json.
  class FileAttrModeCrash < Exception
    getter detail : String

    def initialize(@detail : String)
      super(@detail)
    end
  end

  # Raised by PluginHelpers::DockerClient's sdk_import_gate (the vendored
  # Docker SDK import gate every SDK-based docker plugin runs at client
  # construction); run_and_capture turns it into the exact failure real's
  # client construction produces - msg in the result, detail in the
  # [ERROR] block only. Lives here (like OwnerLookupFailure) because every
  # plugin binary compiles base_plugin, while docker_client.cr is only
  # compiled for the docker plugins.
  class SdkImportGateError < Exception
    getter detail : String

    def initialize(msg : String, @detail : String)
      super(msg)
    end
  end

  # Raised by PluginHelpers::DockerClient's api_version validation, which
  # mirrors the checks the vendored Docker SDK's Client.__init__ runs at
  # client construction. The message is already Ansible's user-facing
  # failure text ("Error connecting: invalid version number 'atoobk'"),
  # and real's fail_json carries no exception for it, so unlike
  # SdkImportGateError there is no separate detail for the [ERROR] block.
  # Lives here for the same reason as SdkImportGateError.
  class DockerClientConfigError < Exception
  end

  # basic.py's AnsibleModule.atomic_move raises chained exceptions (`raise
  # Exception(...) from ex`): Ansible's module crash wrapper joins the outer
  # message and its OSError cause with ": " (the outer message's trailing
  # period stripped) into the fatal msg, and ResultDisplay splits them back
  # out under "<<< caused by >>>". Plugins that convert the crash to a
  # PluginResult use #crash_detail; #message keeps just the outer sentence.
  abstract class AtomicMoveFailure < Exception
    abstract def crash_detail : String
  end

  class AtomicMoveError < AtomicMoveFailure
    getter detail : String
    getter cause_text : String?

    def initialize(@detail : String, @cause_text : String? = nil)
      super(@detail)
    end

    def crash_detail : String
      if cause = @cause_text
        "#{@detail.rstrip(". ")}: #{cause}"
      else
        @detail
      end
    end
  end

  # atomic_move's first rename refused with an errno basic.py does not work
  # around: real raises `Exception(f'Could not replace {dest!r} with
  # {src!r}.')` from the OSError, so the module dies with the outer message's
  # trailing period stripped and the OSError joined after ": ".
  class AtomicMoveCrash < AtomicMoveFailure
    getter detail : String

    def initialize(outer : String, @detail : String)
      super(outer)
    end

    def crash_detail : String
      @detail
    end
  end

  # A digest name basic.py's digest_from_file has no entry for
  # (AVAILABLE_HASH_ALGORITHMS[algorithm] KeyError -> fail_json with
  # "Could not hash file '<path>' with algorithm '<name>'. Available
  # algorithms: ..."). Raised by the shared #native_checksum so every
  # caller gets real's failure instead of a silently-wrong digest;
  # each plugin converts it to its own fail_json shape (get_url's
  # **result dict, find/stat's choices check).
  class UnknownHashAlgorithmError < Exception
  end

  lib LibLocale
    # glibc uses LC_ALL=6; Darwin's locale.h assigns 0 to LC_ALL (6 is
    # LC_MESSAGES there), so a local-connection plugin on macOS must not
    # pass the Linux value.
    LC_ALL = {% if flag?(:darwin) %}0{% else %}6{% end %}
    fun setlocale(category : Int32, locale : UInt8*) : UInt8*
  end

  # Base class for all plugins
  abstract class BasePlugin
    property host : Host
    property params : Hash(String, String)
    property vars : Hash(String, JSON::Any)
    property config : JSON::Any
    property? diff_mode : Bool
    property? async_mode : Bool = false

    # Params the module call carried as an explicit null/None - see
    # NONE_SENTINEL for why this needs bookkeeping at all.
    @null_params = Set(String).new

    # Params seen as native non-string values (see NON_STRING_PARAM_PREFIX
    # and whole-span native templating): key -> the decoded JSON::Any
    # (Int64/Float64/Bool, or a native container/raw-wire value). @params
    # itself holds the demoted plain string, so plugins that never ask see
    # exactly the text they always did.
    @non_string_params = Hash(String, JSON::Any).new

    # Params the parser comma-joined from a YAML list whose members were
    # marked non-string scalars (NON_STRING_MEMBER_PREFIX): key -> the
    # decoded members in wire order. @params holds the demoted comma
    # join, which is indistinguishable from a plain string, so a plugin
    # mirroring Ansible's str()/repr() of a list-valued arg needs this.
    @non_string_member_lists = Hash(String, Array(JSON::Any)).new

    # Params the wire marked as quoted YAML strings (QUOTED_STRING_PARAM_PREFIX).
    # The marker is demoted before @params is built, so a plugin that would
    # otherwise heuristic-parse bracket text preserves the fact it was a str.
    @quoted_string_params = Set(String).new

    def explicit_null_param?(key : String) : Bool
      @null_params.includes?(key)
    end

    def quoted_string_param?(key : String) : Bool
      @quoted_string_params.includes?(key)
    end

    # Whether the task actually GAVE this parameter: on the wire, and not
    # natively None (see #explicit_null_param?). An empty string IS given -
    # this is AnsibleModule's `parameters[name] is None` test, which only
    # required_by applies; the plugin-side twin of Krikri.action_arg_given?.
    def param_given?(key : String) : Bool
      @params.has_key?(key) && !explicit_null_param?(key)
    end

    # AnsibleModule's required_by over the plugin's own demoted params - the
    # shared decision and wording live in Krikri.required_by_error.
    protected def required_by_error(requirements : Enumerable({String, Array(String)})) : String?
      Krikri.required_by_error(requirements, ->(key : String) { param_given?(key) })
    end

    # The native YAML value (JSON::Any) a param carried as a non-string
    # scalar literal, or nil when it is a string/templated value - the
    # plugin-side view of the parser's NON_STRING_PARAM_PREFIX marker, for
    # mirroring real action plugins' Python type checking (copy/fetch/
    # template dest/src).
    def non_string_param(key : String) : JSON::Any?
      @non_string_params[key]?
    end

    # The decoded members of a param the parser comma-joined from a YAML
    # list with at least one marked non-string member (see the
    # @non_string_member_lists comment), or nil.
    def non_string_member_list(key : String) : Array(JSON::Any)?
      @non_string_member_lists[key]?
    end

    # ansible-core's _handle_aliases (parameters.py), which AnsibleModule
    # runs before any other argument check and before the module body
    # reads a single param: every alias PRESENT in the task's args
    # overwrites its canonical key, in argument_spec order - so among an
    # option's several aliases the LAST one listed wins - and the alias
    # key itself stays in the params dict (real keeps it; it is a legal
    # input either way). Live-verified against ansible-core 2.19.4:
    # `stat: {path: a.txt, name: b.txt}` stats b.txt even though the
    # canonical spelling was given too. A module that renders the whole
    # params dict into a generated file passes drop_alias so an alias
    # spelling cannot leak in under its own key (real yum_repository pops
    # them for exactly that reason).
    protected def resolve_param_aliases!(spec : Hash(String, Array(String)), drop_alias : Bool = false) : Nil
      spec.each do |canonical, aliases|
        aliases.each do |alias_name|
          next unless @params.has_key?(alias_name)
          @params[canonical] = @params[alias_name]
          if native = @non_string_params[alias_name]?
            @non_string_params[canonical] = native
          else
            @non_string_params.delete(canonical)
          end
          if members = @non_string_member_lists[alias_name]?
            @non_string_member_lists[canonical] = members
          else
            @non_string_member_lists.delete(canonical)
          end
          # Real copies the VALUE, and @quoted_string_params describes the
          # value's nature (a quoted YAML string, not a container), so the
          # marker follows the copied value to the canonical key - and a
          # plain alias overwriting the canonical value must CLEAR a stale
          # marker the canonical key picked up earlier (issue #3760).
          if @quoted_string_params.includes?(alias_name)
            @quoted_string_params << canonical
          else
            @quoted_string_params.delete(canonical)
          end
          # Real copies the VALUE, so an explicitly-null alias spelling
          # leaves the canonical key None too - without this the demoted ""
          # under the canonical name read as a real empty string, and
          # BasePlugin#param_given? (or any #explicit_null_param? decision)
          # answered for the wrong value (issue #2437's `service: ~` /
          # `name: ~` shapes).
          if explicit_null_param?(alias_name)
            @null_params << canonical
          else
            @null_params.delete(canonical)
          end
          next unless drop_alias
          @params.delete(alias_name)
          @null_params.delete(alias_name)
          @quoted_string_params.delete(alias_name)
        end
      end
    end

    # Python truthiness of one param, native-type aware: the demoted
    # @params value has already lost its marker, so the native value is
    # consulted from @non_string_params through the ONE shared definition
    # the executor-side Krikri.python_param_truthy? also uses (issue
    # #3630: the two copies disagreed on empty marked containers and
    # marked None).
    protected def python_param_truthy?(key : String) : Bool
      if native = @non_string_params[key]?
        return Krikri.python_native_truthy?(native)
      end
      value = @params[key]?
      !value.nil? && !value.empty?
    end

    # module_utils get_bin_path(required=True) failure text: the module
    # process's PATH plus /sbin, /usr/sbin, /usr/local/sbin when missing from
    # it and present on disk, with the executable name double-quoted. The
    # wording itself lives in PluginHelpers::GetBinPath so the plugins that
    # probe on the target and the ones that only list a local PATH cannot
    # drift apart.
    protected def missing_executable_message(name : String) : String
      PluginHelpers::GetBinPath.missing_executable_error(name, missing_executable_search_paths.join(':'))
    end

    # The directory list get_bin_path searches, in order, and the list it
    # quotes in the failure message (see missing_executable_message).
    #
    # The PATH is the MODULE process's, so a task's `environment:` PATH
    # replaces it exactly as it does for real ansible's get_bin_path (which
    # reads os.environ of the module process it runs): a cron task whose
    # environment hides `crontab` reports that directory, not this engine's
    # own PATH (live-verified vs 2.21.6, issue #1992).
    protected def missing_executable_search_paths : Array(String)
      paths = (task_environment.try(&.["PATH"]?) || ENV["PATH"]? || "").split(':')
      PluginHelpers::GetBinPath::SBIN_DIRS.each do |dir|
        paths << dir if !paths.includes?(dir) && Dir.exists?(dir)
      end
      paths
    end

    @bin_searched_paths = ""

    # Shell-probed get_bin_path(required=True) equivalent, working for
    # both local and SSH connections (the plugin process's own PATH can
    # differ from the remote shell's). Records the directories actually
    # searched in @bin_searched_paths for the failure message, and
    # returns the resolved absolute path (or nil when nothing
    # executable is found anywhere).
    protected def find_required_binary(name : String) : String?
      found, searched = PluginHelpers::GetBinPath.find(->(cmd : String) { remote_exec(cmd) }, name)
      @bin_searched_paths = searched
      found
    end

    # Python str(timedelta) for a sub-day span: H:MM:SS.ffffff
    protected def python_delta(span : Time::Span) : String
      total_us = span.total_microseconds.to_i64
      seconds, micros = total_us.divmod(1_000_000_i64)
      minutes, secs = seconds.divmod(60_i64)
      hours, mins = minutes.divmod(60_i64)
      "#{hours}:#{mins.to_s.rjust(2, '0')}:#{secs.to_s.rjust(2, '0')}.#{micros.to_s.rjust(6, '0')}"
    end

    # command/shell's failed os.chdir(): Ansible's fatal msg is the generic
    # "Unable to change directory before execution." while the [ERROR] block
    # shows the OSError text too (Python bytes repr of the path). The errno
    # comes from the same kernel checks real os.chdir makes: a stat lookup
    # for missing paths, non-directories and non-searchable ancestors, and
    # an X_OK check on the directory itself because os.chdir needs search
    # permission on it - stat succeeds on an existing 000 directory while
    # chdir fails EACCES (issue #3942).
    protected def chdir_error_detail(path : String) : String
      errno = chdir_failure(path) || Errno::ENOENT
      "Unable to change directory before execution: [Errno #{errno.value}] #{errno.message}: #{python_bytes_repr(path)}"
    end

    # The OSError real os.chdir(path) would raise, or nil when the
    # directory can be entered. Returns Errno rather than a boolean so the
    # failure message carries the errno the kernel actually gave.
    protected def chdir_failure(path : String) : Errno?
      stat = uninitialized LibC::Stat
      return Errno.value if LibC.stat(path, pointerof(stat)) != 0
      return Errno::ENOTDIR if (stat.st_mode & LibC::S_IFMT) != LibC::S_IFDIR
      return Errno.value if LibC.access(path, LibC::X_OK) != 0
      nil
    end

    # Python's repr of a bytes object, which is how os.chdir's OSError
    # filename reaches the message; shared with FileAttrs.os_error_text so
    # the two renderers of the same repr cannot drift apart.
    protected def python_bytes_repr(path : String) : String
      PluginHelpers::FileAttrs.python_bytes_repr(path)
    end

    # The task's chdir: as Ansible sees it. Ansible gates EVERY chdir: use on
    # Python truthiness (`if chdir:`), so an EMPTY chdir: is treated as
    # absent (no os.chdir; the command runs in the module's own cwd) -
    # fold "" to nil here (issue #2265). A whitespace-only chdir: is still
    # truthy to Python, so it must keep reaching the chdir attempt and
    # fail there - String#presence (blank?) is therefore too wide.
    protected def chdir_param : String?
      @params["chdir"]?.try { |itm| itm.empty? ? nil : itm }
    end

    # One wire param value as the plugin process should see it, recording
    # the native forms the plugins that mirror Ansible's type checking ask
    # about (see #non_string_param and #non_string_member_list).
    private def demote_wire_param(key : String, value : JSON::Any) : String # ameba:disable Metrics/CyclomaticComplexity
      # An explicit JSON null on the wire (or the executor's NONE_SENTINEL
      # for a template that natively resolved to Python None) records as a
      # null param and demotes to "" - NOT value.to_s, which would erase
      # the null-vs-empty-string distinction Ansible's argspec coercion
      # cares about.
      if value.raw.nil? || value.as_s? == NONE_SENTINEL
        @null_params << key
        ""
      elsif (text = value.as_s?) && text.starts_with?(BINARY_WIRE_PREFIX)
        # A binary (invalid-UTF-8) param value the executor base64-wrapped
        # under BINARY_WIRE_PREFIX before the config JSON was built: the
        # JSON round trip is only lossless for the ASCII-encoded form, so
        # the bytes are restored HERE, at the first parse after the wire.
        Krikri.decode_binary_wire_value(text)
      elsif (text = value.as_s?) && (digits = Krikri.bigint_digits(text))
        # A YAML int wider than Int64 rides the wire as a
        # BIGINT_SENTINEL_PREFIX-marked string, but real's module process
        # receives a Python int - so every plugin-side read (an int argspec
        # check, a subprocess flag such as cpu_shares, a port) sees the
        # decimal digits (issue #1980).
        digits
      elsif value.raw.is_a?(Hash) || value.raw.is_a?(Array)
        # A native container on the JSON wire (a raw-wire spec, or a
        # whole-span templated value the executor typed): record it for
        # #non_string_param so a str-typed option reprs it the way
        # Ansible's check_type_str does, and demote to its JSON text
        # exactly as value.to_s did before (hostname's name:/use:,
        # issue #2537).
        @non_string_params[key] = value
        value.to_json
      elsif (text = value.as_s?) && (members = Krikri.list_param_members(text))
        # A literal flat list rides the lossless list marker (issue #3623):
        # keep the native member types for plugins that ask, and demote to the
        # legacy comma-joined plain text every plugin's own split(',') saw.
        decoded_members = members.map { |member| Krikri.unescape_user_markers_json(member) }
        list_native = JSON::Any.new(decoded_members)
        @non_string_params[key] = list_native
        @non_string_member_lists[key] = decoded_members
        Krikri.unescape_user_markers(Krikri.list_param_text(decoded_members))
      elsif (native = Krikri.non_string_scalar(value.as_s?))
        # A parser-marked non-string YAML literal: demote to the same plain
        # string stringify_value always produced (no plugin that never asks
        # changes behavior) and remember the native value for
        # #non_string_param.
        decoded_native = Krikri.unescape_user_markers_json(native)
        @non_string_params[key] = decoded_native
        Krikri.unescape_user_markers(Krikri.non_string_param_text(decoded_native))
      elsif (text = value.as_s?) && (text.includes?(Krikri::NON_STRING_PARAM_PREFIX) || text.includes?(Krikri::NON_STRING_MEMBER_PREFIX))
        # Marked non-string MEMBERS inside a parser comma-joined list (see
        # parse_module_params's list branch): demote them the same way, so
        # every plugin's own split(',') keeps seeing the plain member text
        # it always did.
        if members = Krikri.non_string_list_members(text)
          @non_string_member_lists[key] = members.map { |member| Krikri.unescape_user_markers_json(member) }
        end
        Krikri.unescape_user_markers(Krikri.strip_non_string_markers_in_value(text))
      else
        Krikri.unescape_user_markers(value.to_s)
      end
    end

    # The process environment this plugin's task overrode (see
    # #apply_task_environment_overlay), saved before the overlay so the
    # daemon's next request starts from the process's own environment
    # again. Empty when the task carried no `environment:`.
    @task_env_saved = Hash(String, String?).new

    # Whether the task carries no_log: true, consumed from the executor's
    # `_krikri_no_log` engine marker (see TaskExecutor#substitute_task_params)
    # so action_plugin_diff_entry can apply _get_diff_data's masking.
    @task_no_log = false

    protected def task_no_log? : Bool
      @task_no_log
    end

    def initialize(@config : JSON::Any)
      @host = Host.from_json(@config["host"])

      if params_json = @config["params"]?
        if params_hash = params_json.as_h?
          if marker = params_hash.delete("_krikri_no_log")
            @task_no_log = marker.as_s? == "1"
          end
          demotions = [] of {String, JSON::Any}
          params_hash.each do |key, value|
            if (text = value.as_s?) && (quoted = Krikri.quoted_string_scalar(text))
              @quoted_string_params << key
              demotions << {key, JSON::Any.new(quoted)}
            end
          end
          demotions.each { |(key, value)| params_hash[key] = value }
        end
      end

      # Parse params
      @params = Hash(String, String).new
      if params_json = @config["params"]?
        params_json.as_h.each do |key, value|
          @params[key] = demote_wire_param(key, value)
        end
      end

      # Parse vars
      @vars = Hash(String, JSON::Any).new
      if vars_json = @config["vars"]?
        vars_json.as_h.each do |key, value|
          @vars[Krikri.unescape_user_markers(key)] = Krikri.unescape_user_markers_json(Krikri.restore_nonfinite_json(value))
        end
      end

      # Check for diff mode
      @diff_mode = true?(@params["_ansible_diff"]?)
      @async_mode = @config["_ansible_async"]?.try(&.as_bool?) || false
    end

    # Real Ansible hands a task's `environment:` dict to the MODULE
    # PROCESS's own environment (live-verified vs 2.21.6: a `getent` task
    # with `environment: {PATH: "/nonexistent"}` fails to find `getent`
    # because the module's get_bin_path reads the overwritten PATH), so
    # every value the plugin itself reads - a direct `ENV[...]` lookup,
    # a bare `Process.new`/`Process.run` with no explicit `env:`, a
    # backtick shell-out - must see the overlay exactly as a child
    # spawned through #remote_exec already does. The executor forwards
    # the dict as the `_environment` param (see build_plugin_config);
    # executing a python plugin merges it into the child python's env
    # (py_module.cr), but a native plugin runs in THIS process, so the
    # overlay is applied to this process's ENV at the top of
    # #run_and_capture (and setup/gather_facts' overrides of it),
    # before any plugin body can observe a stale value - inside that
    # method rather than #initialize so the key validation's
    # ArgumentError lands in the same rescued failure shape every
    # other plugin-side validation failure takes, instead of crashing
    # the driver before #run_and_capture_result's rescues. The saved
    # values let the persistent daemon restore the process environment
    # between requests (see #restore_task_environment_overlay) - a
    # one-shot process exits right after, so restoring there only
    # matters for the daemon.
    ENVIRONMENT_KEY_PATTERN = /\A[A-Za-z_][A-Za-z0-9_]*\z/

    # The task `environment:` dict from the `_environment` wire param,
    # validated and nil when absent or empty. Shared by the process
    # overlay (#apply_task_environment_overlay) and #task_environment so
    # every consumer sees the same key validation.
    protected def parsed_task_environment : Hash(String, String)?
      env_json = @params["_environment"]?
      return nil unless env_json
      env = Hash(String, String).from_json(env_json)
      return nil if env.empty?
      validate_environment_keys!(env)
      env
    end

    # The KEY must be a valid POSIX identifier before it can reach a
    # shell: on the SSH path the key is interpolated into an `export`
    # line (executed by a real bash reading the script from stdin), so a
    # task-controlled key like `X; touch /tmp/pwned; #` would execute
    # there. The VALUE side is safe (Shell.single_quote); Ansible hands
    # the dict to subprocess's env and cannot execute through a key, so
    # any key it would have honored as a real env name passes too.
    protected def validate_environment_keys!(env : Hash(String, String)) : Nil
      env.each_key do |key|
        unless key.matches?(ENVIRONMENT_KEY_PATTERN)
          raise ArgumentError.new(
            "Invalid environment variable name #{key.inspect} in task " \
            "environment: keys must match [A-Za-z_][A-Za-z0-9_]*"
          )
        end
      end
    end

    protected def apply_task_environment_overlay : Nil
      overlay = parsed_task_environment
      return unless overlay
      overlay.each do |key, value|
        @task_env_saved[key] = ENV[key]?
        ENV[key] = value
      end
    end

    # Runs *block* with the task's environment overlaid on this process,
    # restoring it afterwards. An invalid key's ArgumentError becomes the
    # standard failed-result JSON; ArgumentErrors raised by *block* itself
    # propagate unchanged.
    protected def with_task_environment_overlay(&block : -> String) : String
      with_task_environment_overlay(
        ->(ex : ArgumentError) { environment_overlay_failure_json(ex) }) { block.call }
    end

    protected def with_task_environment_overlay(failure_json : ArgumentError -> String, &block : -> String) : String
      begin
        apply_task_environment_overlay
      rescue ex : ArgumentError
        return failure_json.call(ex)
      end
      begin
        block.call
      ensure
        restore_task_environment_overlay
      end
    end

    protected def environment_overlay_failure_json(ex : ArgumentError) : String
      PluginResult.new(changed: false, failed: true,
        msg: ex.message || "Invalid environment variable name").to_json
    end

    # Undoes #apply_task_environment_overlay: re-sets each overridden
    # key to its pre-task value, deleting a key the task set but the
    # process environment never had. #with_task_environment_overlay runs
    # this after every request so one task's `environment:` cannot leak
    # into the next task a long-lived daemon serves - real Ansible runs
    # every module in a fresh process, so it never has to.
    def restore_task_environment_overlay : Nil
      @task_env_saved.each do |key, value|
        if value.nil?
          ENV.delete(key)
        else
          ENV[key] = value
        end
      end
      @task_env_saved.clear
    end

    # Abstract method - must be implemented by subclasses
    abstract def execute : PluginResult

    # The pinned collection release whose module source this task resolves
    # to - a top-level config field the executor sets (see
    # build_plugin_config) from krikri's OWN baked per-module release pins
    # (collection_runtime_data.cr), so the answer is the same on the
    # controller and on this target. nil when no release is pinned
    # (ansible-core's own modules, role-private library/ sources, a
    # captured release without a MANIFEST.json).
    def resolved_collection_version : String?
      @config["collection_version"]?.try(&.as_s?)
    end

    # Whether the resolved collection release predates major.minor.patch
    # (see CollectionIndex.version_before?); an unknown release counts as
    # predating, so plugins keep modeling the older module line whenever
    # the executor could not pin one.
    def resolved_collection_version_before?(major : Int32, minor : Int32, patch : Int32 = 0) : Bool
      CollectionIndex.version_before?(resolved_collection_version, major, minor, patch)
    end

    # Last chance for a plugin to add the result keys Ansible's controller
    # appends after the module's own dict - community.postgresql's
    # deprecated-alias warnings (PluginHelpers::PostgresqlDeprecations) for
    # the plugins that opt in, plus the ansible.module_utils import
    # deprecations every plugin whose real counterpart still imports from a
    # deprecated module_utils path carries (ModuleUtilsDeprecations). Wraps
    # #execute rather than living inside it so EVERY exit path gets them, the
    # early argument-validation failures included, exactly as Ansible's
    # AnsibleModule does (the import runs first, then its collected
    # deprecations ride along with the fail_json exit too).
    def finalize_result(result : PluginResult) : PluginResult
      # An uncaught module exception rebuilds the result from
      # {failed, exception} alone, so the import deprecations' registered
      # ENTRIES never reach it - but their console lines were emitted at
      # import time, before the crash, and still print.
      attach_module_utils_import_deprecations(result,
        result_entries: !ModuleCrashWording.crash_msg?(result.msg))
    end

    # Reproduces the deprecated module_utils imports a native plugin's real
    # module source still opens with, for the plugin binaries no python
    # payload runs (see Krikri::ModuleUtilsDeprecations). Real collects them
    # while importing - before the module body - so they are PREPENDED to
    # whatever the plugin already attaches (firewalld_info's exit_json
    # `warnings` deprecation, which real records after them) and deduped by
    # msg against what is already there, since a plugin that reproduces its
    # own import deprecation (sysctl) must keep exactly one entry: real
    # answers each imported name once per run. Only the release line that
    # still carries those imports gets them (ModuleUtilsDeprecations' own
    # 2.1.x-vs-2.2.x gate, fed by resolved_collection_version).
    private def attach_module_utils_import_deprecations(result : PluginResult,
                                                        result_entries : Bool = true) : PluginResult
      # The module a table entry is keyed by is the one this binary
      # implements: the executor's own `_module_name` (the task's spelling)
      # when it is there, else the plugin binary's file name - every plugin
      # binary is a copy of the fat one, so its program name IS the module.
      module_name = @params["_module_name"]? || File.basename(PROGRAM_NAME)
      symbols = ModuleUtilsDeprecations.text_import_deprecation_symbols(module_name, resolved_collection_version)
      return result if symbols.empty?

      texts = ModuleUtilsDeprecations.text_import_deprecation_texts(symbols)
      entries = ModuleUtilsDeprecations.text_import_deprecation_result_entries(symbols)
      if result_entries
        existing_entries = result.extra["deprecations"]?.try(&.as_a?) || [] of JSON::Any
        fresh_entries = entries.reject do |entry|
          existing_entries.any? { |present| present["msg"]?.try(&.as_s?) == entry["msg"].as_s }
        end
        unless fresh_entries.empty?
          result.extra["deprecations"] = JSON::Any.new(fresh_entries + existing_entries.to_a)
        end
      end

      existing_texts = result.extra["_ansible_core_deprecations"]?.try(&.as_a?) || [] of JSON::Any
      fresh_texts = texts.reject do |text|
        existing_texts.any? { |present| present.as_s? == text }
      end
      unless fresh_texts.empty?
        result.extra["_ansible_core_deprecations"] = JSON::Any.new(
          fresh_texts.map { |text| JSON::Any.new(text) } + existing_texts.to_a)
      end
      result
    end

    # Run the plugin and output JSON result. STDOUT carries only that result;
    # any library puts/logs made by the module body go to STDERR instead.
    def run : Nil
      PluginStdio.configure_log
      result = PluginStdio.with_stdout_on_stderr { run_and_capture }
      puts result
    end

    # Emulates the basic.py AnsibleModule init every real module runs before
    # its own code (2.21.6): _set_cwd checks os.access(os.getcwd(), F_OK|R_OK)
    # and, when the process cwd is not accessible to the process user (the
    # module ran under `become` via sudo from the connecting user's login dir,
    # e.g. /root mode 700 while the module itself runs as the become user),
    # walks [tmpdir, $HOME, tempfile.gettempdir()] and chdir()s into the first
    # one it can read. tmpdir is the property that expands remote_tmp - the
    # ansible_remote_tmp var if the task set one, else the DEFAULT_REMOTE_TMP
    # default ~/.ansible/tmp - through os.path.expandvars+expanduser against
    # the process HOME (under sudo that is the become user's home), creates it
    # with os.makedirs(mode=0o700) and self.warn()s the text below when it did
    # not exist, then mkdtemps the `ansible-moduletmp-<time>-<rand>` dir it
    # hands _set_cwd. The warning rides the module result's `warnings` list
    # (init precedes any fail_json, so it rides failure exits too) and prints
    # as a [WARNING] line on stderr - which lands after the PLAY RECAP in the
    # role-tester's stdout+stderr capture. Cold-run only: the directory
    # persists, so warm runs find it and stay silent.
    #
    # The move itself is not cosmetic: every process a module spawns inherits
    # the module's cwd, which is why `podman system migrate` under
    # become_user: podman failed with rc 125 "cannot find UID/GID for user
    # podman" (podman's rootless reexec saves its cwd before the userns and
    # must chdir() back after setresuid, and /root is unreadable to the become
    # user) where real succeeds from the become user's own tmpdir (issue
    # #2940), and why a relative `command: creates:` marker resolved against a
    # directory real never runs in.
    #
    # Found via HUIT-AcademicTechnology-Ops.ansible-role-splunk-universal-
    # forwarder (issue #251, the warning branch alone) and
    # philnewm.podman_rootless_user (issue #2940, the chdir).
    private def module_init_cwd_fallback : String?
      return nil if module_cwd_accessible?

      resolve_remote_tmp
      chdir_to_module_tmpdir
      return @remote_tmp_failure_warning if @remote_tmp_failure_warning
      return nil unless @remote_tmp_created && (basedir = @remote_tmp_basedir)

      "Module remote_tmp #{basedir} did not exist and was created with a mode of 0700, this may cause issues when running as another user. To avoid this, create the remote_tmp dir with the correct permissions manually"
    end

    # The cwd this plugin process inherited, remembered before any fallback
    # moves it: _set_cwd judges the cwd the module's own fresh process got,
    # but one long-lived daemon (plugin_daemon.cr) serves many module runs
    # from a single process, so re-reading Dir.current after the first
    # fallback would let every later request judge the previous run's module
    # tmpdir instead of the inaccessible cwd it inherited.
    @@inherited_cwd : String?
    @@inherited_cwd_known = false

    private def module_cwd_accessible? : Bool
      unless @@inherited_cwd_known
        @@inherited_cwd = Dir.current
        @@inherited_cwd_known = true
      end
      cwd = @@inherited_cwd
      return false unless cwd
      File.exists?(cwd) && File::Info.readable?(cwd)
    rescue IO::Error | File::Error
      false
    end

    @module_tmpdir : String?
    @module_tmpdir_attempted = false

    # tempfile.mkdtemp(prefix="ansible-moduletmp-<time>-", dir=basedir): the
    # per-run directory basic.py's tmpdir property hands _set_cwd, named with
    # tempfile's 8 random chars, created 0700 under remote_tmp when that
    # resolved and under the system temp dir otherwise (a remote_tmp that
    # could not be created leaves basedir None).
    private def module_tmpdir : String?
      return @module_tmpdir if @module_tmpdir_attempted

      @module_tmpdir_attempted = true
      basedir = @remote_tmp_basedir || Dir.tempdir
      chars = "abcdefghijklmnopqrstuvwxyz0123456789_"
      10.times do
        suffix = String.build(8) { |builder| 8.times { builder << chars[Random.rand(chars.size)] } }
        candidate = File.join(basedir, "ansible-moduletmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{suffix}")
        begin
          Dir.mkdir(candidate, 0o700)
        rescue File::Error
          next
        end
        @module_tmpdir = candidate
        break
      end
      @module_tmpdir
    end

    private def chdir_to_module_tmpdir : Nil
      [module_tmpdir, expand_dollar_vars("$HOME"), Dir.tempdir].each do |dir|
        next if dir.nil? || dir.empty?
        next unless File.exists?(dir) && File::Info.readable?(dir)

        begin
          Dir.cd(dir)
          return
        rescue IO::Error | File::Error
          next
        end
      end
    end

    # basic.py registers shutil.rmtree on the tmpdir it created (atexit,
    # unless keep_remote_files), so the directory it moved into never outlives
    # the module run. rmtree-shaped because a module body may have written
    # into its own cwd by then, and the process leaves the doomed directory
    # first: real's process exits right after its atexit rmtree, but one
    # daemon process serves the next module run, and getcwd() on a deleted
    # directory raises.
    private def remove_module_tmpdir : Nil
      dir = @module_tmpdir
      @module_tmpdir = nil
      return unless dir

      begin
        Dir.cd(Dir.tempdir)
      rescue IO::Error | File::Error
        nil
      end
      FileUtils.rm_rf(dir)
    rescue IO::Error | File::Error
      nil
    end

    @remote_tmp_basedir : String?
    @remote_tmp_failure_warning : String?
    @remote_tmp_created = false
    @remote_tmp_resolved = false

    # basic.py's tmpdir property resolves remote_tmp once per module run
    # and memoizes the result: _set_cwd reaches for the property before
    # the plugin body, and a plugin that stages a file (get_url asks for
    # module.tmpdir) reaches for the same property later. Real warns at
    # most once per run, so the creation attempt and its warning happen
    # once here too.
    private def resolve_remote_tmp : Nil
      return if @remote_tmp_resolved
      @remote_tmp_resolved = true

      configured = @vars["ansible_remote_tmp"]?.try(&.as_s?)
      basedir = expand_tilde(expand_dollar_vars(configured && !configured.empty? ? configured : "~/.ansible/tmp"))
      return if basedir.empty?
      if File.exists?(basedir)
        @remote_tmp_basedir = basedir
        return
      end

      missing = remote_tmp_missing_dirs(basedir)
      begin
        missing.reverse_each { |dir| Dir.mkdir(dir, dir == basedir ? 0o700 : 0o777) }
      rescue ex : File::Error
        @remote_tmp_failure_warning = remote_tmp_create_failure_warning(basedir, ex)
        return
      end
      @remote_tmp_basedir = basedir
      @remote_tmp_created = true
    end

    # The remote_tmp basic.py's tmpdir property resolved, or nil when it
    # could not be created (the property then falls back to the system
    # temp dir). Plugins staging files under module.tmpdir stage under
    # this directory too, so a become_user whose home is uncreatable
    # falls back exactly like real instead of crashing (issue #1353).
    protected def module_remote_tmp : String?
      resolve_remote_tmp
      @remote_tmp_basedir
    end

    # Python's os.makedirs(path, mode=0o700) applies the mode only to the
    # leaf mkdir; every intermediate component gets the default 0o777 &
    # ~umask. Walk the missing prefixes so an existing parent keeps its
    # mode, and the caller can mode the intermediates separately.
    private def remote_tmp_missing_dirs(basedir : String) : Array(String)
      missing = [] of String
      walk = basedir
      until walk == "/" || walk == "." || File.exists?(walk)
        missing << walk
        walk = File.dirname(walk)
      end
      missing
    end

    # A failed creation takes real's error_as_warning fallback: the OSError
    # rides the warning (basic.py's tmpdir property keeps going with the
    # system tmp), which on the observed become_user host (/home/prometheus
    # uncreatable, issue #629) prints the compact module-stderr line plus
    # the expanded msg + "<<< caused by >>>" exception block.
    private def remote_tmp_create_failure_warning(basedir : String, ex : File::Error) : String
      errno = ex.os_error
      strerror = errno.try(&.message) || "Unknown error"
      cause = "[Errno #{errno.try(&.value)}] #{strerror}: '#{ex.file}'"
      msg = "Unable to use '#{basedir}' as temporary directory, falling back to system default"
      "#{msg}: #{cause}\n\n#{msg}.\n\n<<< caused by >>>\n\n#{cause}"
    end

    # os.path.expandvars: $name and ${name} expand from the process
    # environment; an undefined name is left verbatim (no error).
    protected def expand_dollar_vars(path : String) : String
      String.build do |expanded|
        pos = 0
        path.scan(/\$(\{(\w+)\}|(\w+))/) do |match|
          expanded << path[pos...match.begin(0)]
          name = match[2]? || match[3]?
          expanded << ((name && ENV[name]?) || match[0])
          pos = match.end(0)
        end
        expanded << path[pos..]
      end
    end

    # Merges a module-init warning into a finished result's `warnings` list.
    # Ours goes FIRST: module init runs before the plugin's own code, so
    # Ansible's collected warnings list has the init warning ahead of any
    # the plugin body accumulated (e.g. apt_lock_retry's retry warnings).
    private def attach_remote_tmp_warning(result : PluginResult, warning_text : String?) : PluginResult
      return result unless warning_text

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = existing.map { |entry| entry.as_s? || entry.to_s }
      texts.unshift(warning_text) unless texts.includes?(warning_text)
      result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
      result
    end

    # Runs the plugin under the task environment overlay and module-tmpdir
    # cleanup and returns the JSON result as a String instead of printing
    # it - the piece #run itself needs, and also what the persistent daemon
    # dispatch (see plugin_daemon.cr) needs: a daemon serves many requests
    # over one long-lived process, so it can never rely on #run's "print to
    # the real STDOUT" behavior - each response has to be framed and written
    # by the daemon loop itself, not by the plugin. #run stays a thin
    # configure-log/stdio wrapper around this, so every existing one-shot
    # call site (each plugin's own driver trailer) is unaffected.
    def run_and_capture : String
      with_task_environment_overlay(
        ->(ex : ArgumentError) { finalized_environment_overlay_failure_json(ex) }) do
        run_and_capture_inner
      end
    ensure
      remove_module_tmpdir
    end

    # The overlay failure shape for ordinary plugins: finalize_result so
    # module-utils import deprecations still ride along, plus the
    # module-init warning/fallback the module would have emitted.
    private def finalized_environment_overlay_failure_json(ex : ArgumentError) : String
      remote_tmp_warning = module_init_cwd_fallback
      finalize_result(attach_remote_tmp_warning(
        PluginResult.new(changed: false, failed: true,
          msg: ex.message || "Invalid environment variable name"),
        remote_tmp_warning)).to_json
    end

    private def run_and_capture_inner : String
      # The sentinel wire rewrite: X509CertInfo.json_int marks integers
      # too wide for Int64 as BIGINT_SENTINEL_PREFIX-marked strings, and
      # the serialized result carries them as quoted strings. Rewriting
      # each marked string to its bare digits here makes the wire bytes
      # exactly what the real module prints (a Python int is unquoted
      # JSON) for every transport at once - one-shot local, one-shot
      # ssh, the batch script, and both daemons - while the controller's
      # bigint-aware parse (Krikri::BigJson) recognizes the digits and
      # restores the marker inside the engine's JSON::Any world. The
      # private-use control character keeps a real string holding this
      # text effectively impossible, so the rewrite cannot touch
      # anything but the marked values.
      #
      # A `msg`/`native_msg`/diff string can carry the same non-UTF-8 bytes
      # the kwargs branch twin-encodes and never passes through that JSON
      # round trip; the controller's parse would mangle them into U+FFFD
      # instead, so twin-encode the finished wire text itself too (valid
      # text is untouched - issue #1811).
      # Deliberately NOT wire_json: a marker key in this result is a
      # controller-side action plugin's own Python dict (set_fact's fact
      # value), which real ansible keeps typed; the display/filter
      # renderers decode it, so stringifying it here would lose the type.
      # Plugin-emitted wide ints now carry PLUGIN_BIGINT_SENTINEL_PREFIX,
      # which the controller's BigJson parse translates to the wire bigint
      # sentinel; unquoting arbitrary single-U+E000 text here would rewrite
      # a module's literal "\uE000bigint:123" string (issue #3622).
      json = run_and_capture_result
      json.valid_encoding? ? json : Krikri::SurrogateEscape.decode(json.to_slice)
    end

    # Wraps a rescued failure in the module-init warning and deprecation
    # footer every fail_json exit takes.
    private def rescued_failure_json(msg : String, remote_tmp_warning : String?, detail : String? = nil) : String
      result = if detail
                 PluginResult.new(changed: false, failed: true, msg: msg, _ansible_error_detail: detail)
               else
                 PluginResult.new(changed: false, failed: true, msg: msg)
               end
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    end

    # A present owner:/group: name lookup failure and the shared
    # apply_owner_group_mode failures all surface basic.py's own fail_json
    # shape: the lookup text is verbatim (same reasoning as file.cr's
    # dispatch_state_rescued), and when the path is known the result carries
    # the path's stat block the way fail_json(path=...) + add_path_info does,
    # while the syscall/mode failures carry the display-only
    # exception/detail text.
    private def file_attr_failure_json(ex : Exception, remote_tmp_warning : String?) : String
      case ex
      when FileAttrSyscallFailure
        file_attr_syscall_failure_json(ex, remote_tmp_warning)
      when FileAttrInvalidModeFailure
        file_attr_invalid_mode_failure_json(ex, remote_tmp_warning)
      when FileAttrModeCrash
        file_attr_mode_crash_json(ex, remote_tmp_warning)
      when OwnerLookupFailure
        owner_lookup_failure_json(ex, remote_tmp_warning)
      else
        rescued_failure_json(ex.message || "owner lookup failed", remote_tmp_warning)
      end
    end

    private def owner_lookup_failure_json(ex : OwnerLookupFailure, remote_tmp_warning : String?) : String
      if path = ex.path
        result = file_attr_lookup_failure(path, ex)
        finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
      else
        rescued_failure_json(ex.message || "owner lookup failed", remote_tmp_warning)
      end
    end

    private def file_attr_syscall_failure_json(ex : FileAttrSyscallFailure, remote_tmp_warning : String?) : String
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::FileAttrs.syscall_msg(ex.attr),
        path: ex.path
      )
      if exception = PluginHelpers::FileAttrs.syscall_exception(ex.attr, ex.path, ex.original)
        result.extra["exception"] = JSON::Any.new(exception)
      end
      add_path_info(result, ex.path)
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    end

    private def file_attr_invalid_mode_failure_json(ex : FileAttrInvalidModeFailure, remote_tmp_warning : String?) : String
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "mode must be in octal or symbolic form",
        path: ex.path
      )
      result.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{ex.clause}")
      add_path_info(result, ex.path)
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    end

    private def file_attr_mode_crash_json(ex : FileAttrModeCrash, remote_tmp_warning : String?) : String
      result = PluginResult.module_crash(ex.detail, include_detail: false)
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    end

    # Every failure exit below still runs through #finalize_result: real
    # collects the payload's deprecated module_utils imports BEFORE the
    # module body (or its argument validation) runs, so those console
    # lines and registered entries ride the fail_json result too - a
    # docker_network_info task with a bogus api_version prints the
    # `_collections_compat` warning before the version-parse error
    # (community.docker 4.7.x, issue #1340). The generic engine-crash
    # rescue at the bottom deliberately skips it, matching real's crash
    # wrapper.
    private def run_and_capture_result : String
      remote_tmp_warning = module_init_cwd_fallback
      # A plugin that stages files asks for module.tmpdir during execute,
      # so its fallback warning is collected only after the body returns.
      # Prepending the init warning afterwards keeps real's order: init
      # runs first, and the two are the same text when init already
      # resolved remote_tmp itself (deduped by the attach helper). Read
      # the recorded warning directly: resolving remote_tmp here would
      # create the directory for plugins that never ask for it.
      result = attach_remote_tmp_warning(execute, @remote_tmp_failure_warning)
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    rescue ex : BoolParamError
      # The message is already the exact user-facing failure Ansible
      # produces at module setup (parameters.py's check_type_bool wrapper,
      # live-verified against ansible-core 2.19.11) - surface it verbatim
      # instead of the generic "Plugin execution failed: " wrapper real
      # never produces, same reasoning as the OwnerLookupFailure rescue
      # below.
      rescued_failure_json(ex.message || "invalid boolean parameter", remote_tmp_warning)
    rescue ex : OwnerLookupFailure | FileAttrSyscallFailure | FileAttrInvalidModeFailure | FileAttrModeCrash
      file_attr_failure_json(ex, remote_tmp_warning)
    rescue ex : SdkImportGateError
      # The Docker SDK import gate (docker_client.cr's sdk_import_gate)
      # raises rather than returning a PluginResult so every SDK-based
      # docker plugin gets real's client-construction failure through the
      # shared DockerClient.build - the message is real's own
      # missing_required_lib wording, the detail belongs in the [ERROR]
      # block only, like the OwnerLookupFailure reasoning above.
      rescued_failure_json(ex.message || "", remote_tmp_warning, detail: ex.detail)
    rescue ex : DockerClientConfigError
      # The Docker client-construction checks (api_version parse/minimum)
      # produce real's fail_json msg with no exception argument, so the
      # result carries the bare message and the [ERROR] block stays the
      # generic "Task failed: Module failed: <msg>" chain.
      rescued_failure_json(ex.message || "", remote_tmp_warning)
    rescue ex : SpawnError
      # #704: a process that could not be spawned at all (fd exhaustion,
      # fork failure, pipe setup failure - a bad target executable stays a
      # nonzero exit, see LocalExecutor.exec's carve-out) is not a command
      # that ran and exited nonzero - remote_exec raises it here instead of
      # handing the plugin a fake exit code its branching could misread
      # (sysctl's "no live value" path reported success off a spawn
      # failure). Echo to STDERR so a full-suite shard log shows the cause
      # even when the result JSON is consumed silently.
      STDERR.puts ex.message.to_s
      rescued_failure_json(ex.message || "Failed to spawn process", remote_tmp_warning)
    rescue ex : AtomicMoveFailure
      result = PluginResult.module_crash(ex.crash_detail)
      finalize_result(attach_remote_tmp_warning(result, remote_tmp_warning)).to_json
    rescue ex : Exception
      # The engine-internal crash shape ("Plugin execution failed: ")
      # deliberately does NOT carry the init warning: real's module crash
      # wrapper rebuilds the result without the warnings collected during
      # init (see ResultDisplay#module_crash_result? for the same shape).
      error_result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "Plugin execution failed: #{ex.message}"
      )
      STDERR.puts ex.backtrace.join("\n")
      error_result.to_json
    end

    # Helper methods for remote execution
    # Supports both SSH and local connections

    # Check if this host should use local connection
    protected def local_connection? : Bool
      # The CONFIG's host is authoritative for where this plugin process
      # is actually running, so the localhost name check must win over
      # @vars: on a delegate_to: localhost task, the config's vars belong
      # to the ORIGIN host (build_vars_context injects
      # ansible_connection="ssh" for every non-local origin host), and
      # checking vars first makes the plugin's own file/remote helpers
      # SSH back to localhost:22 - connection refused on any controller
      # without sshd. (An explicit inventory localhost with
      # ansible_connection=ssh is not distinguishable here -
      # config["host"] carries only name/user/port - and stays
      # unsupported; Ansible's IMPLICIT localhost is always local, which
      # is the case this models.)
      return true if @host.name == "localhost" || @host.name == "127.0.0.1"

      # Check if ansible_connection is set to local
      if conn = @vars["ansible_connection"]?
        return conn.as_s? == "local"
      end

      false
    end

    # Get the actual hostname to connect to (checks ansible_host variable)
    protected def get_connection_host : String
      # Check for ansible_host variable (overrides inventory hostname)
      if ansible_host = @vars["ansible_host"]?
        return ansible_host.as_s
      end

      # Fall back to inventory hostname
      @host.name
    end

    # The identity file this plugin's own SSH calls dial with, resolved
    # through the same ConnectionSettings ladder every other transport
    # uses (both key spellings, then ANSIBLE_PRIVATE_KEY_FILE - issue
    # #1067) - nil (ssh's own default identity/agent resolution)
    # otherwise.
    protected def get_identity_file : String?
      effective_connection.identity_file
    end

    # The EFFECTIVE connection user/port for this plugin's own SSH
    # calls (controller-side plugins like fetch, and any plugin that
    # dials out): resolved from the wire vars first (task-level
    # ansible_user/ansible_port win), then the config's host entry -
    # which build_plugin_config fills with the task's effective
    # settings - then the plain inventory defaults.
    private def effective_connection : ConnectionSettings
      ConnectionSettings.resolve(@host, @vars)
    end

    # timeout: overrides SSHManager's own default per-call process
    # timeout (SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS, 3600s). Callers
    # that need a bounded probe set it explicitly: wait_for_connection:
    # (plugins/wait_for_connection.cr, retrying a short connection probe
    # rather than waiting the normal hour-long ceiling) and the
    # apt_key/rpm_key lock-retry wrappers (which forward their own bound).
    #
    # extra_env carries an environment overlay for THIS command only, on
    # top of the task's `environment:` - the equivalent of AnsibleModule's
    # run_command(environ_update=...). It exists for docker_image_build's
    # type=value secrets, whose env-var name is generated per run and whose
    # value must not ride the command string (issue #2597). Only module
    # plugins use it, and those run on the target with a local connection,
    # so the SSH path's `export NAME=value` restriction (a POSIX
    # identifier) never applies to these generated names.
    protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false, extra_env : Hash(String, String)? = nil, chdir : String? = nil, argv : Array(String)? = nil) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      env = task_environment
      if extra_env && !extra_env.empty?
        env = (env || {} of String => String).merge(extra_env)
      end
      if local_connection?
        # Execute locally. raise_spawn_errors: #704 - a spawn failure must
        # reach #run_and_capture_result as a raised error, not as a fake
        # exit code a plugin's own branching can misread as a real answer.
        LocalExecutor.exec(command, force_shell: force_shell, env: env, raise_spawn_errors: true, stdin: remote_child_stdin, chdir: chdir, argv: argv)
      else
        remote_command = argv ? argv_to_shell_string(argv, chdir) : with_chdir_prefix(command, chdir)
        # Execute via SSH - use ansible_host if set
        conn = effective_connection
        if env
          # No argv-free way exists to hand an environment through a plain
          # `ssh host <string>`: the string IS an argv element, on the local
          # ssh process and on the remote side's `bash -c` alike, so a
          # secret `environment:` value would be readable in any local
          # user's `ps` on both machines. `exec_script` instead feeds the
          # whole thing - export prefix plus command - as a script over
          # that invocation's own stdin (`ssh ... bash -s`), where the
          # values never appear in any argv; the exports are the same
          # single-quoted form the local path used to prefix, so the
          # values stay byte-exact.
          SSHManager.exec_script(
            get_connection_host,
            conn.user,
            with_environment_prefix(env, remote_command),
            conn.port,
            timeout: timeout || SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS,
            identity_file: get_identity_file,
            extra_args: conn.ssh_extra_options,
            raise_spawn_errors: true,
            ssh_executable: conn.ssh_executable,
            connection: conn
          )
        else
          SSHManager.exec(
            get_connection_host,
            conn.user,
            remote_command,
            conn.port,
            timeout: timeout || SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS,
            identity_file: get_identity_file,
            extra_args: conn.ssh_extra_options,
            raise_spawn_errors: true,
            ssh_executable: conn.ssh_executable,
            connection: conn
          )
        end
      end
    end

    # The SSH branch has no direct-exec transport, so an argv/chdir request
    # is rebuilt as a shell command just like the old string callers sent.
    private def argv_to_shell_string(argv : Array(String), chdir : String?) : String
      command = argv.map { |part| shell_single_quote(part) }.join(' ')
      with_chdir_prefix(command, chdir)
    end

    private def with_chdir_prefix(command : String, chdir : String?) : String
      chdir ? "cd #{shell_single_quote(chdir)} && #{command}" : command
    end

    # The stdin every child of a remotely dispatched module inherits. Real
    # runs the module under `ssh -tt`, so its process (and any subprocess
    # AnsibleModule.run_command spawns with stdin=None) holds the session's
    # pty on fd 0. The executor marks remote dispatches with
    # `__krikri_remote_tty`; local dispatches keep nil, because real's local
    # connection never asks ssh for a pty (issue #1728). Returns the
    # manufactured pty's slave end, or nil when none could be made.
    protected def remote_child_stdin : IO::FileDescriptor?
      return nil unless @params["__krikri_remote_tty"]?
      ControllingTty.slave_io
    end

    # The task's `environment:` (Ansible's per-task env-var keyword,
    # forwarded here as a JSON blob under the `_environment` param key by
    # TaskExecutor#build_plugin_config, already {{ }}-substituted) as a
    # plain Hash, or nil when the task sets none. Applied through the
    # child process's environment (LocalExecutor's `env:`, or the
    # stdin-fed export script on the SSH path) rather than a command-string
    # prefix: an `export K='V';` prefix lives in the shell's argv, where
    # any local user on the machine can read secret values with `ps` while
    # the task runs - Ansible passes the dict to the module process's
    # env and it never touches an argv.
    # One shared implementation so every plugin that shells out via
    # #remote_exec gets `environment:` support automatically rather than
    # each plugin needing its own wiring. Protected because the plugins that
    # run a CHILD PROCESS DIRECTLY instead of through #remote_exec (the
    # `validate:` command, see PluginHelpers::ValidateCommand) have to hand
    # it over as that child's own environment - real ansible puts the dict on
    # the module process, so a validator sees the task's PATH/HOME.
    protected def task_environment : Hash(String, String)?
      env = parsed_task_environment
      module_locale_fallback? ? with_usable_locale(env, force_parsable_locale?) : env
    end

    # Only command/shell: their spawned children are where a broken locale
    # becomes visible output (perl's "Setting locale failed" on stderr).
    protected def module_locale_fallback? : Bool
      false
    end

    # dnf5.py's _ensure_dnf does NOT merely repair a broken locale: it runs
    # get_best_parsable_locale and FORCES the result into LANG/LC_ALL/
    # LC_MESSAGES/LANGUAGE before anything else, so every child the dnf5
    # module spawns - the `dnf install -y python3-libdnf5` auto-install
    # included - runs under it even when the inherited locale works (issue
    # #3119's capture round on the kpg Rocky golden: real's auto-install
    # stdout formats dnf's metadata stamp in the C style while this engine's
    # child inherited the host's en_US.utf8 and formatted it differently).
    # Plugins whose real counterpart is dnf5-based override this to true.
    protected def force_parsable_locale? : Bool
      false
    end

    # AnsibleModule#_check_locale: when setlocale(LC_ALL, "") fails under the
    # module process's effective environment (LANG=en_US.UTF-8 exported by
    # ssh's SendEnv but never generated on the target), ansible picks the
    # first of C.utf8, C.UTF-8, en_US.utf8, en_US.UTF-8, C, POSIX that
    # `locale -a` lists and exports it as LANG, LC_ALL and LC_MESSAGES for
    # every child run_command spawns. A working locale is left untouched -
    # unless *force* (dnf5's unconditional get_best_parsable_locale), which
    # also exports LANGUAGE like dnf5.py's _ensure_dnf does.
    protected def with_usable_locale(task_env : Hash(String, String)?, force : Bool = false) : Hash(String, String)?
      keys = %w[LANG LC_ALL LC_CTYPE LC_MESSAGES LANGUAGE]
      saved = keys.map { |k| {k, ENV[k]?} }
      begin
        task_env.try(&.each { |k, v| ENV[k] = v if keys.includes?(k) })
        return task_env unless force || LibLocale.setlocale(LibLocale::LC_ALL, "").null?
      ensure
        # A nil saved value deletes the key (Crystal's ENV[]= with nil).
        saved.each { |k, v| ENV[k] = v }
      end

      best = "C"
      begin
        listing = IO::Memory.new
        status = Process.run("locale", ["-a"], output: listing, error: Process::Redirect::Close)
        if status.success?
          available = listing.to_s.lines.map(&.strip)
          best = ["C.utf8", "C.UTF-8", "en_US.utf8", "en_US.UTF-8", "C", "POSIX"].find { |candidate| available.includes?(candidate) } || "C"
        end
      rescue File::Error
      end

      forced = {"LANG" => best, "LC_ALL" => best, "LC_MESSAGES" => best}
      forced["LANGUAGE"] = best if force
      (task_env || {} of String => String).merge(forced)
    end

    # Builds the stdin-fed script for the SSH path: `export K='V'; ...`
    # followed by *command*, exactly the string the old command-line prefix
    # produced - but fed to `bash -s` over the SSH process's stdin instead
    # of riding in an argv element (see #remote_exec).
    private def with_environment_prefix(env : Hash(String, String), command : String) : String
      exports = env.map do |key, value|
        "export #{key}=#{shell_single_quote(value)}"
      end.join("; ")
      "#{exports}; #{command}"
    end

    # Single-quotes *str* for shell embedding - shared implementation in
    # ./shell.cr (was its own copy, drift risk for a security-relevant
    # primitive).
    private def shell_single_quote(str : String) : String
      Shell.single_quote(str)
    end

    # SECURITY: a staging temp file that will hold copy/template/
    # lineinfile-style content must never hold those bytes readable by
    # anyone the final mode keeps out. Creating the temp with a default
    # perm (0644 & ~umask) and chmod-ing only after the write briefly left
    # the bytes world-readable - the create-then-chmod window the
    # vault-decrypted staging (TaskExecutor#stage_vault_decrypted_source)
    # and AsyncJobs.write_status already avoid. Here the content goes in
    # at 0600 (owner-only under any umask) and *mode* - already narrowed
    # by #staging_temp_mode - is applied immediately after, so the bytes
    # only ever widen to exactly what the task asked for.
    #
    # That order is Ansible's own: copy.py's atomic_move writes the temp,
    # then chmods/chowns it. Settling the temp to its FINAL mode before
    # the write (the old shape here) only worked for writable modes: the
    # non-root owner of a 0440/0400/0444 temp cannot open its own file
    # for writing, so copy/template/blockinfile died "Failed to write
    # temporary file ... Permission denied" and left the empty read-only
    # .tmp behind (live-verified against ansible-core 2.21.5, which
    # creates all of them).
    private def write_staging_temp(path : String, content : String, mode : Int32) : Nil
      File.write(path, content, perm: 0o600)
      File.chmod(path, mode)
    end

    # Bytes overload for the output-encoded writes (template/lineinfile/
    # blockinfile).
    private def write_staging_temp(path : String, content : Bytes, mode : Int32) : Nil
      File.write(path, content, perm: 0o600)
      File.chmod(path, mode)
    end

    # basic.py's `stat.S_IMODE(os.lstat(path).st_mode)`, the full permission
    # word with setuid/setgid/sticky included. `File::Info#permissions.value`
    # carries only the 0o777 bits, so every comparison built on it ignores
    # those three: a converged file whose numeric mode really does set one -
    # `mode: 600` unquoted is a YAML int, and real chmods 600 DECIMAL =
    # 0o1130, sticky set - looked "different" to a check run and made an
    # identical-content template task report changed on every --check
    # (issue #1851, mjcramer.java). plugins/file.cr's own comparison grew a
    # raw-lstat helper for the same reason; this is the shared copy/template
    # counterpart.
    # The raw st_mode, file-type bits included: symbolic mode resolution needs
    # S_IFDIR to decide whether `X` applies, the way basic.py's
    # _get_octal_mode_from_symbolic_perms checks stat.S_ISDIR.
    protected def lstat_raw_mode(path : String) : Int32?
      s = uninitialized LibC::Stat
      return nil unless LibC.lstat(path, pointerof(s)) == 0
      s.st_mode.to_i32
    end

    protected def lstat_mode_bits(path : String) : Int32?
      lstat_raw_mode(path).try(&.&(0o7777))
    end

    # basic.py's `stat.S_IMODE(os.stat(path).st_mode)` - os.stat follows a
    # symlink, which is what keep_dest_attrs needs for a symlink dest (#3967).
    protected def stat_mode_bits(path : String) : Int32?
      s = uninitialized LibC::Stat
      return nil unless LibC.stat(path, pointerof(s)) == 0
      s.st_mode.to_i32 & 0o7777
    end

    # basic.py's '0%03o' permission mode rendering (see #add_path_info's
    # comment for why it is not the stat module's "%04o").
    private def file_mode_string(bits : Int32) : String
      "0#{bits.to_s(8).rjust(3, '0')}"
    end

    # The mode a staging temp should be settled at once its content lands:
    # the task's own numeric `mode:` (the authoritative final
    # mode - re-applying it post-write is a no-op, so final-state
    # behavior is unchanged), or when no numeric mode is given, the
    # existing dest's own mode when one is being overwritten (the
    # rename carries the temp's mode across, and Ansible's
    # atomic_move preserves an existing dest's mode), or *new_file_base*
    # & ~umask for a not-yet-existing dest (copy's atomic_move gives a
    # new dest 0666 & ~umask; the File.write-defaulted staging paths
    # give 0644 & ~umask). A symbolic `mode:` can't be resolved to
    # absolute bits here and is left to the post-write chmod - which is
    # narrow-then-widen, never the reverse. *preserve_dest_mode* is
    # false for staging paths where the temp never inherits the dest's
    # mode today (the validate: staging under ~/.ansible/tmp that is mv'd in as a new
    # inode, and temps that are deleted after use). *apply_task_mode*
    # is false for the module whose real counterpart does NOT pre-apply
    # the task's numeric mode: at creation time - Ansible's
    # set_fs_attributes_if_different must see the 0666 & ~umask (or
    # preserved) creation mode and report the drift itself
    # (lineinfile's "line added and ownership, perms or SE linux
    # context changed" msg suffix depends on that post-write drift
    # being real; live-verified vs 2.19.11). *src_mode* is copy's
    # remote_src staging, where the real module mkstemps a temp and
    # shutil.copystat()s the SOURCE over it, so the overwrite takes the
    # source file's mode instead of the dest's (issue #2051).
    private def staging_temp_mode(dest : String, new_file_base : Int32, preserve_dest_mode : Bool = true, apply_task_mode : Bool = true, src_mode : Int32? = nil) : Int32
      if apply_task_mode && (raw_mode = @params["mode"]?.presence) && (numeric = PluginHelpers::FileAttrs.parse_mode(raw_mode))
        return numeric
      end

      dest_mode = begin
        # shutil.copystat preserves the full st_mode, special bits included,
        # so an overwrite keeps e.g. a 4755 dest at 4755; Crystal's
        # File::Info#permissions only carries the 0o777 bits.
        if preserve_dest_mode && !File.symlink?(dest)
          lstat_mode_bits(dest)
        end
      rescue File::Error
        # Stat itself failed (broken dest?) - fall through to the
        # not-yet-existing default, matching the old stat-preservation
        # blocks' "proceed without preservation" on stat errors.
        nil
      end

      dest_mode || src_mode || (new_file_base & ~creation_umask)
    end

    # Reads the process umask. POSIX has no read-only umask call, so
    # this does the classic set-read-restore dance around a maximally
    # restrictive value - the same dance Ansible's atomic_move does
    # and this repo's own spec helpers use; the window where a
    # concurrent creator would inherit the temporary mask is two
    # adjacent syscalls, and plugin module code is single-threaded.
    protected def creation_umask : Int32
      umask = LibC.umask(0o077)
      LibC.umask(umask)
      umask.to_i32
    end

    # basic.py's keep_dest_attrs block (its default True): when dest
    # exists, dest's owner/group and FULL st_mode go onto src BEFORE
    # the rename, so the moved file keeps them on both the optimistic
    # and the fallback path. The mode comes from raw st_mode bits -
    # File::Info#permissions carries only the 0o777 bits and would
    # drop a 4755 dest's setuid bit (issue #3792) - and chown precedes
    # chmod the way basic.py orders chown/copystat, because Linux
    # clears the setuid/setgid bits of a group/other-executable file
    # on ANY chown, even a no-op one. basic.py stats dest with os.stat
    # and copystat, both of which FOLLOW symlinks, so a symlink dest
    # carries its TARGET's owner/group and mode onto src even though
    # the final rename replaces the link itself (#3791, #3967) - lstat
    # here would copy the link's own 0777. A dangling symlink makes
    # os.path.exists false and is skipped, as basic.py does.
    private def keep_dest_attrs(src : String, dest : String) : Nil
      return unless File.exists?(dest)
      begin
        dest_info = File.info(dest)
        File.chown(src, uid: dest_info.owner_id.to_i64, gid: dest_info.group_id.to_i64)
        if mode_bits = stat_mode_bits(dest)
          File.chmod(src, mode_bits)
        end
      rescue ex : File::Error
        # basic.py swallows EPERM here (a non-root chown onto a dest
        # owned by someone else) and lets anything else propagate.
        raise ex unless ex.os_error.try(&.value) == Errno::EPERM.value
      end
    end

    # basic.py's creating block after a new destination's rename: a temp
    # staged outside the destination directory (validate: under
    # Dir.tempdir or remote_tmp, a remote_tmp move) carries the staging
    # directory's kernel-assigned group across the inode move, so the
    # destination must take the destination directory's gid when that
    # directory is setgid, else the process egid. Non-root chown failures
    # are swallowed like basic.py's bare `except OSError: pass`.
    protected def apply_creating_dest_group(dest : String) : Nil
      dir_stat = uninitialized LibC::Stat
      return unless LibC.stat(File.dirname(dest), pointerof(dir_stat)) == 0
      gid = (dir_stat.st_mode & 0o2000) != 0 ? dir_stat.st_gid : LibC.getegid
      begin
        File.chown(dest, uid: LibC.geteuid.to_i, gid: gid.to_i, follow_symlinks: true)
      rescue File::Error
      end
    end

    # atomic_move's fallback errnos (module_utils/basic.py): an EXDEV
    # rename across mounts, plus the EPERM/EACCES/ETXTBSY/EBUSY ladder
    # basic.py retries through the same sibling-stage path.
    private ATOMIC_MOVE_FALLBACK_ERRNOS = [
      Errno::EPERM.value, Errno::EXDEV.value, Errno::EACCES.value,
      Errno::ETXTBSY.value, Errno::EBUSY.value,
    ]

    # Atomic move with the cross-device fallback Ansible's
    # AnsibleModule.atomic_move provides: try rename(2) first, and on
    # a workaround errno stage the bytes into a temp file NEXT TO dest,
    # then rename that temp onto dest. Staging beside dest is what
    # basic.py's tempfile.mkstemp(dir=dirname(dest)) + os.rename ladder
    # does and is not cosmetic: the final rename replaces dest itself,
    # so a symlink dest becomes a regular file instead of the copy
    # following the link and overwriting its target (issue #3791), and
    # a mid-copy failure or ENOSPC never truncates an existing dest.
    # A final rename that STILL fails dies on basic.py's own wording -
    # "Unable to make <src!r> into to <dest!r>, failed final rename from
    # <stage!r>." (issue #3793: openssh_keypair regenerating over a
    # foreign-uid dest in a sticky dir got the raw rename errno there
    # instead) - with the rename's OSError chained as the cause, the
    # way the Python `raise ... from ex` does. Every OSError escaping the
    # inner copy/chmod ladder wraps as basic.py's "Failed to replace
    # <dest!r> with <src!r>." with the OSError chained (issue #3994).
    protected def atomic_move(src : String, dest : String) : Nil
      creating = !File.exists?(dest)
      keep_dest_attrs(src, dest)

      begin
        File.rename(src, dest)
        apply_creating_dest_group(dest) if creating
        return
      rescue ex : File::Error
        errno = ex.os_error.try(&.value)
        raise ex unless errno
        unless ATOMIC_MOVE_FALLBACK_ERRNOS.includes?(errno)
          outer = "Could not replace #{PythonRepr.string(dest)} with #{PythonRepr.string(src)}."
          raise AtomicMoveCrash.new(outer,
            "#{outer.rstrip(". ")}: #{atomic_move_rename_error_text(ex, src, dest)}")
        end
      end

      atomic_move_through_stage(src, dest)
      apply_creating_dest_group(dest) if creating
    end

    # atomic_move's sibling-stage ladder, split out so the entry point
    # stays under ameba's complexity ceiling.
    private def atomic_move_through_stage(src : String, dest : String) : Nil
      stage_file = create_atomic_move_stage(dest)
      stage = stage_file.path
      begin
        atomic_move_inner_failure(nil, src, dest) { stage_file.close }
        src_info = atomic_move_inner_failure(src, src, dest) do
          File.info(src, follow_symlinks: false)
        end
        atomic_move_inner_failure(src, src, dest) do
          in_file = File.open(src, "r")
          begin
            atomic_move_inner_failure(stage, src, dest) do
              out_file = File.open(stage, "wb")
              begin
                atomic_move_inner_failure(nil, src, dest) { IO.copy(in_file, out_file) }
              ensure
                atomic_move_inner_failure(nil, src, dest) { out_file.close }
              end
            end
          ensure
            atomic_move_inner_failure(nil, src, dest) { in_file.close }
          end
        end
        # The stage carries src's owner and FULL mode - the kept-dest
        # bits keep_dest_attrs applied included (issue #3792); chown
        # first, because a chown after the chmod would clear the
        # setuid bit again.
        begin
          File.chown(stage, uid: src_info.owner_id.to_i64, gid: src_info.group_id.to_i64)
        rescue File::Error
          # Best-effort, matching the copy plugin's own chown stance:
          # non-root can't chown; the copy still lands correct-mode.
        end
        atomic_move_inner_failure(stage, src, dest) do
          File.chmod(stage, lstat_mode_bits(src) || src_info.permissions.value.to_i)
        end
        begin
          File.rename(stage, dest)
        rescue ex : File::Error
          raise AtomicMoveError.new(
            "Unable to make #{PythonRepr.string(src)} into to #{PythonRepr.string(dest)}, failed final rename from #{PythonRepr.string(stage)}.",
            atomic_move_rename_error_text(ex, stage, dest)
          )
        end
        atomic_move_inner_failure(src, src, dest) { File.delete(src) }
      rescue ex : AtomicMoveError
        File.delete(stage) if File.exists?(stage)
        raise ex
      rescue ex : IO::Error
        File.delete(stage) if File.exists?(stage)
        raise AtomicMoveError.new(
          "Failed to replace #{PythonRepr.string(dest)} with #{PythonRepr.string(src)}.",
          atomic_move_inner_error_text(ex, stage)
        )
      rescue ex
        File.delete(stage) if File.exists?(stage)
        raise ex
      end
    end

    # basic.py's inner-ladder `except (shutil.Error, OSError)` wraps any
    # error escaping the copy/chmod steps in `Failed to replace {dest!r}
    # with {src!r}.` chained to the OSError. Python's str(OSError) carries
    # a bytes filename only when the failing syscall got one (open/stat/
    # chmod); a buffered IO.copy/flush failure such as ENOSPC has filename
    # None, so its text stops at the strerror.
    private def atomic_move_inner_failure(path : String?, src : String, dest : String, &)
      yield
    rescue ex : IO::Error
      raise AtomicMoveError.new(
        "Failed to replace #{PythonRepr.string(dest)} with #{PythonRepr.string(src)}.",
        atomic_move_inner_error_text(ex, path))
    end

    private def atomic_move_inner_error_text(ex : IO::Error, path : String?) : String
      errno = ex.os_error.try(&.value)
      return ex.message || "OSError" unless errno
      strerror = ex.os_error.try(&.message) || "Unknown error"
      base = "[Errno #{errno}] #{strerror}"
      path ? "#{base}: #{python_bytes_repr(path)}" : base
    end

    # basic.py raises the destination-directory wording when its
    # tempfile.mkstemp(dir=dirname(dest)) fails (e.g. unwritable dir):
    # a raw Crystal File error would otherwise escape with the wrong
    # message (issue #3963).
    private def create_atomic_move_stage(dest : String) : File
      File.tempfile(".ansible_tmp", File.basename(dest), dir: File.dirname(dest))
    rescue ex : File::Error
      stage_path = ex.file || File.dirname(dest)
      raise AtomicMoveError.new(
        "The destination directory #{PythonRepr.string(File.dirname(dest))} is not writable by the current user.",
        PluginHelpers::FileAttrs.os_error_text(ex, stage_path)
      )
    end

    # Python's str(OSError) for os.rename(from, to): both filenames ride as
    # bytes reprs, joined by " -> ".
    private def atomic_move_rename_error_text(ex : File::Error, from : String, to : String) : String
      errno = ex.os_error.try(&.value)
      base = if errno
               "[Errno #{errno}] #{ex.os_error.try(&.message) || "Unknown error"}"
             else
               ex.message || "OSError"
             end
      "#{base}: #{python_bytes_repr(from)} -> #{python_bytes_repr(to)}"
    end

    protected def remote_upload(local_path : String, remote_path : String) : Nil
      if local_connection?
        FileUtils.cp(local_path, remote_path)
      else
        SSHManager.upload(
          get_connection_host,
          effective_connection.user,
          local_path,
          remote_path,
          effective_connection.port,
          identity_file: get_identity_file,
          extra_args: effective_connection.ssh_extra_options,
          ssh_executable: effective_connection.ssh_executable,
          connection: effective_connection
        )
      end
    end

    protected def remote_download(remote_path : String, local_path : String) : Nil
      if local_connection?
        FileUtils.cp(remote_path, local_path)
      else
        SSHManager.download(
          get_connection_host,
          effective_connection.user,
          remote_path,
          local_path,
          effective_connection.port,
          identity_file: get_identity_file,
          extra_args: effective_connection.ssh_extra_options,
          ssh_executable: effective_connection.ssh_executable,
          connection: effective_connection
        )
      end
    end

    protected def remote_file_exists?(path : String) : Bool
      if local_connection?
        LocalExecutor.file_exists?(path)
      else
        # Ansible's ActionBase._remote_file_exists polls ShellModule.exists,
        # which is `test -e` (any existing path, not just a regular file),
        # matching LocalExecutor.file_exists? on the local branch.
        result = remote_exec("test -e #{shell_single_quote(path)}")
        result[:exit_code] == 0
      end
    end

    protected def remote_dir_exists?(path : String) : Bool
      if local_connection?
        LocalExecutor.dir_exists?(path)
      else
        result = remote_exec("test -d #{shell_single_quote(path)}")
        result[:exit_code] == 0
      end
    end

    # A native stat()/lstat() syscall (no `stat`/`md5sum`/etc. subprocess
    # spawn) - always operates directly on this process's own filesystem,
    # not through remote_exec's local/SSH split: PluginManager already
    # uploads and executes this same compiled plugin binary directly on
    # the remote host for non-local connections (see
    # execute_remote_plugin), so "the filesystem this process can see" IS
    # the target host's filesystem either way. Returns nil if the path
    # doesn't exist (or isn't statable for some other reason - permission
    # denied, a dangling symlink with follow: true, etc.).
    protected def native_stat(path : String, follow : Bool) : Hash(String, JSON::Any)?
      stat_or_errno = native_stat_ex(path, follow)
      stat_or_errno.is_a?(Hash(String, JSON::Any)) ? stat_or_errno : nil
    end

    # The errno-bearing variant: Ansible's stat module only treats
    # ENOENT as "exists: false" and hard-fails on every other OSError
    # with strerror as the message (stat.py, all active branches) - a
    # stat whose parent is a file (ENOTDIR) or an unreadable ancestor
    # (EACCES) is a failed task, not a silent exists: false. Callers
    # that reproduce the Ansible module's error surface use this and map
    # non-ENOENT errnos to failure themselves.
    protected def native_stat_ex(path : String, follow : Bool) : Hash(String, JSON::Any)? | Errno
      stat = uninitialized LibC::Stat
      result = follow ? LibC.stat(path, pointerof(stat)) : LibC.lstat(path, pointerof(stat))
      return Errno.value if result != 0

      # An orphaned uid/gid (no /etc/passwd|group or NSS entry, see
      # nss_entry) resolves to an EMPTY string in Ansible's stat/find
      # results - the "unowned files" idiom (`item.pw_name | length == 0`)
      # depends on this exact convention. (add_path_info's owner/group
      # echo uses the numeric fallback instead - see there.)
      pw_name = System::User.find_by?(id: stat.st_uid.to_s).try(&.username) || nss_user_name(stat.st_uid.to_s) || ""
      gr_name = System::Group.find_by?(id: stat.st_gid.to_s).try(&.name) || nss_group_name(stat.st_gid.to_s) || ""

      flags : Int64? = nil
      generation : Int64? = nil
      {% if flag?(:darwin) %}
        flags = stat.st_flags.to_i64
        generation = stat.st_gen.to_i64
      {% end %}

      PluginHelpers::StatFields.build(
        path,
        mode: stat.st_mode.to_i32,
        size: stat.st_size.to_i64,
        uid: stat.st_uid.to_i64,
        gid: stat.st_gid.to_i64,
        pw_name: pw_name,
        gr_name: gr_name,
        atime: Krikri.stat_atime_f(stat),
        mtime: Krikri.stat_mtime_f(stat),
        ctime: Krikri.stat_ctime_f(stat),
        inode: stat.st_ino.to_i64,
        dev: stat.st_dev.to_i64,
        nlink: stat.st_nlink.to_i64,
        block_size: stat.st_blksize.to_i64,
        blocks: stat.st_blocks.to_i64,
        device_type: stat.st_rdev.to_i64,
        flags: flags,
        generation: generation,
      )
    end

    # Hash names basic.py's AVAILABLE_HASH_ALGORITHMS carries on a
    # stock CPython: hashlib.algorithms_guaranteed, the same fourteen
    # whose entries the dict in basic.py is built from (every one
    # constructs on this host too). The ORDER only matters for the
    # failure message below, which joins this list - real joins its
    # dict, whose order is Python's per-process set order, so two
    # real runs already disagree with each other there (the
    # divergence corpus normalizes it, like the boolean enumeration).
    #
    # shake_128/shake_256 are in real's dict too but have no
    # length-free hexdigest, so basic.py accepts the name and dies
    # later at `.hexdigest()` with a TypeError ("hexdigest() missing
    # required argument 'length' (pos 1)") - an uncaught module crash,
    # not this fail_json. SHAKE_HEXDIGEST_ERROR is that crash's
    # wording, raised at the same two points.
    HASH_ALGORITHMS = %w[
      blake2b blake2s md5 sha1 sha224 sha256 sha384
      sha3_224 sha3_256 sha3_384 sha3_512 sha512 shake_128 shake_256
    ]

    # The OpenSSL EVP spelling of each digestible name above (shake_*
    # has none - OpenSSL cannot finalize it without an output length,
    # matching hashlib's length-required hexdigest).
    HASH_OPENSSL_NAMES = {
      "md5"      => "MD5",
      "sha1"     => "SHA1",
      "sha224"   => "SHA224",
      "sha256"   => "SHA256",
      "sha384"   => "SHA384",
      "sha512"   => "SHA512",
      "sha3_224" => "SHA3-224",
      "sha3_256" => "SHA3-256",
      "sha3_384" => "SHA3-384",
      "sha3_512" => "SHA3-512",
      "blake2s"  => "BLAKE2S256",
      "blake2b"  => "BLAKE2B512",
    }

    SHAKE_ALGORITHMS = %w[shake_128 shake_256]

    SHAKE_HEXDIGEST_ERROR = "hexdigest() missing required argument 'length' (pos 1)"

    # Native file checksum (no `md5sum`/`sha256sum` subprocess spawn) -
    # streams the file through OpenSSL's generic EVP digest API rather
    # than loading it fully into memory.
    #
    # The lookup is exact-name, like basic.py's
    # AVAILABLE_HASH_ALGORITHMS[algorithm]: hashlib does case-fold
    # (hashlib.new('SHA1') works), the dict does not, and get_url.py
    # never lowercases the name it split out of `checksum:` - so
    # "SHA1:..." fails on real and must fail here too, and an unknown
    # name never falls back to another digest (issue #2665).
    #
    # Callers pass either a literal ("sha1"/"md5" - always valid) or
    # a validated name: stat/find gate checksum_algorithm against
    # their choices list before calling, get_url passes the user's
    # name through. An unknown name raises UnknownHashAlgorithmError
    # carrying real's fail_json wording; the caller renders it in its
    # own result shape, exactly as basic.py's fail_json spreads each
    # module's own dict.
    protected def native_checksum(path : String, algorithm : String) : String
      # The map is the exact-name gate as well as the OpenSSL spelling:
      # a name with no entry is precisely the one basic.py's dict has
      # no entry for. Only the exact shake_128/shake_256 names are in
      # that dict, so any other shake_* name falls through to the
      # unknown-algorithm failure rather than the SHAKE hexdigest crash.
      raise UnknownHashAlgorithmError.new(SHAKE_HEXDIGEST_ERROR) if SHAKE_ALGORITHMS.includes?(algorithm)
      openssl_name = HASH_OPENSSL_NAMES[algorithm]? ||
                     raise UnknownHashAlgorithmError.new(unknown_hash_algorithm_message(path, algorithm))

      digest = OpenSSL::Digest.new(openssl_name)
      digest.file(path)
      digest.final.hexstring
    end

    # basic.py's digest_from_file KeyError wording, spelled once so
    # native_checksum and any future caller fail identically.
    private def unknown_hash_algorithm_message(path : String, algorithm : String) : String
      "Could not hash file '#{path}' with algorithm '#{algorithm}'. " \
      "Available algorithms: #{HASH_ALGORITHMS.join(", ")}"
    end

    # stat/find's checksum_algorithm choices check, spelled once:
    # both modules declare the same six choices and the same
    # "value of checksum_algorithm must be one of: ..., got: <name>"
    # failure (parameters.py's check_argument_types against the
    # choices list). Returns the failure message, or nil when the
    # name is one of the choices - the exact-name test is what makes
    # "SHA1" invalid there too.
    protected def checksum_algorithm_choice_error(algorithm : String) : String?
      choices = %w[md5 sha1 sha224 sha256 sha384 sha512]
      return nil if choices.includes?(algorithm)
      "value of checksum_algorithm must be one of: #{choices.join(", ")}, got: #{algorithm}"
    end

    # Ansible's AnsibleModule.add_path_info,
    # which its _return_formatted runs over EVERY module result (both
    # exit_json and fail_json): any result whose `path` (or `dest`) key
    # points at a path that STILL EXISTS at module-exit time gets the
    # file-common stat fields merged in - uid/gid/owner/group (login
    # names, falling back to the stringified numeric id exactly like
    # basic.py's pwd.getpwuid/grp.getgrgid KeyError rescue, NOT the
    # empty-string orphan convention native_stat's stat-module output
    # uses), mode ('0%03o' of the LSTAT'd permission bits - a literal
    # leading "0" in front of a >=3-digit octal, so a symlink reports
    # its own "0777" and a sticky directory its own "01777" - which is
    # NOT the stat module's "%04o" that renders that same directory as
    # "1777"; the two only diverge once a setuid/setgid/sticky bit is
    # set), state ("link"/"directory"/"hard" for a regular file with
    # nlink > 1/"file"), secontext (SELinux hosts only), and size - in
    # that insertion order, which is the order real prints wherever it
    # renders a raw dict.
    #
    # Existence is checked through the link (os.path.exists), so a
    # DANGLING symlink - unstatable through the link - gets no fields
    # at all, matching basic.py exactly.
    #
    # This is the shared protocol layer Ansible's add_file_common_args
    # machinery provides to every file-touching module (file/copy/
    # get_url/...), so a state=absent --check on an existing file reports
    # the file's PRE-removal stats with state "file" (the file still
    # exists when the module exits), while the same task for real
    # reports only state "absent" (the path is gone by exit time, so
    # this no-ops). A result for a path that doesn't exist is left
    # untouched - no fields added - also matching Ansible.
    protected def add_path_info(result : PluginResult, path : String) : Nil
      return if path.empty?
      return unless File.exists?(path)
      stat_hash = native_stat(path, follow: false)
      return unless stat_hash

      result.extra["uid"] = stat_hash["uid"]
      result.extra["gid"] = stat_hash["gid"]
      owner = stat_hash["pw_name"].as_s
      result.extra["owner"] = JSON::Any.new(owner.empty? ? stat_hash["uid"].as_i64.to_s : owner)
      group = stat_hash["gr_name"].as_s
      result.extra["group"] = JSON::Any.new(group.empty? ? stat_hash["gid"].as_i64.to_s : group)
      # native_stat's "mode" is the stat module's own "%04o" rendering;
      # re-format it as basic.py's '0%03o' (see this method's comment).
      mode_bits = stat_hash["mode"].as_s.to_i(8)
      result.extra["mode"] = JSON::Any.new(file_mode_string(mode_bits))
      result.extra["state"] = JSON::Any.new(
        if stat_hash["islnk"].as_bool
          "link"
        elsif stat_hash["isdir"].as_bool
          "directory"
        elsif stat_hash["isreg"].as_bool && stat_hash["nlink"].as_i64 > 1
          "hard"
        else
          "file"
        end
      )
      # basic.py's add_path_info appends the file's current SELinux
      # context as a ':'-joined string on an SELinux-enabled host (only
      # there - the key is absent everywhere else, which is why no
      # non-SELinux run has ever shown it). It does that BEFORE adding
      # size, and a result's key order is its dict's insertion order
      # wherever real prints a raw dict (a loop item line, to_json,
      # not the -v dump, which sorts), so secontext sits between state
      # and size - #2335's `file:` loop item line.
      if context = current_selinux_context(path)
        result.extra["secontext"] = JSON::Any.new(context.join(':'))
      end
      result.extra["size"] = stat_hash["size"]
    end

    # Expands a leading `~` or `~username` the same way Python's own
    # os.path.expanduser does - Ansible's path-type params go
    # through this before any existence check. geerlingguy.composer's
    # own `composer_home_path: '~/.composer'` default feeds straight
    # into command:'s `creates={{ composer_home_path }}/vendor/{{
    # item.name }}`; checking that literal "~/.composer/vendor/..."
    # string against the filesystem can never match (`~` is not a real
    # path component), so the task reported changed: true on every
    # single run, never converging - a real idempotency bug, not the
    # role's fault (Ansible's own AnsibleModule expands `~` for
    # every path-type arg, creates/removes/chdir included).
    protected def expand_tilde(path : String) : String
      NeedleLookup.expand_user(path)
    end

    # The registered `src` echo for a copy/template whose source the action
    # plugin staged on the target, in Ansible's shape: the copy action
    # plugin stages the rendered content as
    # `<remote_tmp>/ansible-tmp-<epoch.micro>-<pid>-<random>/.source` with
    # the dest's extension appended when it has one (action/copy.py:
    # `tmp_src = join(shell.tmpdir, '.source')` + the dest extension), and
    # the copy MODULE's result echoes that path - NOT the controller-side
    # staged source the diff's after_header names (issue #3108, kpg batch
    # 3108-a: a registered template result printed
    # `~/.ansible/tmp/ansible-local-<rnd>/tmp<rnd>/rich.j2` where real
    # printed `/root/.ansible/tmp/ansible-tmp-<...>/.source.txt`; live-
    # verified vs 2.21.6 that the extension follows Python's
    # `os.path.splitext(dest)[1]`: none for `destnoext`, `.conf` for
    # `dest.conf`, `.hidden` for `kpg3108-.hidden`). The staged path sits
    # under the shell plugin's configured remote_tmp option (issue #3749),
    # which the executor resolves from the ansible_remote_tmp var or the
    # controller's ANSIBLE_REMOTE_TMP/[defaults] remote_tmp and ships in
    # the wire vars; the default is ~/.ansible/tmp of the user the plugin
    # process runs as. The action plugin's _remote_expand_user expands a
    # leading `~` against the target user's passwd entry (not $HOME), so
    # use remote_expand_tilde here, and the target shell expands `$VAR`
    # fragments just as expand_dollar_vars does for the module's tmpdir.
    # Krikri's write flow stages wherever it needs to, but the ECHO is
    # reported in Ansible's shape.
    protected def staged_src_echo(dest : String) : String
      configured = @vars["ansible_remote_tmp"]?.try(&.as_s?)
      base = configured && !configured.empty? ? configured : "~/.ansible/tmp"
      base = expand_dollar_vars(remote_expand_tilde(base))
      random = Random.rand(100_000_000_000_000..999_999_999_999_999)
      File.join(base, "ansible-tmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{Process.pid}-#{random}", ".source#{File.extname(dest)}")
    end

    # The OTHER `~` expansion: ActionBase._remote_expand_user, which
    # ansible's action plugins run over the paths THEY gate on before
    # the module ever sees them (unarchive's dest:/creates:, copy's
    # dest, fetch's src). It resolves a bare `~` against the TARGET's
    # passwd entry of the remote/become user and deliberately ignores
    # $HOME (ShellBase.expand_user: "We just ignore $HOME"), so it
    # disagrees with #expand_tilde above whenever HOME is not that
    # user's passwd home - verified vs 2.21.6 in the #3106 matrix.
    # The module then re-expands the RAW value with os.path.expanduser
    # (#expand_tilde) for everything it does itself, so one param can
    # legitimately resolve to two different paths in one task.
    protected def remote_expand_tilde(path : String) : String
      NeedleLookup.expand_remote_user(path)
    end

    # command:/shell:'s own `creates:`/`removes:` idempotency check: Ansible
    # treats the path as a GLOB PATTERN (Python's `glob.glob(path)`, then
    # "any match"), so `File.exists?` alone never matches a `*`/`?`/`[`
    # pattern and would re-run the command on every invocation. `Dir.glob`
    # degrades to a literal existence check when *path* has no glob
    # metacharacters, so this is safe for the literal case too.
    protected def path_or_glob_exists?(path : String) : Bool
      !Dir.glob(path).empty?
    rescue File::BadPatternError
      # Python's glob treats an unmatched '[' as a literal character, where
      # Crystal's Dir.glob raises "unterminated character set" - a path that
      # carries one (a converted container, `creates: ['/tmp/x']`, issue
      # #2662) must reach Ansible's exists/does-not-exist verdict, not crash
      # the plugin process.
      File.exists?(path)
    rescue IO::Error | File::Error
      false
    end

    # Helper to check if a parameter is truthy - Ansible's own
    # BOOLEANS_TRUE (BoolConversion::TRUE_STRINGS), after boolean()'s
    # lower().strip() normalization.
    protected def true?(value : String?, default : Bool = false) : Bool
      return default unless value
      PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(value.downcase.strip)
    end

    # Helper to check if a parameter is explicitly falsy - the mirror of
    # #true? for plugins that need to distinguish "not given" from "given
    # as false" (a nil param is neither). Ansible's own BOOLEANS_FALSE
    # (BoolConversion::FALSE_STRINGS), after boolean()'s lower().strip()
    # normalization.
    protected def false?(value : String?) : Bool
      return false unless value
      PluginHelpers::BoolConversion::FALSE_STRINGS.includes?(value.downcase.strip)
    end

    # --- strict `type: bool` param validation (real check_type_bool) ---
    #
    # Shared with the controller-side action plugins through
    # PluginHelpers::StrictBoolValidation (see that module's block comment
    # for the real-Ansible semantics, wording provenance and opt-in
    # contract). A plugin opts in by overriding #bool_params (plus
    # #bool_param_aliases / #bool_params_none_default where Ansible's argspec
    # has them) and calling #validate_bool_params! where Ansible's
    # module-setup validation would sit in its own arg-check ordering.
    include PluginHelpers::StrictBoolValidation

    # Convenience wrapper: pulls the raw param wire off the plugin config
    # and runs the shared validator over it.
    protected def validate_bool_params! : Nil
      raw_params = @config["params"]?.try(&.as_h?) || return nil
      validate_bool_params_in!(raw_params)
    end

    # NSS fallback for the owner/group resolvers below, and for every
    # other name/id mapping the plugin side does through
    # System::User/System::Group.
    # Those go through libc getpwnam_r/getgrnam_r, which consult NSS only
    # when the binary is dynamically linked - a STATICALLY linked plugin
    # binary (the form krikri's Linux plugins ship in when the controller
    # runs a different OS, e.g. a macOS controller's multiarch bundle)
    # resolves through musl's own files-only backend, reading /etc/passwd
    # and /etc/group directly and never consulting NSS. An SSSD/LDAP-only
    # name then misses even though the target resolves it (issue #2461:
    # `passwd: sss files` in nsswitch.conf), while Ansible's module -
    # Python's pwd/grp modules - resolves it fine. On a libc-lookup miss,
    # ask the target's own `getent` (the same NSS walk Python makes)
    # before concluding the name doesn't exist. Miss-only, so a glibc
    # plugin binary (where the miss already means the name is genuinely
    # absent) pays one extra getent spawn per unknown name, nothing more;
    # a target without getent (or a local macOS run, where libc already
    # consulted Directory Services) just keeps the miss.
    private def nss_user_uid(name : String) : Int64?
      nss_entry("passwd", name).try { |fields| fields[2].to_i64? }
    end

    private def nss_group_gid(group : String) : Int64?
      nss_entry("group", group).try { |fields| fields[2].to_i64? }
    end

    # Reverse (id -> name) half, for the result's owner:/group: echo and
    # the already-correct compare: an id that /etc/passwd doesn't know but
    # NSS does must still resolve to its name (Python's pwd.getpwuid
    # resolves it for real), not fall back to the bare numeric id.
    private def nss_user_name(key : String) : String?
      nss_entry("passwd", key).try(&.[0])
    end

    private def nss_group_name(key : String) : String?
      nss_entry("group", key).try(&.[0])
    end

    private def nss_entry(database : String, key : String) : Array(String)?
      result = remote_exec("getent #{database} #{shell_single_quote(key)}")
      # getent exits nonzero (2) on a miss, which is the common case here.
      return nil unless result[:exit_code] == 0
      line = result[:stdout].split('\n').first?
      return nil if line.nil? || line.empty?
      fields = line.split(':')
      fields.size >= 3 ? fields : nil
    rescue SpawnError
      nil
    end

    # Owner/group name -> uid/gid for the file-common owner:/group: args,
    # shared by every plugin that applies them. Ansible's basic.py
    # treats only a None owner/group as "no change requested" - a present
    # value, INCLUDING an explicit empty string, is always looked up and
    # an unresolvable name fails the task (see OwnerLookupFailure).
    # basic.py tries int() before pwd.getpwnam/getgrnam, so every string
    # int() accepts ("05", " 7", "+7", "1_0", "-1") is a raw id and is
    # never a name lookup (and file.cr's own resolve_uid/resolve_gid does
    # the same).
    protected def resolve_owner_uid(owner : String, path : String? = nil) : Int64
      if uid = PluginHelpers::FileAttrs.python_int(owner)
        uid
      elsif user = System::User.find_by?(name: owner)
        user.id.to_i64
      elsif uid = nss_user_uid(owner)
        uid
      else
        raise OwnerLookupFailure.new(PluginHelpers::FileAttrs.lookup_msg(PluginHelpers::FileAttrs::Attr::Owner, owner), path)
      end
    end

    protected def resolve_group_gid(group : String, path : String? = nil) : Int64
      if gid = PluginHelpers::FileAttrs.python_int(group)
        gid
      elsif grp = System::Group.find_by?(name: group)
        grp.id.to_i64
      elsif gid = nss_group_gid(group)
        gid
      else
        raise OwnerLookupFailure.new(PluginHelpers::FileAttrs.lookup_msg(PluginHelpers::FileAttrs::Attr::Group, group), path)
      end
    end

    # basic.py's set_owner_if_different / set_group_if_different answer a
    # name that does not resolve with fail_json(path=..., msg='chown
    # failed: failed to look up user <name>'), and fail_json's
    # _return_formatted -> add_path_info then grafts that path's stat block
    # onto the failure - so the fatal line AND the registered result carry
    # uid/gid/owner/group/mode/state/size beside the msg (live-verified
    # against 2.21.6, issue #2546). The path comes from the caller: the
    # shared resolver has no file argument of its own, and building the
    # result here keeps `path` ahead of add_path_info's block, exactly
    # where fail_json's own kwarg put it.
    protected def file_attr_lookup_failure(path : String, ex : OwnerLookupFailure) : PluginResult
      failure = PluginResult.new(changed: false, failed: true, msg: ex.message || "owner lookup failed", path: path)
      add_path_info(failure, path)
      failure
    end

    # Ansible's load_file_common_arguments reads an explicit YAML null
    # (`owner:`) as None and skips that setter entirely, while @params
    # carries the demoted "" for it (see explicit_null_param?). Read the
    # file-common owner:/group:/mode: args through here wherever the
    # decision is "is there a value to compare/apply", so a null never
    # turns into a lookup for the empty name.
    protected def file_attr_param(key : String) : String?
      return nil if explicit_null_param?(key)
      @params[key]?
    end

    # file.py's check_owner_exists/check_group_exists, which main() runs in
    # check mode before any state handler: a name that does not resolve is
    # only WARNED about there (a role may create the user/group later in the
    # real play), and the fatal lookup failure comes separately from
    # basic.py's setters. A name and a numeric id get their own text, and an
    # explicit "" is falsy in Python so it warns nothing at all (it still
    # fails the real lookup - see resolve_owner_uid above).
    protected def unknown_owner_group_warnings : Array(String)
      warnings = [] of String
      if owner = file_attr_param("owner")
        if text = unknown_owner_warning(owner)
          warnings << text
        end
      end
      if group = file_attr_param("group")
        if text = unknown_group_warning(group)
          warnings << text
        end
      end
      warnings
    end

    protected def unknown_owner_warning(owner : String) : String?
      unknown_owner_group_warning(owner, user: true)
    end

    protected def unknown_group_warning(group : String) : String?
      unknown_owner_group_warning(group, user: false)
    end

    private def unknown_owner_group_warning(value : String, user : Bool) : String?
      return nil if value.empty?
      kind = user ? "user" : "group"
      numeric = value.matches?(/\A\d+\z/)
      id_or_name = numeric ? value.to_i64.to_s : value
      known = if user
                if numeric
                  System::User.find_by?(id: id_or_name)
                else
                  System::User.find_by?(name: value)
                end || !nss_user_name(id_or_name).nil?
              else
                if numeric
                  System::Group.find_by?(id: id_or_name)
                else
                  System::Group.find_by?(name: value)
                end || !nss_group_name(id_or_name).nil?
              end
      return nil if known
      subject = numeric ? "with #{user ? "uid" : "gid"} #{id_or_name}" : value
      "failed to look up #{kind} #{subject}. Create #{kind} up to this point in real play"
    end

    # Ansible's basic.py set_fs_attributes_if_different owner/group/mode
    # setters applied natively: lstat-compare, then os.lchown (the link
    # itself, matching basic.py even for a symlink path), and mode applied
    # only when it differs. A refused chown/chgrp fails the task the way
    # basic.py's fail_json does instead of being swallowed, and a symbolic
    # mode is resolved natively (basic.py's _symbolic_mode_to_octal) rather
    # than shelling to chmod(1) with the exit status discarded.
    protected def apply_owner_group_mode(path : String, owner : String?, group : String?, mode : String?) : Nil
      if owner
        uid = resolve_owner_uid(owner, path)
        current = File.info?(path, follow_symlinks: false)
        if current.nil? || current.owner_id.to_i64 != uid
          begin
            File.chown(path, uid: uid, gid: -1, follow_symlinks: false)
          rescue ex : File::Error
            raise FileAttrSyscallFailure.new(PluginHelpers::FileAttrs::Attr::Owner, path, ex)
          end
        end
      end

      if group
        gid = resolve_group_gid(group, path)
        current = File.info?(path, follow_symlinks: false)
        if current.nil? || current.group_id.to_i64 != gid
          begin
            File.chown(path, uid: -1, gid: gid, follow_symlinks: false)
          rescue ex : File::Error
            raise FileAttrSyscallFailure.new(PluginHelpers::FileAttrs::Attr::Group, path, ex)
          end
        end
      end

      apply_owner_group_mode_chmod(path, mode) if mode
    end

    private def apply_owner_group_mode_chmod(path : String, mode : String) : Nil
      raw_mode = lstat_raw_mode(path)
      current = raw_mode.try(&.&(0o7777))
      target = PluginHelpers::FileAttrs.parse_mode(mode) || begin
        if clause = PluginHelpers::FileAttrs.invalid_symbolic_clause(mode)
          raise FileAttrInvalidModeFailure.new(path, clause)
        end
        # basic.py keeps the raw stat.st_mode (directory type bits included)
        # for the whole symbolic-mode walk, so X still applies to a directory
        # after an earlier clause removed its execute bits.
        resolve_symbolic_mode(raw_mode || 0, mode)
      end
      return if current == target
      # basic.py's symlink branch chmods through the link only to restore the
      # underlying file's old mode; the link's own mode never changes, so
      # leave the target alone.
      return if File.symlink?(path)

      File.chmod(path, target)
    rescue ex : File::Error
      errno = ex.os_error
      return if errno == Errno::ENOENT || errno == Errno::ELOOP
      raise FileAttrModeCrash.new(PluginHelpers::FileAttrs.os_error_text(ex, path))
    end

    # Ansible's copy module's `dest.endswith(os.sep)` branch (copy.py):
    # a dest the task signaled as a directory (trailing "/") gets its
    # missing directory created with os.makedirs - default umask mode,
    # NOT the task's `mode:` - and then
    # adjust_recursive_directory_permissions applies the task's
    # owner:/group: (and `directory_mode:` when given) to every
    # directory that call created, not just the leaf. Shared by copy
    # (content-inlined-src and src paths) and template, so the
    # dest-signaled branches apply owner:/group: to the directory too.
    protected def create_missing_dest_dir(dest_dir : String, owner : String?, group : String?, directory_mode : String?) : Nil
      created = [] of String
      dir = dest_dir
      while !Dir.exists?(dir) && dir != "/" && dir != "." && !dir.empty?
        created << dir
        dir = File.dirname(dir)
      end
      Dir.mkdir_p(dest_dir)
      created.each do |new_dir|
        apply_owner_group_mode(new_dir, owner, group, directory_mode)
      end
    end

    # Generate unified diff
    protected def generate_unified_diff(before : String, after : String, before_header : String = "before", after_header : String = "after") : JSON::Any
      JSON.parse({
        "before"        => before,
        "after"         => after,
        "before_header" => before_header,
        "after_header"  => after_header,
      }.to_json)
    end

    # Ansible's ActionBase#_get_diff_data, the single-entry dict an action
    # plugin reports for a file it staged on the controller (copy's src, a
    # rendered template, assemble's assembled fragments). For an existing
    # dest the insertion order is before_header, before, after_header, after
    # (an absent dest emits just `before: ""` first; a binary/larger side
    # replaces its content keys with the matching dst_binary/src_binary/
    # dst_larger/src_larger marker). `before_header` is the dest ONLY when
    # the dest could be slurped, and a NUL byte in the dest's first 8192
    # bytes (file.py's execute_diff_peek) or a side past max_diff_size
    # replaces that side with its skip marker instead of content
    # (live-verified vs ansible-core 2.21.6). With no_log: true, the same
    # trailing assignment as _get_diff_data replaces before/after content
    # (headers stay) with "" / the "Diff output has been hidden" note.
    protected def action_plugin_diff_entry(before_content : String, after_content : String, dest : String, after_header : String) : JSON::Any
      entry = {} of String => JSON::Any
      if File.exists?(dest)
        if diff_side_binary?(before_content, diff_peek_bytes)
          entry["dst_binary"] = JSON::Any.new(1)
        elsif before_content.bytesize > max_diff_size
          entry["dst_larger"] = JSON::Any.new(max_diff_size)
        else
          entry["before_header"] = JSON::Any.new(dest)
          entry["before"] = JSON::Any.new(before_content)
        end
      else
        entry["before"] = JSON::Any.new("")
      end

      if after_content.bytesize > max_diff_size
        entry["src_larger"] = JSON::Any.new(max_diff_size)
      elsif diff_side_binary?(after_content)
        entry["src_binary"] = JSON::Any.new(1)
      else
        entry["after_header"] = JSON::Any.new(after_header)
        entry["after"] = JSON::Any.new(after_content)
      end

      # ActionBase#_get_diff_data's trailing no_log mask: only the content
      # sides are replaced (headers stay), and only when the key was present.
      if task_no_log?
        entry["before"] = JSON::Any.new("") if entry.has_key?("before")
        if entry.has_key?("after")
          entry["after"] = JSON::Any.new(" [[ Diff output has been hidden because 'no_log: true' was specified for this result ]]\n")
        end
      end

      JSON::Any.new(entry)
    end

    # MAX_FILE_SIZE_FOR_DIFF - ansible's `max_diff_size` config default
    # (base.yml) - the exact number _get_diff_data stores in the marker.
    private def max_diff_size : Int64
      104448_i64
    end

    # execute_diff_peek's guess window for the dest side; the source side
    # scans the whole content (live-verified: a NUL past 8192 bytes still
    # prints no diff for the dest but does for the source).
    private def diff_peek_bytes : Int32
      8192
    end

    # Byte-level (not char-level) because the whole point is content that
    # is not valid UTF-8; optionally limited to the head, like the peek.
    protected def diff_side_binary?(content : String, limit : Int32 = Int32::MAX) : Bool
      bytes = content.to_slice
      bytes = bytes[0, Math.min(limit, bytes.size)]
      bytes.any? { |byte| byte.zero? }
    end

    # The diff dict shape replace.py and yum_repository.py build: headers
    # FIRST (before_header, before, after_header, after), bare - the
    # callback adds "before: "/"after: " when printing (live-verified vs
    # ansible-core 2.19.11 and 2.21.6).
    protected def header_first_diff(before : String, after : String, before_header : String, after_header : String) : JSON::Any
      JSON::Any.new({
        "before_header" => JSON::Any.new(before_header),
        "before"        => JSON::Any.new(before),
        "after_header"  => JSON::Any.new(after_header),
        "after"         => JSON::Any.new(after),
      })
    end

    # lineinfile/blockinfile's wire diff: a LIST of two entries - the
    # content diff, then the file-attributes diff. Ansible's callback adds
    # the "before: "/"after: " prefixes when it prints, so the headers
    # stored in the result are the bare "<path> (content)" / "<path> (file
    # attributes)" strings (live-verified vs ansible-core 2.19.11 and
    # 2.21.6 - both put before/after BEFORE the two header keys).
    protected def file_module_diff(path : String, before : String, after : String,
                                   attributes_entry : JSON::Any? = nil) : JSON::Any
      content_entry = JSON::Any.new({
        "before"        => JSON::Any.new(before),
        "after"         => JSON::Any.new(after),
        "before_header" => JSON::Any.new("#{path} (content)"),
        "after_header"  => JSON::Any.new("#{path} (content)"),
      })
      attributes_entry ||= JSON::Any.new({
        "before_header" => JSON::Any.new("#{path} (file attributes)"),
        "after_header"  => JSON::Any.new("#{path} (file attributes)"),
      })
      JSON::Any.new([content_entry, attributes_entry])
    end

    # ------------------------------------------------------------------
    # SELinux file contexts (the file-common seuser:/serole:/setype:/
    # selevel: args).
    #
    # Ansible binds libselinux in-process; krikri shells to the
    # equivalent CLIs, so each piece below names the libselinux/Ansible
    # call it stands in for. Every entry point is a graceful no-op on a
    # host without SELinux active - the same skip Ansible's
    # set_context_if_different opens with (`if not
    # self.selinux_enabled(): return changed`).
    #
    # Live-verified against ansible-core 2.21.6 on a Rocky 9 guest
    # (SELinux enforcing, MLS-enabled policy, xfs root) and unchanged on
    # this non-SELinux host.
    # Spec seam (same as facts_gatherer): a sandbox without selinuxfs can
    # otherwise never reach the enabled branch.
    private def selinux_fs_path : String
      ENV["KRIKRI_SELINUX_FS_PATH"]? || "/sys/fs/selinux"
    end

    protected def selinux_enabled? : Bool
      # libselinux's is_selinux_enabled(): the selinuxfs mount point only
      # exists while SELinux is active in the kernel.
      Dir.exists?(selinux_fs_path)
    end

    protected def selinux_mls_enabled? : Bool
      # libselinux's is_selinux_mls_enabled(): only an MLS-enabled
      # policy's context has the 4th (level) part that selevel: addresses.
      File.read(File.join(selinux_fs_path, "mls")).strip == "1"
    rescue IO::Error | File::Error
      false
    end

    protected def secontext_param(key : String) : String?
      return nil if explicit_null_param?(key)
      @params[key]?
    end

    protected def secontext_requested? : Bool
      ["seuser", "serole", "setype", "selevel"].any? { |key| !secontext_param(key).nil? }
    end

    # libselinux's lgetfilecon_raw: `ls -Zd`'s first field (the l-prefix
    # is the same l-stat semantics - the path itself, not its target).
    # Split into at most 4 parts like Ansible's own `context.split(':', 3)`
    # - Python's split takes a MAXSPLIT, Crystal's limit is the FIELD
    # count, so 3 there is 4 here; the level may itself contain ':'
    # (s0:c0.c255). Getting this wrong glued the level onto the type
    # ("user_home_t:s0") and made every chcon call fail as an invalid
    # context.
    protected def current_selinux_context(path : String) : Array(String)?
      return nil unless selinux_enabled?
      result = remote_exec("ls -Zd #{shell_single_quote(path)}")
      return nil unless result[:exit_code] == 0
      context = result[:stdout].strip.split[0]?
      return nil unless context
      parts = context.split(':', 4)
      parts.size == 3 || (selinux_mls_enabled? && parts.size == 4) ? parts : nil
    end

    # The context Ansible lands on: provided parts override, every other
    # part keeps its current value (set_context_if_different iterates the
    # CURRENT context, so an unprovided or None part is a no-op).
    # "_default" is load_file_common_arguments' fill-in from
    # libselinux's matchpathcon(); a matchpathcon failure leaves that part
    # at its current value, which is where Ansible's all-None fallback
    # context ends up too.
    protected def desired_selinux_context(path : String, current : Array(String)) : Array(String)
      desired = current.dup
      {"seuser", "serole", "setype"}.each_with_index do |param, index|
        next unless value = secontext_param(param)
        next if index >= desired.size
        desired[index] = value == "_default" ? selinux_default_context_part(path, index, current) : value
      end
      if selevel = secontext_param("selevel")
        if selinux_mls_enabled? && desired.size > 3
          desired[3] = selevel == "_default" ? selinux_default_context_part(path, 3, current) : selevel
        end
      end
      desired
    end

    private def selinux_default_context_part(path : String, index : Int32, current : Array(String)) : String
      if parts = selinux_default_context(path)
        return parts[index] if parts.size > index
      end
      current[index]
    end

    # libselinux's matchpathcon(): the policy's default context for a
    # path, split into the same 3/4 parts current_selinux_context returns.
    # nil when SELinux is off or the policy has no default for the path -
    # Ansible's selinux_default_context falls back to its all-None
    # initial context there, which every caller then treats as "keep the
    # part's current value" (so a nil here is that same no-op).
    protected def selinux_default_context(path : String) : Array(String)?
      return nil unless selinux_enabled?
      result = remote_exec("matchpathcon -n #{shell_single_quote(path)}")
      return nil unless result[:exit_code] == 0
      context = result[:stdout].strip.split[0]?
      return nil unless context
      parts = context.split(':', 4)
      parts.size == 3 || (selinux_mls_enabled? && parts.size == 4) ? parts : nil
    end

    # {current, desired} when a change is actually pending: nil when
    # nothing was requested, the host has no SELinux, the context can't be
    # read, or it already matches. This is the changed-check half of the
    # handling (read-only, safe in check mode).
    protected def pending_secontext_change(path : String) : {Array(String), Array(String)}?
      return nil unless secontext_requested?
      current = current_selinux_context(path)
      return nil unless current
      desired = desired_selinux_context(path, current)
      desired == current ? nil : {current, desired}
    end

    # libselinux's lsetfilecon(): `chcon -h` with the whole context (the
    # h-prefix is the same l-semantics as the reader above). Returns nil
    # on success, the error text on failure - Ansible fails the task with
    # 'invalid selinux context: <err>' when lsetfilecon raises (the
    # overwhelmingly common case) and 'set selinux context failed' when it
    # returns nonzero.
    protected def set_selinux_context(path : String, desired : Array(String)) : String?
      result = remote_exec("chcon -h #{shell_single_quote(desired.join(':'))} #{shell_single_quote(path)}")
      result[:exit_code] == 0 ? nil : selinux_tool_error(result[:stderr])
    end

    # libselinux's lsetfilecon sets errno and raises OSError, whose
    # str() basic.py prints as "[Errno 22] Invalid argument"; chcon(1)
    # writes the same errno in words instead ("chcon: invalid context:
    # '<ctx>': Invalid argument"). Map the trailing strerror back to its
    # number so an invalid-context failure reads byte-identically to real
    # (live-verified vs 2.21.6 with `seuser: nonexistent_u`); anything
    # that does not parse as a known strerror keeps chcon's own text.
    private def selinux_tool_error(stderr : String) : String
      line = stderr.strip.lines.last?.to_s
      text = line.rpartition(": ")[2]
      return line if text.empty?
      if errno = Errno.values.find { |candidate| candidate.message == text }
        return "[Errno #{errno.value}] #{text}"
      end
      line
    end

    # basic.py's fail_json shape for an lsetfilecon failure:
    # msg='invalid selinux context: <err>', path, cur_context,
    # new_context, input_was - plus the stat block fail_json's own
    # _return_formatted/#add_path_info appends for a result carrying a
    # path (uid/gid/owner/group/mode/state/size and the file's current
    # context as a ':'-joined string). Live-verified byte for byte against
    # 2.21.6.
    protected def selinux_context_failure(path : String, err : String, current : Array(String), desired : Array(String), input_was : JSON::Any) : PluginResult
      failure = PluginResult.new(changed: false, failed: true, msg: "invalid selinux context: #{err}")
      add_path_info(failure, path)
      failure.extra["path"] = JSON::Any.new(path)
      failure.extra["secontext"] = JSON::Any.new(current.join(':'))
      failure.extra["cur_context"] = JSON::Any.new(current.map { |part| JSON::Any.new(part) })
      failure.extra["new_context"] = JSON::Any.new(desired.map { |part| JSON::Any.new(part) })
      failure.extra["input_was"] = input_was
      failure
    end

    # The input_was list the module-param path reports: the task's se*
    # values, whether set or not (unset/null parts stay None, which
    # serializes as null). basic.py's load_file_common_arguments drops the
    # selevel slot when MLS is disabled and resolves "_default" through
    # matchpathcon, using the path when the caller can supply one.
    protected def secontext_input_was(path : String? = nil) : JSON::Any
      keys = ["seuser", "serole", "setype"]
      keys << "selevel" if selinux_mls_enabled?
      values = keys.map { |param| secontext_param(param) }
      defaults = path && values.includes?("_default") ? selinux_default_context(path) : nil
      JSON::Any.new(
        values.map_with_index do |value, index|
          value = defaults.try(&.[index]?) if value == "_default"
          JSON::Any.new(value)
        end
      )
    end

    # ------------------------------------------------------------------
    # atomic_move's own trailing relabel (issue #911).
    #
    # basic.py's atomic_move reads the context the destination is meant
    # to end up with BEFORE it moves the staged temp file onto it:
    #
    #     if os.path.exists(dest) and keep_dest_attrs:
    #         context = self.selinux_context(dest)          # keep it
    #     else:
    #         context = self.selinux_default_context(dest)  # policy default
    #     ... rename / copy ladder ...
    #     if self.selinux_enabled():
    #         # rename might not preserve context
    #         self.set_context_if_different(dest, context, False)
    #
    # and relabels the new inode to it afterwards. krikri's writers rename
    # their own staged temp file into place, so the destination ends up
    # with whatever context that NEW inode got at creation time: on a
    # targeted-policy host the creating process's SELinux user
    # (unconfined_u) where the policy default (and hence the same task
    # under ansible-core) is system_u. Only SELinux hosts show it - the
    # benchmark fleet is Ubuntu/Debian with SELinux off, which is why it
    # went unnoticed until the secontext diffs were live-verified on a
    # Rocky 9 guest.
    #
    # Every plugin that lands a file through its own rename (copy,
    # template, lineinfile, blockinfile, get_url) calls these two halves
    # around its write. Read-only in the first half, so check mode is
    # unaffected.
    protected def prewrite_selinux_context(dest : String, keep_dest_attrs : Bool = true) : Array(String?)?
      return nil unless selinux_enabled?
      if keep_dest_attrs && (current = current_selinux_context(dest))
        return current.map { |part| part.as(String?) }
      end
      selinux_default_context(dest).try(&.map { |part| part.as(String?) })
    end

    # The after half: relabel the just-written dest to *context* (the
    # pre-write capture) when its new inode's context differs. Returns nil
    # when nothing had to be done, or the failed PluginResult real's own
    # relabel raises - fail_json(msg='invalid selinux context: <err>',
    # new_context=, cur_context=, input_was=).
    protected def relabel_written_file(dest : String, context : Array(String?)?) : PluginResult?
      return nil unless context
      current = current_selinux_context(dest)
      return nil unless current
      desired = current.dup
      current.size.times do |index|
        next if index >= context.size
        value = context[index]
        desired[index] = value if value && value != current[index]
      end
      return nil if desired == current
      return nil unless err = set_selinux_context(dest, desired)

      selinux_context_failure(
        dest, err, current, desired,
        JSON::Any.new(context.map { |part| JSON::Any.new(part) })
      )
    end

    # file.py's initial_diff() seeds every attribute diff with the path,
    # then basic.py's setters add one entry per attribute that actually
    # changes, in their own set order (secontext, owner, group, mode,
    # attributes). Returns the seeded pair for a caller to fill in; the
    # secontext entry, being the first setter, is already there.
    protected def attribute_diff_skeleton(path : String) : NamedTuple(before: Hash(String, JSON::Any), after: Hash(String, JSON::Any))
      before = {} of String => JSON::Any
      after = {} of String => JSON::Any
      before["path"] = JSON::Any.new(path)
      after["path"] = JSON::Any.new(path)
      if pending = pending_secontext_change(path)
        current, desired = pending
        before["secontext"] = JSON::Any.new(current.map { |part| JSON::Any.new(part) })
        after["secontext"] = JSON::Any.new(desired.map { |part| JSON::Any.new(part) })
      end
      {before: before, after: after}
    end

    # See file.cr's #update_attributes_if_needed for why this exists. Supports
    # the common u/g/o/a scopes, +/-/= ops, and r/w/x/X/s/t perm chars,
    # comma-separated clauses applied left to right - not every POSIX
    # corner case, but every shape real playbooks (and this project's own
    # fixtures) actually write.
    # Ansible (AnsibleModule._symbolic_mode_to_octal in
    # the Ansible module) validates each comma clause against
    # USERS_RE ^[ugo]+$ and PERMS_RE ^[rwxXstugo]*$ - note the perms
    # class includes u/g/o (copy syntax like `g+u`) - and fails the
    # task with "mode must be in octal or symbolic form" on any
    # violation. This mirrors that check exactly, so modes chmod(1)
    # and Ansible both accept (copy syntax) keep working while
    # anything else is rejected rather than silently no-op'd.
    protected def validate_symbolic_mode(mode : String) : Nil
      mode.split(',').each do |clause|
        next if clause.empty?
        raw_users, permlist, _opers = symbolic_clause_parts(clause)
        users = raw_users.empty? || raw_users == "a" ? "ugo" : raw_users
        unless users.matches?(/\A[ugo]+\z/)
          raise InvalidModeError.new("mode must be in octal or symbolic form")
        end
        unless permlist.all? { |perms| perms.matches?(/\A[rwxXstugo]*\z/) }
          raise InvalidModeError.new("mode must be in octal or symbolic form")
        end
      end
    end

    private def symbolic_clause_parts(clause : String) : {String, Array(String), Array(Char)}
      chars = clause.chars
      raw_users = String::Builder.new
      permlist = [] of String
      opers = [] of Char
      i = 0
      while i < chars.size && !chars[i].in?('+', '-', '=')
        raw_users << chars[i]
        i += 1
      end
      while i < chars.size
        opers << chars[i]
        i += 1
        perms = String::Builder.new
        while i < chars.size && !chars[i].in?('+', '-', '=')
          perms << chars[i]
          i += 1
        end
        permlist << perms.to_s
      end
      {raw_users.to_s, permlist, opers}
    end

    protected def resolve_symbolic_mode(current : Int32, symbolic : String, is_directory : Bool = false) : Int32
      validate_symbolic_mode(symbolic)
      # Python's _symbolic_mode_to_octal works on stat.S_IMODE(st.st_mode),
      # so a caller holding a raw st_mode (file.cr's mode_param_changed?
      # passes info.st_mode) must not lose the comparison to the file-type
      # bits an '=' clause's mask deliberately drops.
      directory = is_directory || (current & LibC::S_IFMT) == LibC::S_IFDIR
      new_mode = current & 0o7777
      umask = creation_umask
      rev_umask = umask ^ 0o7777
      symbolic.split(',').each do |clause|
        raw_users, permlist, opers = symbolic_clause_parts(clause)
        use_umask = raw_users.empty?
        users = raw_users.empty? || raw_users == "a" ? "ugo" : raw_users
        permlist.each_with_index do |perms, index|
          op = opers[index]? || '='
          users.each_char do |user|
            mode_to_apply = symbolic_perms_to_bits(new_mode, user, perms, use_umask, rev_umask, directory)
            new_mode = apply_symbolic_operation(user, op, mode_to_apply, new_mode)
          end
        end
      end
      new_mode & 0o7777
    end

    private def symbolic_perms_to_bits(mode : Int32, user : Char, perms : String, use_umask : Bool, rev_umask : Int32, is_directory : Bool) : Int32 # ameba:disable Metrics/CyclomaticComplexity
      apply_x = is_directory || (mode & 0o111) != 0
      bits = 0
      base_read = case user
                  when 'u' then 0o400
                  when 'g' then 0o040
                  else          0o004
                  end
      base_write = base_read >> 1
      base_exec = base_read >> 2
      copy_bits = case user
                  when 'u' then {'u' => mode & 0o700, 'g' => (mode & 0o070) << 3, 'o' => (mode & 0o007) << 6}
                  when 'g' then {'u' => (mode & 0o700) >> 3, 'g' => mode & 0o070, 'o' => (mode & 0o007) << 3}
                  else          {'u' => (mode & 0o700) >> 6, 'g' => (mode & 0o070) >> 3, 'o' => mode & 0o007}
                  end
      perms.each_char do |perm|
        case perm
        when 'r'
          bits |= use_umask ? (rev_umask & base_read) : base_read
        when 'w'
          bits |= use_umask ? (rev_umask & base_write) : base_write
        when 'x'
          bits |= use_umask ? (rev_umask & base_exec) : base_exec
        when 'X'
          if apply_x
            bits |= use_umask ? (rev_umask & base_exec) : base_exec
          end
        when 's'
          bits |= 0o4000 if user == 'u'
          bits |= 0o2000 if user == 'g'
        when 't'
          bits |= 0o1000 if user == 'o'
        when 'u', 'g', 'o'
          bits |= copy_bits[perm]
        end
      end
      bits
    end

    private def apply_symbolic_operation(user : Char, op : Char, mode_to_apply : Int32, current_mode : Int32) : Int32
      case op
      when '='
        mask = case user
               when 'u' then 0o4700
               when 'g' then 0o2070
               else          0o1007
               end
        inverse = mask ^ 0o7777
        (current_mode & inverse) | mode_to_apply
      when '+'
        current_mode | mode_to_apply
      else
        current_mode & ~mode_to_apply
      end
    end

    # attr:/attributes: - basic.py's set_attributes_if_different splits the
    # raw value into its leading operator ('+'/'-', '=' when bare) plus the
    # flag letters. Shared by every plugin that takes the param.
    protected def attr_args : {Char, String}?
      raw = @params["attr"]? || @params["attributes"]?
      return nil unless raw
      raw = raw.strip
      return nil if raw.empty?
      if raw[0] == '-' || raw[0] == '+'
        {raw[0], raw[1..]}
      else
        {'=', raw}
      end
    end

    # lsattr(1) resolved the way Ansible's get_bin_path('lsattr', False)
    # does (PATH plus the sbin dirs), or nil when the host does not have
    # it. Issue #3755: reading the flags through a bare `lsattr` missed a
    # binary installed only under /sbin, /usr/sbin or /usr/local/sbin -
    # the same lookup basic.py performs for chattr on the write side.
    @lsattr_binary_probed = false
    @lsattr_path : String? = nil

    protected def lsattr_binary : String?
      return @lsattr_path if @lsattr_binary_probed
      @lsattr_path = find_required_binary("lsattr")
      @lsattr_binary_probed = true
      @lsattr_path
    end

    # The file's current chattr flags as Ansible reads them: `lsattr -d`'s
    # first field with the dash-padding stripped ("--------------e-------"
    # -> "e"). An lsattr failure (missing binary, filesystem without
    # support) leaves get_file_attributes' output empty, so basic.py's
    # `existing.get('attr_flags')` records a JSON null, never "" - the
    # chattr call is what surfaces a real failure later.
    protected def current_attr_flags(path : String) : String?
      lsattr = lsattr_binary || return nil
      result = remote_exec("#{shell_single_quote(lsattr)} -d #{shell_single_quote(path)}")
      return nil unless result[:exit_code] == 0
      fields = result[:stdout].strip.split
      return nil if fields.empty?
      fields[0].delete('-').strip
    end

    # basic.py's set_attributes_if_different compares existing.get('attr_flags', '')
    # against the requested flags, with '-' always forcing a change.
    protected def attr_flags_differ?(existing : String?, flags : String, mod : Char) : Bool
      (existing || "") != flags || mod == '-'
    end

    # chattr(1) resolved the way Ansible's get_bin_path('chattr') does, or
    # nil when the host does not have it. basic.py's
    # set_attributes_if_different looks it up and, finding nothing, skips the
    # attribute change entirely and leaves the task's changed flag alone - so
    # a host without e2fsprogs reports the task ok instead of failing it.
    # Issue #2174: l3d.resolvconf's "Resolv.conf is ino longer immutable."
    # task on a minimal rocky host, where ansible said ok and krikri failed
    # the task trying to exec the missing binary. Probed once per plugin
    # process: the task's own `environment:` (which decides the search path)
    # is fixed for the whole run.
    @chattr_binary_probed = false
    @chattr_path : String? = nil

    protected def chattr_binary : String?
      return @chattr_path if @chattr_binary_probed
      @chattr_path = find_required_binary("chattr")
      @chattr_binary_probed = true
      @chattr_path
    end

    # Changed when the current flags differ from the requested ones, or
    # whenever the request is '-'-prefixed - which makes `attr: -i` never
    # converge (ansible/ansible#33745), and `+i` report changed while other
    # flags coexist (ext4's always-on extents `e`: "ie" != "i",
    # ansible/ansible#48839). Both live-verified. A missing chattr is never
    # a change (see chattr_binary).
    protected def attr_changed?(path : String) : Bool
      parsed = attr_args
      return false unless parsed
      mod, flags = parsed
      return false if flags.empty?
      return false unless chattr_binary
      attr_flags_differ?(current_attr_flags(path), flags, mod)
    end

    # Ansible records one diff entry per attribute that actually changes,
    # in basic.py's own set order, seeded with the path (file.py's
    # initial_diff). This is the FILE module's diff dict - reached on the
    # equal-content path, where copy's action plugin dispatches
    # ansible.legacy.file instead of the copy module (live-verified vs
    # 2.21.6: a copy: with unchanged content and a changed mode/owner/
    # group/attributes/secontext prints exactly this, and its registered
    # result's `diff` key is this DICT, not copy's usual list).
    protected def file_attribute_diff(path : String) : JSON::Any?
      return nil unless @diff_mode
      info = File.info?(path, follow_symlinks: false)
      return nil unless info

      skeleton = attribute_diff_skeleton(path)
      before = skeleton[:before]
      after = skeleton[:after]
      add_owner_group_diff(before, after, info)
      add_mode_diff(before, after, info, path)
      add_attributes_diff(before, after, path)
      generate_attribute_diff(before, after)
    end

    # The result copy/template report for an equal-content CHECK run. The
    # copy action plugin sees the two checksums match and dispatches
    # ansible.legacy.file with state=file instead of the copy module, and
    # that module walks basic.py's set_fs_attributes_if_different even in
    # check mode: the owner:/group: setters skip only the LOOKUP for a
    # path that does not exist yet, so an unknown name still fails the
    # task, and a resolvable attribute that differs is still a change.
    # file.py's check_owner_exists/check_group_exists warn about the
    # unknown names first. Issue #1678 (gokev.motd-splash check run):
    # krikri answered a plain `ok` where ansible failed "chgrp failed:
    # failed to look up group wheel" (so the play stopped there) and never
    # reported a stale mode/owner/group as changed. Everything here
    # live-verified against ansible-core 2.21.6.
    protected def check_mode_attrs_result(path : String, checksum : String, key_order : Array(String)) : PluginResult
      warnings = unknown_owner_group_warnings
      failure = nil
      changed = false
      diff = nil

      begin
        if File.exists?(path) && (info = File.info?(path, follow_symlinks: false))
          changed = check_mode_attrs_differ?(path, info)
          diff = file_attribute_diff(path) if changed
        end
      rescue ex : OwnerLookupFailure
        # Ansible's fail_json(path=..., msg=...) routes through
        # add_path_info, so the dest's stat block rides along on the
        # failure; the copy action then injects its checksum into any
        # result that lacks one, failed results included.
        failure = PluginResult.new(
          changed: false,
          failed: true,
          msg: ex.message || "owner lookup failed",
          checksum: checksum,
          path: path
        )
        add_path_info(failure, path)
      end

      result = failure || PluginResult.new(
        changed: changed,
        failed: false,
        diff: diff,
        dest: path,
        checksum: checksum,
        key_order: key_order
      )
      unless failure
        add_path_info(result, path)
        result.extra["path"] = JSON::Any.new(path)
      end
      unless warnings.empty?
        result.extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) })
      end
      result
    end

    # The "would set_fs_attributes_if_different change anything" half of
    # #check_mode_attrs_result, in basic.py's own setter order
    # (secontext, owner, group, mode, attributes). The lookups raise
    # OwnerLookupFailure for an unresolvable name, exactly as the real
    # apply does. *mode_override* replaces the task's own mode: for the
    # callers that reconcile a path with a different mode than the one
    # the task stated (copy's directory_mode, which copy.py substitutes
    # into file_args for the directory branch).
    private def check_mode_attrs_differ?(path : String, info : File::Info, mode_override : String? = nil) : Bool
      changed = false

      if owner = file_attr_param("owner")
        changed = true if info.owner_id.to_i64 != resolve_owner_uid(owner)
      end

      if group = file_attr_param("group")
        changed = true if info.group_id.to_i64 != resolve_group_gid(group)
      end

      if mode = (mode_override || file_attr_param("mode"))
        current_bits, target_bits = current_and_target_mode_bits(path, info, mode)
        changed = true if current_bits != target_bits
      end

      changed = true if attr_changed?(path)
      changed = true if pending_secontext_change(path)
      changed
    end

    # The current permission bits plus the task's mode: resolved against
    # them (octal literal or symbolic) the way basic.py's
    # set_mode_if_different does.
    private def current_and_target_mode_bits(path : String, info : File::Info, mode : String) : {Int32, Int32}
      raw_mode = lstat_raw_mode(path)
      current_bits = raw_mode ? (raw_mode & 0o7777) : (info.permissions.value.to_i & 0o7777)
      target_bits = PluginHelpers::FileAttrs.parse_mode(mode) || resolve_symbolic_mode(raw_mode || current_bits, mode)
      {current_bits, target_bits}
    end

    # set_owner_if_different / set_group_if_different: the raw numeric
    # uid/gid on both sides, and only when the value actually differs.
    private def add_owner_group_diff(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), info : File::Info) : Nil
      if owner = file_attr_param("owner")
        uid = resolve_owner_uid(owner)
        unless info.owner_id.to_i64 == uid
          before["owner"] = JSON::Any.new(info.owner_id.to_i64)
          after["owner"] = JSON::Any.new(uid.to_i64)
        end
      end

      return unless group = file_attr_param("group")
      gid = resolve_group_gid(group)
      return if info.group_id.to_i64 == gid

      before["group"] = JSON::Any.new(info.group_id.to_i64)
      after["group"] = JSON::Any.new(gid.to_i64)
    end

    # set_mode_if_different: '0%03o' on both sides, the AFTER side being
    # the RESOLVED target (a symbolic mode computed against the current
    # stat), not the task's raw string.
    private def add_mode_diff(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), info : File::Info, path : String) : Nil
      return unless mode = file_attr_param("mode")

      current_bits, target_bits = current_and_target_mode_bits(path, info, mode)
      return if current_bits == target_bits

      before["mode"] = JSON::Any.new(file_mode_string(current_bits))
      after["mode"] = JSON::Any.new(file_mode_string(target_bits))
    end

    # set_attributes_if_different: the current lsattr flags against the RAW
    # requested value, operator included ("+i", and "=i" for a bare value,
    # never the resolved "i"). Ansible records this diff entry only when it
    # found chattr to run (see chattr_binary).
    private def add_attributes_diff(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), path : String) : Nil
      parsed = attr_args
      return unless parsed
      mod, flags = parsed
      return if flags.empty?
      return unless chattr_binary

      current = current_attr_flags(path)
      return unless attr_flags_differ?(current, flags, mod)

      before["attributes"] = current.nil? ? JSON::Any.new(nil) : JSON::Any.new(current)
      after["attributes"] = JSON::Any.new("#{mod}#{flags}")
    end

    # Generate attribute diff. Values may be Strings or JSON::Any: Ansible's
    # per-attribute diffs mix types the way file.py's initial_diff seeds
    # path as a string while basic.py's set_owner_if_different records
    # the raw numeric uid/gid as an int.
    protected def generate_attribute_diff(before : Hash(String, V), after : Hash(String, V)) : JSON::Any forall V
      JSON.parse({
        "before" => before,
        "after"  => after,
      }.to_json)
    end
  end
end
