require "json"
require "krikri-jinja/krikri_jinja"
require "./debug_messages"
require "./template_syntax_error_text"
require "./python_filter_runner"
require "./jinja_host_context"
require "./variable_substitutor/filter_engine"

module Krikri
  # The ONE place that recognizes, words and resolves an unknown FILTER
  # name. All the paths that report or retry it (template files, task-arg
  # renders, when:/assert conditions, the hand-rolled evaluator, debug
  # var: expressions and the krikri-jinja registrations) used to carry
  # their own regex, wording and role-local registration retry, which is
  # why "unknown filter" kept diverging at each new call site. ansible's
  # Jinja compiler resolves filter names at compile time ("No filter
  # named 'x'."), with the render-time wording when the name sits in a
  # soft frame (if/conditional expression), and a role-local
  # filter_plugins/*.py file is imported wholesale when the loader first
  # asks for any name it exports.
  module UnknownFilter
    extend self

    # One render-retry attempt's outcome: either the retried result, or
    # the error left once no role-local plugin could resolve the name.
    struct RetryOutcome(T)
      getter value : T?
      getter error : KrikriJinja::TemplateError?

      def initialize(@value : T?, @error : KrikriJinja::TemplateError?)
      end

      def success? : Bool
        @error.nil?
      end

      def unwrap_value : T
        @value.as(T)
      end

      def unwrap_error : KrikriJinja::TemplateError
        @error.as(KrikriJinja::TemplateError)
      end
    end

    # The filter name a krikri-jinja "unknown filter" error names, if any.
    def name_from_engine_error(error : KrikriJinja::TemplateError) : String?
      name_from_engine_feature_error(error, "filter")
    end

    # The test name a krikri-jinja "unknown test" error names, used only
    # by the shared retry loop to load a role-local test_plugins/*.py test.
    def name_from_engine_test_error(error : KrikriJinja::TemplateError) : String?
      name_from_engine_feature_error(error, "test")
    end

    private def name_from_engine_feature_error(error : KrikriJinja::TemplateError, kind : String) : String?
      message = error.message || return nil
      return nil unless message.includes?("unknown #{kind}")
      message.split('"')[1]?
    end

    # The filter name an ansible-worded message names, accepting both the
    # compile-time detail and its "Syntax error in template: " wrapper (not
    # the expression wording - see TemplateSyntaxErrorText).
    def name_from_message(message : String) : String?
      TemplateSyntaxErrorText.unknown_filter_name(message)
    end

    # The filter name an unwrapped detail names ("No filter named 'x'." or
    # the soft-frame "No filter named 'x' found."), nil otherwise.
    def name_from_detail(message : String) : String?
      match = message.match(/\ANo filter named '(.+)'(?: found)?\.\z/m)
      match.try(&.[1])
    end

    # The bare compile-time detail ansible raises for an unresolvable name.
    def detail(name : String) : String
      "No filter named '#{name}'."
    end

    # Whether *message* carries the bare ansible unknown-filter detail.
    def detail?(message : String) : Bool
      message.starts_with?("No filter named '")
    end

    # Jinja's compile-time TemplateSyntaxError wording for a whole template.
    def compile_wording(name : String) : String
      TemplateSyntaxErrorText.wrap(detail(name))
    end

    # The soft-frame render-time wording ("found." suffix).
    def render_wording(name : String) : String
      "Error rendering template: No filter named '#{name}' found."
    end

    # The wording selected by whether the name sat in a non-soft compiler
    # frame (compile time) or a soft if/conditional frame (render time).
    def wording(name : String, compile_time : Bool) : String
      compile_time ? compile_wording(name) : render_wording(name)
    end

    # The wording a debug var: expression failure carries.
    def expression_wording(name : String) : String
      "#{Krikri::EXPRESSION_SYNTAX_PREFIX}#{detail(name)}"
    end

    # The engine's own unknown-filter error, the shape every render retry
    # classifies through #name_from_engine_error.
    def engine_error(name : String, line : Int32 = 0) : KrikriJinja::TemplateError
      KrikriJinja::TemplateError.new("unknown filter #{name.inspect}", line)
    end

    # The hand-rolled evaluator/conditional unknown-filter error.
    def error(name : String) : VariableSubstitutor::FilterEngine::UnknownFilterError
      VariableSubstitutor::FilterEngine::UnknownFilterError.new(detail(name), name)
    end

    def raise_error(name : String) : NoReturn
      raise error(name)
    end

    # Runs *render*, retrying while an unknown filter/test name it raises
    # can be loaded from a role-local plugin. Loops because a template (or
    # expression) may name several such plugins, or a role-local filter
    # plus a genuinely unknown one; a retried render whose new failure is
    # not an unknown name raises that failure so the caller reports the
    # real cause, and an unresolved name returns the last error for the
    # caller's wording.
    def retry_render(error : KrikriJinja::TemplateError,
                     ensure_filter : Proc(String, Bool),
                     ensure_test : Proc(String, Bool),
                     &render : -> T) : RetryOutcome(T) forall T
      current = error
      retried = false
      loop do
        if filter_name = name_from_engine_error(current)
          return RetryOutcome(T).new(nil, current) unless ensure_filter.call(filter_name)
        elsif test_name = name_from_engine_test_error(current)
          return RetryOutcome(T).new(nil, current) unless ensure_test.call(test_name)
        else
          raise current if retried
          return RetryOutcome(T).new(nil, current)
        end
        retried = true
        begin
          return RetryOutcome(T).new(render.call, nil)
        rescue ex : KrikriJinja::TemplateError
          current = ex
        end
      end
    end

    # Role-local `filter_plugins/*.py` define filters on the controller at
    # run time, so they are resolved per render (the rendering scope decides
    # which role's plugin directory applies) and registered on that render's
    # own engine. Ansible imports every file in the plugin directories as a
    # whole, so requesting any name it exports loads every sibling filter
    # too (hudecof.filter_plugins' object_type.py serves both islist and
    # isnone to the same sshd_config.j2).
    # *scope_source* supplies the scope a template render left names out of
    # for laziness (issue #2945): a filter that reads a play variable gets the
    # whole scope, prepared only when the plugin actually runs.
    def ensure_python_filter(name : String, vars : Hash(String, JSON::Any),
                             engine : KrikriJinja::Engine,
                             scope_source : Proc(Hash(String, JSON::Any))? = nil) : Bool
      role_path = vars["role_path"]?.try(&.as_s?)
      playbook_dir = vars["playbook_dir"]?.try(&.as_s?)
      sources = PythonFilterRunner.find_sources(role_path, playbook_dir)
      names = PythonFilterRunner.filter_names(sources)
      return false unless names.includes?(name)

      names.each do |registered|
        register_python_filter(registered, vars, engine, scope_source)
      end
      true
    end

    private def register_python_filter(name : String, vars : Hash(String, JSON::Any),
                                       engine : KrikriJinja::Engine,
                                       scope_source : Proc(Hash(String, JSON::Any))?) : Nil
      engine.register_filter(name) do |value, args, kwargs, _ctx|
        sources = PythonFilterRunner.find_sources(
          vars["role_path"]?.try(&.as_s?), vars["playbook_dir"]?.try(&.as_s?)
        )
        if sources.empty? || !PythonFilterRunner.defines_filter?(name, sources)
          raise KrikriJinja::TemplateError.new(detail(name), 0)
        end
        result = PythonFilterRunner.call_filter(
          name, sources, jsonify_deferred(value),
          args.map { |arg| jsonify_deferred(arg) },
          kwargs.transform_values { |arg| jsonify_deferred(arg) },
          scope_source.try(&.call) || vars
        )
        KrikriJinja.from_json_any(result)
      end
    end

    # Shared-engine twin of #ensure_python_filter, for the `{{ }}` expression
    # path: the filter is registered once on the process-wide default engine,
    # so it must resolve the rendering scope's plugin sources and variables
    # from each call's host context, never from the scope that happened to
    # register it (a later role would otherwise dispatch to the wrong
    # role's plugin file). Every sibling filter from the loaded plugin
    # files is registered with it, like ansible's whole-module import.
    def ensure_shared_python_filter(name : String, vars : Hash(String, JSON::Any)) : Bool
      role_path = vars["role_path"]?.try(&.as_s?)
      playbook_dir = vars["playbook_dir"]?.try(&.as_s?)
      sources = PythonFilterRunner.find_sources(role_path, playbook_dir)
      names = PythonFilterRunner.filter_names(sources)
      return false unless names.includes?(name)

      names.each do |registered|
        register_shared_python_filter(registered, vars)
      end
      true
    end

    private def register_shared_python_filter(name : String, vars : Hash(String, JSON::Any)) : Nil
      KrikriJinja.register_default_filter(name) do |value, args, kwargs, ctx|
        host = ctx.host_context
        scope = host.is_a?(Krikri::JinjaHostContext) ? host.vars : {} of String => JSON::Any
        sources = PythonFilterRunner.find_sources(
          scope["role_path"]?.try(&.as_s?), scope["playbook_dir"]?.try(&.as_s?)
        )
        if sources.empty? || !PythonFilterRunner.defines_filter?(name, sources)
          raise KrikriJinja::TemplateError.new(detail(name), 0)
        end
        KrikriJinja.from_json_any(PythonFilterRunner.call_filter(
          name, sources, KrikriJinja.to_json_any(value),
          args.map { |arg| KrikriJinja.to_json_any(arg) },
          kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }, scope
        ))
      end
    end

    private def jsonify_deferred(value : KrikriJinja::AnyValue) : JSON::Any
      KrikriJinja.to_json_any(VariableSubstitutor::JinjaRenderer.restore_deferred_members(value))
    end
  end
end
