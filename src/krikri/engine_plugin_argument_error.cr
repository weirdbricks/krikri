require "krikri-jinja/krikri_jinja"
require "./plugin_failure"

module Krikri
  # Turns a krikri-jinja ARGUMENT-VALIDATION TypeError (its arg_validation.cr
  # checks, plus the few filter bodies that reject a bad argument type) into
  # ansible-core's plugin-failure exception for the filter or test that was
  # called. ansible wraps these failures as:
  #
  #   The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an
  #   unexpected keyword argument 'sep'
  #
  # (and the test-plugin twin for `is` tests). The engine's own message names
  # the Python function whose signature was checked, not the filter/test's
  # registered name, and its `default` filter reports `do_default()` where
  # ansible's override is `ansible_default()`.
  #
  # The failing plugin name is recovered from the engine's signature table by
  # function name, disambiguating aliases (default vs d, length vs count) from
  # the filter/test calls appearing in *source* (the expression or template
  # text that failed).
  module EnginePluginArgumentError
    extend self

    record Failure, kind : String, plugin : String, detail : String

    FILTER_CALL_RE            = /\|\s*([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)/
    TEST_CALL_RE              = /(?<![A-Za-z0-9_])is\s+(?:not\s+)?([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)/
    DIVISIBLEBY_FORMAT_ERRORS = [
      "not all arguments converted during string formatting",
      "incomplete format",
      "incomplete format key",
      "format requires a mapping",
      "not enough arguments for format string",
      "* wants int",
      "integer modulo by zero",
      "float modulo by zero",
    ]

    @@filter_funcs : Hash(String, Array(String))?
    @@test_funcs : Hash(String, Array(String))?

    # A FilterPluginError / TestPluginError for an engine TypeError raised from
    # a filter/test call, or nil when *error* is not one of those (or cannot be
    # identified safely).
    def self.from_template_error(error : KrikriJinja::TemplateError, source : String) : Exception?
      raw = error.raw_message
      return nil if raw.starts_with?("The filter plugin '") || raw.starts_with?("The test plugin '")

      failure = if error.kind == KrikriJinja::ErrorKind::Type
                  identify(raw, source)
                else
                  identify_body_error(raw, source)
                end
      failure || return nil
      text = PluginFailure.message(failure.kind, failure.plugin, failure.detail)
      if failure.kind == "filter"
        Krikri::FilterPluginError.new(text, failure.detail)
      else
        # Argument validation errors are raised directly by the plugin call
        # (not from inside a wrapped `except` block), so ansible prints no
        # extra caused-by record beyond the wrapper line; TestPluginError's
        # cause_text stays nil for the same reason.
        Krikri::TestPluginError.new(text, nil)
      end
    end

    private def self.identify(raw : String, source : String) : Failure?
      func = function_name(raw)
      if func
        if names = filter_funcs[func]?
          name = resolve_plugin_name(names, filter_calls(source))
          return Failure.new("filter", name, ansible_detail(raw, func))
        end
        if names = test_funcs[func]?
          name = resolve_plugin_name(names, test_calls(source))
          return Failure.new("test", name, ansible_detail(raw, func))
        end
      end
      identify_body_error(raw, source)
    end

    # The Python function name an ansible/Jinja TypeError identifies: the
    # leading `name()` for a CPython signature error, or the bare operator
    # name for an operator test's arity error (`eq expected 2 arguments, got
    # 3`). `_operator.eq` is normalized to `eq` for the table lookup.
    private def self.function_name(raw : String) : String?
      if match = raw.match(/\A([A-Za-z_][A-Za-z0-9_.]*)\(\)/)
        name = match[1]
        return name.lchop("_operator.")
      end
      raw.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s+expected\s+\d+\s+arguments/).try(&.[1])
    end

    # The filter-body TypeError that does not carry a function name: the
    # replace filter's non-integer count, and the random filter's own
    # argument checks.
    private def self.identify_body_error(raw : String, source : String) : Failure?
      filters = filter_calls(source)
      if raw.includes?("object cannot be interpreted as an integer")
        return Failure.new("filter", fqcn("replace"), raw) if filters.any? { |name| short_name(name) == "replace" }
        return Failure.new("filter", fqcn("random"), raw) if filters.any? { |name| short_name(name) == "random" }
      end
      if raw.starts_with?("random ")
        return Failure.new("filter", fqcn("random"), raw) if filters.any? { |name| short_name(name) == "random" }
      end
      if divisibleby_format_error?(raw) &&
         test_calls(source).any? { |name| short_name(name) == "divisibleby" }
        return Failure.new("test", fqcn("divisibleby"), raw)
      end
      nil
    end

    # The divisibleby test's own failure wordings: Python's %-formatting
    # and modulo raise these for an operand (issues #3835/#3836/#3837/
    # #3864), and the raw message is the test plugin's failure detail.
    private def self.divisibleby_format_error?(raw : String) : Bool
      DIVISIBLEBY_FORMAT_ERRORS.includes?(raw) ||
        raw.starts_with?("unsupported format character") ||
        raw.starts_with?("unsupported operand type(s) for %:") ||
        raw.matches?(/\A%[diu] format: a real number is required, not /)
    end

    # The engine names `default`'s function `do_default`; ansible's own
    # override is `ansible_default` (live-verified vs 2.21.6, for both
    # `default` and the `d` alias). Every other builtin signature already
    # carries the Python/Jinja function name ansible prints.
    private def self.ansible_detail(raw : String, func : String) : String
      return raw unless func == "do_default"
      # jinja's default() signature table knows only the two keyword names
      # (default_value, boolean), so a `value=` keyword reports "unexpected"
      # where real Python binds the piped input to `value` positionally and
      # says "multiple values for argument 'value'" (issue #3605).
      raw = raw.sub("do_default() got an unexpected keyword argument 'value'",
        "ansible_default() got multiple values for argument 'value'")
      raw.sub("do_default()", "ansible_default()")
    end

    # Pick the filter/test's reported name. *names* are the engine's
    # registered names whose signature shares the failing function (multiple
    # only for aliases); when more than one exists, the call actually written
    # in *source* decides - the same name ansible's loader reports.
    private def self.resolve_plugin_name(names : Array(String), written : Array(String)) : String
      names.each do |candidate|
        if match = written.find { |name| name == candidate || name.ends_with?(".#{candidate}") }
          return fqcn(match)
        end
      end
      fqcn(names.first)
    end

    private def self.fqcn(name : String) : String
      name.includes?('.') ? name : "ansible.builtin.#{name}"
    end

    private def self.short_name(name : String) : String
      name.count('.') >= 2 ? name.rpartition('.')[2] : name
    end

    private def self.filter_calls(source : String) : Array(String)
      calls = [] of String
      source.scan(FILTER_CALL_RE) { |match| calls << match[1] }
      calls
    end

    private def self.test_calls(source : String) : Array(String)
      calls = [] of String
      source.scan(TEST_CALL_RE) { |match| calls << match[1] }
      calls
    end

    private def self.filter_funcs : Hash(String, Array(String))
      @@filter_funcs ||= build_funcs(KrikriJinja::ArgValidation::FILTER_SIGS)
    end

    private def self.test_funcs : Hash(String, Array(String))
      @@test_funcs ||= build_funcs(KrikriJinja::ArgValidation::TEST_SIGS)
    end

    private def self.build_funcs(sigs : Hash(String, KrikriJinja::ArgValidation::Signature)) : Hash(String, Array(String))
      map = Hash(String, Array(String)).new
      sigs.each do |name, sig|
        if existing = map[sig.func]?
          existing << name
        else
          map[sig.func] = [name]
        end
      end
      map
    end
  end
end
