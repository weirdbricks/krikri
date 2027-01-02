require "json"
require "krikri-jinja/krikri_jinja"

module Krikri
  module VariableSubstitutor
    # ansible-core 2.19+ keeps variable CONTAINERS lazy: templating one leaves
    # every member unrendered until an access reaches it, so a subscripted
    # read (`pdir[docker_compose_persona]`) renders only the selected member -
    # the sibling whose own value is `{{ ansible_env.HOME }}/.docker` never
    # runs, and prints no INJECT_FACTS_AS_VARS block (issue #2144,
    # live-verified against 2.21.6: a whole-value `{{ pdir }}` prints the
    # block at the first fact-reading member, while `{{ pdir.usr }}` prints it
    # only when `usr` itself is the member read).
    #
    # krikri renders a container WHOLE once an expression reads it (the
    # recursive re-templating in JinjaRenderer.prepare_var), so that laziness
    # is recovered here instead: the expression being evaluated is parsed for
    # the subscript path it reads each name through, and a member outside
    # every such path keeps the deprecations its own template would trip to
    # itself. Nothing about the rendered VALUES changes - only which reads
    # real ansible would have made, and therefore warned about.
    class ExpressionReadPaths
      @@scopes = {} of Fiber => Array(ExpressionReadPaths)

      @parsed = false
      @paths : Hash(String, Array(Array(String))?)?
      @operand_names : Set(String)?
      @root_chain : Bool? = nil
      @filter_root : Bool? = nil
      @member_preserving : Bool? = nil
      @list_operand_walks : Bool? = nil
      @filter_argument_undefined : Bool? = nil
      @node : KrikriJinja::Nodes::ExprNode?

      def initialize(@expr : String, @vars : Hash(String, JSON::Any))
        @node = nil
      end

      def initialize(@node : KrikriJinja::Nodes::ExprNode, @vars : Hash(String, JSON::Any))
        @expr = ""
      end

      def initialize(accesses : Hash(String, Array(Array(String))?), @vars : Hash(String, JSON::Any))
        @expr = ""
        @node = nil
        @parsed = true
        @paths = accesses
        @operand_names = Set(String).new
      end

      # Runs *block* with *accesses* (name -> subscript paths, nil for a
      # whole-value read) recorded as the reads a template's expressions
      # make, so a template render's variable preparation narrows to the same
      # members a per-span expression evaluation does (issue #3007).
      def self.with_accesses(accesses : Hash(String, Array(Array(String))?),
                             vars : Hash(String, JSON::Any), & : -> T) : T forall T
        fiber = Fiber.current
        (@@scopes[fiber] ||= Array(ExpressionReadPaths).new).push(new(accesses, vars))
        begin
          yield
        ensure
          if stack = @@scopes[fiber]?
            stack.pop
            @@scopes.delete(fiber) if stack.empty?
          end
        end
      end

      # The names a stored VALUE's template text reads, each with the key/index
      # paths it subscripts them through (nil when read whole or in a shape this
      # cannot place). Used to follow a forwarding chain into a subscripted
      # member only, the way ansible's lazy container renders just that member
      # (issue #3007).
      def self.template_read_accesses(text : String, vars : Hash(String, JSON::Any)) : Hash(String, Array(Array(String))?)
        template = parse_template_for_reads(text)
        return {} of String => Array(Array(String))? unless template
        template_node_read_accesses(template, vars)
      end

      # Only the lexer/parser may fail to make a template's reads unavailable;
      # a bug in the walker beneath must not be mistaken for unparseable input.
      private def self.parse_template_for_reads(text : String) : KrikriJinja::Nodes::TemplateNode?
        KrikriJinja::Parser.parse(text, KrikriJinja::LexerOptions.new(trim_blocks: true))
      rescue KrikriJinja::TemplateError
        nil
      end

      def self.template_node_read_accesses(template : KrikriJinja::Nodes::TemplateNode,
                                           vars : Hash(String, JSON::Any)) : Hash(String, Array(Array(String))?)
        merged = {} of String => Array(Array(String))?
        collect_template_nodes(template.body, vars, merged, Set(String).new)
        merged
      end

      private def self.collect_template_nodes(nodes : Array(KrikriJinja::Nodes::Node), vars : Hash(String, JSON::Any),
                                              merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        nodes.each do |node|
          collect_template_node(node, vars, merged, bound)
        end
      end

      private def self.collect_template_node(node : KrikriJinja::Nodes::Node, vars : Hash(String, JSON::Any),
                                             merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        case node
        when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
          collect_template_expr(node.expr, vars, merged, bound)
        when KrikriJinja::Nodes::IfNode
          collect_if_node(node, vars, merged, bound)
        when KrikriJinja::Nodes::ForNode
          collect_for_node(node, vars, merged, bound)
        when KrikriJinja::Nodes::SetNode
          collect_set_node(node, vars, merged, bound)
        when KrikriJinja::Nodes::MacroNode
          collect_macro_node(node, vars, merged, bound)
        when KrikriJinja::Nodes::CallNode
          collect_call_node(node, vars, merged, bound)
        when KrikriJinja::Nodes::WithNode
          collect_with_node(node, vars, merged, bound)
        else
          collect_fragment_node(node, vars, merged, bound)
        end
      end

      private def self.collect_if_node(node : KrikriJinja::Nodes::IfNode, vars : Hash(String, JSON::Any),
                                       merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        node.branches.each do |(test, body)|
          collect_template_expr(test, vars, merged, bound)
          collect_template_nodes(body, vars, merged, bound)
        end
        if orelse = node.orelse
          collect_template_nodes(orelse, vars, merged, bound)
        end
      end

      private def self.collect_for_node(node : KrikriJinja::Nodes::ForNode, vars : Hash(String, JSON::Any),
                                        merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        collect_template_expr(node.iter, vars, merged, bound)
        if test = node.test
          collect_template_expr(test, vars, merged, bound)
        end
        body_bound = bound + node.targets.map(&.name).to_set
        collect_template_nodes(node.body, vars, merged, body_bound)
        if orelse = node.orelse
          collect_template_nodes(orelse, vars, merged, body_bound)
        end
      end

      private def self.collect_set_node(node : KrikriJinja::Nodes::SetNode, vars : Hash(String, JSON::Any),
                                        merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        collect_template_expr(node.expr, vars, merged, bound)
        if target = node.attr_target
          collect_template_expr(target, vars, merged, bound)
        end
        if body = node.body
          collect_template_nodes(body, vars, merged, bound + node.targets.to_set)
        end
        node.filter_args.each { |arg| collect_template_expr(arg, vars, merged, bound) }
        node.filter_kwargs.each { |kwarg| collect_template_expr(kwarg[1], vars, merged, bound) }
      end

      private def self.collect_macro_node(node : KrikriJinja::Nodes::MacroNode, vars : Hash(String, JSON::Any),
                                          merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        node.params.each do |param|
          if default = param[1]
            collect_template_expr(default, vars, merged, bound)
          end
        end
        collect_template_nodes(node.body, vars, merged, bound + node.params.map(&.[0]).to_set)
      end

      private def self.collect_call_node(node : KrikriJinja::Nodes::CallNode, vars : Hash(String, JSON::Any),
                                         merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        collect_template_expr(node.macro_expr, vars, merged, bound)
        node.args.each { |arg| collect_template_expr(arg, vars, merged, bound) }
        node.kwargs.each { |kwarg| collect_template_expr(kwarg[1], vars, merged, bound) }
        if body = node.body
          collect_template_nodes(body, vars, merged, bound + node.call_params.map(&.[0]).to_set)
        end
      end

      private def self.collect_with_node(node : KrikriJinja::Nodes::WithNode, vars : Hash(String, JSON::Any),
                                         merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        node.bindings.each do |(name, expr)|
          collect_template_expr(expr, vars, merged, bound)
          bound = bound + Set{name}
        end
        collect_template_nodes(node.body, vars, merged, bound)
      end

      private def self.collect_fragment_node(node : KrikriJinja::Nodes::Node, vars : Hash(String, JSON::Any),
                                             merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        case node
        when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::SpacelessNode,
             KrikriJinja::Nodes::FilterBlockNode, KrikriJinja::Nodes::AutoescapeNode
          collect_template_expr(node.filter, vars, merged, bound) if node.is_a?(KrikriJinja::Nodes::FilterBlockNode)
          collect_template_nodes(node.body, vars, merged, bound)
        when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode,
             KrikriJinja::Nodes::ImportNode
          collect_template_expr(node.template, vars, merged, bound)
        when KrikriJinja::Nodes::TransNode
          collect_trans_node(node, vars, merged, bound)
        end
      end

      private def self.collect_trans_node(node : KrikriJinja::Nodes::TransNode, vars : Hash(String, JSON::Any),
                                          merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        if context = node.context
          collect_template_expr(context, vars, merged, bound)
        end
        node.args.each { |arg| collect_template_expr(arg[1], vars, merged, bound) }
        collect_template_nodes(node.body, vars, merged, bound)
        if plural = node.plural
          collect_template_nodes(plural, vars, merged, bound)
        end
      end

      private def self.collect_template_expr(expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any),
                                             merged : Hash(String, Array(Array(String))?), bound : Set(String)) : Nil
        reader = new(expr, vars)
        reader.read_accesses.each do |name, paths|
          next if bound.includes?(name)
          merge_template_access(merged, name, paths)
        end
        reader.operand_read_names.each do |name|
          next if bound.includes?(name)
          merge_template_access(merged, name, nil)
        end
      end

      private def self.merge_template_access(merged : Hash(String, Array(Array(String))?), name : String,
                                             paths : Array(Array(String))?) : Nil
        if paths.nil?
          merged[name] = nil
        elsif !merged.has_key?(name)
          merged[name] = paths.dup
        elsif existing = merged[name]?
          paths.each { |path| existing << path unless existing.includes?(path) }
        end
      end

      # Runs *block* with *expr* recorded as the expression being evaluated.
      # Only a dotted/subscripted expression can reach part of a container,
      # an object-only TEST (`x is string`) reaches none of it, and a filter
      # or call chain without a dot (`b | combine(patch)`) hands its OPERAND
      # to the consumer (see #operand?), so the parse is skipped - and paid
      # lazily on the first container member render - for the rest.
      def self.with_scope(expr : String, vars : Hash(String, JSON::Any), & : -> T) : T forall T
        return yield unless expr.includes?('[') || expr.includes?('.') || expr.includes?(" is ") || expr.includes?('|') || expr.includes?(" in ") || operator_expression?(expr)
        fiber = Fiber.current
        (@@scopes[fiber] ||= Array(ExpressionReadPaths).new).push(new(expr, vars))
        begin
          yield
        ensure
          if stack = @@scopes[fiber]?
            stack.pop
            @@scopes.delete(fiber) if stack.empty?
          end
        end
      end

      # Boolean, ternary and comparison expressions read their operands for
      # truthiness or shape even when no dot/subscript/filter marks them:
      # `d and flag`, `not d`, `d if flag else x`, `d == y` must still be
      # scoped so laziness can keep an untouched member's lookup unrun
      # (issue #3700). Jinja allows the operand to start with `(`, so the
      # keyword is not always followed by a space (`not(d)`, `1 in(d)`).
      private def self.operator_expression?(expr : String) : Bool
        return true if expr.includes?("==") || expr.includes?("!=") ||
                       expr.includes?("<") || expr.includes?(">")
        expr.matches?(/(?<![A-Za-z0-9_])(?:and|or|not|in|if|else)(?![A-Za-z0-9_])/)
      end

      # Whether the member at *path* inside *name*'s container is inside one
      # of the subtrees the expression being evaluated reads. True - nothing
      # is narrowed - whenever the expression reads *name* as a whole value,
      # reads it through a shape this cannot resolve, does not name it at all,
      # or when the member cannot be placed uniquely.
      def self.reached?(name : String, container : JSON::Any?, text : String) : Bool
        return true unless stack = @@scopes[Fiber.current]?
        path = VarSubstitutor.leaf_components(container, text) || return true
        reached_through_scopes?(stack, name, path, !container.try(&.as_a?).nil?)
      end

      # #reached? for a member already placed at *path*: the innermost scope
      # naming *name* decides, and an OPERAND read of it is one level deep
      # (see #operand?).
      private def self.reached_through_scopes?(stack : Array(ExpressionReadPaths), name : String,
                                               path : Array(String), list_container : Bool = false) : Bool
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          return candidate.reached?(name, path, list_container)
        end
        true
      end

      # The key/index paths the expression being evaluated subscripts *name*
      # through, or nil when it does not narrow that name at all (a
      # whole-value read, an unparseable expression, or an expression that
      # never names it). An EMPTY list means the expression reads the name as
      # an object, so no member of it is reached.
      def self.read_paths(name : String) : Array(Array(String))?
        return nil unless stack = @@scopes[Fiber.current]?
        scope = nil
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          scope = candidate
          break
        end
        scope.try(&.accesses(name))
      end

      # Whether the expression being evaluated only inspects *name*'s
      # structure (length/count/type_debug, membership, `.keys()`, an
      # object-only test) and never needs its member VALUES. Callers that
      # would otherwise materialize a container eagerly (the `vars` magic
      # dict, lazy containers) use this to leave values untouched, so an
      # unread member's lookup never runs or fails.
      def self.key_only_read?(name : String) : Bool
        return false unless stack = @@scopes[Fiber.current]?
        stack.reverse_each do |candidate|
          if verdict = candidate.key_only_verdict(name)
            return verdict
          end
        end
        false
      end

      def key_only_verdict(name : String) : Bool?
        node = @node
        if node.nil?
          return nil if @expr.empty?
          return nil unless @expr.matches?(/(?<![A-Za-z0-9_])#{Regex.escape(name)}(?![A-Za-z0-9_])/)
          node = parse_root
          return nil unless node
        end
        found, needed = scan_name_usage(node, name, false)
        return nil unless found
        !needed
      end

      # {mentions *name*, needs a member VALUE of it}. A structure-only
      # position keeps the value context false.
      private def scan_name_usage(node : KrikriJinja::Nodes::ExprNode, name : String, # ameba:disable Metrics/CyclomaticComplexity
                                  keys_only : Bool) : Tuple(Bool, Bool)
        case node
        when KrikriJinja::Nodes::NameNode
          return {node.name == name, node.name == name && !keys_only}
        when KrikriJinja::Nodes::ConstNode, KrikriJinja::Nodes::InTestNode
          return {false, false}
        when KrikriJinja::Nodes::GetattrNode
          return scan_name_usage(node.obj, name, keys_only)
        when KrikriJinja::Nodes::GetitemNode
          found1, needed1 = scan_name_usage(node.obj, name, keys_only)
          found2, needed2 = scan_name_usage(node.key, name, false)
          return {found1 || found2, needed1 || needed2}
        when KrikriJinja::Nodes::SliceNode
          return scan_nodes([node.obj, node.start, node.stop, node.step], name, keys_only)
        when KrikriJinja::Nodes::FilterNode
          structure = STRUCTURE_ONLY_FILTERS.includes?(node.name.split('.').last)
          return scan_filter_like(node.target, node.args, node.kwargs, name, structure)
        when KrikriJinja::Nodes::TestNode
          structure = OBJECT_ONLY_TESTS.includes?(node.name.split('.').last)
          return scan_filter_like(node.target, node.args, node.kwargs, name, structure)
        when KrikriJinja::Nodes::CallExprNode
          func = node.func.as?(KrikriJinja::Nodes::GetattrNode)
          if func && func.attr == "keys"
            found1, needed1 = scan_name_usage(func.obj, name, true)
            found2, needed2 = scan_nodes(node.args, name, false)
            found3, needed3 = scan_kwargs(node.kwargs, name, false)
            return {found1 || found2 || found3, needed1 || needed2 || needed3}
          end
          return scan_nodes([node.func] + node.args, name, false, node.kwargs)
        when KrikriJinja::Nodes::CompareNode
          return scan_compare_usage(node, name)
        when KrikriJinja::Nodes::BinOpNode
          return scan_binop_usage(node, name)
        when KrikriJinja::Nodes::UnaryOpNode
          operand_keys_only = keys_only || node.op == "not"
          return scan_name_usage(node.operand, name, operand_keys_only)
        when KrikriJinja::Nodes::ConcatNode
          return scan_nodes(node.parts, name, keys_only)
        when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
          return scan_nodes(node.items, name, keys_only)
        when KrikriJinja::Nodes::DictExprNode
          return scan_nodes(node.keys + node.values, name, keys_only)
        when KrikriJinja::Nodes::CondExprNode
          return scan_cond_usage(node, name)
        end
        {false, false}
      end

      # `not d` and the left side of `and` only test truthiness (length),
      # while a value-position operand may be handed back whole.
      private def scan_binop_usage(node : KrikriJinja::Nodes::BinOpNode, name : String) : Tuple(Bool, Bool)
        left_keys_only = node.op == "and"
        found1, needed1 = scan_name_usage(node.left, name, left_keys_only)
        found2, needed2 = scan_name_usage(node.right, name, false)
        {found1 || found2, needed1 || needed2}
      end

      private def scan_compare_usage(node : KrikriJinja::Nodes::CompareNode, name : String) : Tuple(Bool, Bool)
        found, needed = scan_name_usage(node.left, name, false)
        node.comparators.each_with_index do |comparator, index|
          op = node.ops[index]?
          key_only = (op == "in" || op == "not in") && !hash_membership_name(comparator).nil?
          f, n = scan_name_usage(comparator, name, key_only)
          found ||= f
          needed ||= n
        end
        {found, needed}
      end

      private def scan_cond_usage(node : KrikriJinja::Nodes::CondExprNode, name : String) : Tuple(Bool, Bool)
        found, needed = scan_name_usage(node.test, name, true)
        f, n = scan_name_usage(node.truthy, name, false)
        found ||= f
        needed ||= n
        if falsy = node.falsy
          f, n = scan_name_usage(falsy, name, false)
          found ||= f
          needed ||= n
        end
        {found, needed}
      end

      private def scan_filter_like(target : KrikriJinja::Nodes::ExprNode,
                                   args : Array(KrikriJinja::Nodes::ExprNode),
                                   kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                                   name : String, structure : Bool) : Tuple(Bool, Bool)
        found, needed = scan_name_usage(target, name, structure ? true : false)
        args_found, args_needed = scan_nodes(args, name, false)
        kw_found, kw_needed = scan_kwargs(kwargs, name, false)
        {found || args_found || kw_found, needed || args_needed || kw_needed}
      end

      private def scan_nodes(nodes, name : String, keys_only : Bool,
                             kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)) = [] of Tuple(String, KrikriJinja::Nodes::ExprNode)) : Tuple(Bool, Bool)
        found = false
        needed = false
        nodes.each do |node|
          next if node.nil?
          f, n = scan_name_usage(node, name, keys_only)
          found ||= f
          needed ||= n
        end
        kw_found, kw_needed = scan_kwargs(kwargs, name, false)
        {found || kw_found, needed || kw_needed}
      end

      private def scan_kwargs(kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                              name : String, keys_only : Bool) : Tuple(Bool, Bool)
        found = false
        needed = false
        kwargs.each do |kwarg|
          f, n = scan_name_usage(kwarg[1], name, keys_only)
          found ||= f
          needed ||= n
        end
        {found, needed}
      end

      # Every name the expression reads, with the key/index paths it reads it
      # through (nil for a whole-value read) - for a reader that has no fiber
      # scope to ask because the operation never reaches the renderer, such
      # as an unbraced `when:` clause evaluated as an expression (see
      # VarSubstitutor#tagged_value_read_in_expression?).
      def read_accesses : Hash(String, Array(Array(String))?)
        paths || {} of String => Array(Array(String))?
      end

      # Names handed to a filter/test/call as an operand. A template's static
      # read walk must keep these unnarrowed even when another read subscripts
      # the same name, since the consumer selects members dynamically
      # (issue #3156).
      def operand_read_names : Array(String)
        paths
        operand_names.try(&.to_a) || [] of String
      end

      # The key/index paths the operation in progress subscripts *name*
      # through, taken from the OUTERMOST scope that narrows it. A nested
      # render re-entered through a fallback - a failing filter chain rendered
      # again as its own bare name - records a whole-value read of that very
      # name, and that inner scope would otherwise hide the access the real
      # template makes (issue #2339: `MARIADB_CONFIG: "{{ default_mariadb |
      # combine(mariadb, recursive=true) }}"` read through
      # `MARIADB_CONFIG.config.path_base` while the merge itself is
      # undefined). nil when no scope narrows the name: a whole-value read
      # finalizes every member of it.
      def self.narrowed_read_paths(name : String) : Array(Array(String))?
        return nil unless stack = @@scopes[Fiber.current]?
        stack.each do |candidate|
          next unless candidate.mentions?(name)
          next unless access = candidate.accesses(name)
          return access
        end
        nil
      end

      # Whether the expression being evaluated reads any of *tagged* - the
      # key/index paths of a loop item's own leaves whose value IS a
      # deprecated fact's value. Real keeps a loop item's members unrendered
      # until an access reaches them, so only a read of such a leaf runs the
      # fact access that trips the block (see
      # VarSubstitutor#emit_loop_item_fact_deprecation); a read of the loop
      # variable alone (`item.token is defined`) renders no member and prints
      # nothing. A whole-value read of *name*, an expression this cannot
      # parse, and an expression that never names it all reach every path.
      def self.reads_any?(name : String, tagged : Array(Array(String))) : Bool
        return true unless stack = @@scopes[Fiber.current]?
        scope = nil
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          scope = candidate
          break
        end
        return true unless scope
        scope.reads_any?(name, tagged)
      end

      def reads_any?(name : String, tagged : Array(Array(String))) : Bool
        map = paths || return true
        return true unless map.has_key?(name)
        accesses = map[name]
        return true unless accesses
        tagged.any? do |path|
          accesses.any? { |access| path.size >= access.size && path[0, access.size] == access }
        end
      end

      # Whether the expression being evaluated READS *name* at all - through a
      # subscript path, as a whole value, or as an OPERAND (see #operand?).
      def mentions?(name : String) : Bool
        paths.try(&.has_key?(name)) || (operand_names.try(&.includes?(name)) || false)
      end

      # Whether the expression HANDS *name*'s container to something that only
      # ever looks at its DIRECT members: a filter, a test or a method call.
      # ansible's lazy containers render one level when such a consumer walks
      # them (`b | combine(patch)`, `b | to_json` - live-verified against
      # 2.21.6: of two fact-reading members, only the one at the container's
      # first level trips a block, the nested one stays unrendered), while
      # everything below that level waits for an access to reach it.
      def operand?(name : String) : Bool
        paths
        operand_names.try(&.includes?(name)) || false
      end

      # #operand? for the operation in progress: whether the innermost scope
      # that names *name* hands its container to a filter, a test or a call.
      def self.operand?(name : String) : Bool
        return false unless stack = @@scopes[Fiber.current]?
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          return candidate.operand?(name)
        end
        false
      end

      # Whether the operation being evaluated hands back the container at one
      # of *tagged*'s paths as (part of) its RESULT. ansible finalizes a
      # top-level template's result member by member, and every member it
      # walks is a managed access, so a chain read prints the block the value
      # was tagged with - while a filter CONSUMES the container without
      # walking it (`{{ r.results | length }}` prints nothing, live-verified
      # against 2.21.6, issue #2296). Only a plain chain's result IS the read
      # subtree; every other root builds a fresh value from it.
      def self.finalizes_any?(name : String, tagged : Array(Array(String))) : Bool
        return true unless stack = @@scopes[Fiber.current]?
        scope = nil
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          scope = candidate
          break
        end
        return true unless scope
        scope.finalizes_any?(name, tagged)
      end

      def finalizes_any?(name : String, tagged : Array(Array(String))) : Bool
        map = paths || return true
        return true unless map.has_key?(name)
        accesses = map[name]
        return true unless accesses
        return false unless root_chain?
        accesses.any? { |access| tagged.any? { |path| ExpressionReadPaths.access_covers?(access, path) } }
      end

      # Whether the operation being evaluated READS THROUGH a test or an
      # operator to a member of *name* at one of *tagged*: `when:
      # cfg[item] is not defined` renders the member it subscripts and warns
      # for it (live-verified against 2.21.6, issue #2451's pure_ftpd warm
      # phase), while a filter or a call only CONSUMES the container and
      # builds a fresh value from it (`{{ r.results | length }}` prints
      # nothing, issue #2296), and an object-only test (`cfg is defined`)
      # reaches no member at all. A whole-value read is left to
      # #finalizes_any?: the operation's own finalization decides whether it
      # walks the members.
      def self.reads_member_any?(name : String, tagged : Array(Array(String))) : Bool
        return false if tagged.any?(&.empty?)
        return false unless stack = @@scopes[Fiber.current]?
        scope = nil
        stack.reverse_each do |candidate|
          next unless candidate.mentions?(name)
          scope = candidate
          break
        end
        return false unless scope
        scope.reads_member_any?(name, tagged)
      end

      def reads_member_any?(name : String, tagged : Array(Array(String))) : Bool
        return false if filter_root?
        map = paths || return false
        accesses = map[name]?
        return false unless accesses
        return false if accesses.empty?
        accesses.any? { |access| tagged.any? { |path| ExpressionReadPaths.access_covers?(access, path) } }
      end

      # Whether the expression's root is a filter or a call, whose result is
      # a value derived from (not the read subtree of) its operand.
      private def filter_root? : Bool
        paths
        @filter_root || false
      end

      # Whether reading the value at *access* walks the tagged value at
      # *path*: the access either hands back an ancestor of it, whose members
      # the finalization then renders, or lands inside the tagged value
      # itself.
      def self.access_covers?(access : Array(String), path : Array(String)) : Bool
        if access.size <= path.size
          path[0, access.size] == access
        else
          access[0, path.size] == path
        end
      end

      # Whether the expression's own root is a plain name/attribute/subscript
      # chain, so its result is exactly the value it read (see
      # #finalizes_any?).
      private def root_chain? : Bool
        paths
        @root_chain || false
      end

      # See ExpressionReadPaths.read_paths: nil unless this expression
      # narrows *name* to the paths it subscripts it through. A name also
      # handed to a consumer as an operand stays unnarrowed: that consumer can
      # select any direct member at runtime (`d.get(dynamic_key)`), so
      # keeping only another read's subscript paths left the selected member's
      # own templates unrendered (issue #3156).
      def accesses(name : String) : Array(Array(String))?
        map = paths || return nil
        return nil if operand_names.try(&.includes?(name))
        map[name]?
      end

      def reached?(name : String, path : Array(String), list_container : Bool = false) : Bool
        map = paths || return true
        operand = operand_names.try(&.includes?(name)) || false
        if map.has_key?(name)
          accesses = map[name] || return true
          return true if accesses.any? { |access| path.size >= access.size && path[0, access.size] == access }
          return operand_reaches?(path, list_container) if operand
          return false
        end
        return operand_reaches?(path, list_container) if operand
        true
      end

      private def operand_reaches?(path : Array(String), list_container : Bool) : Bool
        # A filter whose own argument names an unset variable fails before
        # the filter runs in real ansible; its container target is still a
        # lazy object, so no leaf template is rendered and no deprecation
        # fires (issue #2339's undefined combine argument).
        return false if filter_argument_undefined?
        # A filter whose RESULT still holds the operand's own members hands
        # them back for the operation's own finalization, which walks them
        # at any depth - real renders every one, not just the direct members
        # a consumer itself touches (entercloudsuite.ansible_cfssl's
        # `{{ certificate_directive | dict2items }}`, issue #2430). Every
        # other consumer walks only the DIRECT members.
        return true if member_preserving?
        return true if list_container && list_operand_walks?
        path.size == 1
      end

      # Whether the operation's outermost filter builds a result ansible
      # finalizes over every list element's members (`users | flatten(1)`,
      # `users | list`), unlike a structure-only consumer such as `| length`
      # that never renders the elements themselves (live-verified against
      # 2.21.6, issue #3018).
      private def list_operand_walks? : Bool
        paths
        @list_operand_walks || false
      end

      private def filter_argument_undefined? : Bool
        paths
        @filter_argument_undefined || false
      end

      # Whether any filter in *node*'s chain passes an argument naming a
      # variable that is set nowhere: real Jinja evaluates filter arguments
      # before the filter runs, and a lazy container target renders none of
      # its leaves on the way to that failure.
      private def undefined_filter_argument_node?(node : KrikriJinja::Nodes::ExprNode) : Bool
        case node
        when KrikriJinja::Nodes::FilterNode
          return true if node.args.any? { |arg| undefined_bare_reference?(arg) } ||
                         node.kwargs.any? { |kwarg| undefined_bare_reference?(kwarg[1]) }
          undefined_filter_argument_node?(node.target)
        else
          false
        end
      end

      private def undefined_bare_reference?(node : KrikriJinja::Nodes::ExprNode) : Bool
        case node
        when KrikriJinja::Nodes::NameNode
          name = node.name
          return false if Krikri::NON_VAR_ROOT_NAMES.includes?(name)
          return false if Krikri::JINJA_LITERAL_BAREWORDS.includes?(name)
          !@vars.has_key?(name)
        when KrikriJinja::Nodes::GetattrNode
          undefined_bare_reference?(node.obj)
        when KrikriJinja::Nodes::GetitemNode
          undefined_bare_reference?(node.obj)
        else
          false
        end
      end

      # Name -> the subscript paths the expression reads it through, or nil
      # for a whole-value read. Nil overall when the expression cannot be
      # parsed or holds a node type this walk does not know: an unread shape
      # must not silence a warning real prints.
      private def paths : Hash(String, Array(Array(String))?)?
        return @paths if @parsed
        @parsed = true
        root = @node
        root ||= parse_root
        unless root
          @paths = nil
          return @paths
        end
        collected = {} of String => Array(Array(String))?
        operands = Set(String).new
        @root_chain = chain_node?(root)
        @filter_root = root.is_a?(KrikriJinja::Nodes::FilterNode) || root.is_a?(KrikriJinja::Nodes::CallExprNode)
        @operand_names = operands
        @member_preserving = member_preserving_filter_node?(root)
        @list_operand_walks = list_operand_walking_node?(root)
        @filter_argument_undefined = undefined_filter_argument_node?(root)
        @paths = collect(root, [] of String, collected, operands) ? collected : nil
      end

      # Parser failures are the only reason the expression's read shape is
      # unknown; walker exceptions must propagate rather than masquerade as
      # an unparseable expression.
      private def parse_root : KrikriJinja::Nodes::ExprNode?
        KrikriJinja.parse_expression(@expr)
      rescue KrikriJinja::TemplateError
        nil
      end

      # Whether any filter in *node*'s own chain is one of
      # MEMBER_PRESERVING_FILTERS - the whole expression's filters, since the
      # result they build is what the operation finalizes.
      private def member_preserving_filter_node?(node : KrikriJinja::Nodes::ExprNode) : Bool
        case node
        when KrikriJinja::Nodes::FilterNode
          return true if MEMBER_PRESERVING_FILTERS.includes?(node.name.split('.').last)
          member_preserving_filter_node?(node.target)
        when KrikriJinja::Nodes::TestNode
          member_preserving_filter_node?(node.target)
        when KrikriJinja::Nodes::CallExprNode
          member_preserving_filter_node?(node.func)
        else
          false
        end
      end

      STRUCTURE_ONLY_FILTERS = %w[length count type_debug]

      # Whether *node*'s outermost consumer returns a container built from a
      # list operand's elements, which ansible's top-level finalization then
      # walks recursively to every member.
      private def list_operand_walking_node?(node : KrikriJinja::Nodes::ExprNode) : Bool
        case node
        when KrikriJinja::Nodes::FilterNode
          !STRUCTURE_ONLY_FILTERS.includes?(node.name.split('.').last)
        when KrikriJinja::Nodes::TestNode, KrikriJinja::Nodes::CallExprNode
          true
        else
          false
        end
      end

      # The names handed to a filter/test/call as an OPERAND (see #operand?).
      private def operand_names : Set(String)?
        paths
        @operand_names
      end

      # Filters that hand the operand's own members back inside their RESULT
      # (`dict2items` wraps each value unchanged, `combine` merges the operand's
      # nested dicts into its own result) instead of deriving a fresh scalar
      # value from them, so the operation's own finalization still walks
      # every member an access would (see #reached?; live-verified against
      # 2.21.6 on jaredledvina.sensu_go_ansible's defaults-repo combine,
      # issue #2988).
      MEMBER_PRESERVING_FILTERS = %w[dict2items items2dict combine]

      # Whether the expression being evaluated applies one of those filters.
      private def member_preserving? : Bool
        paths
        @member_preserving || false
      end

      # *outer* is the subscript path applied to this node's value, ordered
      # outermost-first - so it is reversed into the container's own key
      # order once a name is reached.
      private def collect(node : KrikriJinja::Nodes::ExprNode, outer : Array(String)?,
                          paths : Hash(String, Array(Array(String))?),
                          operands : Set(String)) : Bool
        return collect_chain(node, outer, paths, operands) if chain_node?(node)
        return collect_object_only_test(node, paths) if object_only_test?(node, outer)
        if call = node.as?(KrikriJinja::Nodes::CallExprNode)
          return collect_call(call, paths, operands)
        end
        if operator_node?(node)
          return collect_operator(node, paths, operands)
        end
        if consumer_children = call_children(node)
          return consumer_children.all? do |child|
            chain_node?(child) ? collect_operand(child, paths, operands) : collect(child, [] of String, paths, operands)
          end
        end
        children = whole_value_children(node)
        return false unless children
        collect_all(children, paths, operands)
      end

      # A method call materializes its receiver (`u.values()`), so its method
      # name is never a dict member: the receiver chain (not the call's own
      # attribute) is what the expression reads (issue #3007). A static
      # `.get(key)` is the exception: real's lazy dict renders only the
      # requested member (live-verified vs 2.21.6: `.get('a')` leaves a
      # sibling lookup unrun), so it records that key as the receiver's path
      # instead of widening the receiver; only an unresolvable key falls back
      # to an operand read (issue #3156).
      private def collect_call(call : KrikriJinja::Nodes::CallExprNode,
                               paths : Hash(String, Array(Array(String))?),
                               operands : Set(String)) : Bool
        func = call.func.as?(KrikriJinja::Nodes::GetattrNode)
        receiver = func.try(&.obj) || call.func
        if func && func.attr == "get" && (key_arg = call.args.first?) &&
           (key = subscript_key(key_arg, @vars)) && chain_node?(receiver)
          return false unless collect_chain(receiver, [key], paths, operands)
        else
          return false unless collect_call_operand(receiver, paths, operands)
        end
        return false unless call.args.all? { |arg| collect_call_operand(arg, paths, operands) }
        call.kwargs.all? { |kwarg| collect_call_operand(kwarg[1], paths, operands) }
      end

      private def collect_call_operand(node : KrikriJinja::Nodes::ExprNode,
                                       paths : Hash(String, Array(Array(String))?),
                                       operands : Set(String)) : Bool
        chain_node?(node) ? collect_operand(node, paths, operands) : collect(node, [] of String, paths, operands)
      end

      # Records *node*, which a filter/test/call reads as an OPERAND: a bare
      # name is marked as such (a consumer walks its direct members at most,
      # see #operand?), while a subscripted chain keeps the path it reaches.
      # The bare name stays an operand even when another read of the same
      # expression subscripts it, so that subscript cannot narrow the
      # consumer's dynamic member access away (issue #3156). A bare operand
      # carries NO whole-value nil marker: ansible hands the container to the
      # consumer without finalizing every member, so recording nil would
      # claim a whole-value read and render unreached siblings (issue #2430).
      private def collect_operand(node : KrikriJinja::Nodes::ExprNode,
                                  paths : Hash(String, Array(Array(String))?),
                                  operands : Set(String)) : Bool
        if name = node.as?(KrikriJinja::Nodes::NameNode)
          operands << name.name
          return true
        end
        collect_chain(node, [] of String, paths, operands)
      end

      # Tests ansible-core hands the value it is given as an OBJECT - a type
      # or presence check on the object itself - so a container read through
      # one is never rendered member by member. jinja2's own implementations
      # (jinja2/tests.py) are isinstance/bool checks and ansible's
      # defined/undefined/truthy/falsy are too, so no member's own template
      # can run for them: real prints no INJECT_FACTS_AS_VARS block for
      # `when: domains is string` on a list of `"{{ ansible_fqdn }}"` while
      # `domains[0] is string` renders that member and does (live-verified
      # against 2.21.6, issue #2203).
      OBJECT_ONLY_TESTS = %w[
        defined undefined none boolean true false integer float string
        mapping number sequence iterable sameas escaped callable truthy falsy
      ]

      # Whether *node* applies an object-only test to a bare NAME this side
      # of the expression does not subscript. A chain target keeps its own
      # path (see #collect_chain: `domains[0] is string` reaches member 0),
      # and an outer subscript makes the subject the subscript's value, not
      # the container the name holds.
      private def object_only_test?(node : KrikriJinja::Nodes::ExprNode, outer : Array(String)?) : Bool
        return false unless outer.try(&.empty?)
        test = node.as?(KrikriJinja::Nodes::TestNode) || return false
        OBJECT_ONLY_TESTS.includes?(test.name.split('.').last) && test.target.is_a?(KrikriJinja::Nodes::NameNode)
      end

      # Records *node*'s target as read as an OBJECT: no member of the
      # container it holds is reached. An empty access list says exactly
      # that (#reached? finds no access to match); a name the expression
      # also subscripts elsewhere keeps that stronger reading.
      private def collect_object_only_test(node : KrikriJinja::Nodes::ExprNode,
                                           paths : Hash(String, Array(Array(String))?)) : Bool
        name = node.as(KrikriJinja::Nodes::TestNode).target.as(KrikriJinja::Nodes::NameNode).name
        paths[name] = [] of Array(String) unless paths.has_key?(name)
        true
      end

      private def chain_node?(node : KrikriJinja::Nodes::ExprNode) : Bool
        node.is_a?(KrikriJinja::Nodes::NameNode) || node.is_a?(KrikriJinja::Nodes::GetattrNode) ||
          node.is_a?(KrikriJinja::Nodes::GetitemNode)
      end

      private def collect_chain(node : KrikriJinja::Nodes::ExprNode, outer : Array(String)?,
                                paths : Hash(String, Array(Array(String))?),
                                operands : Set(String)) : Bool
        case node
        when KrikriJinja::Nodes::NameNode
          record(paths, node.name, outer)
        when KrikriJinja::Nodes::GetattrNode
          collect_chain(node.obj, outer.try { |outer_path| outer_path + [node.attr] }, paths, operands)
        when KrikriJinja::Nodes::GetitemNode
          collect_subscript(node, outer, paths, operands)
        else
          false
        end
      end

      # The key is a value read of its own (`pdir[key]` reads `key` whole); the
      # object is read through that key.
      private def collect_subscript(node : KrikriJinja::Nodes::ExprNode, outer : Array(String)?,
                                    paths : Hash(String, Array(Array(String))?),
                                    operands : Set(String)) : Bool
        getitem = node.as(KrikriJinja::Nodes::GetitemNode)
        return false unless collect(getitem.key, nil, paths, operands)
        component = subscript_key(getitem.key, @vars)
        collect(getitem.obj, component.try { |key_path| outer.try { |outer_path| outer_path + [key_path] } },
          paths, operands)
      end

      private def operator_node?(node : KrikriJinja::Nodes::ExprNode) : Bool
        node.is_a?(KrikriJinja::Nodes::BinOpNode) || node.is_a?(KrikriJinja::Nodes::UnaryOpNode) ||
          node.is_a?(KrikriJinja::Nodes::CompareNode) || node.is_a?(KrikriJinja::Nodes::CondExprNode)
      end

      # Operators read their operands in two different ways: `and`/`or`/`not`
      # and a ternary's test evaluate truthiness by length without rendering
      # any member, while a returned operand, an equality comparison, or a
      # list membership test needs the operand's values (live-verified against
      # 2.21.6, issue #3700). Dictionary membership checks keys only, so its
      # target stays structure-only.
      private def collect_operator(node : KrikriJinja::Nodes::ExprNode,
                                   paths : Hash(String, Array(Array(String))?),
                                   operands : Set(String)) : Bool
        case node
        when KrikriJinja::Nodes::UnaryOpNode
          if node.op == "not"
            collect_truthiness(node.operand, paths, operands)
          else
            collect_value(node.operand, paths, operands)
          end
        when KrikriJinja::Nodes::BinOpNode
          collect_binop(node, paths, operands)
        when KrikriJinja::Nodes::CompareNode
          collect_compare(node, paths, operands)
        when KrikriJinja::Nodes::CondExprNode
          return false unless collect_truthiness(node.test, paths, operands)
          return false unless collect_value(node.truthy, paths, operands)
          if falsy = node.falsy
            collect_value(falsy, paths, operands)
          else
            true
          end
        else
          false
        end
      end

      private def collect_binop(node : KrikriJinja::Nodes::BinOpNode,
                                paths : Hash(String, Array(Array(String))?),
                                operands : Set(String)) : Bool
        if node.op == "and"
          return false unless collect_truthiness(node.left, paths, operands)
          collect_value(node.right, paths, operands)
        else
          return false unless collect_value(node.left, paths, operands)
          collect_value(node.right, paths, operands)
        end
      end

      private def collect_compare(node : KrikriJinja::Nodes::CompareNode,
                                  paths : Hash(String, Array(Array(String))?),
                                  operands : Set(String)) : Bool
        return false unless collect_value(node.left, paths, operands)
        node.comparators.each_with_index do |comparator, index|
          op = node.ops[index]?
          if (op == "in" || op == "not in") && (target = hash_membership_name(comparator))
            return false unless collect_membership_keys(comparator, paths, operands)
            record_structure_only(paths, target)
          elsif !collect_value(comparator, paths, operands)
            return false
          end
        end
        true
      end

      # A value-position bare name is read WHOLE, so a nil marker survives a
      # sibling truthiness/membership read of the same name in the expression.
      private def collect_value(node : KrikriJinja::Nodes::ExprNode,
                                paths : Hash(String, Array(Array(String))?),
                                operands : Set(String)) : Bool
        if name = node.as?(KrikriJinja::Nodes::NameNode)
          paths[name.name] = nil
          return true
        end
        collect(node, [] of String, paths, operands)
      end

      # An expression read only for its truthiness renders none of a bare
      # name's members; a subscripted chain still reaches the member it
      # names.
      private def collect_truthiness(node : KrikriJinja::Nodes::ExprNode,
                                     paths : Hash(String, Array(Array(String))?),
                                     operands : Set(String)) : Bool
        case node
        when KrikriJinja::Nodes::NameNode
          if container_value?(node.name)
            record_structure_only(paths, node.name)
          else
            paths[node.name] = nil
            true
          end
        when KrikriJinja::Nodes::GetattrNode, KrikriJinja::Nodes::GetitemNode
          collect_chain(node, [] of String, paths, operands)
        when KrikriJinja::Nodes::UnaryOpNode
          collect_truthiness_unary(node, paths, operands)
        when KrikriJinja::Nodes::BinOpNode
          collect_truthiness_binop(node, paths, operands)
        when KrikriJinja::Nodes::CompareNode
          collect_compare(node, paths, operands)
        when KrikriJinja::Nodes::CondExprNode
          collect_truthiness_cond(node, paths, operands)
        else
          collect(node, [] of String, paths, operands)
        end
      end

      private def collect_truthiness_unary(node : KrikriJinja::Nodes::UnaryOpNode,
                                           paths : Hash(String, Array(Array(String))?),
                                           operands : Set(String)) : Bool
        return collect_truthiness(node.operand, paths, operands) if node.op == "not"
        collect_value(node.operand, paths, operands)
      end

      private def collect_truthiness_binop(node : KrikriJinja::Nodes::BinOpNode,
                                           paths : Hash(String, Array(Array(String))?),
                                           operands : Set(String)) : Bool
        if node.op == "and" || node.op == "or"
          return false unless collect_truthiness(node.left, paths, operands)
          collect_truthiness(node.right, paths, operands)
        else
          return false unless collect_value(node.left, paths, operands)
          collect_value(node.right, paths, operands)
        end
      end

      private def collect_truthiness_cond(node : KrikriJinja::Nodes::CondExprNode,
                                          paths : Hash(String, Array(Array(String))?),
                                          operands : Set(String)) : Bool
        return false unless collect_truthiness(node.test, paths, operands)
        return false unless collect_truthiness(node.truthy, paths, operands)
        if falsy = node.falsy
          collect_truthiness(falsy, paths, operands)
        else
          true
        end
      end

      # The root variable of a dictionary-membership target whose whole chain
      # statically resolves to a Hash, or nil. ansible checks dict membership
      # against keys only (_AnsibleLazyTemplateDict has no __contains__
      # override), so no member of the target needs rendering - live-verified
      # against 2.21.6: `'k' in d.a` and `'k' in d['a']` on a dict whose member
      # is an undefined template both return true without rendering it (issue
      # #3903).
      private def hash_membership_name(node : KrikriJinja::Nodes::ExprNode) : String?
        root = nil
        path = [] of String
        current = node
        loop do
          case current
          when KrikriJinja::Nodes::NameNode
            root = current.name
            break
          when KrikriJinja::Nodes::GetattrNode
            path << current.attr
            current = current.obj
          when KrikriJinja::Nodes::GetitemNode
            component = subscript_key(current.key, @vars) || return nil
            path << component
            current = current.obj
          else
            return nil
          end
        end
        name = root || return nil
        value = @vars[name]? || return nil
        path.reverse_each do |component|
          value = membership_child(value, component) || return nil
        end
        value.raw.is_a?(Hash) ? name : nil
      end

      private def membership_child(value : JSON::Any, component : String) : JSON::Any?
        case raw = value.raw
        when Hash
          raw[component]?
        when Array
          index = component.to_i?
          index && index >= 0 && index < raw.size ? raw[index] : nil
        end
      end

      # A membership target's subscript keys are value reads of their own;
      # only the target's own members stay unrendered.
      private def collect_membership_keys(node : KrikriJinja::Nodes::ExprNode,
                                          paths : Hash(String, Array(Array(String))?),
                                          operands : Set(String)) : Bool
        case node
        when KrikriJinja::Nodes::GetattrNode
          collect_membership_keys(node.obj, paths, operands)
        when KrikriJinja::Nodes::GetitemNode
          return false unless collect(node.key, nil, paths, operands)
          collect_membership_keys(node.obj, paths, operands)
        else
          true
        end
      end

      # Only a container's truthiness is decided by its length without
      # rendering anything; a scalar whose value is itself a template must
      # still render to answer truthiness (issue #2368's fact origin).
      private def container_value?(name : String) : Bool
        raw = @vars[name]?.try(&.raw)
        raw.is_a?(Hash) || raw.is_a?(Array)
      end

      private def record_structure_only(paths : Hash(String, Array(Array(String))?), name : String) : Bool
        paths[name] = [] of Array(String) unless paths.has_key?(name)
        true
      end

      # Every expression a NON-chain node reads as a whole value, or nil for a
      # node type this walk does not know - which keeps the whole expression
      # unnarrowed rather than mis-reading a shape.
      private def whole_value_children(node : KrikriJinja::Nodes::ExprNode) : Array(KrikriJinja::Nodes::ExprNode)?
        sequence_children(node) || operator_children(node) || leaf_children(node)
      end

      private def sequence_children(node : KrikriJinja::Nodes::ExprNode) : Array(KrikriJinja::Nodes::ExprNode)?
        case node
        when KrikriJinja::Nodes::ListExprNode
          node.items
        when KrikriJinja::Nodes::TupleExprNode
          node.items
        when KrikriJinja::Nodes::ConcatNode
          node.parts
        when KrikriJinja::Nodes::DictExprNode
          node.keys + node.values
        end
      end

      private def operator_children(node : KrikriJinja::Nodes::ExprNode) : Array(KrikriJinja::Nodes::ExprNode)?
        case node
        when KrikriJinja::Nodes::BinOpNode
          [node.left, node.right]
        when KrikriJinja::Nodes::UnaryOpNode
          [node.operand]
        when KrikriJinja::Nodes::CompareNode
          [node.left] + node.comparators
        when KrikriJinja::Nodes::CondExprNode
          children = [node.test, node.truthy]
          if falsy = node.falsy
            children << falsy
          end
          children
        when KrikriJinja::Nodes::SliceNode
          [node.obj] + [node.start, node.stop, node.step].compact
        end
      end

      # A FILTER/TEST reads its target as a whole value; a method CALL
      # materializes its receiver the same way (`pdir.keys()`), so the call's
      # own attribute must never read as a subscript path.
      private def call_children(node : KrikriJinja::Nodes::ExprNode) : Array(KrikriJinja::Nodes::ExprNode)?
        case node
        when KrikriJinja::Nodes::FilterNode
          [node.target] + node.args + kwargs_exprs(node.kwargs)
        when KrikriJinja::Nodes::TestNode
          [node.target] + node.args + kwargs_exprs(node.kwargs)
        when KrikriJinja::Nodes::CallExprNode
          [node.func] + node.args + kwargs_exprs(node.kwargs)
        end
      end

      private def leaf_children(node : KrikriJinja::Nodes::ExprNode) : Array(KrikriJinja::Nodes::ExprNode)?
        case node
        when KrikriJinja::Nodes::ConstNode, KrikriJinja::Nodes::InTestNode
          [] of KrikriJinja::Nodes::ExprNode
        end
      end

      private def kwargs_exprs(kwargs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode))) : Array(KrikriJinja::Nodes::ExprNode)
        kwargs.map { |kwarg| kwarg[1] }
      end

      # A non-chain node's children are read as whole values, but a child
      # that IS a chain keeps its own subscript path: `pdir.usr | upper`
      # reaches only `usr`, since an empty starting path still collects the
      # attributes (a nil one would record the whole container instead).
      private def collect_all(nodes : Enumerable(KrikriJinja::Nodes::ExprNode),
                              paths : Hash(String, Array(Array(String))?),
                              operands : Set(String)) : Bool
        nodes.all? { |node| collect(node, [] of String, paths, operands) }
      end

      private def record(paths : Hash(String, Array(Array(String))?), name : String,
                         outer : Array(String)?) : Bool
        path = outer.try(&.reverse)
        if path && !path.empty?
          # A whole-value read's nil marker must survive a later subscript of
          # the same name: real materializes the whole container when a
          # dynamic key prevents narrowing (issue #3168).
          if paths.has_key?(name)
            if existing = paths[name]?
              existing << path unless existing.includes?(path)
            end
            return true
          end
          paths[name] = [path] of Array(String)
        else
          paths[name] = nil
        end
        true
      end

      # The dict key / list index *node* subscripts with, when the expression
      # itself determines it: a literal, or a name whose value is one. A
      # genuinely computed key keeps the whole container read.
      private def subscript_key(node : KrikriJinja::Nodes::ExprNode,
                                vars : Hash(String, JSON::Any)) : String?
        case node
        when KrikriJinja::Nodes::ConstNode
          key_component(node.value)
        when KrikriJinja::Nodes::NameNode
          key_component(vars[node.name]?.try(&.raw))
        end
      end

      private def key_component(value) : String?
        case value
        when String
          value
        when Int64
          value.to_s
        end
      end
    end
  end
end
