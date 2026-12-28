require "./base_action_plugin"
require "./template_syntax_error_text"
require "./template_do_scanner"

module Krikri
  # The ONE decision for how a failed krikri-jinja render is reported.
  #
  # ansible-core reports a template failure through one of two families.
  # Either the exception unwinds out of the template ACTION plugin
  # UNCAUGHT, so the task prints the crash shape - the fatal msg keeps the
  # "Task failed: " wrapper while the [ERROR] block shows the bare
  # exception text, the task's own Origin, and the offending file's (or
  # value's) Origin under `<<< caused by >>>` - or it is a wording krikri
  # cannot yet state in real's terms, which keeps the generic "Failed to
  # render template: ..." fallback. Every shape below is pinned against
  # real ansible-core.
  #
  # The classification lives here because deciding it at the emitter is
  # what made the same failure class diverge over and over, once per new
  # shape: the undefined var, the compile error, the unknown filter, the
  # str/int division, the lookup, the `{% do %}` tag, the TypeError and
  # the failed test plugin each arrived as another branch in the action
  # plugin (issues #274, #322, #335, #435, #709, #1531, #1988, #2109,
  # #2427, #2511). The plugin now only fills an Observation from its
  # rescues; this module owns every shape and is the sole emitter of both
  # the crash result and the generic wording.
  module TemplateRenderFailure
    # What the action plugin's rescues observed about the failed render.
    # `message` is the engine's own text for the failure (its "line N: "
    # prefix included), `undefined` says the engine's error kind was
    # Undefined, and each named shape is the pre-worded text ansible-core
    # uses for that class - nil when the render did not fail that way.
    record Observation,
      template_path : String,
      message : String? = nil,
      undefined : Bool = false,
      type_error : String? = nil,
      type_error_origin : String? = nil,
      plugin_failure : String? = nil,
      plugin_cause : String? = nil,
      plugin_cause_origin : String? = nil,
      plugin_cause_help : String? = nil,
      storage : {String, String}? = nil,
      directive_error : String? = nil,
      unknown_filter : String? = nil,
      unknown_filter_line : Int32? = nil,
      unknown_var_filter : Bool = false,
      lookup : String? = nil,
      template_syntax : String? = nil,
      template_syntax_line : Int32? = nil,
      template_missing : String? = nil

    # The ActionResult the task failure must carry, in real's precedence
    # order: the first shape the observation matches wins.
    def self.result(obs : Observation) : ActionResult
      crash_result(obs) || generic_result(obs)
    end

    # The crash shapes, in the order real's own failures surface.
    private def self.crash_result(obs : Observation) : ActionResult?
      directive_result(obs) ||
        undefined_result(obs) ||
        type_error_result(obs) ||
        storage_result(obs) ||
        plugin_failure_result(obs) ||
        do_tag_result(obs) ||
        unknown_var_filter_result(obs) ||
        unknown_filter_result(obs) ||
        lookup_result(obs) ||
        template_missing_result(obs) ||
        template_syntax_result(obs)
    end

    # An invalid `#jinja2:` directive line is an UNCAUGHT Python exception
    # inside Ansible's template action plugin: the fatal dump's msg keeps
    # the "Task failed: " wrapper while the [ERROR] block's cause stays
    # bare and points at the TEMPLATE file's Origin (round 1500121,
    # apolloclark.packetbeat's `#jinja2: trim_blocks: "true"` - a quoted
    # string where the dataclass demands a bool).
    private def self.directive_result(obs : Observation) : ActionResult?
      directive = obs.directive_error
      return nil unless directive
      ActionResult.crash_failure(directive, obs.template_path)
    end

    # Real's undefined-variable failure is an UNCAUGHT
    # AnsibleUndefinedVariable unwinding out of the action plugin - the
    # crash shape (fatal msg "Task failed: 'bind_addr' is undefined",
    # live-verified, round 5300003 wasilak.centos-hashiui), the [ERROR]
    # block's cause carrying the bare wording (no "Failed to render
    # template" wrapper) and the TEMPLATE file as its Origin... which real
    # REPLACES with the failing VALUE's definition when that value is
    # itself an unrendered `{{ }}` template (the executor's
    # _ansible_undef_chain_origin looks it up - see
    # ActionResult#undef_chain). The engine's own "line N: " prefix is
    # dropped: the bare ansible-core wording carries no line info.
    private def self.undefined_result(obs : Observation) : ActionResult?
      message = obs.message
      return nil unless obs.undefined && message
      ActionResult.crash_failure(message, obs.template_path, undef_chain: true)
    end

    # A TypeError from Python's own type rules - iterating a scalar ("Task
    # failed: Error rendering template: 'NoneType' object is not iterable",
    # live-verified, issue #274) or testing membership against one
    # ("argument of type 'NoneType' is not iterable", issue #2427) - takes
    # the same UNCAUGHT crash shape. No undef chain, though: a null value's
    # Origin is the TEMPLATE file itself, unlike an undefined var's layered
    # definition.
    private def self.type_error_result(obs : Observation) : ActionResult?
      wording = obs.type_error
      return nil unless wording
      ActionResult.crash_failure(wording, obs.type_error_origin || obs.template_path)
    end

    # A bound method or function as the template's whole output: ansible's
    # variable-storage conversion refuses it, so the crash block chains
    # "Error rendering template." at the template FILE and then the storage
    # message with the object's repr under a position-less
    # `Origin: <unknown>` (issues #2806 and #2815, live-verified vs 2.21.6).
    private def self.storage_result(obs : Observation) : ActionResult?
      storage = obs.storage
      return nil unless storage
      type_name = storage[0]
      repr = storage[1]
      ActionResult.new(success: false,
        error_message: "Task failed: Error rendering template: Type '#{type_name}' is unsupported for variable storage.",
        action_level: true, error_detail: "Error rendering template.",
        error_origin: obs.template_path,
        error_cause: "Type '#{type_name}' is unsupported for variable storage.",
        error_cause_origin: "Origin: <unknown>\n\n#{repr}")
    end

    # A test plugin that raised inside the render (issue #2511,
    # diodonfrost.ssh_hardening's sshd_config.j2 `is version(...)`): real's
    # Jinja layer lets the plugin's own exception unwind out of the action
    # plugin, so the block is the crash shape with the plugin wrapper as
    # its caused-by stanza - Origin the template FILE - and, when the
    # plugin wrapped an underlying Python exception, the wrapper's own
    # cause as one more record (live-verified vs 2.21.6). Ansible's fatal
    # msg and the block's header carry the whole chain flattened
    # ("... failed: <cause>"), while the block itself keeps the two records
    # apart.
    private def self.plugin_failure_result(obs : Observation) : ActionResult?
      wrapper = obs.plugin_failure
      return nil unless wrapper
      cause = obs.plugin_cause
      summary = cause ? "#{wrapper.rstrip(". ")}: #{cause}" : wrapper
      ActionResult.new(success: false,
        error_message: "Task failed: #{summary}",
        action_level: true, error_detail: wrapper,
        error_origin: obs.template_path, error_cause: cause,
        error_cause_origin: obs.plugin_cause_origin,
        error_cause_help: obs.plugin_cause_help)
    end

    # A `{% do %}` inside a variable's value is compiled by ansible when
    # the template reads it: an uncaught TemplateSyntaxError with the crash
    # shape, whose inner Origin is the variable's definition (live-verified,
    # issue #322).
    private def self.do_tag_result(obs : Observation) : ActionResult?
      message = obs.message
      return nil unless message
      return nil unless message.starts_with?(TemplateSyntaxErrorText.wrap(TemplateDoTagScanner::UNKNOWN_TAG_DO))
      ActionResult.crash_failure(message, obs.template_path, undef_chain: true)
    end

    # An unknown filter inside a VARIABLE's value is compiled when the
    # template reads it: the same uncaught-compile-error crash shape as the
    # {% do %} case, with the chain's inner Origin the variable's definition
    # rather than the template file (issue #709).
    private def self.unknown_var_filter_result(obs : Observation) : ActionResult?
      message = obs.message
      return nil unless obs.unknown_var_filter && message
      ActionResult.crash_failure(message, obs.template_path, undef_chain: true)
    end

    # Same uncaught-compile-error shape for an unknown FILTER name inside
    # the template file itself: "Task failed: Syntax error in template: No
    # filter named 'x'.", the cause's Origin the template file at the
    # failing tag's line (live-verified vs 2.21.6, issues #335 and #1988).
    # No undef chain: the failing name is in the TEMPLATE text, not a
    # variable value.
    private def self.unknown_filter_result(obs : Observation) : ActionResult?
      wording = obs.unknown_filter
      return nil unless wording
      ActionResult.crash_failure(wording, obs.template_path, origin_line: obs.unknown_filter_line)
    end

    # A lookup that cannot be resolved while the template reads a value
    # unwinds out of real's action plugin UNCAUGHT: crash shape, the
    # cause's Origin the template file (live-verified vs 2.21.6, issue
    # #1531).
    private def self.lookup_result(obs : Observation) : ActionResult?
      wording = obs.lookup
      return nil unless wording
      ActionResult.crash_failure(wording, obs.template_path)
    end

    # An `{% include %}`/`{% import %}`/`{% extends %}` name no search
    # path holds: real's Jinja loader raises TemplateNotFound, which the
    # action plugin lets unwind - the crash shape, the block's bare cause
    # carrying the wording (already "Error rendering template: ..." as
    # real words it) and Origin the TEMPLATE file, with no line: the
    # message is the loader's, not a parser's (live-verified vs 2.21.6).
    private def self.template_missing_result(obs : Observation) : ActionResult?
      wording = obs.template_missing
      return nil unless wording
      ActionResult.crash_failure(wording, obs.template_path)
    end

    # The file did not compile: real's Jinja environment raises before any
    # of it runs, an uncaught TemplateSyntaxError whose cause is tagged
    # with the template file at the failing line (live-verified vs 2.21.6,
    # issue #2109).
    private def self.template_syntax_result(obs : Observation) : ActionResult?
      wording = obs.template_syntax
      return nil unless wording
      ActionResult.crash_failure(wording, obs.template_path, origin_line: obs.template_syntax_line)
    end

    # A shape this surface cannot state in real's terms yet: the generic
    # krikri wording, with the engine's own detail appended.
    private def self.generic_result(obs : Observation) : ActionResult
      detail = obs.message ? ": #{obs.message}" : ""
      ActionResult.failure("Failed to render template#{detail}")
    end
  end
end
