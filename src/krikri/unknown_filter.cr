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

    # Jinja2's wording for a name it cannot resolve: a compile error, or the
    # "found." runtime form for a name sitting in a soft frame.
    UNKNOWN_NAME = /\ANo (filter|test) named '(.+?)'(?: found)?\.\z/m

    # The same failure raised by a filter that takes a filter or test NAME as
    # its argument (map, select, ...), which real reports as that filter's own.
    ARGUMENT_UNKNOWN_NAME = /\A(?:The filter plugin '[^']+' failed: )?No (filter|test) named '(.+?)'\.\z/m

    # The filter (or test) name the engine could not resolve while compiling
    # or evaluating the template itself, if that is what *error* says.
    def unknown_name(error : KrikriJinja::TemplateError, kind : String = "filter") : String?
      message = error.raw_message
      return nil unless error.kind.syntax? || message.ends_with?(" found.")
      match = UNKNOWN_NAME.match(message)
      match && match[1] == kind ? match[2] : nil
    end

    # Any name a role-local plugin could still supply: #unknown_name's, or one
    # handed to map/select/reject as an argument.
    def loadable_name(error : KrikriJinja::TemplateError, kind : String = "filter") : String?
      if name = unknown_name(error, kind)
        return name
      end
      match = ARGUMENT_UNKNOWN_NAME.match(error.raw_message)
      match && match[1] == kind ? match[2] : nil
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
      retried = Set({String, String}).new
      loop do
        if filter_name = loadable_name(current)
          key = {"filter", filter_name}
          # A plugin that loads but still does not supply the name ends the
          # retries instead of looping.
          return RetryOutcome(T).new(nil, current) if retried.includes?(key) || !ensure_filter.call(filter_name)
        elsif test_name = loadable_name(current, "test")
          key = {"test", test_name}
          return RetryOutcome(T).new(nil, current) if retried.includes?(key) || !ensure_test.call(test_name)
        else
          raise current unless retried.empty?
          return RetryOutcome(T).new(nil, current)
        end
        retried << key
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
