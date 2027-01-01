require "./json_surrogate_refusal"

module Krikri
  # ansible-core's one wording for a FILTER or TEST plugin that was loaded
  # and ran but raised: "The <kind> plugin '<name>' failed: <cause>". It
  # is a plugin wrapper, so it never carries a python exception type
  # ("ValueError: ...") and the name is whatever the loader resolved the
  # plugin as - the bare spelling for a role-local plugin, an FQCN for a
  # builtin or collection one.
  #
  # Every emitter goes through here because the shape kept being
  # re-derived at each new call site: the python-plugin wrappers shipped
  # their own "custom filter '<name>' failed:" that one caller re-worded
  # (issue #2483), and the builtins' wrappers spelled the same sentence
  # out by hand in a dozen places. A caller that has a plugin's own text
  # (ansible's wording for a specific failure, e.g. "#{name} input must be
  # a text type") passes it as the detail.
  module PluginFailure
    extend self

    def message(kind : String, name : String, detail : String) : String
      "The #{kind} plugin '#{name}' failed: #{detail}"
    end

    # The Origin-less cause record ansible's SourceContext renders for an
    # exception raised with an offending value as its `obj` (and/or a
    # `help_text`). *offending* is the value's str() already shortened the way
    # SourceContext.from_value does; nil means `obj` was None, in which case
    # ansible drops the Origin block and folds single-line help text onto the
    # message line (live-verified vs 2.21.6 for `comment(None)`).
    def self.value_record(detail : String, offending : String?, help_text : String? = nil) : String
      if offending.nil? && help_text
        return "#{detail} #{help_text}"
      end
      lines = [detail]
      if offending
        lines << "Origin: <unknown>"
        lines << ""
        lines << offending
      end
      if help_text
        lines << ""
        lines << help_text
      end
      lines.join("\n")
    end

    # ansible's Display walks the exception chain of a failed plugin, so a
    # cause the plugin raised from inside its own Python `except` block
    # becomes a separate innermost [ERROR] record, while a validation error
    # it raised directly stays inline on the wrapper's own line
    # (live-verified vs 2.21.6, issue #1365: the version test's comparison
    # against the arguments it validates). hash's hashlib ValueError and
    # strftime's rejected epoch argument are the pinned FILTER cases: the
    # core filter lets the builtin exception bubble, so its own text is a
    # second, Origin-less stanza (issue #2771). The version test's
    # "Invalid version type" belongs here too: ansible raises it from
    # inside `except KeyError` on `type_map[version_type]`, so Display
    # chains it as its own record - unlike the directly-raised invalid
    # operator / strict+version_type conflict, which stay inline
    # (live-verified vs 2.21.6, issue #3549). The from_json filter's UTF-8
    # refusal is the one member that is no bare Python exception at all:
    # ansible raises it as an AnsibleRuntimeError, whose help text Display
    # folds onto the cause record (split_chain does the folding; issue
    # #3801). to_uuid's namespace error is raised from ansible's own
    # `except (AttributeError, ValueError)` block, so its Invalid value
    # detail is chained the same way (issue #3945).
    def self.chained_cause?(cause : String) : Bool
      cause.starts_with?("Version comparison failed: ") ||
        cause.starts_with?("Invalid version type (") ||
        cause.starts_with?("unsupported hash type ") ||
        cause.starts_with?("Invalid value for epoch value (") ||
        cause.starts_with?("items2dict requires a list of dictionaries") ||
        cause.starts_with?("Invalid match_type specified. ") ||
        cause.starts_with?(Krikri::JsonSurrogateRefusal::PREFIX) ||
        (cause.starts_with?("Invalid value '") &&
          cause.includes?("' for 'namespace': badly formed hexadecimal UUID string"))
    end

    JSON_QUERY_PREFIX = "JMESPathError in json_query filter plugin:\n"

    # json_query's UnknownFunctionError is raised inside jmespath.py's
    # `except KeyError` block, so Ansible's exception chain carries one more
    # Origin-less stanza repeating it after the filter wrapper's own message
    # (live-verified vs 2.21.6, issue #3511). The wrapper text itself stays
    # intact - only the extra stanza is chained.
    def self.json_query_unknown_function_cause(cause : String) : String?
      return nil unless cause.starts_with?(JSON_QUERY_PREFIX)
      detail = cause[JSON_QUERY_PREFIX.size..]
      detail.starts_with?("Unknown function: ") ? detail : nil
    end

    ARGUMENT_MUST_BE_ITERABLE_PREFIX = "argument must be iterable: "

    # Ansible's reverse filter raises "argument must be iterable" from the
    # TypeError reversed() raised, so Display keeps that sentence on the
    # wrapper stanza and chains only the TypeError's own text after it.
    def self.argument_must_be_iterable_cause(cause : String) : String?
      return nil unless cause.starts_with?(ARGUMENT_MUST_BE_ITERABLE_PREFIX)
      cause[ARGUMENT_MUST_BE_ITERABLE_PREFIX.size..]
    end

    # Rebuilds the typed FilterPluginError from a TemplateError raised by a
    # filter plugin, preserving the richer cause record a
    # FilterPluginTemplateError carries (comment's help text, rekey_on_member's
    # offending item) instead of losing it in a plain-message round trip.
    def self.filter_plugin_error(error : KrikriJinja::TemplateError, detail : String) : Krikri::FilterPluginError
      cause_text = detail.sub(/\AThe filter plugin '[^']+' failed: /m, "")
      cause_record : String? = nil
      if error.is_a?(Krikri::FilterPluginTemplateError)
        cause_text = error.cause_text
        cause_record = error.cause_record
      end
      if cause_record.nil?
        _, split_cause = split_chain(detail)
        cause_record = split_cause if split_cause
      end
      Krikri::FilterPluginError.new(detail, cause_text, cause_record)
    end

    # Splits a wrapper's full text into the stanza real prints as its
    # caused-by record and, when the plugin wrapped an underlying Python
    # exception, the extra record that follows it. Shared by every surface
    # that reports a test/filter plugin failure - a when: evaluation, a
    # task arg's finalization and a template FILE's render alike (issues
    # #1365, #2439, #2511) - so all of them split the chain identically
    # instead of re-deriving it from the message text.
    def self.split_chain(text : String) : {String, String?}
      match = text.match(/\A(The (?:test|filter) plugin '[^']+' failed): (.*)\z/m)
      return {text, nil} unless match
      cause = match[2]
      if inner = argument_must_be_iterable_cause(cause)
        return {"#{match[1]}: argument must be iterable", inner}
      end
      if inner = json_query_unknown_function_cause(cause)
        return {text, inner}
      end
      return {text, nil} unless chained_cause?(cause)
      if cause.starts_with?(Krikri::JsonSurrogateRefusal::PREFIX)
        # The refusal's AnsibleRuntimeError carries single-line help text,
        # which Display folds onto the cause record - the same folding
        # value_record gives a nil-obj error (live-verified vs 2.21.6,
        # issue #3801).
        return {"#{match[1]}.", value_record(cause, nil, Krikri::JsonSurrogateRefusal::HELP)}
      end
      {"#{match[1]}.", cause}
    end

    # The wrapper stanza a chained plugin failure prints as its middle record:
    # reverse keeps its shorter detail ("argument must be iterable"), while
    # directly-raised details in the chained alphabet (hash, strftime,
    # items2dict, comment's structured record) shorten to bare "failed.".
    def self.wrapper_without_detail(message : String, cause : String?) : String
      return message unless cause
      wrapper, split_cause = split_chain(message)
      return wrapper if split_cause
      message.sub(/ failed: .*\z/m, " failed.")
    end

    # A filter plugin that RAN and raised, recovered from the engine's
    # "line N: " wrapper: real lets a .j2 filter failure unwind out of the
    # template action as the crash shape whose caused-by stanza is this
    # wrapper, not the generic "Failed to render template" wording (the
    # b64decode padding failure is the pinned shape).
    def self.executed_filter_detail(message : String?) : String?
      text = message.try(&.sub(/\Aline \d+: /, ""))
      return nil unless text
      return nil unless text.starts_with?("The filter plugin '")
      text
    end
  end
end
