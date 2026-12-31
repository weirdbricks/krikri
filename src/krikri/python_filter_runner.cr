require "json"
require "./bigint_json"
require "./param_sentinels"
require "./spawn_error"
require "./controller_python"
require "./module_utils_deprecations"
require "./plugin_load_warning"
require "./python_plugin_wrapper"
require "./plugin_failure"
# emit_display_deprecations funnels the wrapper's replayed import-time
# deprecations through ResultDisplay.emit_core_deprecation (run-wide dedup
# plus the one-time "deprecation_warnings=False" hint) - a leaf-file require,
# so a compile that pulls only this file still defines the constant.
require "./task_executor/result_display"
require "krikri-jinja/krikri_jinja"

# Runner for role-local custom FILTER plugins - a role's own
# `filter_plugins/*.py` and the playbook-adjacent `filter_plugins/`, the
# filter-side twin of PythonModuleRunner's `library/*.py` support. Ansible
# loads a role's own `filter_plugins/` on the CONTROLLER: a plugin file
# exposes a `FilterModule` class whose `filters()` method returns the
# `{filter_name: callable}` dict.
#
# A filter runs controller-side during Jinja2 template rendering, so there
# is nothing to upload. The runner delegates to the controller's python3: a
# wrapper script is fed the plugin source paths plus the filter call as JSON
# on stdin, imports the plugin files, instantiates `FilterModule`, calls
# `filters()`, and either reports the exposed names ("list") or invokes the
# requested filter with the given arguments and prints the JSON-encoded
# result ("call"). Every failure (no python3, plugin syntax error, an
# exception inside the filter, a non-JSON-serializable result) degrades to
# the caller, which falls back to the plain "No filter named 'X'."
# UnknownFilterError.
#
# Scoped to role-private `filter_plugins/` directories, the playbook-adjacent
# `filter_plugins/`, and Ansible's configured filter dirs; third-party
# COLLECTION filter plugins are out of scope.
#
# `@pass_context`-decorated filters follow Jinja2's calling convention: Jinja
# injects a Context as the FIRST positional argument ahead of the piped value,
# so `{{ item | luks_key }}` calls `luks_key(context, item)`. The wrapper
# detects the decoration (`jinja_pass_arg` for jinja2 >= 3.0, the older
# `contextfilter` marker for < 3.0) and prepends a minimal stub Context built
# from the play vars the Crystal caller passes along. The stub is NOT a real
# jinja2 Context: it supports `context.get(name)`/`context.resolve(name)`/
# `context['name']`/`context.vars`/`context.get_all()` over the play's
# variable snapshot only - no hostvars resolution, no template caching, no
# lazy evaluation.
module Krikri
  module PythonFilterRunner
    extend self

    # Raised when a filter invocation fails after the filter was found
    # and dispatched (a Python exception inside the filter, an
    # unparseable wrapper response). Callers either degrade to the
    # plain unknown-filter error or surface it as a task failure.
    class FilterError < Exception
    end

    # Every legacy role LOADED this run contributes its plugin directories
    # to the search path for the REST of the run, matching ansible-core's
    # `add_all_plugin_dirs(self._role_path)` at Role.load: a meta
    # dependency's filters stay reachable from every later task. Populated
    # by RoleLoader.load_role for non-collection roles; load order kept
    # (deduped) so the nearest role's plugin wins a name conflict.
    @@loaded_role_plugin_roots = {} of String => Array(String)
    @@plugin_roots_mutex = Mutex.new

    def register_role_plugin_roots(role_path : String, collection_name : String? = nil) : Nil
      # Collection-hosted roles resolve plugins through their collection,
      # not role-adjacent directories - Ansible's own gate at Role.load.
      return if collection_name
      @@plugin_roots_mutex.synchronize do
        # Every role-plugin subdir Ansible's add_all_plugin_dirs registers,
        # not just the templating ones: lookup_plugins/ serves lookup()
        # (issue #519), action_plugins/ resolves module names,
        # connection_plugins/ joins the connection loader for the run
        # (issue #1457), and callback_plugins/ decides whether a named
        # callback resolves to the role's own plugin (issue #1473).
        {"filter_plugins", "test_plugins", "library", "lookup_plugins",
         "action_plugins", "connection_plugins", "callback_plugins"}.each do |subdir|
          dir = File.join(role_path, subdir)
          next unless Dir.exists?(dir)
          roots = @@loaded_role_plugin_roots[subdir] ||= [] of String
          roots << dir unless roots.includes?(dir)
        end
      end
    end

    # Directories whose filter_plugins/ files scan_unloadable_plugins has
    # already handed to filter_names. Roles load all run long (play roles,
    # meta dependencies, include_role:), so the render-entry trigger calls
    # back whenever ANY marker-bearing string is rendered, and only still-
    # unseen directories cost a scan. The trigger's own mutex also keeps
    # concurrent render fibers from scanning the same not-yet-cached file
    # in parallel, which would print its warning twice - the once-per-file
    # behaviour filter_names relies on is not itself mutex-protected.
    @@scanned_filter_dirs = Set(String).new
    @@scan_mutex = Mutex.new

    # The "Skipping plugin" warning for an unloadable filter_plugins/*.py
    # file fires when the Templar first compiles a template that USES A
    # FILTER (issue #307): a templating with no filter (`{{ 1 + 1 }}`, a
    # block-tag-only string, a test-only `x is defined`) prints nothing,
    # while the first filter-bearing templating (builtin or custom, task
    # param or template-module .j2) imports every file of every loaded
    # role's (and the playbook-adjacent) filter_plugins/ and warns inline
    # at that point. Merely containing Jinja markers is NOT the trigger.
    def scan_unloadable_plugins(playbook_dir : String? = nil) : Nil
      @@scan_mutex.synchronize do
        # The playbook-adjacent directory warns FIRST, before the loaded
        # roles' directories, matching ansible-playbook's warning order -
        # find_sources' resolution precedence (roles first) is untouched.
        # Configured filter dirs warn after both (issue #793).
        roots = [] of String
        roots << File.join(playbook_dir, "filter_plugins") if playbook_dir && !playbook_dir.empty?
        roots.concat(loaded_role_roots("filter_plugins"))
        roots.concat(configured_roots("filter", "ANSIBLE_FILTER_PLUGINS"))
        roots.each do |dir|
          next if @@scanned_filter_dirs.includes?(dir)
          @@scanned_filter_dirs << dir
          next unless Dir.exists?(dir)
          files = py_sources_in(dir)
          filter_names(files) unless files.empty?
        end
      end
    end

    # Real imports a `filter_plugins/*.py` directory when its Templar first
    # COMPILES a filter-bearing template, so the import's deprecation blocks
    # belong at that compile. A task-level `vars:` value renders EAGERLY at
    # vars-context build (TaskExecutor#render_task_vars) where real
    # templates it lazily at the consuming render, so an eager render can
    # become the run's first filter-bearing compile and print the import's
    # blocks ahead of an EARLIER render's blocks (issue #2262). While an
    # eager render is open, hold the import's texts here; the next real
    # filter-bearing compile prints them where real does. An import no real
    # compile ever follows prints nothing.
    @@eager_var_render_depths = {} of Fiber => Int32
    @@deferred_import_deprecations = [] of String
    @@deferred_import_deprecations_mutex = Mutex.new

    def self.within_eager_var_render(& : -> T) : T forall T
      fiber = Fiber.current
      @@eager_var_render_depths[fiber] = (@@eager_var_render_depths[fiber]? || 0) + 1
      begin
        yield
      ensure
        remaining = (@@eager_var_render_depths[fiber]? || 1) - 1
        if remaining > 0
          @@eager_var_render_depths[fiber] = remaining
        else
          @@eager_var_render_depths.delete(fiber)
        end
      end
    end

    private def self.eager_var_render? : Bool
      (@@eager_var_render_depths[Fiber.current]? || 0) > 0
    end

    # A strict-undefined PROBE render (TaskExecutor's
    # strict_var_value_miss_message, wrapped in #within_probe_render by its
    # two TaskExecutor call sites) is krikri-only speculation:
    # real never templates the value being probed, so a compile the probe
    # makes is not a compile real makes. The fact/vars reads already stay
    # silent under VarSubstitutor.suppress_eager_scope_deprecations, but a
    # collection filter NAME in the probed value re-derives its import
    # block on every compile (see emit_collection_filter_import_
    # deprecations), and outside an eager-var capture the funnel would
    # print it - claiming the run-wide dedupe - for a render real never
    # made (the zero-item loop's eager probe surfacing ansible.utils'
    # _collections_compat block, issue #2336). Probe renders therefore
    # skip the filter scans and both import-emission points entirely; a
    # REAL compile of the same value afterwards derives and prints the
    # block at its own position. Deliberately narrower than the
    # suppress-eager-scope flag above, which also wraps render scopes
    # real DOES make (TemplateActionPlugin's eager prepare), where the
    # collection import must still print.
    @@probe_render_depths = {} of Fiber => Int32

    def self.within_probe_render(& : -> T) : T forall T
      fiber = Fiber.current
      @@probe_render_depths[fiber] = (@@probe_render_depths[fiber]? || 0) + 1
      begin
        yield
      ensure
        remaining = (@@probe_render_depths[fiber]? || 1) - 1
        if remaining > 0
          @@probe_render_depths[fiber] = remaining
        else
          @@probe_render_depths.delete(fiber)
        end
      end
    end

    private def self.probe_render? : Bool
      (@@probe_render_depths[Fiber.current]? || 0) > 0
    end

    # The one emission point for the deprecated-import blocks a
    # filter_plugins scan produces, in the order real's load pass prints
    # them.
    private def self.emit_import_deprecation(text : String) : Nil
      return if probe_render?
      # A block an eager `vars:` render raised is also remembered for a
      # later real compile: the value may never be consumed, and real then
      # prints the block at whichever filter-bearing template it does
      # compile next (or never, if none follows - matching real, which
      # would not have imported the files at all).
      if eager_var_render?
        @@deferred_import_deprecations_mutex.synchronize { @@deferred_import_deprecations << text }
      end
      # The funnel records it against the eager render's capture (see
      # ResultDisplay#capture_eager_var_deprecation), so a consuming render
      # replays it in the eager pass's own raise order; outside an eager
      # render it prints here.
      ResultDisplay.emit_core_deprecation(text)
    end

    # The next real filter-bearing compile prints whatever an eager render
    # raised first, so a block the eager pass earned keeps real's position
    # relative to that compile's own blocks.
    private def self.flush_deferred_import_deprecations : Nil
      return if eager_var_render?
      texts = [] of String
      @@deferred_import_deprecations_mutex.synchronize do
        return if @@deferred_import_deprecations.empty?
        texts = @@deferred_import_deprecations
        @@deferred_import_deprecations = [] of String
      end
      texts.each { |text| ResultDisplay.emit_core_deprecation(text) }
    end

    # A collection's plugins/filter import (see ModuleUtilsDeprecations::
    # FILTER_DIR_IMPORT_DEPRECATIONS) is not the role `filter_plugins/*.py`
    # kind the queue above exists for: real imports that collection's
    # directory only at a compile whose template NAMES one of its filters,
    # and every such compile re-derives the same texts here (see
    # emit_collection_filter_import_deprecations), so holding them for "the
    # next filter-bearing compile" invents a compile real never made (issue
    # #2336). The eager `vars:` capture still replays it at the render that
    # consumes the value.
    private def self.emit_collection_import_deprecation(text : String) : Nil
      ResultDisplay.emit_core_deprecation(text)
    end

    # Every filter call in the AST as (name, line) pairs, in source order.
    # The render-side scan gate: Ansible/Jinja2 compile the whole template,
    # so a filter name is resolved even inside a branch that never executes
    # (see TemplateActionPlugin#validate_template_filters).
    def self.collect_filter_calls(node : KrikriJinja::Nodes::Node) : Array({String, Int32})
      collect_node_filters(node)
    end

    # The compile-frame twin of collect_filter_calls, used by the template
    # action's filter-name validation: only the (name, line) pairs real
    # Jinja2 resolves at COMPILE time. compiler.py's _filter_test_common
    # fails "No filter named 'x'." up front only when the filter's frame
    # is not soft; visit_If (if_frame = frame.soft()) and visit_CondExpr
    # (frame = frame.soft()) hand soft frames to everything they enclose,
    # so an unknown filter in a never-executed if branch or conditional
    # expression is deferred and surfaces at render time instead. Every
    # other block construct (for, with, filter/set/call block, macro,
    # block) builds its frame with Frame.inner(), whose constructor
    # unconditionally resets soft_frame to False - which is why a for
    # nested in a dead if still fails at compile time even though the if
    # never runs (live-verified vs 2.19.11, issue #660).
    def self.collect_compile_time_filter_calls(node : KrikriJinja::Nodes::Node) : Array({String, Int32})
      compile_frame_filters(node, false)
    end

    def self.collect_compile_time_test_calls(node : KrikriJinja::Nodes::Node) : Array(String)
      names = [] of String
      compile_test_node(node, false, names)
      names
    end

    # Every filter call in an expression AST, including calls inside an
    # inline conditional's soft frame - used to emit collection import
    # deprecations before resolution, matching Jinja compiling the template.
    def self.collect_expression_filter_calls(expr : KrikriJinja::Nodes::ExprNode) : Array({String, Int32})
      collect_expr_filters(expr)
    end

    # The expression-AST twin of collect_compile_time_filter_calls: only
    # filter names Jinja resolves while compiling. A CondExprNode softens its
    # whole subtree (test and both arms), so its names are deferred to
    # runtime exactly as in compiler.py's visit_CondExpr.
    def self.collect_compile_time_expression_filter_calls(expr : KrikriJinja::Nodes::ExprNode) : Array({String, Int32})
      compile_expr_filters(expr, false)
    end

    def self.collect_compile_time_expression_test_calls(expr : KrikriJinja::Nodes::ExprNode) : Array(String)
      names = [] of String
      compile_test_expr(expr, false, names)
      names
    end

    private def self.compile_test_node(node : KrikriJinja::Nodes::Node, soft : Bool, names : Array(String)) : Nil
      case node
      when KrikriJinja::Nodes::TemplateNode
        compile_test_list(node.body, soft, names)
      when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
        compile_test_expr(node.expr, soft, names)
      when KrikriJinja::Nodes::IfNode
        node.branches.each do |(cond, body)|
          compile_test_expr(cond, true, names)
          compile_test_list(body, true, names)
        end
        compile_test_body(node.orelse, true, names)
      when KrikriJinja::Nodes::ForNode
        compile_test_expr(node.iter, soft, names)
        compile_test_opt(node.test, false, names)
        compile_test_list(node.body, false, names)
        compile_test_body(node.orelse, false, names)
      when KrikriJinja::Nodes::SetNode
        compile_test_args(node.filter_args, node.filter_kwargs, false, names)
        compile_test_opt(node.expr, soft, names)
        compile_test_body(node.body, false, names)
      when KrikriJinja::Nodes::CallNode
        compile_test_expr(node.macro_expr, soft, names)
        compile_test_args(node.args, node.kwargs, soft, names)
        compile_test_body(node.body, false, names)
      when KrikriJinja::Nodes::WithNode
        node.bindings.each { |(_, value)| compile_test_expr(value, soft, names) }
        compile_test_list(node.body, false, names)
      when KrikriJinja::Nodes::FilterBlockNode
        compile_test_expr(node.filter, false, names)
        compile_test_list(node.body, false, names)
      when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::AutoescapeNode
        compile_test_list(node.body, false, names)
      when KrikriJinja::Nodes::MacroNode
        node.params.each { |(_, default)| compile_test_opt(default, false, names) }
        compile_test_list(node.body, false, names)
      when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
        compile_test_expr(node.template, soft, names)
      end
      nil
    end

    private def self.compile_test_expr(expr : KrikriJinja::Nodes::ExprNode, soft : Bool, names : Array(String)) : Nil
      return if soft
      case expr
      when KrikriJinja::Nodes::CondExprNode
        nil
      when KrikriJinja::Nodes::TestNode
        names << expr.name
        compile_test_expr(expr.target, false, names)
        compile_test_args(expr.args, expr.kwargs, false, names)
      when KrikriJinja::Nodes::FilterNode
        compile_test_expr(expr.target, false, names)
        compile_test_args(expr.args, expr.kwargs, false, names)
      else
        compile_test_expr_compound(expr, names)
      end
      nil
    end

    private def self.compile_test_expr_compound(expr : KrikriJinja::Nodes::ExprNode, names : Array(String)) : Nil
      case expr
      when KrikriJinja::Nodes::BinOpNode
        compile_test_expr(expr.left, false, names)
        compile_test_expr(expr.right, false, names)
      when KrikriJinja::Nodes::UnaryOpNode
        compile_test_expr(expr.operand, false, names)
      when KrikriJinja::Nodes::CompareNode
        compile_test_expr(expr.left, false, names)
        expr.comparators.each { |operand| compile_test_expr(operand, false, names) }
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.each { |item| compile_test_expr(item, false, names) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.each { |key| compile_test_expr(key, false, names) }
        expr.values.each { |value| compile_test_expr(value, false, names) }
      else
        compile_test_expr_access(expr, names)
      end
      nil
    end

    private def self.compile_test_expr_access(expr : KrikriJinja::Nodes::ExprNode, names : Array(String)) : Nil
      case expr
      when KrikriJinja::Nodes::GetattrNode
        compile_test_expr(expr.obj, false, names)
      when KrikriJinja::Nodes::GetitemNode
        compile_test_expr(expr.obj, false, names)
        compile_test_expr(expr.key, false, names)
      when KrikriJinja::Nodes::SliceNode
        compile_test_expr(expr.obj, false, names)
        compile_test_opt(expr.start, false, names)
        compile_test_opt(expr.stop, false, names)
        compile_test_opt(expr.step, false, names)
      when KrikriJinja::Nodes::CallExprNode
        compile_test_expr(expr.func, false, names)
        compile_test_args(expr.args, expr.kwargs, false, names)
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.each { |part| compile_test_expr(part, false, names) }
      end
      nil
    end

    private def self.compile_test_body(body : Array(KrikriJinja::Nodes::Node)?, soft : Bool, names : Array(String)) : Nil
      body.try(&.each { |child| compile_test_node(child, soft, names) })
      nil
    end

    private def self.compile_test_list(body : Array(KrikriJinja::Nodes::Node), soft : Bool, names : Array(String)) : Nil
      body.each { |child| compile_test_node(child, soft, names) }
      nil
    end

    private def self.compile_test_opt(expr : KrikriJinja::Nodes::ExprNode?, soft : Bool, names : Array(String)) : Nil
      compile_test_expr(expr, soft, names) if expr
      nil
    end

    private def self.compile_test_args(args : Array(KrikriJinja::Nodes::ExprNode),
                                       kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                                       soft : Bool, names : Array(String)) : Nil
      args.each { |arg| compile_test_expr(arg, soft, names) }
      kwargs.each { |(_, value)| compile_test_expr(value, soft, names) }
      nil
    end

    # The render-side triggers: a parsed template/expression whose AST
    # contains a filter call runs the scan once (already-scanned dirs
    # are skipped inside). The AST walk is the exact gate - a naive
    # "text contains |" would also fire on a pipe inside a string
    # literal, printing a warning where ansible stays silent.
    def self.scan_for_filter_use(template : KrikriJinja::Nodes::TemplateNode, playbook_dir : String?) : Nil
      scan_filter_calls(collect_filter_calls(template), playbook_dir)
    end

    def self.scan_for_filter_use(expr : KrikriJinja::Nodes::ExprNode, playbook_dir : String?) : Nil
      scan_filter_calls(collect_filter_calls(expr), playbook_dir)
    end

    private def self.scan_filter_calls(filter_calls : Array({String, Int32}), playbook_dir : String?) : Nil
      return if filter_calls.empty?
      return if probe_render?
      flush_deferred_import_deprecations
      emit_collection_filter_import_deprecations(filter_calls.map(&.[0]))
      scan_unloadable_plugins(playbook_dir)
    end

    # Real resolves every filter NAME while compiling a template (a branch
    # that never runs still loads the name - Jinja2's compiler looks it up),
    # and a collection name makes ansible's loader import that collection's
    # whole plugins/filter directory, whose files print the deprecated
    # module_utils import warnings krikri would otherwise never produce (see
    # ModuleUtilsDeprecations::FILTER_DIR_IMPORT_DEPRECATIONS, issue #2063).
    # The one emission point for that block: the template/expression compile
    # scans above and ConditionalEvaluator's compile-time name gate for a
    # `when:`/`until:` expression (same Jinja environment, same import - a
    # clause naming one of the collection's filters compiles it too, issue
    # #2371).
    def self.emit_collection_filter_import_deprecations(filter_names : Array(String)) : Nil
      return if probe_render?
      ModuleUtilsDeprecations.filter_import_deprecation_texts(filter_names).each do |text|
        emit_collection_import_deprecation(text)
      end
    end

    # Same gate for callers that hold only the expression SOURCE text
    # (executor paths that hand the bare expression straight to the
    # engine). A parse failure can never be filter-related, so it skips
    # the scan - the render itself reports the syntax problem later.
    def self.scan_for_filter_expression(source : String, playbook_dir : String?) : Nil
      scan_for_filter_use(KrikriJinja.parse_expression(source), playbook_dir)
    rescue KrikriJinja::TemplateError
      nil
    end

    private def self.collect_node_filters(node : KrikriJinja::Nodes::Node) : Array({String, Int32})
      case node
      when KrikriJinja::Nodes::FilterNode
        collect_expr_filters(node)
      when KrikriJinja::Nodes::FilterBlockNode
        collect_expr_filters(node.filter) + collect_list_filters(node.body)
      when KrikriJinja::Nodes::TemplateNode
        collect_list_filters(node.body)
      when KrikriJinja::Nodes::OutputNode
        collect_expr_filters(node.expr)
      when KrikriJinja::Nodes::IfNode
        collect_if_filters(node)
      when KrikriJinja::Nodes::ForNode
        collect_for_filters(node)
      else
        collect_template_rest_filters(node)
      end
    end

    private def self.collect_if_filters(node : KrikriJinja::Nodes::IfNode) : Array({String, Int32})
      branch_calls = node.branches.flat_map do |(cond, body)|
        collect_expr_filters(cond) + collect_list_filters(body)
      end
      branch_calls + collect_body_filters(node.orelse)
    end

    private def self.collect_for_filters(node : KrikriJinja::Nodes::ForNode) : Array({String, Int32})
      collect_expr_filters(node.iter) + collect_opt_expr_filters(node.test) +
        collect_list_filters(node.body) + collect_body_filters(node.orelse)
    end

    # The less common template-level node kinds (named blocks, macros,
    # with/import/include/...) - split out only to keep each walker's
    # cyclomatic complexity at the ameba gate.
    private def self.collect_template_rest_filters(node : KrikriJinja::Nodes::Node) : Array({String, Int32})
      case node
      when KrikriJinja::Nodes::SetNode
        collect_set_filters(node)
      when KrikriJinja::Nodes::BlockNode
        collect_list_filters(node.body)
      when KrikriJinja::Nodes::MacroNode
        collect_macro_filters(node)
      when KrikriJinja::Nodes::CallNode
        collect_call_filters(node)
      when KrikriJinja::Nodes::WithNode
        collect_with_filters(node)
      when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
        collect_expr_filters(node.template)
      when KrikriJinja::Nodes::DoNode
        collect_expr_filters(node.expr)
      when KrikriJinja::Nodes::AutoescapeNode
        collect_list_filters(node.body)
      else
        [] of {String, Int32}
      end
    end

    private def self.collect_set_filters(node : KrikriJinja::Nodes::SetNode) : Array({String, Int32})
      block_filter = if name = node.filter_name
                       [{name, node.line}]
                     else
                       [] of {String, Int32}
                     end
      block_filter + collect_args_filters(node.filter_args, node.filter_kwargs) +
        collect_expr_filters(node.expr) + collect_opt_expr_filters(node.attr_target) +
        collect_body_filters(node.body)
    end

    private def self.collect_macro_filters(node : KrikriJinja::Nodes::MacroNode) : Array({String, Int32})
      param_defaults = node.params.flat_map { |(_, default)| collect_opt_expr_filters(default) }
      collect_list_filters(node.body) + param_defaults
    end

    private def self.collect_call_filters(node : KrikriJinja::Nodes::CallNode) : Array({String, Int32})
      collect_expr_filters(node.macro_expr) + collect_args_filters(node.args, node.kwargs) +
        collect_body_filters(node.body)
    end

    private def self.collect_with_filters(node : KrikriJinja::Nodes::WithNode) : Array({String, Int32})
      node.bindings.flat_map { |(_, value)| collect_expr_filters(value) } +
        collect_list_filters(node.body)
    end

    private def self.collect_expr_filters(expr : KrikriJinja::Nodes::ExprNode) : Array({String, Int32})
      case expr
      when KrikriJinja::Nodes::FilterNode
        [{expr.name, expr.line}] + collect_expr_filters(expr.target) +
          collect_args_filters(expr.args, expr.kwargs)
      when KrikriJinja::Nodes::ConstNode, KrikriJinja::Nodes::NameNode, KrikriJinja::Nodes::InTestNode
        [] of {String, Int32}
      when KrikriJinja::Nodes::ListExprNode
        expr.items.flat_map { |item| collect_expr_filters(item) }
      when KrikriJinja::Nodes::TupleExprNode
        expr.items.flat_map { |item| collect_expr_filters(item) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.flat_map { |key| collect_expr_filters(key) } +
          expr.values.flat_map { |value| collect_expr_filters(value) }
      when KrikriJinja::Nodes::BinOpNode
        collect_expr_filters(expr.left) + collect_expr_filters(expr.right)
      when KrikriJinja::Nodes::UnaryOpNode
        collect_expr_filters(expr.operand)
      when KrikriJinja::Nodes::CompareNode
        collect_expr_filters(expr.left) +
          expr.comparators.flat_map { |comparator| collect_expr_filters(comparator) }
      else
        collect_expr_rest_filters(expr)
      end
    end

    private def self.collect_expr_rest_filters(expr : KrikriJinja::Nodes::ExprNode) : Array({String, Int32})
      case expr
      when KrikriJinja::Nodes::TestNode
        # A test itself (`x is defined`) does NOT build the filter set in
        # real ansible - live-verified: `{{ 1 is defined }}` prints no
        # warning while `{{ [1, 2] | first }}` does - but a filter nested
        # inside the test's target/arguments does.
        collect_expr_filters(expr.target) + collect_args_filters(expr.args, expr.kwargs)
      when KrikriJinja::Nodes::GetattrNode
        collect_expr_filters(expr.obj)
      when KrikriJinja::Nodes::GetitemNode
        collect_expr_filters(expr.obj) + collect_expr_filters(expr.key)
      when KrikriJinja::Nodes::SliceNode
        collect_slice_filters(expr)
      when KrikriJinja::Nodes::CallExprNode
        collect_expr_filters(expr.func) + collect_args_filters(expr.args, expr.kwargs)
      when KrikriJinja::Nodes::CondExprNode
        collect_cond_filters(expr)
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.flat_map { |part| collect_expr_filters(part) }
      else
        [] of {String, Int32}
      end
    end

    private def self.collect_slice_filters(expr : KrikriJinja::Nodes::SliceNode) : Array({String, Int32})
      collect_expr_filters(expr.obj) + collect_opt_expr_filters(expr.start) +
        collect_opt_expr_filters(expr.stop) + collect_opt_expr_filters(expr.step)
    end

    private def self.collect_cond_filters(expr : KrikriJinja::Nodes::CondExprNode) : Array({String, Int32})
      collect_expr_filters(expr.test) + collect_expr_filters(expr.truthy) +
        collect_opt_expr_filters(expr.falsy)
    end

    # Nilable slots (an `{% if %}`/`{% for %}` `{% else %}` body, a
    # `{% set %}`/`{% call %}` body, the nilable `{% for %}` inline
    # test / slice bound / macro default / condexpr falsy arm) contribute
    # exactly when they carry a filter call; the non-nilable trio siblings
    # keep every collector's `+` chain at the ameba gate.
    private def self.collect_body_filters(body : Array(KrikriJinja::Nodes::Node)?) : Array({String, Int32})
      body.try { |list| collect_list_filters(list) } || [] of {String, Int32}
    end

    private def self.collect_list_filters(body : Array(KrikriJinja::Nodes::Node)) : Array({String, Int32})
      body.flat_map { |child| collect_node_filters(child) }
    end

    private def self.collect_opt_expr_filters(expr : KrikriJinja::Nodes::ExprNode?) : Array({String, Int32})
      expr.try { |sub| collect_expr_filters(sub) } || [] of {String, Int32}
    end

    private def self.collect_args_filters(args : Array(KrikriJinja::Nodes::ExprNode),
                                          kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode))) : Array({String, Int32})
      args.flat_map { |arg| collect_expr_filters(arg) } +
        kwargs.flat_map { |(_, value)| collect_expr_filters(value) }
    end

    # The soft-frame-aware twins of the collectors above: the same walk,
    # but a FilterNode is kept only when its frame is not soft (the
    # `soft` argument mirrors compiler.py's Frame.soft_frame).
    private def self.compile_frame_filters(node : KrikriJinja::Nodes::Node,
                                           soft : Bool) : Array({String, Int32})
      case node
      when KrikriJinja::Nodes::IfNode
        # visit_If: if_frame = frame.soft() covers the test, every elif
        # and the else body - soft no matter what frame the if sits in
        node.branches.flat_map { |(_, body)| compile_body_filters(body, true) } +
          compile_body_filters(node.orelse, true)
      when KrikriJinja::Nodes::ForNode
        # visit_For: the iter is visited with the ENCLOSING frame, but
        # the inline test and the body/else get frame.inner() frames
        # whose constructor resets soft_frame to False
        compile_expr_filters(node.iter, soft) +
          compile_opt_expr_filters(node.test, false) +
          compile_body_filters(node.body, false) +
          compile_body_filters(node.orelse, false)
      when KrikriJinja::Nodes::SetNode
        # a set BLOCK is an AssignBlock inner frame; a plain `{% set %}`
        # visits its expressions with the frame it sits in
        set_soft = node.body ? false : soft
        block_filter = node.filter_name.try { |name| [{name, node.line}] } || [] of {String, Int32}
        block_filter + compile_args_filters(node.filter_args, node.filter_kwargs, set_soft) +
          compile_expr_filters(node.expr, set_soft) +
          compile_opt_expr_filters(node.attr_target, set_soft) +
          compile_body_filters(node.body, set_soft)
      when KrikriJinja::Nodes::CallNode
        # the call itself is visited with the enclosing frame, the
        # macro body (call block) is a macro_body inner frame
        compile_expr_filters(node.macro_expr, soft) +
          compile_args_filters(node.args, node.kwargs, soft) +
          compile_body_filters(node.body, false)
      when KrikriJinja::Nodes::WithNode
        # visit_With: the values are visited with the ENCLOSING frame,
        # the body with the inner with_frame
        node.bindings.flat_map { |(_, value)| compile_expr_filters(value, soft) } +
          compile_body_filters(node.body, false)
      when KrikriJinja::Nodes::FilterBlockNode
        # visit_FilterBlock: even the filter expression is visited with
        # the inner filter_frame
        compile_expr_filters(node.filter, false) + compile_body_filters(node.body, false)
      when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::AutoescapeNode
        compile_body_filters(node.body, false)
      when KrikriJinja::Nodes::MacroNode
        # macro_body's inner frame - a macro's filters resolve when the
        # macro is DEFINED, not when it is called
        node.params.flat_map { |(_, default)| compile_opt_expr_filters(default, false) } +
          compile_body_filters(node.body, false)
      else
        compile_frame_rest_filters(node, soft)
      end
    end

    private def self.compile_frame_rest_filters(node : KrikriJinja::Nodes::Node,
                                                soft : Bool) : Array({String, Int32})
      case node
      when KrikriJinja::Nodes::TemplateNode
        compile_body_filters(node.body, soft)
      when KrikriJinja::Nodes::OutputNode
        compile_expr_filters(node.expr, soft)
      when KrikriJinja::Nodes::DoNode
        compile_expr_filters(node.expr, soft)
      when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
        compile_expr_filters(node.template, soft)
      else
        [] of {String, Int32}
      end
    end

    private def self.compile_body_filters(body : Array(KrikriJinja::Nodes::Node)?,
                                          soft : Bool) : Array({String, Int32})
      body.try { |list| compile_list_filters(list, soft) } || [] of {String, Int32}
    end

    private def self.compile_list_filters(body : Array(KrikriJinja::Nodes::Node),
                                          soft : Bool) : Array({String, Int32})
      body.flat_map { |child| compile_frame_filters(child, soft) }
    end

    private def self.compile_opt_expr_filters(expr : KrikriJinja::Nodes::ExprNode?,
                                              soft : Bool) : Array({String, Int32})
      expr.try { |sub| compile_expr_filters(sub, soft) } || [] of {String, Int32}
    end

    private def self.compile_args_filters(args : Array(KrikriJinja::Nodes::ExprNode),
                                          kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                                          soft : Bool) : Array({String, Int32})
      args.flat_map { |arg| compile_expr_filters(arg, soft) } +
        kwargs.flat_map { |(_, value)| compile_expr_filters(value, soft) }
    end

    # Inside an expression subtree softness can only CHANGE at a
    # conditional expression (visit_CondExpr softens its whole subtree
    # including the test); a soft frame stays soft for everything below
    # it, so a soft expression defers every filter it holds.
    private def self.compile_expr_filters(expr : KrikriJinja::Nodes::ExprNode,
                                          soft : Bool) : Array({String, Int32})
      return [] of {String, Int32} if soft
      case expr
      when KrikriJinja::Nodes::CondExprNode
        # frame = frame.soft() before the test and both arms are visited,
        # so nothing in a conditional expression resolves at compile time
        [] of {String, Int32}
      when KrikriJinja::Nodes::FilterNode
        [{expr.name, expr.line}] + compile_expr_filters(expr.target, false) +
          compile_args_filters(expr.args, expr.kwargs, false)
      when KrikriJinja::Nodes::ConstNode, KrikriJinja::Nodes::NameNode, KrikriJinja::Nodes::InTestNode
        [] of {String, Int32}
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.flat_map { |item| compile_expr_filters(item, false) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.flat_map { |key| compile_expr_filters(key, false) } +
          expr.values.flat_map { |value| compile_expr_filters(value, false) }
      when KrikriJinja::Nodes::BinOpNode
        compile_expr_filters(expr.left, false) + compile_expr_filters(expr.right, false)
      when KrikriJinja::Nodes::UnaryOpNode
        compile_expr_filters(expr.operand, false)
      when KrikriJinja::Nodes::CompareNode
        compile_expr_filters(expr.left, false) +
          expr.comparators.flat_map { |comparator| compile_expr_filters(comparator, false) }
      else
        compile_expr_rest_filters(expr)
      end
    end

    private def self.compile_expr_rest_filters(expr : KrikriJinja::Nodes::ExprNode) : Array({String, Int32})
      case expr
      when KrikriJinja::Nodes::TestNode
        compile_expr_filters(expr.target, false) + compile_args_filters(expr.args, expr.kwargs, false)
      when KrikriJinja::Nodes::GetattrNode
        compile_expr_filters(expr.obj, false)
      when KrikriJinja::Nodes::GetitemNode
        compile_expr_filters(expr.obj, false) + compile_expr_filters(expr.key, false)
      when KrikriJinja::Nodes::SliceNode
        compile_expr_filters(expr.obj, false) + compile_opt_expr_filters(expr.start, false) +
          compile_opt_expr_filters(expr.stop, false) + compile_opt_expr_filters(expr.step, false)
      when KrikriJinja::Nodes::CallExprNode
        compile_expr_filters(expr.func, false) + compile_args_filters(expr.args, expr.kwargs, false)
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.flat_map { |part| compile_expr_filters(part, false) }
      else
        [] of {String, Int32}
      end
    end

    # The callback_plugins twin (issue #596: ovirt.disaster-recovery
    # 1.3.0's stdout.py has `from __future__ import` after other imports ->
    # SyntaxError). Ansible's callback loader imports a role's
    # callback_plugins/*.py EAGERLY at role load, so the warning fires at
    # playbook load time - before the first PLAY banner - and only for
    # roles loaded STATICALLY (play roles:, import_role:, and their meta
    # dependencies); a role reached only through include_role: prints
    # nothing (live-verified vs 2.19.11). Directory-scoped so a role loaded
    # twice costs one scan; per-file warning dedup comes from filter_names'
    # once-per-file cache.
    @@scanned_callback_dirs = Set(String).new

    # Emits Ansible's "Skipping plugin" warning for a role's unloadable
    # callback_plugins/*.py at the static role load (for krikri's parser,
    # playbook parse time, before any PLAY output). Reuses the filter
    # wrapper's import check: a file that fails to import is reported
    # skipped with str(exc); a VALID callback file imports cleanly and
    # contributes no filter names (find_sources never consults
    # callback_plugins/ roots), so nothing is registered or executed beyond
    # Ansible's own load-time import check.
    def warn_unloadable_role_callback_plugins(role_path : String, collection_name : String? = nil) : Nil
      # Collection-hosted roles resolve plugins through their collection,
      # not role-adjacent directories - same gate as
      # register_role_plugin_roots.
      return if collection_name
      dir = File.join(role_path, "callback_plugins")
      @@scan_mutex.synchronize do
        return if @@scanned_callback_dirs.includes?(dir)
        @@scanned_callback_dirs << dir
      end
      return unless Dir.exists?(dir)
      files = py_sources_in(dir)
      filter_names(files) unless files.empty?
    end

    # Test teardown support for the registry scan trigger touches: a spec
    # that registers a fixture role would otherwise keep it reachable from
    # EVERY later marker-bearing render in the suite process (the trigger
    # consults the loaded-role registry), so specs must deregister their
    # fixtures and their scanned-dir coverage before finishing.
    def unregister_role_plugin_roots_under(base_path : String) : Nil
      @@plugin_roots_mutex.synchronize do
        @@loaded_role_plugin_roots.each_value do |roots|
          roots.reject! { |dir| dir.starts_with?(base_path) }
        end
        @@loaded_role_plugin_roots.reject! { |_, roots| roots.empty? }
      end
      @@scan_mutex.synchronize do
        @@scanned_filter_dirs.reject! { |dir| dir.starts_with?(base_path) }
        @@scanned_callback_dirs.reject! { |dir| dir.starts_with?(base_path) }
      end
    end

    # Every direct `.py` child under a plugin directory. Ansible loads
    # ALL files in a plugin directory, not name-matched ones, so there
    # is no per-filter filename check here the way a module's
    # `library/<name>.py` lookup has. Sorted like Ansible's PluginLoader
    # enumerates a plugin directory (live-verified vs 2.21.6 with two
    # unloadable files created in reverse order): the scan order is the
    # order the load's [WARNING]/[DEPRECATION WARNING] lines print in,
    # and last-import-wins name precedence follows it.
    private def py_sources_in(root : String) : Array(String)
      sources = [] of String
      Dir.children(root).sort!.each do |entry|
        next unless entry.ends_with?(".py")
        path = File.join(root, entry)
        sources << path if File.file?(path)
      end
      sources
    end

    def loaded_role_roots(subdir : String) : Array(String)
      @@plugin_roots_mutex.synchronize do
        @@loaded_role_plugin_roots[subdir]?.try(&.dup) || [] of String
      end
    end

    # Ansible's configured plugin directories for *subdir*, the trees its
    # PluginLoader consults AFTER the role/playbook extra dirs (loader.py's
    # _get_paths_with_context puts `_extra_dirs` ahead of the config paths).
    # ANSIBLE_<TYPE>_PLUGINS is a PATH-separated list that REPLACES the
    # defaults (config type pathspec, live-verified against
    # ansible-playbook 2.19.11, issue #793); when unset the defaults are
    # $ANSIBLE_HOME/plugins/<subdir> and /usr/share/ansible/plugins/<subdir>,
    # ANSIBLE_HOME itself defaulting to `~/.ansible`. krikri has no ansible.cfg
    # INI parser (see krikri-playbook.cr), so the ini keys (`filter_plugins =`)
    # stay unsupported - env only, like the other ANSIBLE_* settings krikri
    # reads.
    def configured_roots(subdir : String, env_var : String) : Array(String)
      if custom = ENV[env_var]?
        return custom.split(':').map(&.strip).reject(&.empty?).map { |entry| resolve_configured_root(entry) }
      end
      roots = [] of String
      if home = ansible_home
        roots << File.join(home, "plugins", subdir)
      end
      roots << "/usr/share/ansible/plugins/#{subdir}"
      roots
    end

    # Ansible resolves a relative entry in a path-list setting like
    # ANSIBLE_STRATEGY_PLUGINS against the directory ansible-playbook was
    # INVOKED from (config is loaded at startup, before any playbook path
    # is known), live-verified against 2.21.6 with a playbook in a
    # subdirectory and `ANSIBLE_STRATEGY_PLUGINS=./strategy_plugins`.
    # krikri-playbook chdirs into the playbook's directory, so resolving
    # against Dir.current at this point would re-base every such entry
    # (issue #1460); invocation_dir is captured before that chdir.
    private def resolve_configured_root(entry : String) : String
      File.expand_path(expand_home(entry), invocation_dir)
    end

    # The directory krikri-playbook started in, before it chdirs into the
    # playbook's directory. Lazily falls back to Dir.current for callers
    # that never chdir (the unit tests, the lint CLI).
    @@invocation_dir : String? = nil
    INVOCATION_DIR_MUTEX = Mutex.new

    def invocation_dir : String
      INVOCATION_DIR_MUTEX.synchronize { @@invocation_dir ||= Dir.current }
    end

    def invocation_dir=(dir : String?)
      INVOCATION_DIR_MUTEX.synchronize do
        @@invocation_dir = dir.try { |value| File.expand_path(value) }
      end
    end

    # ANSIBLE_HOME's own default is `~/.ansible`; a `~`-relative override is
    # expanded the way ansible's path-typed setting does.
    def ansible_home : String?
      if custom = ENV["ANSIBLE_HOME"]?
        return expand_home(custom)
      end
      home = home_dir || return nil
      File.join(home, ".ansible")
    end

    def home_dir : String?
      ENV["HOME"]? || ENV["USERPROFILE"]?
    end

    # ansible resolves `~` in its pathlist settings (ConfigManager's
    # resolve_path); a `~/filters` entry would otherwise never match.
    def expand_home(entry : String) : String
      home = home_dir
      return entry unless home
      return home if entry == "~"
      return File.join(home, entry[2..]) if entry.starts_with?("~/")
      entry
    end

    # Finds every `.py` file under the role's own `filter_plugins/`, the
    # `filter_plugins/` of every role LOADED so far this run, the
    # playbook-adjacent `filter_plugins/`, plus Ansible's configured filter
    # dirs (issue #793). Ansible loads ALL files in a plugin directory, not
    # name-matched ones, so there is no per-filter filename check. Empty when
    # no root exists.
    def find_sources(role_path : String?, playbook_dir : String?) : Array(String)
      roots = [] of String
      # The configured dirs come LAST in ansible's search order, and this
      # list is consumed by the wrapper's last-import-wins name dict, so
      # they go first here: a filter a role/playbook also defines keeps
      # winning (live-verified vs 2.19.11, issue #793).
      roots.concat(configured_roots("filter", "ANSIBLE_FILTER_PLUGINS"))
      roots << File.join(role_path, "filter_plugins") if role_path && !role_path.empty?
      roots.concat(loaded_role_roots("filter_plugins"))
      roots << File.join(playbook_dir, "filter_plugins") if playbook_dir && !playbook_dir.empty?

      sources = [] of String
      roots.each do |root|
        sources.concat(py_sources_in(root)) if Dir.exists?(root)
      end
      sources.uniq
    end

    # Retries ONLY an environment-level spawn failure (Krikri::SpawnError,
    # issue #675) on the read-only "list" introspection: three attempts with
    # a growing gap (issue #695). A wrapper that RAN (ok:false, nonzero exit,
    # unparseable output) or a controller with no python3 is returned as-is
    # with NO retry; the result is never cached by filter_names, so a
    # still-failing lookup is retried on the next render. The exhausted
    # SpawnError propagates - filter_names turns it into the stderr
    # introspection warning. The "call" action is never routed through here,
    # since a filter may have side effects.
    private def run_wrapper_retrying(payload) : WrapperAnswer
      run_wrapper(payload)
    rescue ex : SpawnError
      err = ex
      {0.05, 0.2}.each do |gap|
        sleep gap.seconds
        begin
          return run_wrapper(payload)
        rescue exception : SpawnError
          err = exception
        end
      end
      raise err
    end

    # The CONTROLLER's own python3 - the interpreter Ansible needs
    # on the controller anyway (same detection pattern facts_gatherer
    # uses for its controller-side needs).
    def python_executable : String?
      ControllerPython.executable
    end

    # Whether *name* is exposed by any of *sources*' FilterModule classes.
    # filter_names caches per source file (keyed by path, invalidated by
    # mtime), so a `when:` clause's repeated pre-pass does not respawn
    # python3.
    def defines_filter?(name : String, sources : Array(String)) : Bool
      filter_names(sources).includes?(name)
    end

    # The set of filter names exposed across *sources*. A source file that
    # fails to introspect (syntax error, no python3, a `filters()` that
    # raises) contributes no names - never raises. A file whose import raises
    # gets Ansible's "Skipping plugin" warning (one stderr line per
    # unloadable file, emitted on a cache miss, once per file per process).
    #
    # Only a wrapper that actually ANSWERED ({"ok": true}) is cached; a
    # wrapper-level failure (python3 unspawnable, an ok:false crash) is not,
    # so a transient spawn hiccup does not permanently turn later lookups
    # into "No filter named" (issue #675). An UNLOADABLE file (import error)
    # caches as empty: that answer is final and keeps the warning
    # once-per-process.
    def filter_names(sources : Array(String)) : Set(String)
      names = Set(String).new
      deprecations = [] of String
      worker_noise = ""
      sources.each do |path|
        mtime = (File.info(path).modification_time.to_unix_ms rescue nil)
        next unless mtime

        if cached = @@names_cache[path]?
          if cached[0] == mtime
            cached[1].each { |cached_name| names << cached_name }
            next
          end
        end

        worker_noise += load_filter_source(path, mtime, names, deprecations)
      end
      deprecations.each { |line| emit_import_deprecation(line) }
      emit_worker_stream_noise(worker_noise)
      names
    end

    private def load_filter_source(path : String, mtime : Int64, names : Set(String),
                                   deprecations : Array(String)) : String
      answer = begin
        run_wrapper_retrying({
          "action" => "list",
          "paths"  => [path],
        })
      rescue ex : SpawnError
        # The introspection path has no exception to carry the spawn
        # failure's text, so stderr is the diagnosability channel.
        emit_spawn_warning(path, ex.message || "unknown spawn failure")
        nil
      end
      worker_noise = ""
      if captured = answer.try(&.captured)
        worker_noise = worker_stream_noise(captured)
      end
      # A plugin importing ansible.errors before _text fires its
      # deprecation straight to the wrapper's stderr (controller
      # context), so it arrives with the response instead of in the
      # replayed display block. Buffer it with the other load
      # deprecations so the skip warning still prints first, as real's
      # TaskExecutor orders a task's warnings ahead of deprecations.
      deprecations.concat(answer.try(&.stderr_deprecations) || [] of String)
      result = answer.try(&.json)
      set = Set(String).new
      if result && result["ok"]?.try(&.as_bool?)
        result["names"]?.try(&.as_a?).try do |exposed|
          exposed.each { |exposed_name| set << exposed_name.to_s }
        end
        if skipped = result["skipped"]?.try(&.as_a?)
          skipped.each do |entry|
            error = entry["error"]?.try(&.as_s?) || "unknown error"
            PluginLoadWarning.emit_skip_warning(path, error)
          end
        end
        # Real prints every [WARNING] of the load pass first and the
        # deprecations second: the deprecations are buffered and emitted
        # after the whole scan, in the sorted file order they fired in
        # (live-verified vs 2.21.6 with two unloadable files beside one
        # good file - issue #1180).
        deprecations.concat(display_deprecation_lines(result))
        deprecations.concat(text_import_deprecation_lines(result))
        @@names_cache[path] = {mtime, set}
      end
      set.each { |set_name| names << set_name }
      worker_noise
    end

    # Invokes filter *name* from *sources* with the Jinja operand
    # *value* and its resolved arguments, returning the structured
    # result. Raises FilterError when the filter is not found or the
    # invocation fails (callers degrade to the plain unknown-filter
    # error).
    def call_filter(name : String, sources : Array(String), value : JSON::Any,
                    args : Array(JSON::Any), kwargs : Hash(String, JSON::Any),
                    vars : Hash(String, JSON::Any)? = nil) : JSON::Any
      answer = begin
        run_wrapper({
          "action" => "call",
          "paths"  => sources,
          "name"   => name,
          "value"  => value,
          "args"   => args,
          "kwargs" => kwargs,
          "vars"   => vars,
          # Which string in value/args/kwargs stands for Ansible's `omit`
          # magic variable - the wrapper swaps it for the `_OmitType`
          # singleton real passes to a plugin (issue #2282).
          "omit" => Krikri::OMIT_SENTINEL,
        })
      rescue ex : SpawnError
        # The wrapper never RAN - not "produced no result" - so carry the
        # spawn text into the FilterError.
        raise FilterError.new("filter plugin wrapper failed to spawn: #{ex.message}")
      end
      answer.stderr_deprecations.each { |text| emit_import_deprecation(text) }
      if captured = answer.captured
        emit_worker_stream_noise(worker_stream_noise(captured))
      end
      result = answer.json
      raise FilterError.new("filter plugin wrapper produced no result (is python3 available?)") unless result
      # The call path re-imports the plugin files in a fresh process, so a
      # first dispatch before any "list" introspection still reports the
      # import's deprecations (the run-wide dedup keeps it one-per-text).
      emit_display_deprecations(result)
      unless result["ok"]?.try(&.as_bool?)
        detail = result["error"]?.try(&.as_s?) || "unknown error"
        raise FilterError.new(PluginFailure.message("filter", name, detail))
      end
      result["result"]? || JSON::Any.new(nil)
    end

    @@names_cache = Hash(String, {Int64, Set(String)}).new

    # Where warning lines go when a spec captures them - forwarding to the
    # shared sink keeps the old per-runner seam working now that every
    # plugin loader emits through PluginLoadWarning.
    def self.warning_sink : IO?
      PluginLoadWarning.warning_sink
    end

    def self.warning_sink=(io : IO?)
      PluginLoadWarning.warning_sink = io
    end

    private def emit_spawn_warning(path : String, error : String) : Nil
      (PluginLoadWarning.warning_sink || STDERR).puts "[WARNING]: Filter plugin introspection failed (#{File.expand_path(path)}): #{error}"
    end

    # The `[DEPRECATION WARNING]: ` prefix ControllerPython#stderr_deprecations
    # keys on: those lines are replayed through Display, so in real they
    # reach the controller over the worker's queue and never land in its own
    # stderr buffer.
    DEPRECATION_LINE_MARKER = "[DEPRECATION WARNING]: "

    # WorkerProcess._run reports the first 256 characters of whatever a
    # worker's own stderr collected, indented four spaces
    # (ansible/executor/process/worker.py).
    WORKER_STREAM_LIMIT = 256

    # The task a controller-side write belongs to, as real's worker formats it:
    # the host it ran for and the task's own label (`TASK: <role> : <name>`).
    # The label is a proc because rendering a templated `name:` builds a whole
    # vars context, and the overwhelming majority of names need none.
    record WorkerTask, host_name : String, label : Proc(String)

    # Fiber-scoped stack of the tasks being executed, innermost last - the
    # same per-fiber shape the substitutor's render state uses, so a nested
    # task (a block's child, an included role) names itself and then restores
    # its parent's.
    @@worker_tasks = {} of Fiber => Array(WorkerTask)

    def with_worker_task(host_name : String, label : Proc(String), &) : Nil
      stack = (@@worker_tasks[Fiber.current] ||= [] of WorkerTask)
      stack.push(WorkerTask.new(host_name, label))
      begin
        yield
      ensure
        stack.pop
      end
    end

    # Everything the plugin files wrote straight to the wrapper's stderr, minus
    # the deprecation lines replayed through Display (see the marker above).
    # This is what real reports as a WorkerProcess warning: a role-local filter
    # plugin's import IS a controller-side write, so its SyntaxWarning or bare
    # stderr print used to vanish here while real printed it under the task
    # that first loaded the plugin (issue #2206).
    private def worker_stream_noise(captured : ControllerPython::Captured) : String
      captured[:stderr].lines(chomp: false).reject do |line|
        line.includes?(DEPRECATION_LINE_MARKER) || line.includes?(DeprecationHint::HINT_TEXT)
      end.join
    end

    # Real only produces this warning for a worker's own stream, so a write
    # outside any task (a play- or inventory-level render) stays silent - which
    # is also where krikri's controller-side plugins run without a task around
    # them.
    private def emit_worker_stream_noise(noise : String) : Nil
      return if noise.empty?
      task = @@worker_tasks[Fiber.current]?.try(&.last?)
      return unless task
      label = worker_task_label(task)
      return unless label
      stream = noise[0, WORKER_STREAM_LIMIT]
      return if stream.empty?
      ResultDisplay.emit_display_warning(
        "WorkerProcess for [#{task.host_name}/#{label}] errantly sent data directly to stderr instead of using Display:\n" \
        "#{indent_worker_stream(stream)}")
    end

    # textwrap.indent's default predicate: only lines that carry content get
    # the four spaces, so a blank line inside the text stays blank.
    private def indent_worker_stream(text : String) : String
      text.lines(chomp: false).map { |line| line.strip.empty? ? line : "    #{line}" }.join
    end

    # Rendering a templated `name:` can look a filter up and so write to stderr
    # again; without the task popped that write would demand the very label
    # being built. The popped task is restored no matter how the render ends.
    private def worker_task_label(task : WorkerTask) : String?
      stack = @@worker_tasks[Fiber.current]?
      popped = stack.try(&.pop?)
      begin
        task.label.call
      ensure
        stack.try(&.push(popped)) if popped
      end
    end

    # The wrapper replays a plugin file's IMPORT-time deprecations (e.g.
    # `from ansible.module_utils._text import to_bytes`) through ansible's own
    # Display and ships the text back as its "display" field: a wrapper
    # process is not ansible's controller, and module_utils' deprecate() only
    # reaches stderr via Display inside the ansible-playbook process.
    private def emit_display_deprecations(result : JSON::Any) : Nil
      display_deprecation_lines(result).each do |line|
        ResultDisplay.emit_core_deprecation(line)
      end
      text_import_deprecation_lines(result).each do |line|
        ResultDisplay.emit_core_deprecation(line)
      end
    end

    # The [DEPRECATION WARNING] texts in the wrapper's replayed display
    # text, without the prefix - the list pass batches them so they print
    # after the pass's [WARNING] lines, as real's display orders them.
    private def display_deprecation_lines(result : JSON::Any) : Array(String)
      text = result["display"]?.try(&.as_s?) || return [] of String
      lines = [] of String
      text.each_line do |line|
        next unless line.starts_with?(DEPRECATION_LINE_MARKER)
        lines << line.lchop(DEPRECATION_LINE_MARKER)
      end
      lines
    end

    # The deprecated `ansible.module_utils._text` names the wrapper saw a
    # plugin import under an ansible-core that predates 2.21's deprecating
    # shim (see the wrapper's _record_text_imports), formatted with the
    # 2.21.6 wording real prints - the parity target's own text, which the
    # installed interpreter's Display would otherwise word differently.
    private def text_import_deprecation_lines(result : JSON::Any) : Array(String)
      symbols = result["text_imports"]?.try(&.as_a?) || return [] of String
      symbols.compact_map do |symbol|
        name = symbol.as_s?
        ModuleUtilsDeprecations.text_import_deprecation_text(name) if name
      end
    end

    # One wrapper round trip: the parsed response, nil when the wrapper RAN but
    # did not answer, plus the process's captured streams so a caller can
    # report what the plugin files wrote straight to stderr (real's
    # WorkerProcess warning - see #emit_worker_stream_noise).
    record WrapperAnswer, json : JSON::Any?, captured : ControllerPython::Captured?, stderr_deprecations : Array(String)

    # Runs the wrapper script below against one request. Returns nil json when
    # the wrapper RAN but did not answer (nonzero exit, unparseable output, a
    # post-spawn I/O failure), and raises Krikri::SpawnError only when python3
    # could not be spawned at all - LocalExecutor's #704 rule, so a wrapper
    # that ran is never reclassified as a spawn failure.
    private def run_wrapper(payload) : WrapperAnswer
      # wire_json: a bigint marker must reach the filter as a
      # real Python int, the way Ansible passes its own int objects.
      # ControllerPython retries an interpreter that answered "ansible is
      # not importable" under the one ansible-playbook itself runs under
      # (issue #778: the plain python3 on PATH need not have ansible).
      captured = ControllerPython.run_wrapper(python_executable, WRAPPER,
        Krikri.wire_json(payload.to_json))
      return WrapperAnswer.new(nil, captured, [] of String) unless captured
      return WrapperAnswer.new(nil, captured, [] of String) unless captured[:status].success?

      # BigJson, not JSON.parse: a filter result with an integer wider
      # than Int64 made plain JSON.parse raise "Invalid Int64".
      parsed = (Krikri::BigJson.parse(captured[:stdout], escape_user_strings: true) rescue nil)
      return WrapperAnswer.new(nil, captured, [] of String) unless parsed && parsed.as_h?
      # The import's controller-context deprecations (see
      # ControllerPython#stderr_deprecations) are on stderr only and belong
      # to the load response - the caller orders them after the skip
      # warnings real's load pass prints first.
      WrapperAnswer.new(parsed, captured, ControllerPython.stderr_deprecations(captured))
    end

    # The controller-side wrapper: imports each plugin file, merges
    # every FilterModule class's `filters()` dict, then either reports
    # the merged names ("list") or invokes the requested filter with
    # the JSON-encoded operand and arguments ("call") and prints the
    # JSON-encoded result. A file that fails to import is reported in
    # the "skipped" list instead of failing the whole response - Ansible
    # keeps loading a directory's remaining plugin files and warns on
    # stderr for the one that failed, so the skip arrives as data on
    # stdout and the Crystal side turns it into that stderr line.
    # Always responds with a single-line JSON object
    # ({"ok": true, ...} / {"ok": false, kind, error}), so a plugin
    # that prints its own noise cannot corrupt the protocol - only the
    # LAST line of stdout is parsed.
    WRAPPER = <<-PYTHON
      import importlib.util
      import io
      import json
      import os
      import sys


      _loaded = []

      try:
          from ansible.module_utils.common import warnings as _ansible_warnings
      except Exception:
          _ansible_warnings = None


      _TEXT_IMPORT_NAMES = ("to_bytes", "to_native", "to_text")
      _text_imports = []


      def _record_text_imports():
          # ansible-core 2.21 serves ansible.module_utils._text as a shim whose
          # module-level __getattr__ deprecates each name imported from it, and
          # _display_deprecations replays those entries through Display. An
          # OLDER ansible-core carries the same names as plain attributes, so
          # such an import records nothing and the 2.21 lines real prints would
          # be missing. krikri's parity target is 2.21.6, so intercept the three
          # deprecated names and report the ones a plugin really imports; the
          # Crystal side formats the 2.21.6 text.
          try:
              import ansible.module_utils._text as _text_module
          except Exception:
              return
          if getattr(_text_module, "__getattr__", None) is not None:
              return
          stashed = {}
          for name in _TEXT_IMPORT_NAMES:
              if name in _text_module.__dict__:
                  stashed[name] = _text_module.__dict__.pop(name)

          def __getattr__(name):
              if name in stashed:
                  _text_imports.append(name)
                  return stashed[name]
              raise AttributeError(
                  "module %r has no attribute %r" % (_text_module.__name__, name))

          _text_module.__getattr__ = __getattr__


      def _display_deprecations():
          # Ansible shows a plugin import's module-level deprecations
          # (`from ansible.module_utils._text import to_bytes`) through its
          # own Display: module_utils' deprecate() reaches stderr only via
          # Display inside the ansible-playbook process, so replay the
          # entries the import left in _global_deprecations through the real
          # Display.deprecated (hint, wording and dedup included) with
          # stderr captured, and ship the text back in the response.
          if _ansible_warnings is None:
              return ""
          try:
              entries = list(_ansible_warnings._global_deprecations)
          except Exception:
              return ""
          if not entries:
              return ""
          try:
              from ansible.utils.display import Display
          except Exception:
              return ""
          buffer = io.StringIO()
          old_stderr = sys.stderr
          sys.stderr = buffer
          try:
              display = Display()
              for entry in entries:
                  display.deprecated(
                      msg=entry.event.msg, version=entry.version,
                      date=entry.date, deprecator=entry.deprecator,
                      help_text=entry.event.help_text)
          except Exception:
              return ""
          finally:
              sys.stderr = old_stderr
          return buffer.getvalue()


      def _with_deprecations(body):
          display = _display_deprecations()
          if display:
              body["display"] = display
          if _text_imports:
              body["text_imports"] = _text_imports
          return body


      def _respond(body, dumps_kwargs):
          sys.stdout.write(json.dumps(_with_deprecations(body), **dumps_kwargs))


      def _load_plugin(path):
          modname = "krikri_filter_%d" % len(_loaded)
          spec = importlib.util.spec_from_file_location(modname, path)
          if spec is None or spec.loader is None:
              raise ImportError("cannot load filter plugin: %s" % path)
          module = importlib.util.module_from_spec(spec)
          spec.loader.exec_module(module)
          _loaded.append(module)
          return module


      #{PythonPluginWrapper::PASS_ARG_SUPPORT}

      class _AnsibleTaggedStr(str):
          pass


      class _AnsibleTaggedInt(int):
          pass


      class _AnsibleTaggedFloat(float):
          pass


      class _AnsibleLazyTemplateList(list):
          pass


      class _AnsibleLazyTemplateDict(dict):
          pass


      def _tag_var(value):
          # Ansible 2.19+ data tagging wraps every value flowing from
          # play vars into a Python filter in a tagged subclass, so
          # `type(var).__name__` reports the tag, not the plain
          # builtin. The JSON-marshaled operand carries no provenance,
          # so all var-like operands are tagged here (ansible keeps
          # computed values like `v | upper` plain str - an accepted
          # approximation). bool cannot be tagged and None stays
          # NoneType in ansible, so both are left untouched; args and
          # kwargs are literal expressions, never tagged.
          if value is None or isinstance(value, bool):
              return value
          if isinstance(value, str):
              return _AnsibleTaggedStr(value)
          if isinstance(value, int):
              return _AnsibleTaggedInt(value)
          if isinstance(value, float):
              return _AnsibleTaggedFloat(value)
          if isinstance(value, list):
              return _AnsibleLazyTemplateList(_tag_var(item) for item in value)
          if isinstance(value, dict):
              return _AnsibleLazyTemplateDict(
                  (_tag_var(key), _tag_var(item)) for key, item in value.items())
          return value


      class _OmitType(object):
          # ansible-core 2.19+ hands `omit` to a Jinja plugin as this
          # singleton (ansible/_internal/_templating/_utils.py): an opaque,
          # truthy object with NO attributes whose repr is "<<Omit>>".
          # Filters written against the pre-2.19 `__omit_place_holder__<hash>`
          # STRING sentinel therefore crash on it - accelize.linux_kernel's
          # deb_kernel does `variant.startswith("__omit_place_holder__")` and
          # dies with "'_OmitType' object has no attribute 'startswith'"
          # (issue #2282, live-verified vs 2.21.6). The class name matters:
          # it is the type name in that AttributeError, so a replica is all
          # that is needed and this stays off ansible's private module path.
          __slots__ = ()

          def __repr__(self):
              return "<<Omit>>"


      _Omit = _OmitType()


      def _decode_omit(value, sentinel):
          # The Crystal side marks `omit` with its own sentinel string (the
          # JSON wire has no other way to spell it); real Ansible hands the
          # filter the Omit object instead, so swap it here, containers
          # included (`{{ x | f([omit]) }}`).
          if not sentinel:
              return value
          if isinstance(value, str):
              return _Omit if value == sentinel else value
          if isinstance(value, list):
              return [_decode_omit(item, sentinel) for item in value]
          if isinstance(value, dict):
              return dict((key, _decode_omit(item, sentinel))
                          for key, item in value.items())
          return value


      def _plugin_filters(path):
          module = _load_plugin(path)
          plugin_dir = os.path.dirname(os.path.abspath(path))
          if plugin_dir not in sys.path:
              sys.path.insert(0, plugin_dir)
          plugin_class = getattr(module, "FilterModule", None)
          if plugin_class is None:
              return {}
          # Ansible's own PluginLoader instantiates the plugin
          # class before calling filters() on the instance - a
          # filters() defined as a plain instance method (the common
          # spelling) fails with "missing self" when called on the
          # class directly.
          filters = plugin_class().filters()
          if not isinstance(filters, dict):
              return {}
          return filters


      def _serialize(value):
          if isinstance(value, (set, frozenset)):
              return list(value)
          if isinstance(value, bytes):
              return value.decode("utf-8", "replace")
          if hasattr(value, "__next__"):
              # A filter is free to return a generator - jinja2's own
              # do_unique does, and `| list` in the template consumes it.
              # The wrapper can only ship a JSON value, so materialize it
              # here; adding str(gen) instead would hand the caller a
              # memory address.
              return list(value)
          return str(value)


      def _load_all(paths):
          # Ansible's PluginLoader warns about a plugin file that fails
          # to import and keeps loading the rest, so one broken file
          # must not take down its siblings' filters.
          names = {}
          skipped = []
          for path in paths:
              try:
                  names.update(_plugin_filters(path))
              except Exception as exc:
                  skipped.append({"path": path, "error": str(exc)})
          return names, skipped


      def main():
          payload = json.loads(sys.stdin.read())
          _record_text_imports()
          names, skipped = _load_all(payload.get("paths", []))
          if payload.get("action") == "list":
              _respond({"ok": True, "names": sorted(names), "skipped": skipped}, {})
              return
          name = payload.get("name")
          func = names.get(name)
          if func is None:
              _respond({"ok": False, "kind": "not_found",
                        "error": "no filter named %s in the given plugin files" % name}, {})
              return
          call_args = _pass_args(func, payload.get("vars") or {})
          sentinel = payload.get("omit")
          call_args.append(_tag_var(_decode_omit(payload.get("value"), sentinel)))
          call_args.extend(_decode_omit(payload.get("args") or [], sentinel))
          kwargs = _decode_omit(payload.get("kwargs") or {}, sentinel)
          result = func(*call_args, **kwargs)
          _respond({"ok": True, "result": result}, {"default": _serialize})


      try:
          main()
      except Exception as exc:
          # str(exc) only: ansible-core 2.19 surfaces a raising filter's
          # error as the exception's own message ("The filter plugin 'x'
          # failed: No XRT version found for this OS"), never with the
          # python type name prefixed.
          body = {"ok": False, "kind": "error",
                  "error": str(exc)}
          sys.stdout.write(json.dumps(_with_deprecations(body)))
      PYTHON
  end
end
