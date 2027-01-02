require "json"
require "c/sys/stat"
require "krikri-jinja/krikri_jinja"
require "./jinja_parser_test_call_args"
require "./attribute_miss_wording"
require "./filter_signatures"
require "./python_repr"
require "./no_else_undefined"
require "./plugin_failure"
require "./python_keyword_suggestion"
require "./plugin_helpers/bool_conversion"
require "./variable_substitutor/filter_core"
require "./ipaddr_core"
require "./crypto_filter_core"
require "./jmespath"
require "./ansible_value_tags"
require "./python_lookup_runner"
require "./python_test_runner"
require "./jinja_host_context"
require "./loop_item_keys"
require "./variable_substitutor/filter_engine"
require "./py_random"
require "./py_dump"
require "./random_filter"
require "./vault"
require "./task_executor/result_display"
require "./krikri_jinja_lookups"
require "./jinja_datetime"
require "./variable_substitutor/omit_value"

module Krikri
  # Jinja2 3.x's do_groupby yields _GroupTuple namedtuples: each pair
  # supports item.0/item.1, tuple unpacking and .grouper/.list, and
  # renders as a Python tuple ("('a', [...])") where a list renders with
  # brackets. A TupleValue subclass carries that shape: ansible's CONCAT
  # finalization (rendered template text) converts only exact tuple types
  # to lists, leaving a namedtuple alone, while a value reaching variable
  # storage (task args) is converted to a list with ansible's "Type
  # 'GroupTuple' is unsupported in variable storage" warning (issue
  # #2730, live-verified against ansible-core 2.21.6).
  class GroupTupleValue < KrikriJinja::TupleValue
    def initialize(items : Array(KrikriJinja::AnyValue))
      super(items, ["grouper", "list"])
    end
  end

  # Real's lazy containers define some methods in Python (`items`, `values`,
  # `get`, `pop`, `popitem`, `setdefault`), and inherit `copy` from the tagged
  # base classes. Those are genuine bound methods, printed with their container;
  # the inherited C ones print an address (issue #2806). The list's
  # `index`/`remove`/`sort` are Python methods too (`_AnsibleLazyTemplateMixin`,
  # ansible-core 2.21.6 `_lazy_containers.py:513-522`), so real prints them as
  # `_AnsibleLazyTemplateList` bound methods (issue #3642).
  module LazyMethods
    DICT_METHODS = %w[get items pop popitem setdefault values]
    LIST_METHODS = %w[pop index remove sort]

    def self.owner_class(method : KrikriJinja::BoundMethod) : String?
      case method.owner.raw
      when Hash
        return "_AnsibleLazyTemplateDict" if DICT_METHODS.includes?(method.name)
        return "_AnsibleTaggedDict" if method.name == "copy"
      when Array
        return "_AnsibleLazyTemplateList" if LIST_METHODS.includes?(method.name)
        return "_AnsibleTaggedList" if method.name == "copy"
      end
      nil
    end

    def self.type_name(method : KrikriJinja::BoundMethod) : String
      owner_class(method) ? "method" : method.type_name
    end

    def self.text(method : KrikriJinja::BoundMethod) : String
      if owner = owner_class(method)
        return "<bound method #{owner}.#{method.name} of #{KrikriJinja.stringify(method.owner)}>"
      end
      label = owner_label(method)
      if label != method.owner_type
        if method.builtin?
          return "<built-in method #{method.name} of #{label} object at 0x0>"
        end
      end
      method.default_text
    end

    # The ansible runtime class of the method's receiver: a YAML-sourced
    # scalar is its datatag subclass and a lazy container its lazy wrapper
    # (real prints those names in the method's repr).
    private def self.owner_label(method : KrikriJinja::BoundMethod) : String
      owner = method.owner
      case raw = owner.raw
      when Hash  then "_AnsibleLazyTemplateDict"
      when Array then "_AnsibleLazyTemplateList"
      else
        if owner.ansible_tagged?
          case raw
          when String, KrikriJinja::Markup     then "_AnsibleTaggedStr"
          when Int64, KrikriJinja::BigIntValue then "_AnsibleTaggedInt"
          when Float64                         then "_AnsibleTaggedFloat"
          else                                      method.owner_type
          end
        else
          method.owner_type
        end
      end
    end
  end

  # ansible-core's finalization refuses to put a Python object it cannot
  # represent (a method, a function) into variable storage. The repr rides
  # along because real's chain prints it as the innermost record's value
  # (issues #2806 and #2815, live-verified vs 2.21.6).
  class VariableStorageError < KrikriJinja::TemplateError
    getter type_name : String
    getter repr : String

    def initialize(@type_name : String, @repr : String)
      super("Type '#{@type_name}' is unsupported for variable storage.", 0)
    end
  end

  class MethodStorageError < VariableStorageError
    def initialize(method : KrikriJinja::BoundMethod)
      super(LazyMethods.type_name(method), method.text)
    end
  end

  class ObjectStorageError < VariableStorageError
  end

  # Python objects variable storage refuses, at any depth of *value*.
  def self.refuse_unstorable(value : KrikriJinja::AnyValue) : Nil
    case raw = value.raw
    when KrikriJinja::BoundMethod then raise MethodStorageError.new(raw)
    when UndefFunction            then raise FunctionStorageError.new(raw.repr)
    when JinjaDateTime::TimeDelta then raise ObjectStorageError.new("timedelta", raw.to_s)
    when KrikriJinja::RangeValue  then raise ObjectStorageError.new("range", raw.repr)
    when KrikriJinja::Joiner      then raise ObjectStorageError.new("Joiner", "<jinja2.utils.Joiner object at 0x0>")
    when KrikriJinja::Cycler      then raise ObjectStorageError.new("Cycler", "<jinja2.utils.Cycler object at 0x0>")
    when KrikriJinja::Namespace
      raise ObjectStorageError.new("Namespace", raw.repr)
    when Array                   then raw.each { |item| refuse_unstorable(item) }
    when Hash                    then raw.each_value { |item| refuse_unstorable(item) }
    when KrikriJinja::TupleValue then raw.items.each { |item| refuse_unstorable(item) }
    end
  end

  # `undef` is Jinja's `_undef` FUNCTION, so `{{ undef }}` (or a `{% set %}`
  # target the render then outputs) finalizes a function object; real fails
  # the task with the same storage refusal (issue #2815, live-verified vs
  # 2.21.6).
  class FunctionStorageError < VariableStorageError
    def initialize(repr : String)
      super("function", repr)
    end
  end

  # Real's `undef` global is the Python function `_undef`: using the NAME
  # without calling it hands the function object on, so finalization refuses
  # it and `| string` prints its Python repr (issue #2815).
  class UndefFunction < KrikriJinja::Callable
    # Python's address is allocated per process; two real runs already
    # disagree on it, so the transcript normalizer masks it (see
    # DivergenceTranscript::FUNCTION_REPR).
    REPR = "<function _undef at 0x0>"

    def call(args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
             ctx : KrikriJinja::Context) : KrikriJinja::AnyValue
      hint = kwargs["hint"]?.try { |kwarg| KrikriJinja.to_json_any(kwarg).as_s? }
      undefined = KrikriJinja::StrictUndefined.new
      undefined.hint = hint || "Mandatory variable has not been overridden"
      KrikriJinja::AnyValue.new(undefined)
    end

    def repr : String
      REPR
    end

    def to_s(io : IO) : Nil
      io << repr
    end
  end

  # ansible's to_json filter serializes through a profile no Python method
  # can satisfy (issue #2806, live-verified vs 2.21.6).
  class MethodJsonError < KrikriJinja::TemplateError
    def initialize(method : KrikriJinja::BoundMethod)
      super("Object of type '#{LazyMethods.type_name(method)}' is not JSON serializable by the 'tagless' profile.", 0)
    end
  end
end

module KrikriJinja
  # A strict undefined reaching Python %-formatting consumes the marker,
  # whose message names the missing value (real ansible's int filter leaves
  # the marker for `%` to trip on). The base CondExprUndefined is not strict
  # and still formats as "".
  @@percent_format_type_labels = {} of Fiber => Int32

  def self.with_percent_format_type_labels(& : -> T) : T forall T
    depth = (@@percent_format_type_labels[Fiber.current]? || 0) + 1
    @@percent_format_type_labels[Fiber.current] = depth
    begin
      yield
    ensure
      if depth == 1
        @@percent_format_type_labels.delete(Fiber.current)
      else
        @@percent_format_type_labels[Fiber.current] = depth - 1
      end
    end
  end

  def self.percent_format_type_labels? : Bool
    (@@percent_format_type_labels[Fiber.current]? || 0) > 0
  end

  def self.py_format(fmt : String, args : Array(AnyValue), tuple_arg : Bool = true, markup : Bool = false) : String
    args.each do |arg|
      items = arg.raw.is_a?(TupleValue) ? arg.raw.as(TupleValue).items : [arg]
      items.each do |item|
        if (undefined = item.raw.as?(Undefined)) && !undefined.is_a?(CondExprUndefined)
          raise TemplateError.new(KrikriJinja.undefined_message(undefined), 0, kind: ErrorKind::Undefined)
        end
      end
    end
    with_percent_format_type_labels { previous_def }
  end

  # An ansible YAML/CLI variable reaches a filter as a tagged Python value
  # (issue #3863), so %-format's "%d format: ... not X" must report the
  # datatag class while literals stay plain. Scoped to py_format: other
  # engine errors keep their existing type labels.
  def self.type_label(value : AnyValue) : String
    if percent_format_type_labels? && value.ansible_tagged?
      case value.raw
      when Int64, BigIntValue then return "_AnsibleTaggedInt"
      when Float64            then return "_AnsibleTaggedFloat"
      when String             then return "_AnsibleTaggedStr"
      when Array              then return "_AnsibleLazyTemplateList"
      when Hash               then return "_AnsibleLazyTemplateDict"
      when TupleValue         then return "_AnsibleLazyAccessTuple"
      end
    end
    previous_def
  end

  class Evaluator
    # The engine's `%` branch rebuilds a scalar right operand from its raw
    # value, dropping AnyValue's ansible_tagged provenance before py_format
    # names its type. Re-handle `%` here with the original boxed operands so
    # a variable-sourced %-format failure keeps its datatag class (issue
    # #3863); every other operator defers unchanged.
    private def eval_binop(expr : Nodes::BinOpNode) : AnyValue
      return previous_def unless expr.op == "%"
      left_value = eval(expr.left)
      right_value = eval(expr.right)
      left = left_value.raw
      right = right_value.raw
      # A string left operand owns `%`: CPython's str.__mod__ formats any
      # object through str()/repr() before the right operand's hooks run, so
      # host objects such as `omit` must not intercept it.
      fmt_left : String? = if left.is_a?(Markup)
        left.as(Markup).value
      elsif left.is_a?(String)
        left.as(String)
      end
      if f = fmt_left
        tuple_arg = right.is_a?(TupleValue)
        fmt_args = tuple_arg ? right.as(TupleValue).items : [right_value]
        formatted = KrikriJinja.py_format(f, fmt_args, tuple_arg, left.is_a?(Markup))
        return AnyValue.new(left.is_a?(Markup) ? Markup.new(formatted) : formatted)
      end
      if left.is_a?(HostObject) || right.is_a?(HostObject)
        result = left.as?(HostObject).try(&.binary_op(expr.op, right_value, false)) ||
                 right.as?(HostObject).try(&.binary_op(expr.op, left_value, true))
        return result if result
        raise operand_error(left, right, expr.op, expr.line)
      end
      if left.is_a?(Undefined) || right.is_a?(Undefined)
        offending = left.is_a?(Undefined) ? left : right.as(Undefined)
        raise undefined_operand_error(offending, expr.line)
      end
      AnyValue.wrap(modulo(left, right, expr.line))
    end
  end

  # ansible-core's AnsibleEnvironment is built WITH its None->'' finalize, so
  # every `{{ }}` node it compiles renders through it - a macro body's own
  # nodes included.
  ANSIBLE_OUTPUT_FINALIZE = ->(value : AnyValue) { Krikri::KrikriJinjaFilters.ansible_finalize(value) }

  class Evaluator
    # Python/Jinja ordering comparisons with a NaN operand are all False
    # (NaN is unordered, not equal). The engine's compare_values returns an
    # Int32 total-order result and maps NaN to 0, so `<=`/`>=` answered
    # True; check the raw operands before asking it for a comparison.
    private def eval_compare(expr : Nodes::CompareNode) : Bool
      left = eval(expr.left)
      expr.ops.each_with_index do |op, i|
        right = eval(expr.comparators[i])
        ok = case op
             when "==" then values_equal(left, right)
             when "!=" then !values_equal(left, right)
             when "<", ">", "<=", ">="
               !nan_operand?(left) && !nan_operand?(right) && ordered_compare(left, right, op)
             when "in"     then contains?(right, left)
             when "not in" then !contains?(right, left)
             else               raise TemplateError.new("unknown comparison #{op}", expr.line)
             end
        return false unless ok
        left = right
      end
      true
    end

    private def nan_operand?(value : AnyValue) : Bool
      raw = value.raw
      raw.is_a?(Float64) && raw.nan?
    end

    private def ordered_compare(left : AnyValue, right : AnyValue, op : String) : Bool
      cmp = compare_values(left, right, op)
      case op
      when "<"  then cmp < 0
      when ">"  then cmp > 0
      when "<=" then cmp <= 0
      else           cmp >= 0
      end
    end
  end

  class MacroCallable
    # ansible-core 2.19's AnsibleEnvironment.concat returns None for a body
    # that emitted no nodes, so a macro whose output is entirely trimmed away
    # yields None rather than '' (`{{ m() | indent(2) }}` then fails with
    # "unsupported operand type(s) for +=: 'NoneType' and 'str'").
    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      result = previous_def
      raw = result.raw
      if (raw.is_a?(String) && raw.empty?) || (raw.is_a?(Markup) && raw.value.empty?)
        AnyValue.new(nil)
      else
        result
      end
    end
  end
end

module Krikri
  # Ansible's own filters, registered directly on the krikri-jinja engine
  # shared by the module-level `render` / `evaluate_expression` helpers, so
  # expression evaluation and template rendering resolve the same names with
  # the same semantics.
  module KrikriJinjaFilters
    # Filters whose undefined value or arguments they handle themselves:
    # default/d pick their fallback, type_debug names the marker, mandatory
    # reports the missing name, ternary returns an argument untouched.
    UNDEFINED_TOLERANT_FILTERS = Set{"default", "d", "type_debug", "mandatory", "ternary"}
    # Filters whose value is a container they only read selectively (or hand
    # on lazily), so the engine leaves the container alone and the hook below
    # decides which reads consume a deferred member.
    CONTAINER_POLICY_FILTERS = Set{
      "combine", "selectattr", "rejectattr", "map", "select", "reject",
      "path_join", "list", "length", "count", "random",
    }
    # Tests whose answer depends only on the operand's type or presence,
    # never on reading its container members (`l is defined`, `l is
    # sequence`).
    NON_CONSUMING_TESTS = Set{
      "defined", "undefined", "none", "string", "number", "integer",
      "float", "boolean", "mapping", "sequence", "iterable", "callable",
      "sameas", "escaped", "filter", "test",
    }

    # Filters that tell a range from the list it iterates as.
    RANGE_AWARE_FILTERS = Set{"type_debug", "string", "default", "d", "length", "count", "to_yaml", "to_nice_yaml"}

    # krikri's own filters know lists, not ranges, and every other filter
    # only iterates its operand.
    private def self.range_as_list(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      (range = value.raw.as?(KrikriJinja::RangeValue)) ? KrikriJinja::AnyValue.new(range.to_a) : value
    end

    # ansible.utils' AnsibleArgSpecValidator refuses any keyword outside
    # the filter plugin's documented options (issue #3799); the detail is
    # the list-repr text AnsibleFilterError carries.
    private def self.reject_utils_unknown_kwargs!(name : String, kwargs : Hash(String, JSON::Any)) : Nil
      if detail = IpAddrCore.unsupported_kwargs_message(name, kwargs.keys)
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "ansible.utils.#{name}", detail), 0)
      end
    end

    # The real plugins bind `dict(zip(keys, args[1:]))` then merge kwargs,
    # so the piped value supplies the first option unless overridden by a
    # keyword (value=/arg=) and extra positionals bind later option names;
    # the argspec validator then int-converts its integer options.
    private def self.bind_utils_options!(name : String, value : JSON::Any, args : Array(JSON::Any),
                                         kwargs : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      bound = IpAddrCore.bind_options(name, value, args, kwargs)
      if detail = IpAddrCore.validate_bound_options(bound)
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "ansible.utils.#{name}", detail), 0)
      end
      bound
    end

    private def self.undefined_tolerant_short_name(name : String) : String
      (name.count('.') >= 2 ? name.rpartition('.')[2] : name).downcase
    end

    # The engine calls this on a filter's or test's value and arguments
    # before it runs. A non-tolerant filter consumes a deferred container
    # member, so the member resolves (and raises its missing name when it
    # bottoms out at an unset variable); tests only consume the members
    # their kind actually reads (issue #3596).
    def self.undefined_propagation_hook(kind : String, name : String, value : KrikriJinja::AnyValue,
                                        args : Array(KrikriJinja::AnyValue),
                                        kwargs : Hash(String, KrikriJinja::AnyValue)) : KrikriJinja::AnyValue
      short = undefined_tolerant_short_name(name)
      if kind == "filter"
        unless RANGE_AWARE_FILTERS.includes?(short)
          value = range_as_list(value)
          args.map! { |arg| range_as_list(arg) }
          kwargs.transform_values! { |arg| range_as_list(arg) }
        end
      end
      if kind == "test"
        unless NON_CONSUMING_TESTS.includes?(short)
          resolve_deferred_members(value)
          args.each { |arg| resolve_deferred_members(arg) }
          kwargs.each_value { |arg| resolve_deferred_members(arg) }
        end
        return value
      end
      return value if UNDEFINED_TOLERANT_FILTERS.includes?(short)
      if short == "regex_replace"
        raise_unhashable_regex_arg(args)
        raise_unhashable_regex_arg(kwargs.values)
      end
      # length/count only measure the container; they never read its
      # members, so a lazy container still answers (a direct undefined
      # value is propagated by the engine before this hook).
      return value if short.in?("length", "count")
      case short
      when "combine", "selectattr", "rejectattr", "path_join"
        return value
      when "first", "last"
        if items = value.raw.as?(Array)
          (short == "first" ? items.first? : items.last?).try { |item| resolve_deferred_members(item) }
        end
        return value
      when "random"
        return value
      when "join", "reverse", "list", "sort"
        # Python/Jinja iterate a dict for its keys only, so a deferred dict
        # value must never resolve (issues #3948/#3904). Handing the filter
        # the key list also keeps the engine's own nested-undefined
        # propagation from walking the dict's values before the filter runs.
        value = KrikriJinja::AnyValue.new(KrikriJinja.to_iterable(value)) if value.raw.is_a?(Hash)
      when "map"
        unless kwargs.has_key?("attribute")
          value = KrikriJinja::AnyValue.new(KrikriJinja.to_iterable(value)) if value.raw.is_a?(Hash)
          consume_undefined(value)
          args.each { |arg| consume_undefined(arg) }
          kwargs.each_value { |arg| consume_undefined(arg) }
        end
        return value
      when "select", "reject"
        test_name = (args[0]?.try(&.raw.as?(String)) || kwargs["test"]?.try(&.raw.as?(String))).to_s
        return value if test_name.in?("defined", "undefined")
        consume_undefined(value)
        args.each { |arg| consume_undefined(arg) }
        kwargs.each_value { |arg| consume_undefined(arg) }
        return value
      end
      resolve_deferred_members(KrikriJinja.filter_reads(short, value, args, kwargs))
      args.each { |arg| resolve_deferred_members(arg) }
      kwargs.each_value { |arg| resolve_deferred_members(arg) }
      value
    end

    # real's regex_replace hands its pattern/replacement straight to Python's
    # regex engine, which rejects a lazy container operand as unhashable
    # before reading its members.
    private def self.raise_unhashable_regex_arg(args : Array(KrikriJinja::AnyValue)) : Nil
      args.each do |arg|
        type_name = case arg.raw
                    when Array then "'_AnsibleLazyTemplateList'"
                    when Hash  then "'_AnsibleLazyTemplateDict'"
                    end
        next unless type_name
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "ansible.builtin.regex_replace",
            "unhashable type: #{type_name}"), 0)
      end
    end

    private def self.strict_or_nested_undefined(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue?
      case raw = value.raw
      when KrikriJinja::CondExprUndefined
        nil
      when KrikriJinja::Undefined
        return value if raw.is_a?(KrikriJinja::StrictUndefined)
        marker = KrikriJinja::StrictUndefined.new(raw.name, raw.chainable)
        marker.hint = raw.hint
        KrikriJinja::AnyValue.new(marker)
      when Array
        raw.each do |item|
          if found = strict_or_nested_undefined(item)
            return found
          end
        end
        nil
      when Hash
        # `list` over a dict reads its keys only, never the mapping values,
        # so a deferred value under a key must stay unread (issue #3904).
        nil
      when KrikriJinja::TupleValue
        raw.items.each do |item|
          if found = strict_or_nested_undefined(item)
            return found
          end
        end
        nil
      when KrikriJinja::GeneratorValue
        raw.items.each do |item|
          if found = strict_or_nested_undefined(item)
            return found
          end
        end
        nil
      end
    end

    private def self.register_lenient_collection_filters : Nil
      list_builtin = KrikriJinja.default_engine.filters["list"]?
      if list_builtin
        KrikriJinja.register_default_filter("list") do |value, args, kwargs, context|
          if (raw = value.raw).is_a?(KrikriJinja::Undefined) && !raw.is_a?(KrikriJinja::CondExprUndefined)
            if !raw.strict? && !Krikri::VarSubstitutor.strict_span_active?
              next KrikriJinja::AnyValue.new([] of KrikriJinja::AnyValue)
            end
            if raw.is_a?(KrikriJinja::StrictUndefined)
              next value
            end
            marker = KrikriJinja::StrictUndefined.new(raw.name, raw.chainable)
            marker.hint = raw.hint
            next KrikriJinja::AnyValue.new(marker)
          end
          if found = strict_or_nested_undefined(value)
            next found
          end
          list_builtin.call(value, args, kwargs, context)
        end
      end
      {"length", "count"}.each do |name|
        builtin = KrikriJinja.default_engine.filters[name]?
        next unless builtin
        KrikriJinja.register_default_filter(name) do |value, args, kwargs, context|
          if (raw = value.raw).is_a?(KrikriJinja::Undefined) && !raw.is_a?(KrikriJinja::CondExprUndefined)
            if !raw.strict? && !Krikri::VarSubstitutor.strict_span_active?
              next KrikriJinja::AnyValue.new(0i64)
            end
            if raw.is_a?(KrikriJinja::StrictUndefined)
              next value
            end
            marker = KrikriJinja::StrictUndefined.new(raw.name, raw.chainable)
            marker.hint = raw.hint
            next KrikriJinja::AnyValue.new(marker)
          end
          builtin.call(value, args, kwargs, context)
        end
      end
    end

    private def self.resolve_deferred_members(value : KrikriJinja::AnyValue) : Nil
      case raw = value.raw
      when Array
        raw.each { |item| resolve_deferred_members(item) }
      when Hash
        raw.each_value { |item| resolve_deferred_members(item) }
      when KrikriJinja::TupleValue
        raw.items.each { |item| resolve_deferred_members(item) }
      when KrikriJinja::GeneratorValue
        raw.items.each { |item| resolve_deferred_members(item) }
      when Krikri::DeferredUndefined
        raise KrikriJinja::TemplateError.new(raw.hint || "'undefined' is undefined", 0,
          kind: KrikriJinja::ErrorKind::Undefined)
      end
    end

    private def self.consume_undefined(value : KrikriJinja::AnyValue) : Nil
      case raw = value.raw
      when KrikriJinja::CondExprUndefined
        return
      when KrikriJinja::Undefined
        raise KrikriJinja::TemplateError.new(KrikriJinja.undefined_message(raw), 0,
          kind: KrikriJinja::ErrorKind::Undefined)
      when Array
        raw.each { |item| consume_undefined(item) }
      when Hash
        raw.each_value { |item| consume_undefined(item) }
      when KrikriJinja::TupleValue
        raw.items.each { |item| consume_undefined(item) }
      when KrikriJinja::GeneratorValue
        raw.items.each { |item| consume_undefined(item) }
      end
    end

    # A deferred container member reaches the engine as DeferredUndefined
    # (see JinjaRenderer.engine_value_from_json); JSON-level filters and
    # tests treat it as the raw template text the lazy container holds, so an
    # untouched member stays lazy and real consumption is caught by the
    # deferred-leaf leak guards (issue #3075).
    private def self.jsonify_deferred(value : KrikriJinja::AnyValue) : JSON::Any
      KrikriJinja.to_json_any(VariableSubstitutor::JinjaRenderer.restore_deferred_members(value))
    end

    # The second operand of a set filter plus whether it came from an
    # ansible-tagged variable. FilterCore.set_second_arg validates the
    # signature and picks args[0] over the b= keyword the same way.
    private def self.set_filter_other(filter_name : String,
                                      args : Array(KrikriJinja::AnyValue),
                                      kwargs : Hash(String, KrikriJinja::AnyValue)) : {JSON::Any, Bool}
      json_args = args.map { |arg| jsonify_deferred(arg) }
      json_kwargs = kwargs.transform_values { |arg| jsonify_deferred(arg) }
      other = VariableSubstitutor::FilterCore.set_second_arg(filter_name, json_args, json_kwargs)
      tagged = if args.empty?
                 kwargs["b"]?.try(&.ansible_tagged?) || false
               else
                 args[0].ansible_tagged?
               end
      {other, tagged}
    end

    def self.register_json_filter(name : String, &block : KrikriJinja::JsonFilterFn) : KrikriJinja::Engine
      KrikriJinja.register_default_filter(name) do |value, args, kwargs, _ctx|
        begin
          result = block.call(
            jsonify_deferred(value),
            args.map { |arg| jsonify_deferred(arg) },
            kwargs.transform_values { |arg| jsonify_deferred(arg) }
          )
          KrikriJinja.from_json_any(result)
        rescue ex : KrikriJinja::TemplateError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::UndefinedVariableError | Krikri::LookupPluginError | Krikri::PythonLookupRunner::LookupError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | Krikri::VariableSubstitutor::UnknownTestError | Krikri::VariableSubstitutor::TemplateSyntaxError
          raise ex
        rescue ex
          raise_wrapped_filter_error(name, ex)
        end
      end
    end

    # A JSON-level filter that RAN and raised gets ansible's plugin wrapper
    # here, naming the filter the caller wrote, instead of leaking the bare
    # exception as a generic rendering failure on routes that do not fall
    # back through FilterEngine (debug `var:` expression evaluation, issue
    # #3609). A failure that already carries the wrapper keeps its own chain.
    private def self.raise_wrapped_filter_error(name : String, ex : Exception) : NoReturn
      message = ex.message || "filter failed"
      raise ex if message.starts_with?("The filter plugin '") || message.starts_with?("The test plugin '")
      fqcn = name.includes?('.') ? name : "ansible.builtin.#{name}"
      raise KrikriJinja::TemplateError.new(PluginFailure.message("filter", fqcn, message), 0)
    end

    # Per-node provenance for the json_query filter: containers crossing
    # jinja are _AnsibleLazyTemplate*, while scalar leaves and dict keys keep
    # the tag of their variable/filter origin (issue #3511).
    def self.jmespath_tags(value : KrikriJinja::AnyValue) : Krikri::JMESPath::TagNode
      case raw = value.raw
      when Array
        Krikri::JMESPath::TagNode.new(true, items: raw.map { |item| jmespath_tags(item) })
      when Hash
        fields = Hash(String, Krikri::JMESPath::TagNode).new
        raw.each { |key, item| fields[KrikriJinja.dict_key_wire(key)] = jmespath_tags(item) }
        Krikri::JMESPath::TagNode.new(true, fields: fields, keys_tagged: value.ansible_tagged?)
      when KrikriJinja::TupleValue
        Krikri::JMESPath::TagNode.new(true, items: raw.items.map { |item| jmespath_tags(item) })
      when KrikriJinja::GeneratorValue
        Krikri::JMESPath::TagNode.new(true, items: raw.materialize.map { |item| jmespath_tags(item) })
      when Nil, Bool, KrikriJinja::Undefined
        Krikri::JMESPath::TagNode.new(false)
      else
        Krikri::JMESPath::TagNode.new(value.ansible_tagged?)
      end
    end

    def self.register_json_test(name : String, &block : KrikriJinja::JsonTestFn) : KrikriJinja::Engine
      KrikriJinja.register_default_test(name) do |value, args, kwargs, _ctx|
        block.call(
          jsonify_test_operand(value),
          args.map { |arg| jsonify_test_operand(arg) },
          kwargs.transform_values { |arg| jsonify_test_operand(arg) }
        )
      end
    end

    # The JSON conversion of a test's value and arguments (issue #3862):
    # real ansible-core fails EVERY test applied to an undefined value -
    # defined/undefined excepted, which the engine answers itself and so
    # never reach a JSON test - with the undefined wording, while the
    # lenient undefined marker would otherwise convert to JSON null and the
    # test would answer from NoneType ("'NoneType' object is not iterable"
    # where real reports "'no_such_var' is undefined").
    private def self.jsonify_test_operand(value : KrikriJinja::AnyValue) : JSON::Any
      if (raw = value.raw).is_a?(KrikriJinja::Undefined)
        raise KrikriJinja.undefined_error(raw.as(KrikriJinja::Undefined))
      end
      jsonify_deferred(value)
    end

    # test/core.py truthy/falsy(value, convert_bool=False) are ordinary Python
    # functions, so CPython's call binding rejects extra positionals, a keyword
    # colliding with a bound positional, or an unknown keyword before the body
    # runs. CPython walks the keyword args in call order and checks each one
    # before the positional count, so either kind of keyword error wins over a
    # too-many-positionals error (live-verified vs 2.21.6).
    private def self.convert_bool_argument?(test_name : String,
                                            args : Array(JSON::Any),
                                            kwargs : Hash(String, JSON::Any)) : Bool
      kwargs.each_key do |key|
        detail = if key == "value"
                   "#{test_name}() got multiple values for argument 'value'"
                 elsif key == "convert_bool"
                   unless args.empty?
                     "#{test_name}() got multiple values for argument 'convert_bool'"
                   end
                 else
                   PythonKeywordSuggestion.unexpected_keyword(test_name, key, ["value", "convert_bool"])
                 end
        raise_plugin_failure("test", "ansible.builtin.#{test_name}", detail) if detail
      end
      if args.size > 1
        raise_plugin_failure("test", "ansible.builtin.#{test_name}",
          "#{test_name}() takes from 1 to 2 positional arguments but #{args.size + 1} were given")
      end
      arg = args[0]? || kwargs["convert_bool"]?
      arg ? py_truthy(arg) : false
    end

    # Real truthy() runs convert_bool.boolean() first when asked, catching its
    # TypeError and falling back to plain Python truthiness, so an unparsed
    # spelling like "maybe" stays truthy while "false"/"off"/"0" are false.
    # boolean() only changes the verdict for recognized string spellings;
    # numbers (0/1), bools, None and containers already match bool().
    private def self.truthy_test(value : JSON::Any, convert_bool : Bool) : Bool
      if convert_bool && (raw = value.raw).is_a?(String)
        converted = PluginHelpers::BoolConversion.strict_string_value(raw)
        return converted unless converted.nil?
      end
      py_truthy(value)
    end

    # Real Python/Jinja2 truthiness over JSON values: `false`, `0`, null,
    # undefined, the empty string, and empty collections are falsy.
    def self.py_truthy(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil          then false
      when Bool         then raw
      when Int64, Int32 then raw != 0
      when Float64      then raw != 0.0
      when String       then !raw.empty?
      when Array        then !raw.empty?
      when Hash         then !raw.empty?
      else                   true
      end
    end

    private def self.any_all_items(test_name : String, value : JSON::Any, tagged : Bool = false) : Array(JSON::Any)
      if (items = value.as_a?)
        return items
      end
      if (hash = value.as_h?)
        return hash.keys.map { |key| JSON::Any.new(key) }
      end
      if !Krikri.bigint_digits(value).nil? ||
         value.raw.nil? || value.raw.is_a?(Bool) || value.raw.is_a?(Int64) ||
         value.raw.is_a?(Int32) || value.raw.is_a?(Float64)
        raise_plugin_failure("test", "ansible.builtin.#{test_name}",
          "'#{py_type_name(value, tagged)}' object is not iterable")
      end
      if value.raw.is_a?(String)
        value.as_s.chars.map { |char| JSON::Any.new(char.to_s) }
      else
        [] of JSON::Any
      end
    end

    # mathstuff's `issubset(a, b)` / `issuperset(a, b)` bind the tested value
    # to `a` and accept `b` either positionally or by keyword. Reproduce
    # CPython's binding order before either set() runs (issue #3879):
    # keywords are checked in insertion order for unknown names and duplicate
    # bindings, then too many positionals, then the missing required `b`.
    private def self.subset_test_operand(test_name : String,
                                         args : Array(KrikriJinja::AnyValue),
                                         kwargs : Hash(String, KrikriJinja::AnyValue)) : KrikriJinja::AnyValue
      func = test_name.includes?("superset") ? "issuperset" : "issubset"
      bound_b = !args.empty?
      kw_b : KrikriJinja::AnyValue? = nil
      kwargs.each do |key, arg|
        unless key == "a" || key == "b"
          raise_subset_test_failure(test_name,
            PythonKeywordSuggestion.unexpected_keyword(func, key, ["a", "b"]))
        end
        if key == "a" || bound_b
          raise_subset_test_failure(test_name, "#{func}() got multiple values for argument '#{key}'")
        end
        bound_b = true
        kw_b = arg
      end
      if args.size > 1
        raise_subset_test_failure(test_name,
          "#{func}() takes 2 positional arguments but #{args.size + 1} were given")
      end
      operand_b = args[0]? || kw_b
      if operand_b.nil?
        raise_subset_test_failure(test_name, "#{func}() missing 1 required positional argument: 'b'")
      end
      operand_b
    end

    private def self.raise_subset_test_failure(test_name : String, detail : String) : NoReturn
      raise_plugin_failure("test", "ansible.builtin.#{test_name}", detail)
    end

    # The subset/superset tests' operand iteration. FilterCore decides
    # which operands Python's set() iterates (array elements / string
    # characters / mapping keys) and raises the non-iterable TypeError
    # wording (issues #3828/#3829); real's test plugin wrapper reports it
    # under the test name the template asked for - `is issubset` reports
    # ansible.builtin.issubset - so the failure is wrapped here with the
    # registration's own name.
    private def self.set_test_items(test_name : String, value : JSON::Any, tagged : Bool = false) : Array(JSON::Any)
      VariableSubstitutor::FilterCore.test_operand_items(value, tagged)
    rescue ex : VariableSubstitutor::FilterCore::SetOperandError
      raise_plugin_failure("test", "ansible.builtin.#{test_name}",
        ex.message || "test failed")
    end

    def self.any_list(items : Array(String)) : Array(JSON::Any)
      items.map { |item| JSON::Any.new(item) }
    end

    # uri.py's is_uri/is_urn/is_url verdicts over Python's own urlparse
    # semantics. *name* is the test name asked: "uri" accepts any
    # parseable string, "urn" additionally filters the lowercased `urn`
    # scheme, and "url" requires a non-empty netloc or a `file` scheme.
    # *schemes* is the optional first argument (Python's `in` check); a
    # FALSY argument (empty list/dict/string, false, 0) is `not schemes`
    # in Python, so it skips the membership check entirely.
    def self.uri_test(name : String, value : JSON::Any, schemes : JSON::Any?) : Bool
      # urlparse's _decode_args coerces any falsy non-string operand (0, 0.0,
      # false, empty list/dict) to '', so ansible-core accepts all of them
      # as a `uri`; truthy non-strings still fail the decode and are false.
      text = case raw = value.raw
             when Nil    then ""
             when String then raw
             else
               return false if py_truthy(value)
               ""
             end
      parsed = uri_test_parse(text)
      return false unless parsed
      scheme, netloc = parsed
      if schemes && py_truthy(schemes)
        member = case wanted = schemes.raw
                 when String then wanted.includes?(scheme) # Python `in` on a string is substring
                 when Array  then wanted.any? { |entry| entry.raw.as?(String) == scheme }
                   # Python `in` on a mapping tests the keys; a marked key
                   # stands for a non-string, so it never equals the scheme.
                 when Hash then wanted.keys.any? { |key| key == scheme }
                 else           return false
                 end
        return false unless member
      end
      case name
      when "urn" then scheme == "urn"
      when "url" then !netloc.empty? || scheme == "file"
      else            true
      end
    end

    # The scheme/netloc urlparse would read out of *text*, or nil where
    # urlparse raises: a netloc failing urlsplit's bracketed-IPv6
    # validation (unmatched brackets, junk between ']' and the port, or a
    # bracketed host that is not an IPv6/IPvFuture literal), or whose NFKC
    # normalization introduces a /?#@: delimiter. Leading C0 control and
    # space characters are stripped first (WHATWG's basic URL parser
    # strips them), then ASCII tab/CR/LF throughout, like urllib does
    # since its CVE fix.
    def self.uri_test_parse(text : String) : {String, String}?
      text = text.lstrip { |char| char.ord <= 0x20 }
      text = text.gsub(/[\t\r\n]/, "")
      scheme = ""
      rest = text
      if colon = text.index(':')
        candidate = text[0...colon]
        if !candidate.empty? && candidate[0].ascii_letter? &&
           candidate.each_char.all? { |char| char.ascii_alphanumeric? || char == '+' || char == '-' || char == '.' }
          scheme = candidate.downcase
          rest = text[(colon + 1)..]
        end
      end
      netloc = ""
      if rest.starts_with?("//")
        after = rest[2..]
        cut = after.size
        after.each_char_with_index do |char, index|
          if char == '/' || char == '?' || char == '#'
            cut = index
            break
          end
        end
        netloc = after[0...cut]
      end
      begin
        VariableSubstitutor::FilterCore.validate_urlsplit_brackets(netloc)
      rescue ArgumentError
        return nil
      end
      return nil if netloc.includes?('[') && !netloc.includes?(']')
      # urlsplit's _checknetloc: an empty or ASCII netloc is never
      # rejected; otherwise strip the ASCII @:#? the netloc legitimately
      # carries (userinfo/port), NFKC-normalize what is left, and reject
      # only when the normalization changed it AND the result introduces
      # a /?#@: delimiter.
      unless netloc.empty? || netloc.ascii_only?
        stripped = netloc.gsub(/[@:#?]/, "")
        normalized = stripped.unicode_normalize(:nfkc)
        if stripped != normalized &&
           (normalized.includes?('/') || normalized.includes?('?') ||
           normalized.includes?('#') || normalized.includes?('@') ||
           normalized.includes?(':'))
          return nil
        end
      end
      {scheme, netloc}
    end

    # YAML documents carry no JSON typing, so convert structurally rather
    # than round-tripping through JSON text. A mapping key keeps the Python
    # type the YAML resolver gave it (from_yaml of `1: a` is a dict with the
    # int key 1 in real ansible, so dict2items/to_yaml report an int), which
    # the string-keyed JSON model carries as the engine's key marker.
    def self.yaml_to_json(node : YAML::Any) : JSON::Any
      case raw = node.raw
      when Nil     then JSON::Any.new(nil)
      when Bool    then JSON::Any.new(raw)
      when Int64   then JSON::Any.new(raw)
      when Float64 then JSON::Any.new(raw)
      when String  then JSON::Any.new(raw)
      when Array   then JSON::Any.new(raw.map { |item| yaml_to_json(item) })
      when Hash    then JSON::Any.new(raw.to_h { |key, item| {Krikri::Vault.yaml_key_text(key, true), yaml_to_json(item)} })
      else              JSON::Any.new(node.to_s)
      end
    end

    # Role-local `test_plugins/*.py` define tests on the controller at run
    # time, so they are resolved per render (the rendering scope decides
    # which role's plugin directory applies) and registered on that render's
    # own engine - the test-side twin of Krikri::UnknownFilter.
    # *scope_source* is the same lazy whole-scope supplier as
    # UnknownFilter.ensure_python_filter's.
    def self.ensure_python_test(name : String, vars : Hash(String, JSON::Any),
                                engine : KrikriJinja::Engine,
                                scope_source : Proc(Hash(String, JSON::Any))? = nil) : Bool
      role_path = vars["role_path"]?.try(&.as_s?)
      playbook_dir = vars["playbook_dir"]?.try(&.as_s?)
      return false unless PythonTestRunner.defines_test?(name, PythonTestRunner.find_sources(role_path, playbook_dir))

      engine.register_test(name) do |value, args, kwargs, _ctx|
        sources = PythonTestRunner.find_sources(
          vars["role_path"]?.try(&.as_s?), vars["playbook_dir"]?.try(&.as_s?)
        )
        if sources.empty? || !PythonTestRunner.defines_test?(name, sources)
          raise KrikriJinja::TemplateError.new("No test named '#{name}'.", 0)
        end
        py_truthy(PythonTestRunner.call_test(
          name, sources, jsonify_deferred(value),
          args.map { |arg| jsonify_deferred(arg) },
          kwargs.transform_values { |arg| jsonify_deferred(arg) },
          scope_source.try(&.call) || vars
        ))
      end
      true
    end

    private def self.combinable_items(value : JSON::Any, filter_name : String) : Array(JSON::Any)
      case raw = value.raw
      when Array
        raw
      when Hash
        raw.keys.map { |key| Krikri.key_marker_value(key) || JSON::Any.new(key) }
      when String
        raw.chars.map { |char| JSON::Any.new(char.to_s) }
      else
        raise_plugin_failure("filter", "ansible.builtin.#{filter_name}",
          "'#{lazy_container_simple_name(value)}' object is not iterable")
      end
    end

    # A missing key is raised inside ansible's `except KeyError` block, so
    # Display prints its own Origin-less caused-by record after the plugin
    # wrapper; every other subelements failure is raised directly and stays
    # inline on the wrapper line (issue #3606, live-verified vs 2.21.6).
    private def self.subelements_failure(detail : String, chained : Bool = false) : NoReturn
      raise_plugin_failure("filter", "ansible.builtin.subelements", detail, chained: chained)
    end

    # The filter's field spec is either a dotted string or a list whose items
    # are used verbatim, so an integer item stays an integer (issue #3788).
    private def self.subelements_fields(field_spec : JSON::Any) : Array(JSON::Any)
      if text = field_spec.as_s?
        text.split('.').map { |field| JSON::Any.new(field) }
      elsif list = field_spec.as_a?
        list
      else
        subelements_failure("subelements must be a list or a string")
      end
    end

    # A Python dict's non-string key lives in the string-keyed JSON model
    # under the engine's marker encoding; try the same type-preserving form
    # and the True/1 alias real Python dicts resolve.
    private def self.subelements_field_key(hash : Hash(String, JSON::Any), field : JSON::Any) : String?
      key = KrikriJinja.from_json_any(field)
      candidates = [KrikriJinja.dict_key(key)]
      if alternate = KrikriJinja.dict_key_alt(key)
        candidates << alternate
      end
      if string_alt = KrikriJinja.dict_key_string_alt(key)
        candidates << string_alt
      end
      candidates.find { |candidate| hash.has_key?(candidate) }
    end

    # Python's `values[subelement]`: a string field keys a mapping, while a
    # sequence indexes with an integer (and a missing mapping key is the only
    # subscript failure skip_missing swallows). A list/dict field item is
    # unhashable against a mapping (issue #3789, live-verified vs 2.21.6).
    private def self.subelements_child(values : JSON::Any, field : JSON::Any,
                                       skip_missing : Bool) : JSON::Any?
      if hash = values.raw.as?(Hash(String, JSON::Any))
        if field.raw.is_a?(Array) || field.raw.is_a?(Hash)
          subelements_failure(
            "the key #{py_str(field)} should point to a dictionary, got '#{py_str(values)}': unhashable type: '#{lazy_container_simple_name(field)}'")
        end
        if key = subelements_field_key(hash, field)
          return hash[key]
        end
        return nil if skip_missing
        subelements_failure(
          "could not find #{ResultDisplay.python_repr(field)} key in iterated item #{ResultDisplay.python_repr(values)}",
          chained: true)
      end
      subelements_index(values, field)
    end

    private def self.subelements_index(values : JSON::Any, field : JSON::Any) : JSON::Any
      case raw = values.raw
      when Array(JSON::Any)
        if index = subelements_int_index(field)
          if resolved = subelements_resolve_index(index, raw.size)
            return raw[resolved]
          end
          subelements_failure("list index out of range")
        end
        subelements_subscript_failure(values, field, "list indices must be integers or slices")
      when String
        subelements_failure("'int' object is not subscriptable") if Krikri.bigint_digits(raw)
        if index = subelements_int_index(field)
          chars = raw.chars
          if resolved = subelements_resolve_index(index, chars.size)
            return JSON::Any.new(chars[resolved].to_s)
          end
          subelements_failure("string index out of range")
        end
        subelements_subscript_failure(values, field, "string indices must be integers", quoted: true)
      else
        subelements_failure(
          "the key #{py_str(field)} should point to a dictionary, got '#{py_str(values)}': " \
          "'#{py_type_name(values)}' object is not subscriptable")
      end
    end

    private def self.subelements_int_index(field : JSON::Any) : Int64?
      case raw = field.raw
      when Int64 then raw
      when Bool  then raw ? 1_i64 : 0_i64
      when String
        # A marked bigint is still a Python int to the subscript, and CPython
        # rejects an int too wide for ssize_t as an IndexError rather than a
        # TypeError (live-verified vs 2.21.6: `[1][2**64]`).
        if digits = Krikri.bigint_digits(raw)
          return digits.to_i64? || subelements_failure("cannot fit 'int' into an index-sized integer")
        end
      end
    end

    private def self.subelements_resolve_index(index : Int64, size : Int32) : Int32?
      actual = index < 0 ? index + size : index
      return nil if actual < 0 || actual >= size
      actual.to_i32
    end

    # The TypeError `values[subelement]` raises when a sequence is subscripted
    # with a non-integer (issue #3614, live-verified vs 2.21.6).
    private def self.subelements_subscript_failure(values : JSON::Any, field : JSON::Any,
                                                   prefix : String, quoted : Bool = false) : NoReturn
      got = values.raw.is_a?(Hash) || values.raw.is_a?(Array) ? ResultDisplay.python_repr(values) : py_str(values)
      type = subelements_index_type_name(field)
      type = "'#{type}'" if quoted
      subelements_failure(
        "the key #{py_str(field)} should point to a dictionary, got '#{got}': #{prefix}, not #{type}")
    end

    # A Python index type name: strings stay their builtin name, while a
    # list/dict comes from an ansible template and reports the lazy
    # container wrapper's unquoted class name (issue #3789).
    private def self.subelements_index_type_name(field : JSON::Any) : String
      case field.raw
      when Array, Hash then lazy_container_simple_name(field)
      else                  py_type_name(field)
      end
    end

    # Shared-engine twin of #ensure_python_test, for the `{{ }}` expression
    # path: the test is registered once on the process-wide default engine,
    # so it must resolve the rendering scope's plugin sources and variables
    # from each call's host context, never from the scope that happened to
    # register it (a later role would otherwise dispatch to the wrong role's
    # plugin file). Mirrors UnknownFilter.ensure_shared_python_filter.
    def self.ensure_shared_python_test(name : String, vars : Hash(String, JSON::Any)) : Bool
      role_path = vars["role_path"]?.try(&.as_s?)
      playbook_dir = vars["playbook_dir"]?.try(&.as_s?)
      return false unless PythonTestRunner.defines_test?(name, PythonTestRunner.find_sources(role_path, playbook_dir))

      KrikriJinja.register_default_test(name) do |value, args, kwargs, ctx|
        host = ctx.host_context
        scope = host.is_a?(Krikri::JinjaHostContext) ? host.vars : {} of String => JSON::Any
        sources = PythonTestRunner.find_sources(
          scope["role_path"]?.try(&.as_s?), scope["playbook_dir"]?.try(&.as_s?)
        )
        if sources.empty? || !PythonTestRunner.defines_test?(name, sources)
          raise KrikriJinja::TemplateError.new("No test named '#{name}'.", 0)
        end
        py_truthy(PythonTestRunner.call_test(
          name, sources, KrikriJinja.to_json_any(value),
          args.map { |arg| KrikriJinja.to_json_any(arg) },
          kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }, scope
        ))
      end
      true
    end

    # Python's type name for a JSON value, as Ansible's error messages
    # report it. A value read from an ansible variable carries a datatag
    # subclass (issue #3863); literals and computed values keep plain names.
    def self.py_type_name(value : JSON::Any, tagged : Bool = false) : String
      case raw = value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then tagged ? "_AnsibleTaggedInt" : "int"
      when Float64 then tagged ? "_AnsibleTaggedFloat" : "float"
      when String
        if Krikri.bigint_digits(raw)
          tagged ? "_AnsibleTaggedInt" : "int"
        else
          tagged ? "_AnsibleTaggedStr" : "str"
        end
      when Array then tagged ? "_AnsibleLazyTemplateList" : "list"
      else            tagged ? "_AnsibleLazyTemplateDict" : "dict"
      end
    end

    # ansible's task-argument templating hands every collection operand to a
    # filter as a lazy container, so a filter's own TypeError names that
    # class where krikri's JSON model has only the plain collection:
    # `[1] | dict2items` reports _AnsibleLazyTemplateList in 2.21.6, never
    # list (issue #2731). Scalars keep their plain Python type name.
    private def self.lazy_container_simple_name(value : JSON::Any, tagged : Bool = false) : String
      case value.raw
      when Array then "_AnsibleLazyTemplateList"
      when Hash  then "_AnsibleLazyTemplateDict"
      else            py_type_name(value, tagged)
      end
    end

    # The qualified spelling the same message uses inside `<class '...'>`:
    # dict2items/items2dict build it from `type(value)`, whose repr carries
    # the class's module path, unlike root's TypeError which prints
    # `__name__` alone.
    private def self.lazy_container_qualified_name(value : JSON::Any) : String
      case value.raw
      when Array then "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList"
      when Hash  then "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict"
      else            py_type_name(value)
      end
    end

    # Ansible's `bool` filter (ansible/plugins/filter/core.py's to_bool):
    # strings are lowercased and ints stringified before matching the fixed
    # true/false keyword sets; anything else is matched as the raw object in
    # `v in {set}` / `v == 1`, where only a float equal to 1 is truthy and a
    # list raises TypeError in the set membership check (caught as False).
    # Every fallback value emits core's deprecation (removed in ansible-core
    # 2.23).
    TRUE_KEYWORDS  = {"yes", "on", "true", "1"}
    FALSE_KEYWORDS = {"no", "off", "false", "0"}

    # Jinja2's base Undefined (a false else-less inline conditional) is
    # class Undefined, not ansible's UndefinedMarker subclass, and the
    # bool filter names both its value and type with that class name
    # (live-verified vs ansible-core 2.21.6, issue #2889).
    private def self.ansible_bool_value(value : KrikriJinja::AnyValue) : Bool
      if value.raw.is_a?(KrikriJinja::CondExprUndefined)
        ResultDisplay.emit_core_deprecation(
          "The `bool` filter coerced invalid value Undefined (Undefined) to False. " \
          "This feature will be removed from ansible-core version 2.23."
        )
        return false
      end
      ansible_bool(KrikriJinja.to_json_any(value))
    end

    def self.ansible_bool(value : JSON::Any) : Bool
      raw = value.raw
      keyword = case raw
                when String      then raw.downcase
                when Int64, Bool then raw.to_s.downcase
                end
      if keyword
        # Bools and recognized keyword spellings return early, never warn.
        return true if TRUE_KEYWORDS.includes?(keyword)
        return false if FALSE_KEYWORDS.includes?(keyword)
      end
      # Fallback: only a float equal to 1 is truthy (`v == 1`); strings,
      # other ints (2 | bool is False), None, lists and dicts are False.
      result = raw.is_a?(Float64) && raw == 1.0
      ResultDisplay.emit_core_deprecation(
        "The `bool` filter coerced invalid value #{ResultDisplay.python_repr(value)} " \
        "(#{py_type_name(value)}) to #{result ? "True" : "False"}. " \
        "This feature will be removed from ansible-core version 2.23."
      )
      result
    end

    # The engine hands native filters boxed AnyValue payloads (Markup,
    # Undefined, tuples) that py_type_name's JSON::Any input can't carry, so
    # an error raised from a native filter needs its own mapping to the
    # Python type name ansible-core would report for the same value.
    private def self.py_raw_type_name(raw) : String
      case raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when String
        if Krikri.bigint_digits(raw)
          "int"
        elsif raw == UNDEFINED_MARKER_SENTINEL
          "UndefinedMarker"
        else
          "str"
        end
      when KrikriJinja::Markup            then "Markup"
      when Array                          then "list"
      when Hash                           then "dict"
      when KrikriJinja::TupleValue        then "tuple"
      when KrikriJinja::GeneratorValue    then "list"
      when KrikriJinja::RangeValue        then "range"
      when KrikriJinja::BytesValue        then "bytes"
      when KrikriJinja::CondExprUndefined then "Undefined"
      when KrikriJinja::Undefined         then "UndefinedMarker"
      when KrikriJinja::MacroCallable     then "Macro"
      when KrikriJinja::LoopObject        then "LoopContext"
      when KrikriJinja::BoundMethod       then LazyMethods.type_name(raw)
      when KrikriJinja::SimpleCallable    then raw.name
      when JinjaDateTime::Date            then "date"
      when JinjaDateTime::DateTime        then "datetime"
      when JinjaDateTime::TimeDelta       then "timedelta"
      else                                     raw.class.name.split("::").last
      end
    end

    # `type_debug` reports `type(value).__name__`, so it has to look at the
    # BOXED value: a JSON conversion first erases exactly the types the
    # filter exists to show. A safe string is markupsafe's Markup subclass,
    # os.path.splitext's pair is a tuple, and an undefined is Ansible's
    # UndefinedMarker, never str/list/NoneType (live-verified vs 2.21.6,
    # issue #2874). A lazy generator reports 'list' because that is what
    # real's own lazy container reports for the map/select family.
    #
    # Jinja's own objects are named the way Python names them too - a macro
    # is a Macro, the loop variable a LoopContext, a Python-defined
    # container method a plain bound method, and a global callable its own
    # __name__ (likewise live-verified vs 2.21.6).
    private def self.type_debug_name(raw) : String
      case raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when KrikriJinja::Markup             then "Markup"
      when Array                           then "list"
      when Hash                            then "dict"
      when KrikriJinja::TupleValue         then "tuple"
      when KrikriJinja::GeneratorValue     then "list"
      when KrikriJinja::CondExprUndefined  then "Undefined"
      when KrikriJinja::Undefined          then "UndefinedMarker"
      when KrikriJinja::MacroCallable      then "Macro"
      when KrikriJinja::LoopObject         then "LoopContext"
      when KrikriJinja::BoundMethod        then LazyMethods.type_name(raw)
      when KrikriJinja::RangeValue         then "range"
      when KrikriJinja::SimpleCallable     then raw.name
      when JinjaDateTime::Date             then "date"
      when JinjaDateTime::DateTime         then "datetime"
      when JinjaDateTime::TimeDelta        then "timedelta"
      when String
        # The two string-shaped storage encodings: a BIGINT_SENTINEL_PREFIX
        # value IS the integer it stands for, UNDEFINED_MARKER_SENTINEL IS
        # an undefined.
        if Krikri.bigint_digits(raw)
          "int"
        elsif raw == UNDEFINED_MARKER_SENTINEL
          "UndefinedMarker"
        else
          "str"
        end
      else
        raw.class.name.split("::").last
      end
    end

    # The operand class name real's sum() TypeError reports: a template
    # literal and a variable alike reach the filter as the controller's lazy
    # wrapper (live-verified vs 2.21.6: a list operand says
    # '_AnsibleLazyTemplateList', a dict operand '_AnsibleLazyTemplateDict'
    # and a tuple literal '_AnsibleLazyAccessTuple'), while scalars keep the
    # plain Python name.
    private def self.sum_operand_type(raw) : String
      case raw
      when Array                   then "_AnsibleLazyTemplateList"
      when Hash                    then "_AnsibleLazyTemplateDict"
      when KrikriJinja::TupleValue then "_AnsibleLazyAccessTuple"
      else                              py_raw_type_name(raw)
      end
    end

    # PyYAML's dumper has no representer for markupsafe's Markup, and
    # ansible's to_yaml/to_nice_yaml hand the value straight to yaml.dump:
    # a Markup nested anywhere in the structure fails the task inside the
    # filter with the RepresenterError's own two-argument repr, so the whole
    # boxed value is walked (issue #2890).
    private def self.reject_markup_for_yaml(value : KrikriJinja::AnyValue, name : String) : Nil
      if range = first_range(value)
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", default_plugin_name(name),
            "('cannot represent an object', #{range.repr})"), 0)
      end
      if omit = first_omit(value)
        # PyYAML's dumper has no representer for ansible's _OmitType either.
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", default_plugin_name(name),
            "('cannot represent an object', #{omit.repr})"), 0)
      end
      markup = first_markup(value) || return
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", default_plugin_name(name),
          "('cannot represent an object', Markup(#{Krikri::PythonRepr.string(markup.value)}))"), 0)
    end

    private def self.first_omit(value : KrikriJinja::AnyValue) : Krikri::OmitValue?
      case raw = value.raw
      when Krikri::OmitValue then raw
      when Array
        raw.each do |item|
          found = first_omit(item)
          return found if found
        end
        nil
      when KrikriJinja::TupleValue
        raw.items.each do |item|
          found = first_omit(item)
          return found if found
        end
        nil
      when Hash
        raw.each_value do |item|
          found = first_omit(item)
          return found if found
        end
        nil
      end
    end

    private def self.first_range(value : KrikriJinja::AnyValue) : KrikriJinja::RangeValue?
      case raw = value.raw
      when KrikriJinja::RangeValue then raw
      when Array
        raw.each do |item|
          found = first_range(item)
          return found if found
        end
        nil
      when KrikriJinja::TupleValue
        raw.items.each do |item|
          found = first_range(item)
          return found if found
        end
        nil
      when Hash
        raw.each_value do |item|
          found = first_range(item)
          return found if found
        end
        nil
      end
    end

    private def self.first_markup(value : KrikriJinja::AnyValue) : KrikriJinja::Markup?
      case raw = value.raw
      when KrikriJinja::Markup then raw
      when Array
        raw.each do |item|
          found = first_markup(item)
          return found if found
        end
        nil
      when KrikriJinja::TupleValue
        raw.items.each do |item|
          found = first_markup(item)
          return found if found
        end
        nil
      when Hash
        raw.each_value do |item|
          found = first_markup(item)
          return found if found
        end
        nil
      end
    end

    # Python's float() accepts PEP 515 underscores between digits.
    private def self.filesizeformat_float(text : String) : Float64?
      normalized = text.strip
      normalized.gsub(/(?<=\d)_(?=\d)/, "").to_f64?
    end

    # Jinja2's do_filesizeformat over a float byte count (the caller
    # converts numeric strings). The byte count is compared as a float, so
    # `1.5` reports "1 Bytes" while a literal `1` reports "1 Byte" - the
    # exact split real has.
    private def self.filesizeformat_text(bytes : Float64, binary : Bool) : String
      base = binary ? 1024.0 : 1000.0
      prefixes = binary ? ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB", "ZiB", "YiB"] : ["kB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
      return "1 Byte" if bytes == 1
      return "#{bytes.to_i64} Bytes" if bytes < base

      index = 0
      while index < prefixes.size
        unit = base ** (index + 2)
        return sprintf("%.1f %s", base * bytes / unit, prefixes[index]) if bytes < unit
        index += 1
      end
      sprintf("%.1f %s", base * bytes / (base ** (prefixes.size + 1)), prefixes.last)
    end

    # jinja2's default()/d() take (value, default_value, boolean): ansible
    # validates that THIRD parameter as a real bool before doing anything
    # else (`validate_arg_type('boolean', boolean, bool)` is ansible_default's
    # first statement), so a role that writes its intended fallback in that
    # slot fails the task with the argument's own Python type name instead of
    # rendering the empty-string fallback. Re-registering the engine's own
    # block on top of itself adds that check while every other call keeps the
    # builtin's undefined/falsy semantics (issue #2487).
    private def self.override_default_filter(name : String) : Nil
      builtin = KrikriJinja.default_engine.filters[name]?
      return unless builtin
      KrikriJinja.register_default_filter(name) do |value, args, kwargs, ctx|
        boolean = kwargs["boolean"]? || args[1]? || KrikriJinja::AnyValue.new(false)
        unless boolean.raw.is_a?(Bool)
          detail = default_boolean_failure(boolean.raw)
          plugin_name = default_plugin_name(name)
          record : String? = default_boolean_context(boolean).try do |shown|
            "#{detail}\nOrigin: <unknown>\n\n#{shown}"
          end
          raise Krikri::FilterPluginTemplateError.new(
            PluginFailure.message("filter", plugin_name, detail), detail, record)
        end
        # ansible's ansible_default replaces jinja2's default entirely and
        # coalesces only its classic undefined marker - the undefined an
        # unresolvable name yields. A false else-less inline conditional
        # is jinja's raw base Undefined instead, so it passes through
        # unconsumed (rendering as "" at the text boundary, and failing
        # variable storage), while the boolean form still replaces its
        # falsy value (plugins/filter/core.py's ansible_default,
        # live-verified vs ansible-core 2.21.6).
        if NoElseUndefined.marker?(value.raw.as?(KrikriJinja::Undefined))
          boolean.raw == true ? (args[0]? || KrikriJinja::AnyValue.new("")) : value
        else
          builtin.call(value, args, kwargs, ctx)
        end
      end
    end

    # ansible names the plugin by the spelling the caller wrote, an alias
    # included (`| d('', 'x')` reports 'ansible.builtin.d', live-verified vs
    # 2.21.6).
    private def self.default_plugin_name(name : String) : String
      name.includes?('.') ? name : "ansible.builtin.#{name}"
    end

    # validate_arg_type's two spellings: an Undefined Marker trips before the
    # type name is ever appended, so that branch has no "not ..." suffix.
    private def self.default_boolean_failure(raw) : String
      return "The 'boolean' argument must be of type 'bool'." if raw.is_a?(KrikriJinja::Undefined)
      "The 'boolean' argument must be of type 'bool', not '#{py_raw_type_name(raw)}'."
    end

    # The offending value's Python str() for the Origin context, or nil when
    # there is none: boxed values bypass the JSON conversion so their Python
    # spelling (range(0, 2), b'...', datetime text) is shown instead of
    # failing the conversion itself.
    private def self.default_boolean_context(boolean : KrikriJinja::AnyValue) : String?
      case boolean.raw
      when KrikriJinja::Undefined
        nil
      when KrikriJinja::RangeValue, KrikriJinja::BytesValue, KrikriJinja::TupleValue,
           KrikriJinja::MacroCallable, KrikriJinja::LoopObject, KrikriJinja::BoundMethod,
           KrikriJinja::SimpleCallable, JinjaDateTime::Date, JinjaDateTime::DateTime,
           JinjaDateTime::TimeDelta
        KrikriJinja.stringify(boolean)
      else
        json_boolean = KrikriJinja.to_json_any(boolean)
        json_boolean.raw.nil? ? nil : python_str_value(json_boolean)
      end
    end

    # str.split's own TypeError/ValueError surface wrapped the way
    # ansible names the filter plugin (issue #2724).
    private def self.raise_split_error(detail : String) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.split", detail), 0)
    end

    # Only an omitted maxsplit defaults to -1; an explicit None reaches
    # Python's int() conversion and raises TypeError (2.21.6).
    private def self.split_maxsplit(value : JSON::Any?) : Int64
      return -1_i64 unless value
      case raw = value.raw
      when Bool    then raw ? 1_i64 : 0_i64
      when Int64   then raw
      when String  then raise_split_error("'str' object cannot be interpreted as an integer")
      when Float64 then raise_split_error("'float' object cannot be interpreted as an integer")
      else              raise_split_error("'#{py_type_name(value)}' object cannot be interpreted as an integer")
      end
    end

    private def self.human_readable_size(value : JSON::Any) : Float64
      case raw = value.raw
      when Int64   then raw.to_f
      when Float64 then raw
      when Bool    then raw ? 1.0 : 0.0
      when String
        if digits = Krikri.bigint_digits(raw)
          digits.to_f
        else
          raise_human_readable_input_error(value)
        end
      else
        raise_human_readable_input_error(value)
      end
    end

    # The type name real's str.split TypeError reports for an operand:
    # plain Python names for scalars, but the controller's lazy container
    # wrapper for a list/dict value (live-verified vs 2.21.6). A marked bigint is real's tagged int
    # class here too (issue #3529), while human_readable's plain-int spelling keeps `int` above.
    private def self.split_operand_type(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "_AnsibleTaggedFloat"
      when Array   then "_AnsibleLazyTemplateList"
      when Hash    then "_AnsibleLazyTemplateDict"
      when String  then Krikri.bigint_digits(raw) ? "_AnsibleTaggedInt" : "str"
      else              py_type_name(value)
      end
    end

    # split's separator names: a marked bigint is real's tagged int, containers are real's lazy classes,
    # scalars keep their Python name (issue #3529, live-verified vs 2.21.6).
    private def self.split_separator_name(value : JSON::Any) : String
      if (text = value.as_s?) && Krikri.bigint_digits(text)
        "_AnsibleTaggedInt"
      elsif value.raw.is_a?(Array)
        "_AnsibleLazyTemplateList"
      elsif value.raw.is_a?(Hash)
        "_AnsibleLazyTemplateDict"
      else
        py_type_name(value)
      end
    end

    private def self.raise_human_readable_input_error(value : JSON::Any) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.human_readable",
          "human_readable() failed on bad input: '>=' not supported between instances of " \
          "'#{split_operand_type(value)}' and 'int'"), 0)
    end

    private def self.raise_urlsplit_error(detail : String) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.urlsplit", detail), 0)
    end

    # Python's `str()` of a JSON value, for tests that read their operand as
    # text (path and pattern tests).
    def self.py_str(value : JSON::Any) : String
      PythonRepr.str(value)
    end

    # Python's str() of an offending value for a SourceContext Origin record:
    # containers use Python's repr-shaped str ("{'a': 1}"), scalars stay bare.
    private def self.python_str_value(value : JSON::Any) : String
      case raw = value.raw
      when Array, Hash then ResultDisplay.python_repr(value)
      when Nil         then "None"
      when Bool        then raw ? "True" : "False"
      else                  py_str(value)
      end
    end

    # Real calls dict_to_list_of_dict_key_value_elements(mydict, key_name='key',
    # value_name='value') for dict2items and
    # list_of_dict_key_value_elements_to_dict(mylist, key_name='key',
    # value_name='value') for items2dict, so CPython's argument binding runs
    # before the body. It walks keyword arguments in call order and reports
    # the first unknown or colliding name before checking whether the
    # positional count overflowed (live-verified against 2.21.6).
    private def self.validate_key_value_arguments(filter_name : String, python_func : String,
                                                  first_param : String,
                                                  args : Array(JSON::Any), kwargs : Hash(String, JSON::Any)) : Nil
      positional_count = args.size + 1
      kwargs.each_key do |name|
        index = case name
                when first_param  then 0
                when "key_name"   then 1
                when "value_name" then 2
                end
        raise_key_value_binding_error(filter_name, python_func,
          PythonKeywordSuggestion.keyword_detail(name,
            [first_param, "key_name", "value_name"])) unless index
        if index < positional_count
          raise_key_value_binding_error(filter_name, python_func,
            "got multiple values for argument '#{name}'")
        end
      end
      return unless positional_count > 3
      raise_key_value_binding_error(filter_name, python_func,
        "takes from 1 to 3 positional arguments but #{positional_count} were given")
    end

    private def self.raise_key_value_binding_error(filter_name : String, python_func : String,
                                                   detail : String) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", filter_name, "#{python_func}() #{detail}"), 0)
    end

    # dict2items' key_name/value_name become dict keys in real, so a None
    # name is a real Python None dict key (the engine's None KEY_MARKER):
    # filter serialization (json.dumps/PyYAML) spells it "null", while the
    # callback display stringifies it with str(None) -> "None" (issues
    # #3939, #3970). Lists/dicts are unhashable, so building the result dict
    # raises TypeError naming the lazy container class (issue #3652).
    private def self.mapping_field_name(arg : JSON::Any) : String
      case raw = arg.raw
      when String  then Krikri.bigint_digits(raw) || raw
      when Bool    then raw ? "true" : "false"
      when Int64   then raw.to_s
      when Float64 then PyDump.py_float_str(raw)
      when Nil     then "#{Krikri::KEY_MARKER}n"
      when Array, Hash
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "ansible.builtin.dict2items",
            "unhashable type: '#{lazy_container_simple_name(arg)}'"), 0)
      else py_str(arg)
      end
    end

    # A filter/test plugin failure: under a strict span (task-argument
    # finalization) raise the upgraded FilterPluginError/TestPluginError so
    # the expression evaluator does not fall back to a lenient hand-rolled
    # retry that could swallow the failure; direct engine renders keep the
    # plain TemplateError shape.
    # *offending* is the offending value's already-shortened str() for a
    # SourceContext `Origin: <unknown>` block; *help_text* is ansible's
    # exception help paragraph; *chained* marks a directly-raised error that
    # nonetheless carries an implicit Python exception context (subelements'
    # missing key), so Display still splits it into a caused-by record.
    def self.raise_plugin_failure(kind : String, name : String, detail : String,
                                  *, cause_text : String? = nil,
                                  offending : String? = nil,
                                  help_text : String? = nil,
                                  chained : Bool = false) : NoReturn
      message = PluginFailure.message(kind, name, detail)
      strict = Krikri::VarSubstitutor.strict_span_active? || Krikri::VarSubstitutor.conditional_eval_active?
      record = if chained
                 detail
               elsif offending || help_text
                 PluginFailure.value_record(detail, offending, help_text)
               end
      origin = offending ? "Origin: <unknown>\n\n#{offending}" : nil
      text = cause_text || detail
      if kind == "test"
        if strict
          raise Krikri::TestPluginError.new(message, nil, record)
        end
        # The engine re-raises TemplateError subclasses untouched but wraps any
        # other exception in a plain TemplateError, so the record-bearing type
        # must be a TemplateError subclass itself to survive the filter call.
        if record
          raise Krikri::TestPluginTemplateError.new(message, text, record, origin, help_text)
        end
        raise KrikriJinja::TemplateError.new(message, 0)
      end
      # The engine re-raises TemplateError subclasses untouched but wraps any
      # other exception in a plain TemplateError, so the record-bearing type
      # must be a TemplateError subclass itself to survive the filter call.
      if strict || record
        raise Krikri::FilterPluginTemplateError.new(message, text, record, origin, help_text)
      end
      raise KrikriJinja::TemplateError.new(message, 0)
    end

    # A non-string test name handed to select/selectattr reaches ansible's
    # test-plugin loader, whose `name.removeprefix(...)` raises Python's
    # attribute error, wrapped as a test-plugin load failure inside the
    # select family's own plugin failure (ansible-core 2.21.6).
    private def self.raise_select_test_load_error(value : KrikriJinja::AnyValue, filter_name : String) : NoReturn
      json = KrikriJinja.to_json_any(value)
      shown = ResultDisplay.python_repr(json)
      detail = "The test plugin #{shown} failed to load: " \
               "'#{py_raw_type_name(value.raw)}' object has no attribute 'removeprefix'"
      raise_plugin_failure("filter", "ansible.builtin.#{filter_name}", detail)
    end

    private def self.any_int(value : KrikriJinja::AnyValue?) : Int32?
      value.try { |arg| arg.raw.as?(Int64).try { |int| int.to_i32 } }
    end

    # itertools.product's repeat= kwarg: omitted means 1, bool is an int
    # subclass, and a negative count fails with ValueError rather than empty.
    private def self.product_repeat(value : JSON::Any?) : Int64
      return 1_i64 unless value
      repeat = case raw = value.raw
               when Bool  then raw ? 1_i64 : 0_i64
               when Int64 then raw
               else
                 raise_plugin_failure("filter", "ansible.builtin.product",
                   "'#{py_raw_type_name(raw)}' object cannot be interpreted as an integer")
               end
      if repeat < 0
        raise_plugin_failure("filter", "ansible.builtin.product", "repeat argument cannot be negative")
      end
      repeat
    end

    # The r operand of itertools' combinatorial filters (combinations/
    # permutations). Only Python ints pass operator.index() - bool is the
    # int subclass it is, so True/False convert to 1/0 - and an int wider
    # than CPython's Py_ssize_t passes the index check but fails the
    # conversion with OverflowError. Every other type raises TypeError:
    # combinations names each rejecting type, while permutations uses one
    # wording for all of them but keeps None as its full-length default
    # (live-verified vs ansible-core 2.21.6 on CPython 3.13, issue #3812).
    private def self.itertools_r(value : JSON::Any, filter_name : String,
                                 nil_default : Int64? = nil) : Int64
      permutations = filter_name == "permutations"
      case raw = value.raw
      when Nil
        if default = nil_default
          return default
        end
        raise_plugin_failure("filter", "ansible.builtin.#{filter_name}",
          "'NoneType' object cannot be interpreted as an integer")
      when Bool
        raw ? 1_i64 : 0_i64
      when Int64
        raw
      when String
        if Krikri.bigint_digits(raw)
          raise_plugin_failure("filter", "ansible.builtin.#{filter_name}",
            "Python int too large to convert to C ssize_t")
        elsif permutations
          raise_plugin_failure("filter", "ansible.builtin.permutations", "Expected int as r")
        else
          raise_plugin_failure("filter", "ansible.builtin.combinations",
            "'str' object cannot be interpreted as an integer")
        end
      when Float64
        if permutations
          raise_plugin_failure("filter", "ansible.builtin.permutations", "Expected int as r")
        else
          raise_plugin_failure("filter", "ansible.builtin.combinations",
            "'float' object cannot be interpreted as an integer")
        end
      else
        if permutations
          raise_plugin_failure("filter", "ansible.builtin.permutations", "Expected int as r")
        else
          raise_plugin_failure("filter", "ansible.builtin.combinations",
            "'#{py_raw_type_name(raw)}' object cannot be interpreted as an integer")
        end
      end
    end

    # The comment filter's count kwargs (issue #3815). Real passes
    # prefix_count through CPython int() -- but only inside its
    # `if p['prefix']:` guard, so a falsy prefix skips the conversion
    # entirely -- and postfix_count through range(), whose index check
    # accepts bool and int only. Wide ints travel as BIGINT sentinels;
    # the overflow wordings are CPython 3.13's own, live-verified against
    # ansible-core 2.21.6.
    private def self.comment_prefix_count(prefix : JSON::Any, count : JSON::Any?) : Int32
      return 0_i32 unless comment_python_truthy(prefix)
      count.nil? ? 1_i32 : comment_int_count(count)
    end

    private def self.comment_postfix_count(count : JSON::Any?) : Int32
      return 1_i32 if count.nil?
      case raw = count.raw
      when Bool
        raw ? 1_i32 : 0_i32
      when Int64
        comment_clamped_count(raw)
      when Float64
        raise_plugin_failure("filter", "ansible.builtin.comment",
          "'float' object cannot be interpreted as an integer")
      when String
        if digits = Krikri.bigint_digits(raw)
          digits.starts_with?('-') ? 0_i32 : comment_count_overflow
        else
          raise_plugin_failure("filter", "ansible.builtin.comment",
            "'str' object cannot be interpreted as an integer")
        end
      when Nil
        raise_plugin_failure("filter", "ansible.builtin.comment",
          "'NoneType' object cannot be interpreted as an integer")
      else
        raise_plugin_failure("filter", "ansible.builtin.comment",
          "'#{lazy_container_simple_name(count)}' object cannot be interpreted as an integer")
      end
    end

    # CPython int() on a comment count kwarg: bool is the int subclass,
    # floats truncate toward zero, strings parse with Python's own grammar
    # (Unicode whitespace, sign, Nd digits, inter-digit underscores), and
    # anything else fails with int()'s TypeError wording.
    private def self.comment_int_count(value : JSON::Any) : Int32
      case raw = value.raw
      when Bool
        raw ? 1_i32 : 0_i32
      when Int64
        comment_clamped_count(raw)
      when Float64
        if raw.nan?
          raise_plugin_failure("filter", "ansible.builtin.comment",
            "cannot convert float NaN to integer")
        end
        if raw.infinite?
          raise_plugin_failure("filter", "ansible.builtin.comment",
            "cannot convert float infinity to integer")
        end
        truncated =
          begin
            raw.to_i128
          rescue
            # int() truncates any finite float, however large; the bound
            # check reports the engine's own overflow wording for it.
            raw < 0 ? Int128::MIN : Int128::MAX
          end
        comment_clamped_count(truncated)
      when String
        if Krikri.bigint_digits(raw)
          comment_count_overflow
        else
          parsed = Krikri.python_int_from_string(raw).first
          if parsed
            comment_clamped_count(parsed)
          else
            raise_plugin_failure("filter", "ansible.builtin.comment",
              "invalid literal for int() with base 10: #{ResultDisplay.python_repr_string(raw)}")
          end
        end
      when Nil
        raise_plugin_failure("filter", "ansible.builtin.comment",
          "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
      else
        raise_plugin_failure("filter", "ansible.builtin.comment",
          "int() argument must be a string, a bytes-like object or a real number, " \
          "not '#{lazy_container_simple_name(value)}'")
      end
    end

    # The engine's historical bound for comment counts: the rest clamps
    # into the repeat loop's Int32 range.
    private def self.comment_clamped_count(value : Int128) : Int32
      if value > Int64::MAX.to_i128 || value < Int64::MIN.to_i128
        comment_count_overflow
      end
      value.clamp(0_i128, Int32::MAX.to_i128).to_i32
    end

    # str-repeat and range()'s index check both overflow for a count
    # wider than the engine's ssize_t, with CPython 3.13's own wording
    # (live-verified vs ansible-core 2.21.6: prefix_count=10**31).
    private def self.comment_count_overflow : NoReturn
      raise_plugin_failure("filter", "ansible.builtin.comment",
        "cannot fit 'int' into an index-sized integer")
    end

    # Python truthiness at the JSON::Any layer, for real's
    # `if p['prefix']:` guard around prefix_count's int() call.
    private def self.comment_python_truthy(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil     then false
      when Bool    then raw
      when Int64   then !raw.zero?
      when Float64 then !(raw == 0.0)
      when String  then !raw.empty?
      when Array   then !raw.empty?
      when Hash    then !raw.empty?
      else              true
      end
    end

    # Python's type name for an AnyValue operand in a path error.
    private def self.path_operand_name(value : KrikriJinja::AnyValue) : String
      case raw = value.raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when String                          then Krikri.bigint_digits(raw) ? "int" : "str"
      when KrikriJinja::Markup             then "str"
      when Array                           then "list"
      when Hash                            then "dict"
      when KrikriJinja::TupleValue         then "tuple"
      else                                      raw.class.name.split("::").last
      end
    end

    # os.fspath's operand check for the path filters: only str/Markup pass,
    # with the two Python wordings normpath/realpath and the os.path wrappers
    # use respectively.
    private def self.path_filter_string(value : KrikriJinja::AnyValue, name : String,
                                        normpath : Bool = false, realpath : Bool = false) : String
      if raw = value.raw.as?(String)
        return raw unless Krikri.bigint_digits(raw)
      elsif raw = value.raw
        return raw.value if raw.is_a?(KrikriJinja::Markup)
      end
      detail = if normpath
                 "_path_normpath: path should be string, bytes or os.PathLike, not #{path_operand_name(value)}"
               else
                 "expected str, bytes or os.PathLike object, not #{path_operand_name(value)}"
               end
      raise_plugin_failure("filter", "ansible.builtin.#{name}", detail)
    end

    # JSON serialization for to_json/to_nice_json: datetime uses isoformat
    # (while str()/YAML use the space-separated form) and timedelta is the
    # tagless profile's own refusal.
    private def self.json_serialization_value(value : KrikriJinja::AnyValue, plugin_name : String) : JSON::Any
      case raw = value.raw
      when Krikri::OmitValue
        # Real's 'tagless' JSON profile refuses the _OmitType singleton rather
        # than encoding its internal sentinel (issue #3893).
        raise_plugin_failure("filter", plugin_name,
          "Object of type '_OmitType' is not JSON serializable by the 'tagless' profile.")
      when JinjaDateTime::Date
        # datetime.date JSON serializes as its ISO "YYYY-MM-DD" (issue #3626).
        JSON::Any.new(raw.isoformat)
      when JinjaDateTime::DateTime
        JSON::Any.new(raw.isoformat)
      when JinjaDateTime::TimeDelta
        raise_plugin_failure("filter", plugin_name,
          "Object of type 'timedelta' is not JSON serializable by the 'tagless' profile.")
      when Array
        JSON::Any.new(raw.map { |item| json_serialization_value(item, plugin_name) })
      when KrikriJinja::TupleValue
        JSON::Any.new(raw.items.map { |item| json_serialization_value(item, plugin_name) })
      when KrikriJinja::GeneratorValue
        JSON::Any.new(raw.materialize.map { |item| json_serialization_value(item, plugin_name) })
      when Hash
        object = {} of String => JSON::Any
        raw.each { |key, item| object[KrikriJinja.dict_key_wire(key)] = json_serialization_value(item, plugin_name) }
        JSON::Any.new(object)
      else
        KrikriJinja.to_json_any(value)
      end
    end

    # YAML dump representation: datetime uses Python str() (space-separated),
    # unlike its JSON isoformat.
    private def self.yaml_representation_value(value : KrikriJinja::AnyValue) : JSON::Any
      case raw = value.raw
      when JinjaDateTime::Date
        # YAML dumps datetime.date via str(), the same "YYYY-MM-DD" text.
        JSON::Any.new(raw.to_text)
      when JinjaDateTime::DateTime
        JSON::Any.new(raw.to_text)
      when Array
        JSON::Any.new(raw.map { |item| yaml_representation_value(item) })
      when KrikriJinja::TupleValue
        JSON::Any.new(raw.items.map { |item| yaml_representation_value(item) })
      when KrikriJinja::GeneratorValue
        JSON::Any.new(raw.materialize.map { |item| yaml_representation_value(item) })
      when Hash
        object = {} of String => JSON::Any
        raw.each { |key, item| object[KrikriJinja.dict_key_wire(key)] = yaml_representation_value(item) }
        JSON::Any.new(object)
      else
        KrikriJinja.to_json_any(value)
      end
    end

    # Python's to_text() for a version-test operand: str() of a bool is
    # "True"/"False" (Crystal's Bool#to_s is lowercase), floats follow
    # Python's str(float), and containers render through Python repr. A
    # BIGINT_SENTINEL string IS an int too wide for Int64, so its digits
    # print bare. Shared by the template-file path and the when: evaluator.
    def self.version_operand_text(value : JSON::Any) : String
      case raw = value.raw
      when Nil          then "None"
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then Krikri::PyDump.py_float_str(raw)
      when String       then Krikri.bigint_digits(raw) || raw
      when Array, Hash  then ResultDisplay.python_repr(value)
      else                   value.to_s
      end
    end

    # ansible-core's mandatory() raises to_text(msg) whenever the msg
    # argument is not None (core.py: `if msg is not None: raise
    # AnsibleFilterError(to_text(msg))`) - `false` is a MESSAGE ("False"),
    # not an absent msg (issue #3845) - and otherwise spells the UNDEFINED
    # variable's name with Python's !r (core.py: f'{to_text(a._undefined_name)!r} ')
    # - for a missing attribute that is the attribute, not the root object
    # (`d.nope` reports "'nope'"), and a name holding a single quote gets
    # double quotes (`d["it's"]` reports "\"it's\"", issue #3849,
    # live-verified vs 2.21.6). An undef() value carries NO name, so
    # core's `a._undefined_name is not None` test takes the `name = ''`
    # branch and emits "Mandatory variable not defined." with no quoted
    # name (issue #3848, live-verified vs 2.21.6) - krikri must not
    # invent one.
    private def self.mandatory_message(undefined : KrikriJinja::Undefined,
                                       msg : KrikriJinja::AnyValue?) : String
      if (msg_value = msg) && !msg_value.raw.nil?
        text = mandatory_msg_text(msg_value)
        # AnsibleError.__init__ replaces an EMPTY message with
        # "Unexpected <class name> error." (errors/__init__.py), and
        # AnsibleFilterError is a deprecated alias of
        # AnsibleTemplatePluginError, so mandatory('') fails with that
        # wording (live-verified vs 2.21.6).
        return text.empty? ? "Unexpected AnsibleTemplatePluginError error." : text
      end
      if (name = mandatory_undefined_name(undefined))
        "Mandatory variable #{PythonRepr.string(name)} not defined."
      else
        "Mandatory variable not defined."
      end
    end

    # to_text(msg) for the mandatory filter: a string passes through,
    # everything else is Python's str() of it (to_text's 'simplerepr'
    # nonstring mode) - bools spell True/False, floats Python's float
    # text, containers their repr (issue #3845, live-verified vs 2.21.6).
    private def self.mandatory_msg_text(msg : KrikriJinja::AnyValue) : String
      case raw = msg.raw
      when String then raw
      else             PythonRepr.str(KrikriJinja.to_json_any(msg))
      end
    end

    # The name to quote: the undefined's own, or - for a deferred leaf the
    # template scope loaded with a full message as its hint - the name that
    # hint names. nil when the undefined carries no name at all (an
    # undef() value's `_undefined_name` is None in core), so the caller
    # emits the nameless wording (issue #3848).
    private def self.mandatory_undefined_name(undefined : KrikriJinja::Undefined) : String?
      if (name = undefined.name)
        return name
      end
      if (hint = undefined.hint) && (match = hint.match(/\A'([^']*)' is undefined\z/))
        return match[1]
      end
      nil
    end

    # The `version` test shares FilterCore's LooseVersion comparison with
    # the `when:` evaluator, so both keep unmatched spans as string components
    # and report the same TypeError real ansible raises (issue #3556).
    def self.compare_versions(a : String, b : String) : Int32
      VariableSubstitutor::FilterCore.loose_version_cmp(a, b)
    rescue ex : VariableSubstitutor::FilterCore::VersionCompareError
      raise KrikriJinja::TemplateError.new(
        "Version comparison failed: #{ex.message}", 0
      )
    end

    # ansible's async/connection result tests (plugins/test/core.py) require a
    # MutableMapping and raise "The '<name>' test expects a dictionary" for
    # anything else. `timedout` also demands a truthy nested `period` (a
    # truthy non-mapping `timedout` crashes with Python's missing-`get`
    # error), while `started`/`finished` warn on a non-async result and answer
    # True when their key is absent.
    def self.async_result_test(test_name : String, value : JSON::Any) : Bool
      hash = value.as_h?
      unless hash
        detail_name = test_name == "reachable" ? "unreachable" : test_name
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("test", "ansible.builtin.#{test_name}",
            "The '#{detail_name}' test expects a dictionary"), 0)
      end
      case test_name
      when "reachable"
        !async_result_test("unreachable", value)
      when "timedout"
        timedout = hash["timedout"]?
        return false unless timedout && py_truthy(timedout)
        period_holder = timedout.as_h?
        unless period_holder
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("test", "ansible.builtin.timedout",
              "'#{py_type_name(timedout)}' object has no attribute 'get'"), 0)
        end
        (period = period_holder["period"]?) ? py_truthy(period) : false
      when "started", "finished"
        if flag = hash[test_name]?
          py_truthy(flag)
        else
          ResultDisplay.emit_display_warning(
            "The '#{test_name}' test expects an async task, but a non-async task was tested")
          true
        end
      else
        (flag = hash["unreachable"]?) ? py_truthy(flag) : false
      end
    end

    # ansible's `mount` test is Python's os.path.ismount: an lstat of the
    # path itself (a symlink is never a mount point, even when it targets
    # one) compared against `path/..`'s device/inode. mountpoint(8) follows
    # symlinks and a missing binary was silently read as False.
    def self.mountpoint?(path : String) : Bool
      info = uninitialized LibC::Stat
      return false unless LibC.lstat(path, pointerof(info)) == 0
      return false if (info.st_mode & LibC::S_IFMT) == LibC::S_IFLNK

      parent_path = mountpoint_parent_path(path)
      parent = uninitialized LibC::Stat
      unless LibC.lstat(parent_path, pointerof(parent)) == 0
        parent_path = VariableSubstitutor::FilterCore.realpath(parent_path)
        return false unless LibC.lstat(parent_path, pointerof(parent)) == 0
      end
      info.st_dev != parent.st_dev || info.st_ino == parent.st_ino
    end

    private def self.mountpoint_parent_path(path : String) : String
      return ".." if path.empty?
      path.ends_with?('/') ? "#{path}.." : "#{path}/.."
    end

    # Python's `value % num == 0` for the divisibleby test (IT-005/IT-006).
    # A string operand goes through Python's %-formatting, so a plain
    # string with no conversion directive raises Python's
    # "not all arguments converted during string formatting" instead of an
    # operand-length error, and zero divisors raise CPython's exact
    # int/float ZeroDivisionError wording (big ints count as ints).
    private def self.divisibleby_int_text(raw) : String?
      case raw
      when Int64                    then raw.to_s
      when Bool                     then raw ? "1" : "0"
      when KrikriJinja::BigIntValue then raw.value
      end
    end

    private def self.divisibleby_number?(raw) : Bool
      raw.is_a?(Int64) || raw.is_a?(Bool) || raw.is_a?(Float64) || raw.is_a?(KrikriJinja::BigIntValue)
    end

    private def self.divisibleby_float(raw) : Float64
      case raw
      when Float64                  then raw
      when Int64                    then raw.to_f64
      when Bool                     then raw ? 1.0 : 0.0
      when KrikriJinja::BigIntValue then raw.value.to_f64
      else                               raise "not a number"
      end
    end

    private def self.divisibleby_type_name(raw) : String
      case raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when String, KrikriJinja::Markup     then "str"
      when Array                           then "_AnsibleLazyTemplateList"
      when Hash                            then "_AnsibleLazyTemplateDict"
      else                                      py_raw_type_name(raw)
      end
    end

    private def self.divisibleby_integer_arg?(raw) : Bool
      raw.is_a?(Int64) || raw.is_a?(Bool) || raw.is_a?(KrikriJinja::BigIntValue)
    end

    # CPython's %-formatting scan over a str operand: '%%' is an escaped
    # literal percent that consumes no argument, so the divisor is only
    # consumed by a '%' outside any '%%' pair ('%%%s' formats to '%s').
    # A '%' that opens a conversion the string never completes - a
    # trailing lone '%', or flags/width/precision digits running out of
    # string - is CPython's "incomplete format" (issue #3836), raised
    # before the divisor is ever looked at. A mapping key ('%(...)') needs
    # a mapping divisor (issue #3864), and each conversion prefix consumes
    # arguments left to right: '*' wants an integer, a missing operand is
    # "not enough arguments for format string", and %d/%i/%u want a real
    # number (not a str). The conversion character itself must be one
    # CPython implements (issue #3837), checked once its arguments are
    # consumed but before the %d/%i/%u numeric-type check, matching
    # CPython's switch order. The scan indexes codepoints, exactly the
    # index CPython reports for an unsupported character. The formatted
    # string is never equal to 0, so once every check passes the test
    # answers false.
    private def self.divisibleby_check_format!(text : String, divisor) : Nil
      i = 0
      conversions = 0
      positional_used = 0
      mapping = divisor.is_a?(Hash)
      keyed_conversion = false
      while i < text.size
        if text[i] != '%'
          i += 1
          next
        end
        i += 1
        raise KrikriJinja::TemplateError.new("incomplete format", 0) if i >= text.size
        if text[i] == '%'
          i += 1
          next
        end
        conversions += 1
        keyed = false
        if text[i] == '('
          # CPython checks for a mapping before it parses the key.
          unless mapping
            raise KrikriJinja::TemplateError.new("format requires a mapping", 0)
          end
          keyed = true
          keyed_conversion = true
          i += 1
          while i < text.size && text[i] != ')'
            i += 1
          end
          if i >= text.size
            raise KrikriJinja::TemplateError.new("incomplete format key", 0)
          end
          i += 1
        end
        while i < text.size && "#0- +".includes?(text[i])
          i += 1
        end
        width_star = i < text.size && text[i] == '*'
        if width_star
          i += 1
        else
          while i < text.size && text[i].ascii_number?
            i += 1
          end
        end
        precision_star = false
        if i < text.size && text[i] == '.'
          i += 1
          if i < text.size && text[i] == '*'
            precision_star = true
            i += 1
          else
            while i < text.size && text[i].ascii_number?
              i += 1
            end
          end
        end
        i += 1 if i < text.size && "hlL".includes?(text[i])
        raise KrikriJinja::TemplateError.new("incomplete format", 0) if i >= text.size
        conversion = text[i]
        conversion_index = i
        i += 1

        {width_star, precision_star}.each do |star|
          next unless star
          if positional_used >= 1
            raise KrikriJinja::TemplateError.new("not enough arguments for format string", 0)
          end
          positional_used += 1
          unless divisibleby_integer_arg?(divisor)
            raise KrikriJinja::TemplateError.new("* wants int", 0)
          end
        end
        unless keyed
          if positional_used >= 1
            raise KrikriJinja::TemplateError.new("not enough arguments for format string", 0)
          end
          positional_used += 1
        end
        # CPython's implemented conversion characters: the switch in
        # Objects/unicodeobject.c's unicode_format_arg_format, whose
        # default case raises unsupported format character.
        unless "diouxXeEfFgGcrsa".includes?(conversion)
          raise KrikriJinja::TemplateError.new(
            divisibleby_unsupported_format_message(conversion, conversion_index), 0)
        end
        next if keyed
        if "diu".includes?(conversion) && !divisibleby_number?(divisor)
          raise KrikriJinja::TemplateError.new(
            "%#{conversion} format: a real number is required, not #{divisibleby_type_name(divisor)}", 0)
        end
      end
      if conversions == 0
        raise KrikriJinja::TemplateError.new("not all arguments converted during string formatting", 0)
      end
      if positional_used < 1 && !keyed_conversion
        raise KrikriJinja::TemplateError.new("not all arguments converted during string formatting", 0)
      end
    end

    # CPython's wording for a conversion character it does not implement
    # (the default case of Objects/unicodeobject.c's
    # unicode_format_arg_format): the character prints verbatim between
    # 31 and 126 and as '?' outside that range, the codepoint follows as
    # bare lowercase hex, and the index counts codepoints from the
    # format string's start.
    private def self.divisibleby_unsupported_format_message(char : Char, index : Int32) : String
      codepoint = char.ord
      display = (31 <= codepoint && codepoint <= 126) ? char : '?'
      "unsupported format character '#{display}' (0x#{codepoint.to_s(16)}) at index #{index}"
    end

    private def self.divisibleby_truthy?(raw_value : KrikriJinja::AnyValue,
                                         raw_args : Array(KrikriJinja::AnyValue),
                                         raw_kwargs : Hash(String, KrikriJinja::AnyValue)) : Bool
      return false if raw_value.raw.is_a?(KrikriJinja::Undefined)
      divisor = (raw_args[0]? || raw_kwargs["num"]? || KrikriJinja::AnyValue.new(nil)).raw
      value = raw_value.raw
      if value.is_a?(String) || value.is_a?(KrikriJinja::Markup)
        text = value.is_a?(KrikriJinja::Markup) ? value.value : value.as(String)
        divisibleby_check_format!(text, divisor)
        return false
      end
      left_int = divisibleby_int_text(value)
      right_int = divisibleby_int_text(divisor)
      if left_int && right_int
        if right_int == "0" || right_int == "-0"
          raise KrikriJinja::TemplateError.new("integer modulo by zero", 0)
        end
        _, remainder = KrikriJinja.big_divmod(left_int, right_int)
        return remainder.lstrip('-') == "0"
      end
      if divisibleby_number?(value) && divisibleby_number?(divisor)
        xf = divisibleby_float(value)
        yf = divisibleby_float(divisor)
        if yf == 0.0
          raise KrikriJinja::TemplateError.new("float modulo by zero", 0)
        end
        remainder = xf - (xf / yf).floor * yf
        return remainder == 0.0
      end
      raise KrikriJinja::TemplateError.new(
        "unsupported operand type(s) for %: '#{divisibleby_type_name(value)}' and '#{divisibleby_type_name(divisor)}'", 0)
    end

    # CPython's os.stat path operand check (exists/file/directory/samefile):
    # path strings and integer file descriptors are accepted, and Python ints
    # (including the bigint sentinel) are fds rather than filenames. None and
    # other values raise the test plugin's own failure instead of being
    # stringified into "None".
    private def self.stat_path_operand(value : JSON::Any, test_name : String) : String | Int64
      if raw = value.as_s?
        if digits = Krikri.bigint_digits(raw)
          return digits.to_i64? || (digits.starts_with?('-') ? Int64::MIN : Int64::MAX)
        end
        return raw
      end
      case raw = value.raw
      when Int64 then raw
      when Bool  then raw ? 1_i64 : 0_i64
      else
        raise_plugin_failure("test", "ansible.builtin.#{test_name}",
          "stat: path should be string, bytes, os.PathLike or integer, not #{py_type_name(value)}")
      end
    end

    # CPython's os.lstat path check (islink/lexists/ismount): only path
    # strings are accepted, so integer operands raise lstat's wording and a
    # bigint sentinel still reports as int.
    private def self.lstat_path_string(value : JSON::Any, test_name : String) : String
      if (raw = value.as_s?) && !Krikri.bigint_digits(raw)
        return raw
      end
      raise_plugin_failure("test", "ansible.builtin.#{test_name}",
        "lstat: path should be string, bytes or os.PathLike, not #{py_type_name(value)}")
    end

    private def self.fstat_stat(fd : Int64, stat : LibC::Stat*) : Bool
      return false unless fd >= 0 && fd <= Int32::MAX
      {% if LibC.has_method?(:__fxstat) %}
        LibC.__fxstat(LibC::STAT_VER, fd.to_i32, stat) == 0
      {% else %}
        LibC.fstat(fd.to_i32, stat) == 0
      {% end %}
    end

    private def self.stat_operand_info(operand : String | Int64) : File::Info?
      if operand.is_a?(String)
        File.info?(operand)
      else
        stat = uninitialized LibC::Stat
        fstat_stat(operand, pointerof(stat)) ? File::Info.new(stat) : nil
      end
    rescue File::Error | ArgumentError
      nil
    end

    private def self.lstat_operand_info(path : String) : File::Info?
      File.info?(path, follow_symlinks: false)
    rescue File::Error | ArgumentError
      nil
    end

    # Python's OSError text from opening the path as bytes, e.g.
    # "[Errno 21] Is a directory: b'/tmp'".
    private def self.vaulted_file_os_error(path : String, ex : IO::Error) : String
      errno = ex.os_error
      return ex.message.to_s unless errno.is_a?(Errno)
      "[Errno #{errno.value}] #{errno.message}: b#{ResultDisplay.python_repr_string(path)}"
    end

    private def self.same_file_stat(operand : String | Int64, test_name : String) : File::Info
      if operand.is_a?(String)
        begin
          return File.info(operand)
        rescue File::NotFoundError
          raise_plugin_failure("test", "ansible.builtin.#{test_name}",
            "[Errno 2] No such file or directory: '#{operand}'")
        rescue File::Error
          errno = Errno.value
          raise_plugin_failure("test", "ansible.builtin.#{test_name}",
            "[Errno #{errno.value}] #{errno.message}: '#{operand}'")
        end
      end
      stat = uninitialized LibC::Stat
      return File::Info.new(stat) if fstat_stat(operand, pointerof(stat))
      detail = if operand >= 0 && operand <= Int32::MAX
                 errno = Errno.value
                 "[Errno #{errno.value}] #{errno.message}: #{operand}"
               else
                 "[Errno 9] Bad file descriptor: #{operand}"
               end
      raise_plugin_failure("test", "ansible.builtin.#{test_name}", detail)
    end

    private def self.abs_test_path(value : JSON::Any, test_name : String) : String
      if (raw = value.as_s?) && !Krikri.bigint_digits(raw)
        raw
      else
        raise_plugin_failure("test", "ansible.builtin.#{test_name}",
          "expected str, bytes or os.PathLike object, not #{py_type_name(value)}")
      end
    end

    # Ansible's regex test validates match_type before stringifying the value
    # and raises with the rejected value as the SourceContext obj; `regex`
    # defaults to search while the `search` and `match` tests fix their mode.
    private def self.regex_match_type(args : Array(KrikriJinja::AnyValue),
                                      kwargs : Hash(String, KrikriJinja::AnyValue)) : String
      value = args[3]? || kwargs["match_type"]?
      return "search" unless value
      if (name = value.raw.as?(String)) && (name == "search" || name == "match" || name == "fullmatch")
        return name
      end
      offending = ResultDisplay.shorten_event_source(python_str_value(jsonify_deferred(value)))
      raise_plugin_failure("test", "ansible.builtin.regex",
        "Invalid match_type specified. Expected one of: search, match, fullmatch.",
        offending: offending)
    end

    # A pattern the regex tests cannot COMPILE fails the task as Ansible's
    # test-plugin failure - "The test plugin 'ansible.builtin.<name>'
    # failed: <Python re.error text>" (issue #3854), the same framing the
    # invalid-match_type validation above already produces. Python compiles
    # the pattern the user wrote, so the wording's positions are relative to
    # THAT: match/fullmatch compile `\A(?:<pattern>)`, whose own offsets run
    # 3 characters late, so the translation retries the raw pattern - the
    # same split the ConditionalEvaluator's when:-side regex path makes
    # (raise_regex_test_error).
    private def self.regex_test_compile_failure(test_name : String, pattern : String,
                                                ex : VariableSubstitutor::FilterCore::RegexCompileError) : NoReturn
      detail = begin
        Regex.new(KrikriJinja.python_regex_pattern(pattern))
        # The raw pattern compiles: the failure belonged to krikri's
        # `\A(?:` wrap alone - shift the wrap's offsets back by the
        # prefix's 3 characters.
        Krikri::PythonReError.message(ex.source, ex.pcre_message, -3) || ex.pcre_message
      rescue e : Regex::Error | ArgumentError
        raw = e.message || "invalid regular expression"
        Krikri::PythonReError.message(pattern, raw) || raw
      end
      raise_plugin_failure("test", "ansible.builtin.#{test_name}", detail)
    end

    # Python's `item in dict` matches the dict's keys natively, never their
    # string form: an int key 1 is not the string key "1" (and `none` is not
    # the string "None"), while True/1 and 1/1.0 hash equal. Wire keys carry
    # the engine's type-preserving markers (ParamSentinels::KEY_MARKER), so
    # the needle is looked up by the same candidate encodings the engine's
    # `in` operator uses (issue #3825); an unhashable needle matches nothing
    # here the way stringifying it would have.
    def self.dict_member?(raw : Hash(String, JSON::Any), other : JSON::Any) : Bool
      needle = KrikriJinja.from_json_any(other)
      candidates = [KrikriJinja.dict_key(needle)]
      if alternate = KrikriJinja.dict_key_alt(needle)
        candidates << alternate
      end
      if string_alt = KrikriJinja.dict_key_string_alt(needle)
        candidates << string_alt
      end
      candidates.any? { |candidate| raw.has_key?(candidate) }
    end

    # Ansible's own tests (ansible.builtin), which Jinja2 does not ship.
    def self.register_tests : Nil
      KrikriJinja.register_default_test("divisibleby") do |raw_value, raw_args, raw_kwargs, _ctx|
        divisibleby_truthy?(raw_value, raw_args, raw_kwargs)
      end
      {"version", "version_compare"}.each do |test_name|
        # Raw-value registration instead of register_default_json_test: the
        # JSON wrapper coerces a lenient Undefined operand to null, so the test
        # could only report it as "Input version value cannot be empty". Real
        # ansible names the missing variable instead: for
        # "{{ dirsrv_package_version is version('1.4.0', '<') }}" with the
        # variable never set it fails with "'dirsrv_package_version' is
        # undefined". Returning false here lets the lenient evaluation finish so
        # the strict-undefined probe raises that named message; a variable
        # deliberately defined as null still gets "Input version value cannot be
        # empty", as in Ansible.
        KrikriJinja.register_default_test(test_name) do |raw_value, raw_args, raw_kwargs, _ctx|
          next false if raw_value.raw.is_a?(KrikriJinja::Undefined)
          value = KrikriJinja.to_json_any(raw_value)
          args = raw_args.map { |arg| KrikriJinja.to_json_any(arg) }
          kwargs = raw_kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
          begin
            # The same kwargs semantics as the `when:`-side evaluator
            # (conditional_evaluator.cr's evaluate_version_test, which owns
            # the full validation-order pinning): trailing
            # strict=/version_type= kwargs select the comparison scheme,
            # positionals past the operator bind to strict/version_type in
            # signature order, and the same error wordings apply - kept in
            # sync here because a version test inside a template FILE takes
            # this path, not the conditional one.
            fail_test = ->(inner : String) {
              raise KrikriJinja::TemplateError.new(
                PluginFailure.message("test", "ansible.builtin.#{test_name}", inner), 0
              )
            }
            unknown = kwargs.keys.find { |k| !{"operator", "version", "strict", "version_type"}.includes?(k) }
            fail_test.call(PythonKeywordSuggestion.unexpected_keyword("version_compare", unknown,
              ["value", "version", "operator", "strict", "version_type"])) if unknown
            compare_to = args[0]? || kwargs["version"]?
            fail_test.call("version_compare() got multiple values for argument 'version'") if args[0]? && kwargs.has_key?("version")
            if compare_to.nil?
              fail_test.call("version_compare() missing 1 required positional argument: 'version'")
            end
            operator = args[1]? || kwargs["operator"]?
            fail_test.call("version_compare() got multiple values for argument 'operator'") if args[1]? && kwargs.has_key?("operator")
            strict = args[2]? || kwargs["strict"]?
            version_type = args[3]? || kwargs["version_type"]?
            if args.size > 4
              fail_test.call("version_compare() takes from 2 to 5 positional arguments but #{args.size + 1} were given")
            end
            strict_given = !strict.nil? && !strict.raw.nil?
            version_type_given = !version_type.nil? && !version_type.raw.nil?
            fail_test.call("Cannot specify both 'strict' and 'version_type'") if strict_given && version_type_given
            # ansible tests the operand's own truthiness BEFORE to_text(), so
            # `none is version('1')` is "Input version value cannot be empty"
            # (a null stringifies to "None", which is not empty) - verified
            # against ansible-core 2.21.6 both in a task argument and in a
            # template file. After that check the operand goes through
            # `to_text()`, so a container arrives as Python's `str()` (the
            # value's own repr) and the comparator raises on its mixed
            # components - a bare `ansible_version` dict fails the task
            # (timorunge.sssd, live-verified vs 2.21.6).
            fail_test.call("Input version value cannot be empty") unless py_truthy(value)
            left = version_operand_text(value)
            fail_test.call("Version parameter to compare against cannot be empty") unless py_truthy(compare_to)
            compare_text = version_operand_text(compare_to)
            mode = "loose"
            if strict_given && (strict_val = strict) && py_truthy(strict_val)
              mode = "strict"
            elsif version_type_given && (version_type_val = version_type)
              case py_str(version_type_val)
              when "loose"
                mode = "loose"
              when "strict"
                mode = "strict"
              when "semver", "semantic"
                mode = "semver"
              when "pep440"
                mode = "pep440"
              else
                fail_test.call("Invalid version type (#{py_str(version_type_val)}). Must be one of 'loose', 'strict', 'semver', 'semantic', 'pep440'")
              end
            end
            op_map = {
              "==" => "eq", "=" => "eq", "eq" => "eq",
              "<" => "lt", "lt" => "lt",
              "<=" => "le", "le" => "le",
              ">" => "gt", "gt" => "gt",
              ">=" => "ge", "ge" => "ge",
              "!=" => "ne", "<>" => "ne", "ne" => "ne",
            }
            op_text = py_str(operator || JSON::Any.new("eq"))
            op = op_map[op_text]?
            unless op
              fail_test.call("Invalid operator type (#{op_text}). Must be one of '==', '=', 'eq', '<', 'lt', '<=', 'le', '>', 'gt', '>=', 'ge', '!=', '<>', 'ne'")
            end
            cmp = case mode
                  when "strict" then VariableSubstitutor::FilterCore.strict_version_cmp(left, compare_text)
                  when "semver" then VariableSubstitutor::FilterCore.semver_cmp(left, compare_text)
                  when "pep440" then VariableSubstitutor::FilterCore.pep440_cmp(left, compare_text)
                  else               VariableSubstitutor::FilterCore.loose_version_cmp(left, compare_text)
                  end
            case op
            when "eq" then cmp == 0
            when "ne" then cmp != 0
            when "lt" then cmp < 0
            when "le" then cmp <= 0
            when "gt" then cmp > 0
            else           cmp >= 0
            end
          rescue ex : VariableSubstitutor::FilterCore::VersionCompareError
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("test", "ansible.builtin.#{test_name}",
                "Version comparison failed: #{ex.message}"), 0
            )
          end
        end
      end

      # `search` and `regex` match anywhere by default, `match` anchors at the
      # start, and `regex(match_type='fullmatch')` requires the whole subject
      # (Python's re.search / re.match / re.fullmatch).
      {"regex", "search", "match"}.each do |test_name|
        # Native (not JSON-level): str() of the operands consumes a deferred
        # lazy-container leaf, whose strict marker must raise its missing-name
        # hint instead of being restored to raw template text by the JSON
        # conversion.
        KrikriJinja.register_default_test(test_name) do |value, args, kwargs, _ctx|
          pattern = args[0]? || kwargs["pattern"]?
          pattern_text = pattern ? KrikriJinja.stringify(pattern) : ""
          match_type = test_name == "regex" ? regex_match_type(args, kwargs) : test_name
          options = Regex::Options::None
          options |= Regex::Options::IGNORE_CASE if (args[1]? || kwargs["ignorecase"]?).try { |flag| py_truthy(jsonify_deferred(flag)) }
          # Python's re.M (what Ansible's test kwargs build) only moves
          # ^/$ to line boundaries; `.` must NOT cross newlines. Crystal's
          # Regex::Options::MULTILINE maps to PCRE MULTILINE|DOTALL (Ruby
          # semantics), so MULTILINE_ONLY is the Python-equivalent here.
          options |= Regex::Options::MULTILINE_ONLY if (args[2]? || kwargs["multiline"]?).try { |flag| py_truthy(jsonify_deferred(flag)) }
          # re.match and re.fullmatch anchor at the START of the subject, even
          # under re.M - an outer `^` would become "any line start" once the
          # multiline flag is set, so the wrap has to be `\A`; fullmatch also
          # anchors the absolute end with `\z`.
          source = case match_type
                   when "match"     then "\\A(?:#{pattern_text})"
                   when "fullmatch" then "\\A(?:#{pattern_text})\\z"
                   else                  pattern_text
                   end
          # A pattern that fails to COMPILE is a test-plugin failure in
          # Ansible - "The test plugin 'ansible.builtin.<name>' failed:
          # <Python re.error text>" (issue #3854) - not the bare PCRE2
          # wording under an "Action failed:"/"Error rendering template:"
          # wrapper. The typed RegexCompileError carries the raw pattern
          # and PCRE2's own message so the wording can be recomputed
          # against the pattern the user wrote (the \A(?:...) wrap would
          # shift every reported position). The value's stringify keeps
          # its pre-wrap position: a deferred leaf's strict marker must
          # still raise its missing-name hint ahead of a bad pattern.
          subject = KrikriJinja.stringify(value)
          regex = begin
            VariableSubstitutor::FilterEngine.cached_regex(source, options)
          rescue ex : VariableSubstitutor::FilterCore::RegexCompileError
            raise regex_test_compile_failure(test_name, pattern_text, ex)
          end
          !!(subject =~ regex)
        end
      end

      {"any", "all"}.each do |test_name|
        KrikriJinja.register_default_test(test_name) do |value, _args, _kwargs, _ctx|
          items = any_all_items(test_name, jsonify_test_operand(value), value.ansible_tagged?)
          test_name == "any" ? items.any? { |item| py_truthy(item) } : items.all? { |item| py_truthy(item) }
        end
      end
      KrikriJinjaFilters.register_json_test("truthy") { |value, args, kwargs| truthy_test(value, convert_bool_argument?("truthy", args, kwargs)) }
      KrikriJinjaFilters.register_json_test("falsy") { |value, args, kwargs| !truthy_test(value, convert_bool_argument?("falsy", args, kwargs)) }

      {"subset", "issubset"}.each do |test_name|
        KrikriJinja.register_default_test(test_name) do |value, args, kwargs, _ctx|
          # mathstuff.py's `issubset(a, b)` (`set(a) <= set(b)`) takes the
          # second operand as a required positional, so omitting it makes
          # CPython raise at call time, before either set() runs; Python
          # binds it as the `b` keyword too (issue #3830).
          first = subset_test_operand(test_name, args, kwargs)
          # Python evaluates set(a) before set(b) in `set(a) <= set(b)`,
          # so the tested value is iterated first: when both operands are
          # non-iterable, real reports the value's own TypeError.
          left_items = set_test_items(test_name, jsonify_test_operand(value), value.ansible_tagged?)
          other = set_test_items(test_name, jsonify_test_operand(first), first.ansible_tagged?)
          left_items.all? { |item| other.includes?(item) }
        end
      end
      {"superset", "issuperset"}.each do |test_name|
        KrikriJinja.register_default_test(test_name) do |value, args, kwargs, _ctx|
          first = subset_test_operand(test_name, args, kwargs)
          target = set_test_items(test_name, jsonify_test_operand(value), value.ansible_tagged?)
          arg = set_test_items(test_name, jsonify_test_operand(first), first.ansible_tagged?)
          arg.all? { |item| target.includes?(item) }
        end
      end

      # `contains(item)`: Python's `item in value` for the value's shape.
      # ansible-core's `def contains(seq, value)` receives the tested value as
      # `seq` (Jinja invokes tests with the tested value as the first
      # positional), so the needle binds from a single extra positional or
      # the `value=` keyword. Python rejects unknown keywords, duplicate
      # bindings and extra positionals before `value in seq` runs (issue
      # #3878, live-verified against ansible-core 2.21.6).
      # Against a string value Python requires a string needle (issue
      # #3826): every other needle type raises the builtin's TypeError
      # wording as the test plugin's failure, and a bigint-sentinel
      # string is an int on the wire, so it raises too. A non-iterable
      # value raises Python's `argument of type '<type>' is not iterable`
      # (issue #3827), and a bigint-sentinel value is an int on the wire,
      # so it raises the same wording before the string branch.
      KrikriJinja.register_default_test("contains") do |value, args, kwargs, _ctx|
        unknown = kwargs.keys.find { |key| key != "value" && key != "seq" }
        if unknown
          raise_plugin_failure("test", "ansible.builtin.contains",
            PythonKeywordSuggestion.unexpected_keyword("contains", unknown, ["seq", "value"]))
        end
        kwargs.each_key do |key|
          duplicate = key == "seq" || (key == "value" && !args.empty?)
          if duplicate
            raise_plugin_failure("test", "ansible.builtin.contains",
              "contains() got multiple values for argument '#{key}'")
          end
        end
        if args.size > 1
          raise_plugin_failure("test", "ansible.builtin.contains",
            "contains() takes 2 positional arguments but #{args.size + 1} were given")
        end
        other_any = if args.empty?
                      if kwargs.has_key?("value")
                        kwargs["value"]
                      else
                        raise_plugin_failure("test", "ansible.builtin.contains",
                          "contains() missing 1 required positional argument: 'value'")
                      end
                    else
                      args[0]
                    end
        json_value = jsonify_test_operand(value)
        other = jsonify_test_operand(other_any)
        tagged = value.ansible_tagged?
        raw = json_value.raw
        if raw.is_a?(String) && Krikri.bigint_digits(raw)
          raise_plugin_failure("test", "ansible.builtin.contains",
            "argument of type '#{py_type_name(json_value, tagged)}' is not iterable")
        end
        case raw
        when Array then raw.includes?(other)
        when Hash  then dict_member?(raw, other)
        when String
          if other.as_s? && Krikri.bigint_digits(other).nil?
            raw.includes?(py_str(other))
          else
            raise_plugin_failure("test", "ansible.builtin.contains",
              "'in <string>' requires string as left operand, not #{lazy_container_simple_name(other, other_any.ansible_tagged?)}")
          end
        else
          raise_plugin_failure("test", "ansible.builtin.contains",
            "argument of type '#{py_type_name(json_value, tagged)}' is not iterable")
        end
      end

      # Path tests run against the controller's filesystem, like Ansible's
      # own os.path wrappers. Their CPython helpers split into os.stat
      # (exists/file/directory/samefile, which accepts integer fds) and
      # os.lstat (link/link_exists/mount, which reject ints); each raises
      # its own wording as the test plugin's failure, same_file raises
      # FileNotFoundError for a nonexistent path instead of answering false,
      # and its missing f2 argument is rejected before operand validation.
      KrikriJinjaFilters.register_json_test("exists") do |value, _args, _kwargs|
        !stat_operand_info(stat_path_operand(value, "exists")).nil?
      end
      {"file", "is_file"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, _args, _kwargs|
          info = stat_operand_info(stat_path_operand(value, name))
          !info.nil? && info.type.file?
        end
      end
      {"directory", "is_dir"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, _args, _kwargs|
          info = stat_operand_info(stat_path_operand(value, name))
          !info.nil? && info.type.directory?
        end
      end
      KrikriJinjaFilters.register_json_test("is_abs") do |value, _args, _kwargs|
        abs_test_path(value, "is_abs").starts_with?("/")
      end
      {"link", "is_link"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, _args, _kwargs|
          info = lstat_operand_info(lstat_path_string(value, name))
          !info.nil? && info.type.symlink?
        end
      end
      {"mount", "is_mount"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, _args, _kwargs|
          mountpoint?(lstat_path_string(value, name))
        end
      end
      KrikriJinjaFilters.register_json_test("link_exists") do |value, _args, _kwargs|
        !lstat_operand_info(lstat_path_string(value, "link_exists")).nil?
      end
      {"same_file", "is_same_file"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, args, _kwargs|
          unless second = args[0]?
            raise_plugin_failure("test", "ansible.builtin.#{test_name}",
              "samefile() missing 1 required positional argument: 'f2'")
          end
          path1 = same_file_stat(stat_path_operand(value, test_name), test_name)
          path2 = same_file_stat(stat_path_operand(second, test_name), test_name)
          path1.same_file?(path2)
        end
      end

      KrikriJinjaFilters.register_json_test("vault_encrypted") { |value, _args, _kwargs| Krikri::Vault.encrypted?(py_str(value)) }
      KrikriJinjaFilters.register_json_test("vaulted_file") do |value, _args, _kwargs|
        # Real opens the file and re-raises any OSError as its filter error
        # ("Cannot test if the file ... is a vault"), so a missing path,
        # directory or unreadable file is a task failure rather than `false`
        # or an uncaught read error (issues #2873, #3665).
        path = py_str(value)
        begin
          Krikri::Vault.encrypted?(File.read(path))
        rescue ex : IO::Error
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("test", "ansible.builtin.vaulted_file",
              "Cannot test if the file '#{path}' is a vault: " \
              "#{vaulted_file_os_error(path, ex)}"), 0)
        end
      end

      # uri.py's trio, in Python's own urlparse terms (issue #3108,
      # live-verified vs 2.21.6): urlparse coerces None to b'' and only
      # raises for an operand without `.decode`, so `is uri` is True for
      # EVERY string (`''`, `'x'`, `'[abc'`, `'a b'` and even
      # `'http://<x>'` all answer True) and for `none`, False only for
      # ints/floats/bools/containers. The only strings that DO fail the
      # parse are an unbracketed IPv6 netloc and a netloc carrying an
      # NFKC-invalid character. The scheme is lowercased before the
      # `is urn` filter; `is url` adds a non-empty netloc or a `file`
      # scheme (`//host/x` and `'http://x:abc/'` are URLs - a bogus port
      # is only noticed lazily by urlparse's `.port` - while
      # `mailto:a@b` is not). A `schemes` argument filters membership the
      # Python way (`not schemes or x.scheme in schemes`), so a falsy
      # argument skips the check.
      {"uri", "urn", "url"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, args, kwargs|
          KrikriJinjaFilters.uri_test(name, value, args[0]? || kwargs["schemes"]?)
        end
      end

      {"started", "timedout", "unreachable", "reachable"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) { |value, _args, _kwargs| async_result_test(test_name, value) }
      end

      # `abs` is Ansible's path test (os.path.isabs), not a number check:
      # live-verified, `'/etc/x' is abs` is True and `5 is abs` fails the
      # task ("expected str, bytes or os.PathLike object, not int").
      KrikriJinjaFilters.register_json_test("abs") do |value, _args, _kwargs|
        abs_test_path(value, "abs").starts_with?("/")
      end
      {"isnan", "nan"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, _args, _kwargs|
          raw = value.raw
          raw.is_a?(Float64) && raw.nan?
        end
      end
    end

    # Ansible's finalize for rendered output: None renders as an empty
    # string and tuples as lists (live-verified: `a{{ none }}b` is "ab",
    # `{{ d | dictsort }}` inside text is "[['a', 1]]"). groupby's pairs
    # are namedtuples, not plain tuples: ansible's concat finalization
    # converts only exact tuple types, so the pair keeps its tuple repr in
    # rendered text (issue #2730). A function output node (bare `undef`,
    # or a `{% set %}` target that holds it) is refused the same way real's
    # finalization refuses it, rather than being stringified (issue #2815).
    def self.ansible_finalize(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      # A mapping's iteration hands its marked keys out as VALUES, where real
      # ansible's finalization sees the Python scalar (issue #2824).
      value = Krikri::VariableSubstitutor::JinjaRenderer.decode_marked_value(value)
      case raw = value.raw
      when UndefFunction           then raise FunctionStorageError.new(raw.repr)
      when Nil                     then KrikriJinja::AnyValue.new("")
      when OmitValue               then KrikriJinja::AnyValue.new(Krikri::OMIT_SENTINEL)
      when GroupTupleValue         then value
      when KrikriJinja::TupleValue then KrikriJinja::AnyValue.new(raw.items.map { |item| tuples_to_lists(item) })
      when Array, Hash             then tuples_to_lists(value)
      else                              value
      end
    end

    private def self.tuples_to_lists(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      case raw = value.raw
      when GroupTupleValue         then value
      when KrikriJinja::TupleValue then KrikriJinja::AnyValue.new(raw.items.map { |item| tuples_to_lists(item) })
      when Array                   then KrikriJinja::AnyValue.new(raw.reject { |item| item.raw.is_a?(OmitValue) }.map { |item| tuples_to_lists(item) })
      when Hash
        kept = {} of String => KrikriJinja::AnyValue
        raw.each { |key, item| kept[key] = tuples_to_lists(item) unless item.raw.is_a?(OmitValue) }
        KrikriJinja::AnyValue.new(kept)
      else value
      end
    end

    # jinja2's wordwrap is `"\n".join(textwrap.wrap(...))`. The vendored
    # shard splits words on its own, which packs lines differently from
    # textwrap: a space before a split long word stays on its line, and
    # whitespace at a line end is dropped. So the port below mirrors
    # textwrap's chunking (wordsep_re) and line-filling rules directly.
    TEXTWRAP_WS      = "[ \\t\\n\\x0b\\x0c\\r]"
    TEXTWRAP_WORDSEP = Regex.new(
      "(" + TEXTWRAP_WS + "+" \
                          "|(?<=[\\w!\"'&.,?])-{2,}(?=\\w)" \
                          "|[^ \\t\\n\\x0b\\x0c\\r]+?(?:" \
                          "-(?:(?<=[^\\d\\W]{2}-)|(?<=[^\\d\\W]-[^\\d\\W]-))(?=[^\\d\\W]-?[^\\d\\W])" \
                          "|(?=" + TEXTWRAP_WS + "|\\z)" \
                                                 "|(?<=[\\w!\"'&.,?])(?=-{2,}\\w)" \
                                                 "))"
    )
    TEXTWRAP_WHITESPACE = Regex.new(TEXTWRAP_WS + "+")

    # textwrap's _split: every match is a chunk, and any text between matches
    # is kept too (re.split does the same), so no input is silently dropped.
    private def self.textwrap_chunks(text : String, pattern : Regex) : Array(String)
      chunks = [] of String
      pos = 0
      while match = pattern.match(text, pos)
        start = match.begin(0)
        chunks << text[pos...start] if start > pos
        chunks << match[0]
        pos = match.end(0)
      end
      chunks << text[pos..] if pos < text.size
      chunks
    end

    # textwrap's _handle_long_word: a chunk wider than the remaining space is
    # split, filling the current line first. With break_on_hyphens the cut
    # moves to just after the last hyphen that fits, when a non-hyphen comes
    # before it.
    private def self.textwrap_handle_long_word(chunks : Array(String), cur_line : Array(String), cur_len : Int32, width : Int32, break_long_words : Bool, break_on_hyphens : Bool) : Nil
      space_left = width < 1 ? 1 : width - cur_len
      if break_long_words
        chunk = chunks.last
        cut = space_left
        if break_on_hyphens && chunk.size > space_left
          limit = Math.min(space_left, chunk.size) - 1
          hyphen = limit >= 0 ? (chunk.rindex('-', limit) || -1) : -1
          cut = hyphen + 1 if hyphen > 0 && chunk[0, hyphen].each_char.any? { |char| char != '-' }
        end
        cur_line << chunk[0, cut]
        chunks[-1] = chunk[cut..]
      elsif cur_line.empty?
        cur_line << chunks.pop
      end
    end

    # Python's str.splitlines(): line terminators are dropped and a trailing
    # empty line is not yielded.
    private def self.python_splitlines(text : String) : Array(String)
      lines = [] of String
      chars = text.chars
      return lines if chars.empty?
      builder = String::Builder.new
      index = 0
      while index < chars.size
        char = chars[index]
        if char.in?('\n', '\r', '\v', '\f', '\u001c', '\u001d', '\u001e', '\u0085', '\u2028', '\u2029')
          lines << builder.to_s
          builder = String::Builder.new
          index += 1
          index += 1 if char == '\r' && index < chars.size && chars[index] == '\n'
        else
          builder << char
          index += 1
        end
      end
      trailing = builder.to_s
      lines << trailing unless trailing.empty?
      lines
    end

    # textwrap's _wrap_chunks. Leading whitespace is dropped from every line
    # after the first, and trailing whitespace from every line.
    private def self.textwrap_wrap(text : String, width : Int32, break_long_words : Bool, break_on_hyphens : Bool) : Array(String)
      pattern = break_on_hyphens ? TEXTWRAP_WORDSEP : TEXTWRAP_WHITESPACE
      chunks = textwrap_chunks(text, pattern).reject(&.empty?).reverse!
      lines = [] of String
      until chunks.empty?
        cur_line = [] of String
        cur_len = 0
        chunks.pop if !lines.empty? && chunks.last.strip.empty?
        while !chunks.empty? && cur_len + chunks.last.size <= width
          chunk = chunks.pop
          cur_line << chunk
          cur_len += chunk.size
        end
        if !chunks.empty? && chunks.last.size > width
          textwrap_handle_long_word(chunks, cur_line, cur_len, width, break_long_words, break_on_hyphens)
        end
        cur_line.pop if !cur_line.empty? && cur_line.last.strip.empty?
        lines << cur_line.join unless cur_line.empty?
      end
      lines
    end

    # The ipaddr family's query/count argument in the core's text form:
    # real netaddr accepts an int query (`| ansible.utils.ipaddr(1)` is the
    # first usable address), so the integer must reach IpAddrCore as text,
    # not be cast with `&.as_s` (issue #335).
    private def self.ipaddr_query_text(arg : JSON::Any?) : String
      case raw = arg.try(&.raw)
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      else              ""
      end
    end

    private def self.ipaddr_query_text?(arg : JSON::Any?) : String?
      case raw = arg.try(&.raw)
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      end
    end

    private def self.ipaddr_option_version(arg : JSON::Any?) : Int32?
      version = arg.try(&.as_i?)
      version && version != 0 ? version : nil
    end

    private def self.ipaddr_option_alias(arg : JSON::Any?) : String
      return "ipaddr" unless arg
      ipaddr_query_text(arg)
    end

    # The community.crypto info filters take PEM TEXT; the collection's own
    # Python refuses anything else up front with "The <fqcn> input must be a
    # text type, not <python type>" before it ever looks at the PEM.
    private def self.crypto_filter_text(value : JSON::Any, name : String) : String
      if (text = value.as_s?) && !Krikri.bigint_digits(text)
        return text
      end
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", name,
          "The #{name} input must be a text type, not #{python_value_type_repr(value)}"), 0
      )
    end

    # `type(value)`'s repr in the collection's own type messages: scalars
    # keep their plain Python class while Jinja hands list/dict values to a
    # filter as ansible's lazy containers (live-verified vs 2.21.6).
    private def self.python_value_type_repr(value : JSON::Any) : String
      name = case value.raw
             when Array then "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList"
             when Hash  then "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict"
             else            py_type_name(value)
             end
      "<class '#{name}'>"
    end

    # community.crypto's filter is a plain Python function
    # `openssl_privatekey_info_filter(data, passphrase=None,
    # return_private_key_data=False)`: Jinja's extra positional arguments
    # bind to passphrase then return_private_key_data, and a call that does
    # not bind fails with Python's own TypeError before the body runs
    # (live-verified vs community.crypto 3.1.1).
    private def self.openssl_privatekey_info_bound_options(args : Array(JSON::Any),
                                                           kwargs : Hash(String, JSON::Any))
      binding = "openssl_privatekey_info_filter()"
      if args.size > 2
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "community.crypto.openssl_privatekey_info",
            "#{binding} takes from 1 to 3 positional arguments but #{args.size + 1} were given"), 0)
      end
      options = {} of String => JSON::Any
      options["passphrase"] = args[0] if args.size > 0
      options["return_private_key_data"] = args[1] if args.size > 1
      kwargs.each do |key, value|
        unless key == "passphrase" || key == "return_private_key_data"
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.crypto.openssl_privatekey_info",
              PythonKeywordSuggestion.unexpected_keyword("openssl_privatekey_info_filter", key,
                ["data", "passphrase", "return_private_key_data"])), 0)
        end
        if options.has_key?(key)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.crypto.openssl_privatekey_info",
              "#{binding} got multiple values for argument '#{key}'"), 0)
        end
        options[key] = value
      end
      {options["passphrase"]?, options["return_private_key_data"]?}
    end

    # The collection validates both options itself, before opening the key,
    # reporting Python's type() repr (live-verified vs community.crypto
    # 3.1.1 on ansible-core 2.21.6).
    private def self.openssl_privatekey_info_passphrase(arg : JSON::Any?) : String?
      return nil unless arg
      raw = arg.raw
      return nil if raw.nil?
      return raw if raw.is_a?(String) && !Krikri.bigint_digits(raw)
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "community.crypto.openssl_privatekey_info",
          "The passphrase option must be a text type, not #{python_value_type_repr(arg)}"), 0)
    end

    private def self.openssl_privatekey_info_return_flag(arg : JSON::Any?) : Bool
      return false unless arg
      raw = arg.raw
      return raw if raw.is_a?(Bool)
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "community.crypto.openssl_privatekey_info",
          "The return_private_key_data option must be a boolean, not #{python_value_type_repr(arg)}"), 0)
    end

    # ansible-core 2.21's Jinja2Loader re-runs PluginLoader#__init__ with the
    # loader's own empty alias mapping when the templating engine is
    # deep-copied, which Display deprecates for both the filter and test
    # loaders. The ansible.utils filters deep-copy a list/dict argument
    # through AnsibleArgSpecValidator; a str/int argument never warns, and
    # Display dedupes repeated deprecation text (live-verified vs 2.21.6 and
    # ansible.utils 6.0.0).
    LOADER_ALIASES_HELP_TEXT = "Aliases should be defined in the collection's meta/runtime.yml file, " \
                               "by using symlinks, or the caller should query the plugin loader for " \
                               "each identifier. Set the DISPLAY_TRACEBACK configuration to 'deprecated' " \
                               "to see details."
    LOADER_ALIAS_DEPRECATION_TYPES = {"filter", "test"}

    # See LOADER_ALIASES_HELP_TEXT. A mapping value never reaches the
    # validator inside the plugins whose own type gate raises for it first
    # (ipaddr/ipv4/ipv6/ipwrap), while the ungated plugins hand it - and any
    # container in a later argument - straight to the deepcopy.
    private def self.emit_loader_alias_deprecations(value : JSON::Any, args : Array(JSON::Any),
                                                    kwargs : Hash(String, JSON::Any),
                                                    mapping_value_rejected : Bool) : Nil
      copied = value.raw.is_a?(Array) ||
               (!mapping_value_rejected && value.raw.is_a?(Hash)) ||
               args.any? { |arg| container_argument?(arg) } ||
               kwargs.any? { |_, arg| container_argument?(arg) }
      return unless copied
      LOADER_ALIAS_DEPRECATION_TYPES.each do |plugin_type|
        ResultDisplay.emit_core_deprecation(
          "Instantiating #{plugin_type} PluginLoader with aliases is deprecated. " \
          "#{LOADER_ALIASES_HELP_TEXT} This feature will be removed from ansible-core version 2.25."
        )
      end
    end

    private def self.container_argument?(value : JSON::Any) : Bool
      raw = value.raw
      raw.is_a?(Array) || raw.is_a?(Hash)
    end

    # do_sort's positional boolean slots go through Python truthiness, so
    # `sort(1)` reverses just like `sort(true)`.
    private def self.sort_flag(positional : KrikriJinja::AnyValue?, keyword : KrikriJinja::AnyValue?) : Bool
      value = positional || keyword
      value ? KrikriJinja.truthy?(value) : false
    end

    # Jinja's ignore_case postprocess runs on each extracted attribute component
    # before the comma-separated components form the comparison key.
    private def self.sort_key_value(value : KrikriJinja::AnyValue, case_sensitive : Bool) : KrikriJinja::AnyValue
      if !case_sensitive && (text = value.raw.as?(String))
        KrikriJinja::AnyValue.new(text.downcase)
      else
        value
      end
    end

    # Python str() of a non-string sort attribute, for make_attrgetter's per-item miss (issue #3529,
    # live-verified vs 2.21.6): a wide int prints its bare digits, never the sentinel bytes or a class name.
    private def self.sort_attribute_wording(value : KrikriJinja::AnyValue) : String
      case raw = value.raw
      when KrikriJinja::BigIntValue then raw.value
      when String                   then Krikri.bigint_digits(raw) || raw
      when KrikriJinja::Markup      then raw.value
      when Bool                     then raw ? "True" : "False"
      when Nil                      then "None"
      when Int64, Float64           then raw.to_s
      when Array                    then "[" + raw.map { |item| sort_attribute_wording(item) }.join(", ") + "]"
      when Hash                     then "{" + raw.map { |k, v| "'#{k}': #{sort_attribute_wording(v)}" }.join(", ") + "}"
      else                               raw.to_s
      end
    end

    # Python's comparison inside sorted(): an ordering failure names the
    # two operand types in comparison order, where the engine reports its
    # Crystal class names ("cannot compare String and Int64"). groupby sorts
    # through the same Python machinery, so it names its own filter plugin
    # in the wrapper (live-verified vs 2.21.6, issue #2730).
    private def self.sort_key_comparison(left : KrikriJinja::AnyValue, right : KrikriJinja::AnyValue,
                                         filter_name : String = "ansible.builtin.sort") : Int32
      KrikriJinja.compare_values(left, right)
    rescue ex : KrikriJinja::TemplateError
      detail = ex.raw_message.sub(/\Aline \d+: /, "")
      # A dict/list operand's Crystal class carries its generic arguments
      # ("Hash(String, JSON::Any)"), so the capture is the whole class text
      # and the name mapper strips them.
      if match = detail.match(/\Acannot compare (.+?) and (.+)\z/)
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", filter_name,
            "'<' not supported between instances of '#{sort_comparison_type_name(match[1])}' and '#{sort_comparison_type_name(match[2])}'"), 0)
      end
      if match = detail.match(/\A'<' not supported between instances of '([^']+)' and '([^']+)'\z/)
        raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", filter_name,
            "'<' not supported between instances of '#{sort_comparison_type_name(match[1])}' and '#{sort_comparison_type_name(match[2])}'"), 0)
      end
      raise ex
    end

    # Python's TypeError names the operand's own class. Every list/dict
    # ansible hands a filter is a lazy container, so a collection operand
    # is named by that private class (live-verified vs 2.21.6 for both
    # sort and groupby, issues #2729 and #2805).
    private def self.sort_comparison_type_name(crystal_class : String) : String
      case name = crystal_class.split('(').first.strip.split("::").last
      when "String", "Markup", "str"                then "str"
      when "Int64", "Int32", "BigIntValue", "int"   then "int"
      when "Float64", "float"                       then "float"
      when "Bool", "bool"                           then "bool"
      when "Array", "list"                          then "_AnsibleLazyTemplateList"
      when "TupleValue", "GroupTupleValue", "tuple" then "tuple"
      when "Hash", "dict"                           then "_AnsibleLazyTemplateDict"
      when "Nil", "NoneType"                        then "NoneType"
      else                                               name
      end
    end

    # The operand shapes jinja's non-generator iterable filters (list,
    # unique, ...) accept: a string per character, a dict over its keys,
    # and the engine's lazy generators. Anything else is Python's
    # TypeError, which ansible reports as the filter plugin's own failure.
    private def self.iterable_filter_operand?(value : KrikriJinja::AnyValue) : Bool
      case value.raw
      when Array, KrikriJinja::GeneratorValue, String, KrikriJinja::Markup,
           KrikriJinja::TupleValue, Hash, KrikriJinja::Undefined
        true
      else
        false
      end
    end

    # Jinja2's GENERATOR filters (select/reject/selectattr/rejectattr and
    # map) open with `if value:` and only then iterate, so a FALSY operand
    # yields nothing instead of Python's TypeError: real 2.21.6 answers
    # `[]` for `{{ none | select('equalto', 1) | list }}` (and even skips
    # an unknown test name) where iterating would have raised (issue
    # #2892, live-verified). Only concrete falsy scalars qualify - an
    # Undefined must keep flowing so a strict marker still fails.
    private def self.falsy_filter_operand?(value : KrikriJinja::AnyValue) : Bool
      case raw = value.raw
      when Nil                      then true
      when Bool                     then !raw
      when Int64                    then raw == 0
      when Float64                  then raw == 0.0
      when KrikriJinja::BigIntValue then raw.value == "0"
      else                               false
      end
    end

    # Python's full truthiness for map's `if value:` gate: jinja2's
    # sync_do_map skips prepare_map (and its keyword check) entirely for a
    # falsy operand, so `[] | map(attribute='a', bogus=1)` answers [] where
    # a truthy operand refuses the stray kwarg (issue #3820). Only concrete
    # values qualify - an Undefined keeps flowing so a strict marker still
    # fails.
    private def self.python_falsy_operand?(value : KrikriJinja::AnyValue) : Bool
      case raw = value.raw
      when Nil                      then true
      when Bool                     then !raw
      when Int64                    then raw == 0
      when Float64                  then raw == 0.0
      when KrikriJinja::BigIntValue then raw.value == "0"
      when String                   then raw.empty?
      when Array                    then raw.empty?
      when Hash                     then raw.empty?
      when KrikriJinja::TupleValue  then raw.items.empty?
      else                               false
      end
    end

    private def self.empty_generator : KrikriJinja::AnyValue
      KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new([] of KrikriJinja::AnyValue))
    end

    # Python's TypeError for a non-iterable operand, already carrying the
    # filter plugin's own failure wrapper the way real ansible reports a
    # filter that RAN and raised.
    private def self.iterable_filter_failure(filter_name : String, value : KrikriJinja::AnyValue) : KrikriJinja::TemplateError
      KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.#{filter_name}",
          "'#{KrikriJinja.type_label(value)}' object is not iterable"), 0)
    end

    # The result a GENERATOR filter owes a non-iterable operand: nothing for
    # a falsy one (`if value:`), Python's TypeError for the rest. nil means
    # the operand IS iterable and the filter's own implementation runs.
    private def self.non_iterable_generator_result(filter_name : String, value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue?
      if falsy_filter_operand?(value)
        empty_generator
      elsif !iterable_filter_operand?(value)
        raise iterable_filter_failure(filter_name, value)
      end
    end

    # Real to_nice_json(a, indent=4, sort_keys=True, **kwargs) pops
    # separators and forwards the rest to json.dumps, so ensure_ascii and
    # string indents are honored and an unknown keyword fails inside
    # JSONEncoder.__init__ (live-verified vs 2.21.6, issue #3664).
    private def self.to_nice_json_error(detail : String) : NoReturn
      raise_plugin_failure("filter", "ansible.builtin.to_nice_json", detail)
    end

    private def self.to_nice_json_indent(arg : KrikriJinja::AnyValue) : Int32 | String | Nil
      case raw = arg.raw
      when Nil                 then nil
      when Bool                then raw ? 1 : 0
      when Int64               then raw < 0 ? 0 : raw.to_i32
      when String              then raw
      when KrikriJinja::Markup then raw.value
      else
        to_nice_json_error("can't multiply sequence by non-int of type '#{py_raw_type_name(raw)}'")
      end
    end

    private def self.nonfinite_float_in_json(value : JSON::Any) : Float64?
      case raw = value.raw
      when Float64
        raw.finite? ? nil : raw
      when Array
        raw.each do |item|
          if found = nonfinite_float_in_json(item)
            return found
          end
        end
        nil
      when Hash
        raw.each_value do |item|
          if found = nonfinite_float_in_json(item)
            return found
          end
        end
        nil
      end
    end

    # to_json's profile= value as ansible consumes it: a falsy value
    # (None, false, empty string) selects the default encoder without
    # conflicting with the legacy flags, while a truthy non-string reaches
    # get_serialization_module_name's isinstance check and fails there
    # (live-verified vs 2.21.6, issue #3881).
    private def self.json_profile_arguments(arg : KrikriJinja::AnyValue?) : {String?, String?}
      return {nil, nil} unless arg && KrikriJinja.truthy?(arg)
      case raw = arg.raw
      when String
        Krikri.bigint_digits(raw) ? {nil, "int"} : {raw, nil}
      when KrikriJinja::Markup
        raw.value.empty? ? {nil, nil} : {raw.value, nil}
      else
        {nil, py_raw_type_name(raw)}
      end
    end

    private def self.parse_to_nice_json_options(args : Array(KrikriJinja::AnyValue),
                                                kwargs : Hash(String, KrikriJinja::AnyValue))
      if args.size > 2
        to_nice_json_error("to_nice_json() takes from 1 to 3 positional arguments but #{args.size + 1} were given")
      end
      if args.size >= 1 && kwargs.has_key?("indent")
        to_nice_json_error("to_nice_json() got multiple values for argument 'indent'")
      end
      if args.size >= 2 && kwargs.has_key?("sort_keys")
        to_nice_json_error("to_nice_json() got multiple values for argument 'sort_keys'")
      end
      if kwargs.has_key?("a")
        to_nice_json_error("to_nice_json() got multiple values for argument 'a'")
      end
      profile_name, profile_type_name = json_profile_arguments(kwargs["profile"]?)
      begin
        VariableSubstitutor::FilterCore.validate_json_profile(profile_name, profile_type_name,
          kwargs.has_key?("vault_to_text"), kwargs.has_key?("preprocess_unsafe"))
      rescue ex : Exception
        to_nice_json_error(ex.message || "")
      end
      if kwargs.has_key?("cls")
        to_nice_json_error("json.dumps() got multiple values for keyword argument 'cls'")
      end
      allowed = Set{"indent", "sort_keys", "separators", "skipkeys", "ensure_ascii",
                    "check_circular", "allow_nan", "default", "a", "cls",
                    "profile", "vault_to_text", "preprocess_unsafe"}
      kwargs.each_key do |key|
        next if allowed.includes?(key)
        to_nice_json_error(PythonKeywordSuggestion.unexpected_keyword("JSONEncoder.__init__", key,
          ["self", "skipkeys", "ensure_ascii", "check_circular", "allow_nan",
           "sort_keys", "indent", "separators", "default"]))
      end
      indent_arg = if args.size >= 1
                     args[0]
                   elsif kwargs.has_key?("indent")
                     kwargs["indent"]
                   else
                     KrikriJinja::AnyValue.new(4_i64)
                   end
      sort_arg = if args.size >= 2
                   args[1]
                 elsif kwargs.has_key?("sort_keys")
                   kwargs["sort_keys"]
                 else
                   KrikriJinja::AnyValue.new(true)
                 end
      ensure_ascii = kwargs.has_key?("ensure_ascii") ? KrikriJinja.truthy?(kwargs["ensure_ascii"]) : true
      allow_nan = kwargs.has_key?("allow_nan") ? KrikriJinja.truthy?(kwargs["allow_nan"]) : true
      {indent: to_nice_json_indent(indent_arg), sort_keys: KrikriJinja.truthy?(sort_arg),
       ensure_ascii: ensure_ascii, allow_nan: allow_nan}
    end

    # The engine's marked-key encoding for a scalar items2dict key, keeping
    # its Python type (bool/int/float); None and containers keep the previous
    # Python str form (real's debug JSON writes a None key as "None").
    private def self.items2dict_key_text(entry_key : JSON::Any) : String
      value = KrikriJinja.from_json_any(entry_key)
      case value.raw
      when String, Bool, Int64, Float64, KrikriJinja::BigIntValue
        KrikriJinja.dict_key(value)
      else
        py_str(entry_key)
      end
    end

    # CPython dict equality for an items2dict key: bool aliases an int
    # (True == 1, False == 0) and integral floats encode as their int
    # already, so those share one token while strings and other types stay
    # distinct (issue #3947).
    private def self.items2dict_key_equality(entry_key : JSON::Any) : String
      value = KrikriJinja.from_json_any(entry_key)
      case raw = value.raw
      when Bool
        KrikriJinja.dict_key(KrikriJinja::AnyValue.new(raw ? 1_i64 : 0_i64))
      when String, Int64, Float64, KrikriJinja::BigIntValue, Nil
        KrikriJinja.dict_key(value)
      else
        "\u0000x:#{py_str(entry_key)}"
      end
    end

    def self.register : Nil
      KrikriJinja.default_engine.finalize = KrikriJinja::ANSIBLE_OUTPUT_FINALIZE
      # Undefined propagates through filters and consuming tests instead of
      # reaching a filter as a placeholder (issues #3596, #3597); the host
      # names the tolerant filters and resolves its lazy members in the hook.
      KrikriJinja.default_engine.undefined_propagation = true
      KrikriJinja.default_engine.bound_method_text = ->(method : KrikriJinja::BoundMethod) { LazyMethods.text(method) }
      KrikriJinja.default_engine.bound_method_json = ->(method : KrikriJinja::BoundMethod) : JSON::Any { raise MethodJsonError.new(method) }
      # Ingress-escaped user content: engine string literals must decode
      # to the same wire-escaped form so NUL/marker dict keys are
      # reachable from when: conditions (krikri #3855 / #3843).
      KrikriJinja.literal_escape = ->(text : String) { Krikri.escape_decoded_user_text(text) }
      KrikriJinja.default_engine.undefined_value_filters = UNDEFINED_TOLERANT_FILTERS | CONTAINER_POLICY_FILTERS
      KrikriJinja.default_engine.undefined_argument_filters = UNDEFINED_TOLERANT_FILTERS
      register_lenient_collection_filters
      KrikriJinja.default_engine.undefined_hook = ->(kind : String, name : String, value : KrikriJinja::AnyValue, hook_args : Array(KrikriJinja::AnyValue), hook_kwargs : Hash(String, KrikriJinja::AnyValue)) do
        KrikriJinjaFilters.undefined_propagation_hook(kind, name, value, hook_args, hook_kwargs)
      end
      # The engine's own random filter only recognises Int64/Bool as ints,
      # so a Python int wider than Int64 is treated as a sequence and fails
      # with "'int' object is not iterable"; ansible's rand() also reports
      # its own plugin failures rather than the engine's sequence/range
      # wording (issue #3040, live-verified vs 2.21.6).
      KrikriJinja.register_default_filter("random") do |value, args, kwargs, ctx|
        RandomFilter.call(value, args, kwargs, ctx)
      end
      # Jinja2 has no `strip` filter (only `trim`), but the engine also
      # exposes the Python string-method names as filters, so a `| strip`
      # resolved here while real ansible-core 2.21.6 refuses the template at
      # compile time with "Syntax error in template: No filter named
      # 'strip'." (issue #2737, live-verified). Dropped from the shared
      # engine so no render path (task params, `when:`, `.j2` files) can
      # resolve it; the hand-rolled FilterEngine has no branch for it either.
      KrikriJinja.default_engine.rwlock.write do
        KrikriJinja.default_engine.filters.delete("strip")
      end
      # ansible-core exposes `omit` as a Jinja GLOBAL in every templating
      # context, so a `.j2` template file's `val != omit` / `x | default(omit)`
      # resolves. Registered as the real `_OmitType` object (issue #3699),
      # and derive_engine copies it into derived engines.
      KrikriJinja.default_engine.register_global("omit", KrikriJinja::AnyValue.new(Krikri::OmitValue::INSTANCE))
      # range() consumes integer arguments, so an undefined marker argument
      # reports the missing name (real's marker trips in int conversion)
      # instead of an internal-class TypeError; the base CondExprUndefined
      # keeps the plain conversion failure.
      original_range = KrikriJinja::BUILTIN_GLOBALS["range"]
      KrikriJinja.default_engine.register_global("range", KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("range") do |args, kwargs, ctx|
        args.each do |arg|
          if (undefined = arg.raw.as?(KrikriJinja::Undefined)) && !undefined.is_a?(KrikriJinja::CondExprUndefined)
            raise KrikriJinja::TemplateError.new(KrikriJinja.undefined_message(undefined), 0, kind: KrikriJinja::ErrorKind::Undefined)
          end
        end
        original_range.raw.as(KrikriJinja::SimpleCallable).call(args, kwargs, ctx)
      end))
      # `undef(hint=...)` is a Jinja GLOBAL in every templating context, not
      # a variable: it RETURNS a strict undefined carrying the hint as its
      # failure message - `| default('x')` catches it and `is defined` is
      # false; a bare use fails with the hint, or "Mandatory variable has not
      # been overridden" without one. The value is UndefFunction, not a plain
      # registered block, so `{% set x = undef %}` stores the FUNCTION itself
      # and `| string` prints its Python repr (issue #2815).
      KrikriJinja.default_engine.register_global("undef", KrikriJinja::AnyValue.new(UndefFunction.new))
      # pprint sorts and wraps plain containers only; ansible's lazy ones
      # have their own repr, which it prints as it is.
      builtin_pprint = KrikriJinja.default_engine.filters["pprint"]
      KrikriJinja.default_engine.register_filter("pprint") do |value, args, kwargs, context|
        if value.raw.is_a?(Array) || value.raw.is_a?(Hash)
          KrikriJinja::AnyValue.new(KrikriJinja.stringify(value))
        else
          builtin_pprint.call(value, args, kwargs, context)
        end
      end
      # Python's str() of that function is its repr, which the engine's own
      # `string` filter could not produce (it renders every Callable as
      # "<callable>") - live-verified vs 2.21.6, issue #2815.
      KrikriJinja.default_engine.register_filter("string") do |value, _args, _kwargs, _context|
        if (raw = value.raw).is_a?(UndefFunction)
          KrikriJinja::AnyValue.new(raw.repr)
        else
          KrikriJinja::AnyValue.new(KrikriJinja.stringify(value))
        end
      end
      # ansible-core 2.21.6 iterates a mapping's KEYS for a bare
      # `{% for k, v in some_dict %}` (and fails a 1-char key with "not
      # enough values to unpack (expected 2, got 1)"), so the engine's
      # dict_pair_unpacking leniency stays off; issue #3612.
      KrikriJinja.default_engine.strict_subscripts = true
      # Jinja2's do_tojson returns Markup (its htmlsafe_json_dumps wraps the
      # dump in markupsafe), which is what real reports through type_debug
      # and why the result is exempt from further escaping. Ansible passes
      # Jinja's filter straight through; the engine's builtin answers a
      # plain String, so the Markup wrapper is restored here (live-verified
      # vs 2.21.6, issue #2874). Ansible's own to_json/to_nice_json stay
      # plain str, so they are deliberately not wrapped.
      tojson_builtin = KrikriJinja::BUILTIN_FILTERS["tojson"]
      KrikriJinja.register_default_filter("tojson") do |value, args, kwargs, context|
        result = tojson_builtin.call(value, args, kwargs, context)
        raw = result.raw
        raw.is_a?(KrikriJinja::Markup) ? result : KrikriJinja::AnyValue.new(KrikriJinja::Markup.new(raw.to_s))
      end
      KrikriJinjaFilters.register_json_filter("pytruthy") do |value, _args, _kwargs|
        JSON::Any.new(py_truthy(value))
      end

      # Jinja2's make_attrgetter feeds every attribute segment through
      # Environment.getitem, which retries an all-digit segment as an INTEGER
      # INDEX after the string lookup fails. Resolve segments here: engine
      # get_attr first (dict key, method names), then int indexing on lists
      # and strings (issue #389).
      map_attr_segment = ->(current : KrikriJinja::AnyValue, part : String) : KrikriJinja::AnyValue? do
        found = item_or_attr(current, part)
        if found.nil? || found.raw.is_a?(KrikriJinja::Undefined)
          if idx = part.to_i64?
            case raw = current.raw
            when Array
              idx += raw.size if idx < 0
              found = raw[idx]?
            when String
              idx += raw.size if idx < 0
              found = KrikriJinja::AnyValue.new(raw[idx]?.to_s) if (0...raw.size).covers?(idx)
            end
          end
        end
        found
      end

      # A missing path segment is Jinja2's strict undefined marker: consuming
      # it fails with the marker's hint "object of type '<type>' has no
      # attribute '<part>'", while `defined`/`undefined` and map's `default=`
      # still answer without touching it (issue #2380).
      attr_path_lookup = ->(item : KrikriJinja::AnyValue, attr : String, context : KrikriJinja::Context) do
        current = item
        missing_on : KrikriJinja::AnyValue? = nil
        missing_part = ""
        attr.split('.').each do |part|
          break if current.raw.is_a?(KrikriJinja::Undefined)
          found = map_attr_segment.call(current, part)
          if found.nil?
            missing_on = current
            missing_part = part
            break
          end
          current = found
        end
        if owner = missing_on
          # Jinja2's make_attrgetter turns an all-digit segment into an
          # INTEGER index, so ansible's marker hint names that miss
          # unquoted ("object of type 'list' has no attribute 1") while
          # an attribute name keeps its quotes (live-verified vs 2.21.6).
          # The hint is built for a TRUTHY name only: the falsy 0 index
          # reaches jinja's own "has no element" wording naming the
          # owner's runtime class, and the index prints as its int repr
          # ('01' -> 1) (live-verified vs 2.21.6, issue #3824).
          if missing_part.matches?(/\A\d+\z/)
            if index = missing_part.to_i64?
              hint = if index.zero?
                       Krikri::AttributeMissWording.integer_index_miss_element_wording(
                         KrikriJinja.type_label(owner))
                     else
                       Krikri::AttributeMissWording.attribute_miss_repr_wording(
                         KrikriJinja.type_label(owner), index.to_s)
                     end
            else
              # An index past Int64 stays truthy; Python's bignum repr is
              # the segment's own digits.
              hint = Krikri::AttributeMissWording.attribute_miss_repr_wording(
                KrikriJinja.type_label(owner), missing_part)
            end
            context.undefined_named(missing_part, hint)
          else
            context.missing_attribute(owner, missing_part)
          end
        else
          current
        end
      end

      # map(attribute='a.b') resolves the dotted path through nested dicts
      # (ansible_facts.q through a registered result list). The attribute
      # form is intercepted (see attr_path_lookup for why the miss carries
      # the marker); a filter/test/none form keeps krikri-jinja's own
      # implementation, except that a positional filter argument alongside
      # attribute= follows Jinja's prepare_map precedence (issue #3819).
      original_map = KrikriJinja::BUILTIN_FILTERS["map"]
      KrikriJinja.default_engine.register_filter("map") do |value, args, kwargs, context|
        attr = kwargs["attribute"]?
        # Jinja's sync_do_map gates everything behind `if value:` - a
        # falsy operand yields nothing and never reaches prepare_map -
        # and prepare_map pops attribute=/default= and refuses any
        # remaining kwarg BEFORE iterating, so the kwarg check
        # outranks a non-iterable operand's TypeError (issue #3820).
        if python_falsy_operand?(value)
          empty_generator
        elsif attr && args.empty? &&
              (extra = kwargs.keys.find { |key| key != "attribute" && key != "default" })
          raise_plugin_failure("filter", "ansible.builtin.map",
            "Unexpected keyword argument '#{extra}'")
        elsif args.empty? && !kwargs.has_key?("attribute")
          # prepare_map indexes args[0] in its non-attribute branch before
          # the operand is iterated, so a missing filter argument outranks
          # a non-iterable operand's TypeError (issue #3883).
          raise_plugin_failure("filter", "ansible.builtin.map",
            "map requires a filter argument")
        elsif shortcut = non_iterable_generator_result("map", value)
          shortcut
        elsif attr && args.empty?
          attr_s = attr.raw.is_a?(String) ? attr.raw.as(String) : KrikriJinja.stringify(attr)
          default = kwargs["default"]? || KrikriJinja::AnyValue.new(nil)
          has_default = !default.raw.nil? && !default.raw.is_a?(KrikriJinja::Undefined)
          items = KrikriJinja.to_iterable(value).map do |item|
            found = attr_path_lookup.call(item, attr_s, context)
            if found.raw.is_a?(KrikriJinja::Undefined)
              has_default ? default : found
            else
              found
            end
          end
          KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new(items))
        elsif attr
          # Jinja's prepare_map gives the positional filter argument
          # precedence over the attribute kwarg (`if not args and
          # "attribute" in kwargs`): the filter named by args[0] runs per
          # item and the kwargs - the stray attribute included - go to it
          # untouched, so a filter that does not take it fails with its own
          # CPython-style binding error (map('upper', attribute='a') is
          # real's do_upper() TypeError, issue #3819).
          fname = args[0].raw.as?(String) || KrikriJinja.stringify(args[0])
          inner = context.filter(fname)
          raise KrikriJinja::TemplateError.new("No filter named '#{fname}'.", 0) unless inner
          rest = args[1..]
          KrikriJinja::ArgValidation.validate_filter(fname, rest, kwargs)
          items = KrikriJinja.to_iterable(value).map do |item|
            inner.call(item, rest, kwargs, context)
          end
          KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new(items))
        else
          original_map.call(value, args, kwargs, context)
        end
      end

      # selectattr/rejectattr resolve a dotted attribute path through nested
      # dicts and list indices, exactly like map's attribute form. Jinja2's
      # make_attrgetter turns an all-digit segment into an integer list index
      # (issues #127 and #2087).
      attr_path_select = ->(value : KrikriJinja::AnyValue, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue), context : KrikriJinja::Context, keep : Bool) do
        if args.empty? || args[0].raw.nil?
          plugin = keep ? "selectattr" : "rejectattr"
          raise_plugin_failure("filter", "ansible.builtin.#{plugin}",
            "Missing parameter for attribute name")
        end
        attr_arg = args[0]
        attr = attr_arg.raw.as?(String) || KrikriJinja.stringify(attr_arg)
        items = KrikriJinja.to_iterable(value)
        test_arg = args[1]? || kwargs["test"]?
        if test_arg
          if fname = test_arg.raw.as?(String)
            test = context.test(fname)
            raise KrikriJinja::TemplateError.new("No test named '#{fname}'.", 0) unless test
            rest = args.size > 2 ? args[2..] : [] of KrikriJinja::AnyValue
            items.select do |item|
              val = attr_path_lookup.call(item, attr, context)
              result = test.call(val, rest, kwargs, context)
              keep ? result : !result
            end
          else
            plugin = keep ? "selectattr" : "rejectattr"
            raise_select_test_load_error(test_arg, plugin)
          end
        else
          # No test name is Jinja2's bare truthiness check, and truthiness
          # CONSUMES the value: a strict marker trips there (real fails
          # `selectattr('status')` over entries without one) while a
          # lenient undefined simply answers false.
          items.select do |item|
            val = attr_path_lookup.call(item, attr, context)
            result = KrikriJinja.truthy?(val)
            keep ? result : !result
          end
        end
      end
      {"selectattr" => true, "rejectattr" => false}.each do |filter_name, keep|
        KrikriJinja.default_engine.register_filter(filter_name) do |value, args, kwargs, context|
          if shortcut = non_iterable_generator_result(filter_name, value)
            shortcut
          else
            KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new(attr_path_select.call(value, args, kwargs, context, keep)))
          end
        end
      end
      # select/reject need the same operand guard (see
      # non_iterable_generator_result); the engine builtins iterate eagerly.
      {"select", "reject"}.each do |filter_name|
        select_builtin = KrikriJinja.default_engine.filters[filter_name]
        KrikriJinja.default_engine.register_filter(filter_name) do |value, args, kwargs, context|
          if shortcut = non_iterable_generator_result(filter_name, value)
            shortcut
          else
            test_arg = args[0]? || kwargs["test"]?
            if test_arg && !test_arg.raw.is_a?(String)
              raise_select_test_load_error(test_arg, filter_name)
            end
            select_builtin.call(value, args, kwargs, context)
          end
        end
      end

      # sum(attribute=) resolves each item's attribute through Jinja2's
      # make_attrgetter and consumes it in the reduction, so a miss fails with
      # ansible-core's marker hint. The reduction itself is CPython's builtin
      # sum() from the start value: a LIST start concatenates, a STRING start
      # is refused by sum() itself, and a DICT start has no + at all (issues
      # #2772 and #2803).
      builtin_sum = KrikriJinja.default_engine.filters["sum"]
      KrikriJinja.register_default_filter("sum") do |value, args, kwargs, context|
        # Jinja's sync_do_sum(environment, iterable, attribute=None, start=0)
        # binds positionals left-to-right, so `sum('a')` sums the 'a' attribute
        # and `sum('a', 5)` starts at 5 (issue #3821).
        attr = kwargs["attribute"]? || args[0]?
        attr = nil if attr && attr.raw.nil?
        items = if attr
                  attr_s = attr.raw.is_a?(String) ? attr.raw.as(String) : KrikriJinja.stringify(attr)
                  KrikriJinja.to_iterable(value).map do |item|
                    found = attr_path_lookup.call(item, attr_s, context)
                    if (undefined = found.raw.as?(KrikriJinja::Undefined)) && (hint = undefined.hint)
                      raise KrikriJinja::TemplateError.new(hint, 0, kind: KrikriJinja::ErrorKind::Undefined)
                    end
                    found
                  end
                else
                  KrikriJinja.to_iterable(value)
                end
        reduction_kwargs = kwargs.reject { |key, _| key == "attribute" }
        start = reduction_kwargs["start"]? || args[1]?
        if start
          case start_raw = start.raw
          when String, KrikriJinja::Markup
            unless start_raw.is_a?(String) && Krikri.bigint_digits(start_raw)
              raise KrikriJinja::TemplateError.new(
                PluginFailure.message("filter", "ansible.builtin.sum",
                  "sum() can't sum strings [use ''.join(seq) instead]"), 0)
            end
          when Array
            result = start_raw.dup
            items.each do |item|
              if item_array = item.raw.as?(Array)
                result.concat(item_array)
              else
                raise KrikriJinja::TemplateError.new(
                  PluginFailure.message("filter", "ansible.builtin.sum",
                    "can only concatenate list (not \"#{sum_operand_type(item.raw)}\") to list"), 0)
              end
            end
            next KrikriJinja::AnyValue.new(result)
          when Hash
            if item = items.first?
              raise KrikriJinja::TemplateError.new(
                PluginFailure.message("filter", "ansible.builtin.sum",
                  "unsupported operand type(s) for +: " \
                  "'_AnsibleLazyTemplateDict' and '#{sum_operand_type(item.raw)}'"), 0)
            end
            next start
          end
        end
        # CPython's sum() adds item-by-item from the start itself, so with a
        # numeric (or absent) start the first non-numeric operand fails with
        # the plugin wrapper naming the controller's lazy container. The left
        # operand starts as the start's own type (a bool start fails as 'bool'
        # until an addition turns bool + numeric into int, issue #3882), and a
        # float seen before the failing item flips it to 'float' (issue
        # #3822). The engine's own sum would report the plain 'dict'/'list'
        # name with no wrapper, so the scan raises first; an Undefined item
        # is left for the engine to propagate as undefined.
        numeric_start = false
        left_type = "int"
        if start
          case start.raw
          when Float64
            numeric_start = true
            left_type = "float"
          when Bool
            numeric_start = true
            left_type = "bool"
          when Int64, KrikriJinja::BigIntValue
            numeric_start = true
          end
        else
          numeric_start = true
        end
        if numeric_start
          items.each do |item|
            case item_raw = item.raw
            when Float64
              left_type = "float"
            when Bool, Int64, KrikriJinja::BigIntValue
              left_type = "int" if left_type == "bool"
            when KrikriJinja::Undefined
              break
            else
              raise KrikriJinja::TemplateError.new(
                PluginFailure.message("filter", "ansible.builtin.sum",
                  "unsupported operand type(s) for +: '#{left_type}' and '#{sum_operand_type(item_raw)}'"), 0)
            end
          end
        end
        # The positional attribute was already resolved above, so it must not
        # reach the engine's own sum (it would re-bind args[0] as the attribute
        # and re-apply it to the mapped items); a positional start moves into
        # the kwargs instead.
        delegation_kwargs = reduction_kwargs
        if start && !reduction_kwargs.has_key?("start")
          delegation_kwargs = reduction_kwargs.dup
          delegation_kwargs["start"] = start
        end
        builtin_sum.call(KrikriJinja::AnyValue.new(items), [] of KrikriJinja::AnyValue,
          delegation_kwargs, context)
      end

      # Jinja2's do_join is `sep.join(map(str, value))`, so a non-iterable
      # operand raises Python's TypeError wrapped as the filter plugin's own
      # failure (issues #2771 and #2772). Iterables keep the engine's
      # implementation.
      builtin_join = KrikriJinja.default_engine.filters["join"]
      KrikriJinja.register_default_filter("join") do |value, args, kwargs, context|
        raise iterable_filter_failure("join", value) unless iterable_filter_operand?(value)
        builtin_join.call(value, args, kwargs, context)
      end

      # Ansible's reverse filter wraps the TypeError of a non-iterable operand
      # as "argument must be iterable: ..."; the engine's own builtin raises a
      # bare Crystal-classed error instead (issue #3042, live-verified vs
      # 2.21.6).
      builtin_reverse = KrikriJinja.default_engine.filters["reverse"]
      KrikriJinja.register_default_filter("reverse") do |value, args, kwargs, context|
        case value.raw
        when Array, KrikriJinja::GeneratorValue, String, KrikriJinja::Markup,
             KrikriJinja::TupleValue, Hash, KrikriJinja::Undefined
          builtin_reverse.call(value, args, kwargs, context)
        else
          raise KrikriJinja::TemplateError.new(
            "The filter plugin 'ansible.builtin.reverse' failed: " \
            "argument must be iterable: '#{KrikriJinja.type_label(value)}' object is not iterable", 0)
        end
      end

      # Jinja2's do_groupby (ansible.builtin.groupby is sync_do_groupby)
      # yields _GroupTuple namedtuples and resolves the attribute path through
      # Environment.getitem. krikri-jinja's builtin emitted plain lists and
      # looked attributes up literally (issue #2730).
      KrikriJinja.default_engine.register_filter("groupby") do |value, args, kwargs, context|
        if detail = FilterSignatures.error(FilterSignatures::GROUPBY, args.size, kwargs.keys)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.groupby", detail), 0)
        end
        attribute = args[0]? || kwargs["attribute"]?
        unless attribute
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.groupby",
              "sync_do_groupby() missing 1 required positional argument: 'attribute'"), 0)
        end
        # Jinja's make_attrgetter keeps an INTEGER attribute as an integer
        # path segment (Environment.getitem, not a string key lookup), so
        # groupby(0) indexes into each item instead of looking for a "0"
        # key (live-verified vs 2.21.6, issue #2805).
        integer_attr = attribute.raw.as?(Int64)
        attr = attribute.raw.is_a?(String) ? attribute.raw.as(String) : KrikriJinja.stringify(attribute)
        # real's signature takes `default`, but ansible-core 2.21.6 never lets
        # it rescue a missing attribute: the lazy marker the lookup returns is
        # not a jinja2 Undefined instance, so make_attrgetter's default check
        # misses it and consuming the marker fails the task (live-verified,
        # both the positional and keyword forms raise "object of type 'dict'
        # has no attribute 'n'").
        case_sensitive = sort_flag(args[2]?, kwargs["case_sensitive"]?)
        # A missing segment is Ansible's lazy STRICT marker: real fails the
        # task when the key is consumed, whatever the render context's own
        # undefined strictness (live-verified: "object of type 'dict' has no
        # attribute 'n'").
        groupby_attr = ->(item : KrikriJinja::AnyValue) do
          found = if (index = integer_attr) && item.raw.is_a?(Hash)
                    # A dict handed to the filter is ansible's lazy container,
                    # and its integer lookup missing is Jinja's getitem
                    # fallback: the marker's "has no attribute" hint is only
                    # built for a TRUTHY index, so the falsy 0 names the
                    # CONTAINER's internal class with "has no element 0"
                    # while a truthy index keeps the attribute wording
                    # (live-verified vs 2.21.6, issues #2805 and #3824).
                    hint = if index.zero?
                             Krikri::AttributeMissWording.integer_index_miss_element_wording("dict")
                           else
                             Krikri::AttributeMissWording.attribute_miss_repr_wording("dict", index.to_s)
                           end
                    context.undefined_named(index.to_s, hint)
                  elsif integer_attr.nil? && !attribute.raw.is_a?(String)
                    # A non-string attribute (a list, say) is ONE getitem
                    # segment whose own repr goes into the miss hint unquoted:
                    # `groupby(['a','b'])` on a dict fails "object of type
                    # 'dict' has no attribute ['a', 'b']" in real, never with
                    # a second quote pair around the list (issue #2872).
                    found_item = item.raw.as?(Hash).try { |hash| KrikriJinja.dict_lookup(hash, attribute) }
                    found_item || context.undefined_named(
                      attr, "'#{KrikriJinja.type_label(item)} object' has no attribute #{attr}")
                  else
                    attr_path_lookup.call(item, attr, context)
                  end
          if (undefined = found.raw).is_a?(KrikriJinja::Undefined) && !undefined.strict?
            strict = KrikriJinja::StrictUndefined.new(undefined.name, chainable: true)
            strict.hint = undefined.hint
            KrikriJinja::AnyValue.new(strict)
          else
            found
          end
        end
        # ansible wraps the exceptions do_groupby's own body raises as "The
        # filter plugin 'ansible.builtin.groupby' failed: ..." (its
        # invocation wrapper does); only a missing attribute - an undefined
        # MARKER - escapes unwrapped (live-verified vs 2.21.6, issue
        # #2730). Iteration is where Python's own TypeError surfaces.
        raw_items = value.raw
        unless iterable_filter_operand?(value)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.groupby",
              "'#{py_raw_type_name(raw_items)}' object is not iterable"), 0)
        end
        items = KrikriJinja.to_iterable(value)
        keys = items.map { |item| groupby_attr.call(item) }
        group_keys = keys.map do |key|
          if !case_sensitive && (text = key.raw.as?(String))
            KrikriJinja::AnyValue.new(text.downcase)
          else
            key
          end
        end
        # Python's sorted() probes items[1] < items[0] first, the comparison
        # whose operand types its TypeError names.
        sort_key_comparison(group_keys[1], group_keys[0], "ansible.builtin.groupby") if group_keys.size >= 2
        decorated = items.map_with_index { |item, index| {group_keys[index], item, index} }
        decorated.sort! do |left, right|
          comparison = sort_key_comparison(left[0], right[0], "ansible.builtin.groupby")
          comparison == 0 ? left[2] <=> right[2] : comparison
        end
        grouped_keys = [] of KrikriJinja::AnyValue
        groups = [] of Array(KrikriJinja::AnyValue)
        decorated.each do |key, item, _index|
          if (last = grouped_keys.last?) && KrikriJinja.values_equal(last, key)
            groups.last << item
          else
            grouped_keys << key
            groups << [item]
          end
        end
        grouped = groups.map_with_index do |members, index|
          # The case-insensitive key is lowercase only for COMPARISON; the
          # reported grouper keeps the case of the group's first member.
          reported = case_sensitive ? grouped_keys[index] : groupby_attr.call(members[0])
          KrikriJinja::AnyValue.new(GroupTupleValue.new([reported, KrikriJinja::AnyValue.new(members)]))
        end
        KrikriJinja::AnyValue.new(grouped)
      end

      KrikriJinja.default_engine.register_filter("bool") do |value, _args, _kwargs, _ctx|
        KrikriJinja::AnyValue.new(ansible_bool_value(value))
      end

      # ansible validates default()'s `boolean` flag as a real bool before
      # anything else; override_default_filter adds that check while the
      # engine builtin keeps the undefined/falsy semantics (issue #2487).
      override_default_filter("default")
      override_default_filter("d")

      # ternary is a PASS-THROUGH filter: arguments arrive as Python objects
      # and one is returned verbatim, so a strict Undefined flows through
      # UNCONSUMED and only raises if selected. Registered natively so the
      # AnyValue arguments pass through untouched; only the condition is
      # consumed, like real's bool(value) (issue #2771).
      KrikriJinja.register_default_filter("ternary") do |value, args, kwargs, _ctx|
        # CPython's own signature check, with the argument names and the
        # plugin wrapper real prints: a filter that never ran is still a
        # filter PLUGIN that failed, so the task-arg chain and a .j2 template
        # alike report "The filter plugin 'ansible.builtin.ternary' failed:
        # ternary() missing 1 required positional argument: 'false_val'"
        # (issue #2771, live-verified vs 2.21.6).
        if detail = FilterSignatures.error(FilterSignatures::TERNARY, args.size, kwargs.keys)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.ternary", detail), 0)
        end
        # A false else-less inline conditional is an undefined condition that
        # acts like JSON null: the none_val branch wins when one was given.
        # Any other undefined condition raises its missing name, matching
        # real's bool(undefined) inside the filter.
        if (undefined = value.raw.as?(KrikriJinja::Undefined)) &&
           !undefined.is_a?(KrikriJinja::CondExprUndefined)
          next value
        end
        lenient_undefined = value.raw.is_a?(KrikriJinja::CondExprUndefined)
        true_val = args[0]? || kwargs["true_val"]? || KrikriJinja::AnyValue.new(nil)
        false_val = args[1]? || kwargs["false_val"]? || KrikriJinja::AnyValue.new(nil)
        none_arg = args[2]? || kwargs["none_val"]?
        next none_arg if (value.raw.nil? || lenient_undefined) && none_arg && !none_arg.raw.nil?
        KrikriJinja.truthy?(value) ? true_val : false_val
      end

      # Ansible's own `comment` filter: renders a shell/config comment block
      # into the rendered output, per the chosen style (os_hardening's
      # `{{ ansible_managed | comment }}` headers are the common case).
      KrikriJinjaFilters.register_json_filter("comment") do |value, args, kwargs|
        # Real's `comment(text, style='plain', **kw)` binds at most two
        # positional arguments, so CPython rejects a third with a TypeError
        # before the body runs (issue #3816).
        if args.size > 1
          raise_plugin_failure("filter", "ansible.builtin.comment",
            "comment() takes from 1 to 2 positional arguments but #{args.size + 1} were given")
        end
        args_first = args[0]? || kwargs["style"]? || JSON::Any.new("plain")
        # real's `style not in comment_styles` hashes the operand first, so a
        # lazy list/dict raises TypeError before the style check.
        if args_first.raw.is_a?(Array) || args_first.raw.is_a?(Hash)
          raise_plugin_failure("filter", "ansible.builtin.comment",
            "unhashable type: '#{lazy_container_simple_name(args_first)}'")
        end
        style = args_first.as_s?
        unless style && {"plain", "erlang", "c", "cblock", "xml"}.includes?(style)
          detail = "Invalid style #{ResultDisplay.python_repr(args_first)}."
          offending = args_first.raw.nil? ? nil : ResultDisplay.shorten_event_source(python_str_value(args_first))
          raise_plugin_failure("filter", "ansible.builtin.comment", detail,
            offending: offending, help_text: "Available styles: plain, erlang, c, cblock, xml")
        end
        beginning_default, decoration_default, ending_default = case style
                                                                when "erlang" then {"", "% ", ""}
                                                                when "c"      then {"", "// ", ""}
                                                                when "cblock" then {"/*", " * ", " */"}
                                                                when "xml"    then {"<!--", " - ", "-->"}
                                                                else               {"", "# ", ""}
                                                                end
        decoration = kwargs["decoration"]?.try { |arg| arg.as_s? || py_str(arg) } || decoration_default
        prepostfix = kwargs["decoration"]?.try { |arg| arg.as_s? || py_str(arg) } || decoration_default
        newline = kwargs["newline"]?.try { |arg| arg.as_s? || py_str(arg) } || "\n"
        beginning = kwargs["beginning"]?.try { |arg| arg.as_s? || py_str(arg) } || beginning_default
        ending = kwargs["end"]?.try { |arg| arg.as_s? || py_str(arg) } || ending_default
        prefix = kwargs["prefix"]?.try { |arg| arg.as_s? || py_str(arg) } || prepostfix.rstrip
        postfix = kwargs["postfix"]?.try { |arg| arg.as_s? || py_str(arg) } || prepostfix.rstrip
        # Real evaluates the counts in source order -- int(prefix_count)
        # inside `if p['prefix']:`, then text.replace, then
        # range(postfix_count) -- so a falsy prefix skips prefix_count's
        # conversion entirely and a container operand fails after the
        # prefix count but before the postfix one (issue #3815).
        prefix_raw = kwargs["prefix"]? || JSON::Any.new(prepostfix.rstrip)
        prefix_count = comment_prefix_count(prefix_raw, kwargs["prefix_count"]?)
        # Real's comment calls str.replace on its operand, so a container
        # fails with the operand's own class rather than being stringified
        # into this engine's internals (issue #2870). A wide int travels as
        # a BIGINT_SENTINEL_PREFIX string but is still a Python int, which
        # real reports the same way (issue #3041).
        text = if (raw = value.raw.as?(String)) && !Krikri.bigint_digits(raw)
                 raw
               else
                 raise KrikriJinja::TemplateError.new(
                   PluginFailure.message("filter", "ansible.builtin.comment",
                     "'#{lazy_container_simple_name(value)}' object has no attribute 'replace'"), 0)
               end
        postfix_count = comment_postfix_count(kwargs["postfix_count"]?)

        str_beginning = beginning.empty? ? "" : "#{beginning}#{newline}"
        str_prefix = if prefix.empty?
                       ""
                     elsif prefix != newline
                       ("#{prefix}#{newline}") * prefix_count
                     else
                       newline * prefix_count
                     end
        replaced = text.gsub(newline, "#{newline}#{decoration}")
        str_text = "#{decoration}#{replaced}".gsub("#{decoration}#{newline}", "#{decoration.rstrip}#{newline}")
        postfix_parts = [""]
        postfix_count.times { postfix_parts << postfix }
        str_postfix = postfix_parts.join(newline)
        str_end = ending.empty? ? "" : "#{newline}#{ending}"
        JSON::Any.new("#{str_beginning}#{str_prefix}#{str_text}#{str_postfix}#{str_end}")
      end

      # xmlattr is Jinja2's do_xmlattr (ansible.builtin.xmlattr): every value
      # that is neither None nor undefined becomes ` key="escaped"`, joined
      # by spaces and prefixed with one space unless autospace is false.
      # Registered natively because the engine's own builtin leaked AnyValue
      # reprs as the attribute values (issue #2871).
      KrikriJinja.register_default_filter("xmlattr") do |value, args, kwargs, _ctx|
        autospace_arg = args[0]? || kwargs["autospace"]?
        autospace = autospace_arg.nil? ? true : KrikriJinja.truthy?(autospace_arg)
        pairs = value.raw.as?(Hash) || raise KrikriJinja::TemplateError.new(
          PluginFailure.message("filter", "ansible.builtin.xmlattr",
            "'#{py_raw_type_name(value.raw)}' object has no attribute 'items'"), 0)
        items = [] of String
        pairs.each do |raw_key, item|
          next if item.raw.nil? || item.raw.is_a?(KrikriJinja::Undefined)
          key = KrikriJinja.stringify(KrikriJinja.decode_key(raw_key))
          if key.matches?(/[\s\/>=]/)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.xmlattr",
                "Invalid character in attribute name: #{KrikriJinja.py_repr_string(key)}"), 0)
          end
          items << "#{KrikriJinja.escape_html(key)}=\"#{KrikriJinja.escape_html(KrikriJinja.stringify(item))}\""
        end
        rendered = items.join(" ")
        rendered = " #{rendered}" if autospace && !rendered.empty?
        KrikriJinja::AnyValue.new(rendered)
      end

      # Real to_nice_json(a, indent=4, sort_keys=True, **kwargs) pops
      # separators and forwards the rest to to_json, so ensure_ascii,
      # string indents and to_json's own profile/vault_to_text/
      # preprocess_unsafe parameters are honored and an unknown keyword
      # fails inside JSONEncoder.__init__ (live-verified vs 2.21.6, issues
      # #3664, #3881).
      KrikriJinja.register_default_filter("to_nice_json") do |value, args, kwargs, _ctx|
        options = parse_to_nice_json_options(args, kwargs)
        native = json_serialization_value(value, "ansible.builtin.to_nice_json")
        unless options[:allow_nan]
          if nan = nonfinite_float_in_json(native)
            to_nice_json_error("Out of range float values are not JSON compliant: #{Krikri::PyDump.py_float_str(nan)}")
          end
        end
        KrikriJinja::AnyValue.new(Krikri::PyDump.json(native, options[:indent], options[:sort_keys],
          options[:ensure_ascii], unescape_user: true))
      end

      # lower/upper/trim/replace are krikri-jinja builtins; re-register them
      # with a strict-undefined pass-through: Ansible passes an undefined
      # value through string filters unconsumed (a discarded ternary branch
      # never fails; the error only surfaces if the value is rendered), while
      # register_default_json_filter's own to_json_any conversion would raise
      # on the spot. A `default` further down the same chain still consumes
      # the passing undefined.
      {
        "lower" => KrikriJinja::BUILTIN_FILTERS["lower"],
        "upper" => KrikriJinja::BUILTIN_FILTERS["upper"],
        "trim"  => KrikriJinja::BUILTIN_FILTERS["trim"],
      }.each do |name, original|
        KrikriJinja.default_engine.register_filter(name) do |value, args, kwargs, context|
          raw = value.raw
          next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
          original.call(value, args, kwargs, context)
        end
      end

      # jinja2's do_replace needs both `old` and `new`; the shard's builtin
      # defaults a missing new to "", while real raises Python's own TypeError
      # (issue #2732). The strict-undefined pass-through above still applies.
      replace_builtin = KrikriJinja::BUILTIN_FILTERS["replace"]
      KrikriJinja.default_engine.register_filter("replace") do |value, args, kwargs, context|
        raw = value.raw
        next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
        missing = if args[0]?.nil? && kwargs["old"]?.nil?
                    "old"
                  elsif args[1]?.nil? && kwargs["new"]?.nil?
                    "new"
                  end
        if missing
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.replace",
              "do_replace() missing 1 required positional argument: '#{missing}'"), 0)
        end
        replace_builtin.call(value, args, kwargs, context)
      end

      # String/collection shaping filters whose JSON-level implementations
      # live in FilterCore.
      #
      # These filters read their operand through Python's str() (to_text /
      # to_bytes with nonstring='simplerepr'), so a bool has to arrive as
      # "True"/"False" and None as "None" - JSON's "true"/"false"/"" hashes
      # to a different digest and encodes to different base64 (issue #2745).
      #
      # Ansible passes an undefined value through these string filters
      # unconsumed, so the strict-undefined error only surfaces if the value
      # is rendered or consumed by a later `default`; the guard sits at the
      # AnyValue level because to_json_any raises for a strict Undefined.
      {
        "urldecode" => ->(s : String) { VariableSubstitutor::FilterCore.urldecode(s) },
        "md5"       => ->(s : String) { VariableSubstitutor::FilterCore.md5(s) },
        "sha1"      => ->(s : String) { VariableSubstitutor::FilterCore.sha1(s) },
      }.each do |name, handler|
        if name == "md5"
          KrikriJinja.register_default_filter(name) do |value, _args, _kwargs, _ctx|
            raw = value.raw
            next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
            KrikriJinja::AnyValue.new(handler.call(py_str(KrikriJinja.to_json_any(value))))
          end
        else
          KrikriJinjaFilters.register_json_filter(name) do |value, _args, _kwargs|
            JSON::Any.new(handler.call(py_str(value)))
          end
        end
      end

      # Path filters validate their operand like os.fspath: None/int raise
      # the filter plugin failure instead of being stringified into "None"
      # or "5". Strict undefined values still propagate unconsumed, as with
      # the other string filters.
      {
        "normpath"     => ->(s : String) { VariableSubstitutor::FilterCore.normpath(s) },
        "basename"     => ->(s : String) { VariableSubstitutor::FilterCore.basename(s) },
        "dirname"      => ->(s : String) { VariableSubstitutor::FilterCore.dirname(s) },
        "win_basename" => ->(s : String) { VariableSubstitutor::FilterCore.win_basename(s) },
        "win_dirname"  => ->(s : String) { VariableSubstitutor::FilterCore.win_dirname(s) },
        "expanduser"   => ->(s : String) { VariableSubstitutor::FilterCore.expanduser(s) },
        "expandvars"   => ->(s : String) { VariableSubstitutor::FilterCore.expandvars(s) },
        "realpath"     => ->(s : String) { VariableSubstitutor::FilterCore.realpath(s) },
      }.each do |name, handler|
        KrikriJinja.register_default_filter(name) do |value, _args, _kwargs, _ctx|
          raw = value.raw
          next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
          input = path_filter_string(value, name, normpath: name == "normpath", realpath: name == "realpath")
          KrikriJinja::AnyValue.new(handler.call(input))
        end
      end

      # quote(None) maps None to "" before shlex.quote, so it yields "''"
      # rather than quoting the text "None".
      KrikriJinja.register_default_filter("quote") do |value, _args, _kwargs, _ctx|
        raw = value.raw
        next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
        text = raw.nil? ? "" : py_str(KrikriJinja.to_json_any(value))
        KrikriJinja::AnyValue.new(Process.quote(text))
      end

      # b64encode/b64decode forward Ansible's encoding and urlsafe options to
      # FilterCore instead of dropping them through the generic String map.
      KrikriJinja.register_default_filter("b64encode") do |value, args, kwargs, _ctx|
        raw = value.raw
        next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
        encoding = (args[0]? || kwargs["encoding"]?).try { |arg| KrikriJinja.to_json_any(arg).as_s? } || "utf-8"
        urlsafe = (urlsafe_arg = args[1]? || kwargs["urlsafe"]?) ? KrikriJinja.truthy?(urlsafe_arg) : false
        begin
          KrikriJinja::AnyValue.new(
            VariableSubstitutor::FilterCore.b64encode(py_str(KrikriJinja.to_json_any(value)), urlsafe, encoding))
        rescue ex : KrikriJinja::TemplateError
          raise ex
        rescue ex
          raise_plugin_failure("filter", "ansible.builtin.b64encode", ex.message || "")
        end
      end

      # filesizeformat/dictsort/round are Jinja2 builtins for their natural
      # operand type only; each is wrapped so a string filesizeformat or a
      # wrong-type dictsort/round gets real's value or plugin error instead of
      # the hand-rolled fallback's "No filter named 'X'" (issue #2869).
      # filesizeformat accepts a float-convertible string (Jinja's
      # `float(value)`); dictsort/round keep the builtin for valid operands.
      filesizeformat_builtin = KrikriJinja::BUILTIN_FILTERS["filesizeformat"]
      KrikriJinja.register_default_filter("filesizeformat") do |value, args, kwargs, context|
        if (text = value.raw.as?(String))
          bytes = filesizeformat_float(text) || raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.filesizeformat",
              "could not convert string to float: #{KrikriJinja.py_repr_string(text)}"), 0)
          binary = (kwargs["binary"]? || args[0]?).try { |flag| KrikriJinja.truthy?(flag) } || false
          KrikriJinja::AnyValue.new(filesizeformat_text(bytes, binary))
        else
          filesizeformat_builtin.call(value, args, kwargs, context)
        end
      end

      urlencode_builtin = KrikriJinja::BUILTIN_FILTERS["urlencode"]
      KrikriJinja.register_default_filter("urlencode") do |value, args, kwargs, context|
        begin
          urlencode_builtin.call(value, args, kwargs, context)
        rescue ex : KrikriJinja::TemplateError
          message = ex.raw_message
          raise ex if message.starts_with?("The filter plugin '")
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.urlencode", message), 0, kind: ex.kind)
        end
      end

      dictsort_builtin = KrikriJinja::BUILTIN_FILTERS["dictsort"]
      KrikriJinja.register_default_filter("dictsort") do |value, args, kwargs, context|
        unless value.raw.is_a?(Hash)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.dictsort",
              "'#{sum_operand_type(value.raw)}' object has no attribute 'items'"), 0)
        end
        dictsort_builtin.call(value, args, kwargs, context)
      end

      # abs accepts only numbers (and bools, which Python treats as ints):
      # a str/list/dict/None operand fails with Python's TypeError wording
      # instead of the engine's generic message (and the hand-rolled
      # chain's old `numeric(...) || 0.0` silently answered 0.0).
      KrikriJinja.register_default_filter("abs") do |value, _args, _kwargs, _ctx|
        case raw = value.raw
        when KrikriJinja::Undefined
          value
        when Int64
          KrikriJinja::AnyValue.new(raw.abs)
        when KrikriJinja::BigIntValue
          KrikriJinja::AnyValue.new(raw.absolute)
        when Float64
          KrikriJinja::AnyValue.new(raw.abs)
        when Bool
          KrikriJinja::AnyValue.new(raw ? 1i64 : 0i64)
        else
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.abs",
              "bad operand type for abs(): '#{sum_operand_type(raw)}'"), 0)
        end
      end

      round_builtin = KrikriJinja::BUILTIN_FILTERS["round"]
      KrikriJinja.register_default_filter("round") do |value, args, kwargs, context|
        method = (args[1]? || kwargs["method"]?).try { |arg| KrikriJinja.stringify(arg) } || "common"
        unless {"common", "ceil", "floor"}.includes?(method)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.round",
              "method must be common, ceil or floor"), 0)
        end
        if value.raw.is_a?(String)
          # common goes through Python's round(), which words a str operand
          # differently from math.floor/ceil's "must be real number" check.
          detail = method == "common" ? "type str doesn't define __round__ method" : "must be real number, not str"
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.round", detail), 0)
        end
        round_builtin.call(value, args, kwargs, context)
      end

      # checksum's second parameter is a CALLABLE (secure_hash_s' hash_func,
      # default sha1), so `'hello' | checksum('sha256')` fails with Python's
      # "'str' object is not callable" (issue #2732). Every extra argument is
      # non-callable in template space.
      KrikriJinjaFilters.register_json_filter("checksum") do |value, args, kwargs|
        unless args.empty? && kwargs.empty?
          offending = args[0]? || kwargs.values.first?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.checksum",
              "'#{lazy_container_simple_name(offending || JSON::Any.new(nil))}' object is not callable"), 0)
        end
        JSON::Any.new(VariableSubstitutor::FilterCore.checksum(py_str(value)))
      end

      # ntpath.splitdrive returns a 2-tuple, which the String handler map
      # cannot express (issue #2769).
      KrikriJinjaFilters.register_json_filter("win_splitdrive") do |value, _args, _kwargs|
        drive, tail = VariableSubstitutor::FilterCore.win_splitdrive(py_str(value))
        JSON::Any.new([JSON::Any.new(drive), JSON::Any.new(tail)])
      end

      # b64decode's binascii failures are the whole plugin stanza real
      # prints, including the discarded-character success path that no
      # other filter's String handler needs to name.
      KrikriJinjaFilters.register_json_filter("b64decode") do |value, args, kwargs|
        encoding = (args[0]? || kwargs["encoding"]?).try(&.as_s?) || "utf-8"
        urlsafe = (urlsafe_arg = args[1]? || kwargs["urlsafe"]?) ? py_truthy(urlsafe_arg) : false
        begin
          JSON::Any.new(VariableSubstitutor::FilterCore.b64decode(py_str(value), urlsafe, encoding))
        rescue ex
          raise_plugin_failure("filter", "ansible.builtin.b64decode", ex.message || "")
        end
      end

      # to_uuid's namespace: positional or keyword (`to_uuid(x, ns)` /
      # `to_uuid(x, namespace=ns)` - real filter_plugin's plain second
      # parameter). Registered natively so the namespace's AnyValue keeps
      # its ansible_tagged provenance: real names _AnsibleTaggedInt/Float
      # for a variable-sourced scalar, but a literal keeps the plain name.
      KrikriJinja.register_default_filter("to_uuid") do |value, args, kwargs, _ctx|
        namespace_arg = kwargs["namespace"]? || args[0]?
        namespace = namespace_arg ? jsonify_deferred(namespace_arg) : JSON::Any.new(VariableSubstitutor::FilterCore::ANSIBLE_UUID_NAMESPACE)
        tagged = namespace_arg.try(&.ansible_tagged?) || false
        begin
          result = VariableSubstitutor::FilterCore.to_uuid(py_str(jsonify_deferred(value)), namespace, tagged)
          KrikriJinja::AnyValue.new(result)
        rescue ex : KrikriJinja::TemplateError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::UndefinedVariableError | Krikri::LookupPluginError | Krikri::PythonLookupRunner::LookupError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | Krikri::VariableSubstitutor::UnknownTestError | Krikri::VariableSubstitutor::TemplateSyntaxError
          raise ex
        rescue ex
          detail = ex.message || "filter failed"
          # ansible catches uuid.UUID's ValueError/AttributeError and raises
          # AnsibleFilterError from inside that except block, so Display
          # chains the Invalid value namespace detail as its own stanza.
          raise_plugin_failure("filter", "ansible.builtin.to_uuid", detail,
            chained: true) if detail.starts_with?("Invalid value '")
          raise_wrapped_filter_error("to_uuid", ex)
        end
      end

      # human_readable(isbits=False, unit=None) and
      # human_to_bytes(default_unit=None, isbits=False) are ports of
      # ansible-core's formatters (issue #2725): a string/None size is
      # bytes_to_human's own TypeError, a unit's first letter selects the
      # 1024 power, and human_to_bytes returns a real int.
      KrikriJinjaFilters.register_json_filter("human_readable") do |value, args, kwargs|
        isbits = py_truthy(args[0]? || kwargs["isbits"]? || JSON::Any.new(false))
        unit = (args[1]? || kwargs["unit"]?).try(&.as_s?)
        size = human_readable_size(value)
        JSON::Any.new(VariableSubstitutor::FilterCore.format_human_readable(size, isbits, unit))
      end

      KrikriJinjaFilters.register_json_filter("human_to_bytes") do |value, args, kwargs|
        default_unit = (args[0]? || kwargs["default_unit"]?).try(&.as_s?)
        isbits = py_truthy(args[1]? || kwargs["isbits"]? || JSON::Any.new(false))
        begin
          VariableSubstitutor::FilterCore.human_to_bytes(py_str(value), default_unit, isbits)
        rescue ex : ArgumentError
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.human_to_bytes",
              "human_to_bytes() can't interpret the input: #{ex.message}"), 0)
        end
      end

      KrikriJinjaFilters.register_json_filter("commonpath") do |value, _args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.commonpath(value))
      end

      # os.path.splitext returns a Python TUPLE: real reports it as 'tuple'
      # through type_debug and prints "('root', '.ext')" from `| string`,
      # where a JSON-level registration could only ever hand back a list
      # (live-verified vs 2.21.6, issue #2874).
      KrikriJinja.register_default_filter("splitext") do |value, _args, _kwargs, _context|
        root, ext = VariableSubstitutor::FilterCore.splitext(KrikriJinja.to_json_any(value).to_s)
        KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new([
          KrikriJinja::AnyValue.new(root),
          KrikriJinja::AnyValue.new(ext),
        ]))
      end

      # Native rather than JSON-level because a JSON filter cannot see a
      # strict undefined: conversion would finalize it before the body runs.
      # A .j2 `{{ x | mandatory }}` fails with "The filter plugin
      # 'ansible.builtin.mandatory' failed: Mandatory variable 'x' not
      # defined." as both task error and cause (issues #2226 and #132); a
      # defined null passes through and renders empty. Only a strict undefined
      # fails - lenient re-templating paths rely on unresolvable values
      # staying unresolvable.
      KrikriJinja.register_default_filter("mandatory") do |value, args, kwargs, _ctx|
        if detail = FilterSignatures.error(FilterSignatures::MANDATORY, args.size, kwargs.keys)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.mandatory", detail), 0)
        end
        if (undefined = value.raw.as?(KrikriJinja::Undefined)) && undefined.strict?
          detail = mandatory_message(undefined, args[0]? || kwargs["msg"]?)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.mandatory", detail),
            0, kind: KrikriJinja::ErrorKind::Undefined
          )
        end
        value
      end

      # Native, not JSON-level: type_debug exists to name the value's own
      # type, and the JSON conversion a json filter runs would erase it
      # (Markup -> str, tuple -> list) and fail outright on a strict
      # undefined where real answers "UndefinedMarker" (issue #2874).
      KrikriJinja.register_default_filter("type_debug") do |value, _args, _kwargs, _context|
        KrikriJinja::AnyValue.new(type_debug_name(value.raw))
      end

      # Set filters keep element types and first-seen order (Ansible's own
      # unique-preserving implementations), shared with FilterEngine.
      # Operands go through FilterCore.to_set_items: Python's set() over a
      # dict iterates its keys, so Ansible treats a dict operand as its
      # key list rather than an empty list. Registered natively so
      # AnyValue's ansible_tagged provenance survives jsonification: real
      # names _AnsibleTaggedInt/_AnsibleTaggedFloat/_AnsibleTaggedStr in a
      # variable-sourced TypeError while literals stay plain (issue #3895).
      {"union", "intersect", "difference", "symmetric_difference"}.each do |filter_name|
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, _ctx|
          begin
            other, other_tagged = set_filter_other(filter_name, args, kwargs)
            left_value = jsonify_deferred(value)
            left_tagged = value.ansible_tagged?
            left, right = if filter_name == "union"
                            VariableSubstitutor::FilterCore.union_operand_items(
                              left_value, other, left_tagged, other_tagged)
                          else
                            {
                              VariableSubstitutor::FilterCore.set_operand_items(
                                left_value, true, left_tagged),
                              VariableSubstitutor::FilterCore.set_operand_items(
                                other, false, other_tagged),
                            }
                          end
            result = case filter_name
                     when "union"      then VariableSubstitutor::FilterCore.union(left, right)
                     when "intersect"  then VariableSubstitutor::FilterCore.intersect(left, right)
                     when "difference" then VariableSubstitutor::FilterCore.difference(left, right)
                     else                   VariableSubstitutor::FilterCore.symmetric_difference(left, right)
                     end
            KrikriJinja.from_json_any(JSON::Any.new(result))
          rescue ex : KrikriJinja::TemplateError | Krikri::FilterPluginError
            raise ex
          rescue ex : VariableSubstitutor::FilterCore::SetOperandError
            raise_plugin_failure("filter", "ansible.builtin.#{filter_name}",
              ex.message || "filter failed", chained: ex.chained?)
          rescue ex
            raise_plugin_failure("filter", "ansible.builtin.#{filter_name}", ex.message || "filter failed")
          end
        end
      end

      # path_join takes a list of components; an absolute one resets. Native
      # because ansible hands a TUPLE operand straight to os.path.join: a
      # strict undefined inside one crosses unconsumed and fails with the
      # TypeError in the plugin wrapper (issue #1853). A LIST literal keeps
      # the JSON-path behavior because real consumes its elements before the
      # filter runs.
      KrikriJinja.register_default_filter("path_join") do |value, args, _kwargs, _ctx|
        # 2.21's path_join(paths) takes only the piped value; the removed
        # variadic form is Python's own arity TypeError (issue #2867).
        unless args.empty?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.path_join",
              "path_join() takes 1 positional argument but #{1 + args.size} were given"), 0)
        end
        if (tuple = value.raw.as?(KrikriJinja::TupleValue)) &&
           tuple.items.any? { |part| part.raw.as?(KrikriJinja::Undefined).try(&.strict?) }
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.path_join",
              "expected str, bytes or os.PathLike object, not UndefinedMarker"),
            0, kind: KrikriJinja::ErrorKind::Undefined
          )
        end
        json = KrikriJinja.to_json_any(value)
        parts = json.as_a?.try(&.map { |part| py_str(part) }) || [py_str(json)]
        KrikriJinja.from_json_any(JSON::Any.new(VariableSubstitutor::FilterCore.path_join(parts)))
      end

      # Python's str.split(sep, maxsplit) (issue #2724): the separator is
      # literal (no whitespace collapsing) and maxsplit keeps the
      # remainder; an empty separator is a ValueError and a non-string
      # operand is str.split's descriptor TypeError.
      KrikriJinjaFilters.register_json_filter("split") do |value, args, kwargs|
        separator_arg = args[0]? || kwargs["sep"]?
        separator = if separator_arg.nil? || separator_arg.raw.nil?
                      nil
                    elsif (text = separator_arg.as_s?) && !Krikri.bigint_digits(text)
                      text
                    else
                      raise_split_error("must be str or None, not #{split_separator_name(separator_arg)}")
                    end
        maxsplit = split_maxsplit(args[1]? || kwargs["maxsplit"]?)
        text = if (raw_text = value.as_s?) && !Krikri.bigint_digits(raw_text)
                 raw_text
               else
                 raise_split_error(
                   "descriptor 'split' for 'str' objects doesn't apply to a '#{split_operand_type(value)}' object")
               end
        begin
          JSON::Any.new(any_list(VariableSubstitutor::FilterCore.split_string(text, separator, maxsplit)))
        rescue ex : ArgumentError
          raise_split_error(ex.message || "empty separator")
        end
      end

      # The remaining Ansible filters keep Krikri's own JSON-level
      # implementations (FilterEngine) as the single source of truth, reached
      # through the host context's variable scope so a registered filter and
      # a hand-rolled one can never drift apart.
      %w(
        fileglob flatten
        regex_replace regex_search regex_findall regex_escape
        vault unvault splitlines
        password_hash to_json
      ).each do |filter_name|
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          host = ctx.host_context
          vars = host.is_a?(Krikri::JinjaHostContext) ? host.vars : {} of String => JSON::Any
          # ansible's to_json wraps the serializer's rejection in its own
          # filter-plugin wording, not the generic "not JSON compatible"
          # wording every other JSON-level filter failure keeps (issue
          # #2806, live-verified vs 2.21.6).
          if filter_name == "to_json" && (method = value.raw.as?(KrikriJinja::BoundMethod))
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.to_json", MethodJsonError.new(method).raw_message), 0)
          end
          if filter_name == "to_json" && value.raw.is_a?(KrikriJinja::CondExprUndefined)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.to_json",
                "Object of type 'Undefined' is not JSON serializable by the 'tagless' profile."), 0)
          end
          json_value = if filter_name == "to_json"
                         json_serialization_value(value, "ansible.builtin.to_json")
                       else
                         KrikriJinja.to_json_any(value)
                       end
          json_args = args.map { |arg| KrikriJinja.to_json_any(arg) }
          json_kwargs = kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
          parts = json_args.map(&.to_json)
          json_kwargs.each { |key, arg| parts << "#{key}=#{arg.to_json}" }
          result = VariableSubstitutor::FilterEngine.new(vars)
            .apply(json_value, "#{filter_name}(#{parts.join(", ")})")
          KrikriJinja.from_json_any(result)
        end
      end

      # hash/strftime reach the same JSON-level implementations, but their
      # own builtin exception is what real reports for a filter that RAN and
      # raised, never the action plugin's "Failed to render template"
      # wording: the wrapper (and, once PluginFailure.chained_cause? says so,
      # its Python cause) is the crash shape a .j2 render prints (issue
      # #2771, live-verified vs 2.21.6).
      %w(hash strftime).each do |filter_name|
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          host = ctx.host_context
          vars = host.is_a?(Krikri::JinjaHostContext) ? host.vars : {} of String => JSON::Any
          json_value = KrikriJinja.to_json_any(value)
          json_args = args.map { |arg| KrikriJinja.to_json_any(arg) }
          json_kwargs = kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
          parts = json_args.map(&.to_json)
          json_kwargs.each { |key, arg| parts << "#{key}=#{arg.to_json}" }
          begin
            result = VariableSubstitutor::FilterEngine.new(vars)
              .apply(json_value, "#{filter_name}(#{parts.join(", ")})")
          rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
            raise KrikriJinja::TemplateError.new(ex.message.to_s, 0)
          end
          KrikriJinja.from_json_any(result)
        end
      end

      # urlsplit(value, query='', alias='urlsplit') - see
      # FilterCore.urlsplit for the Python model (issue #2727).
      KrikriJinjaFilters.register_json_filter("urlsplit") do |value, args, kwargs|
        component = (args[0]? || kwargs["query"]?).try(&.as_s?)
        alias_name = kwargs["alias"]?.try(&.as_s?) || "urlsplit"
        text = if value.raw.nil?
                 ""
               else
                 value.as_s? || raise_urlsplit_error("#{py_type_name(value).inspect} object has no attribute 'decode'")
               end
        begin
          VariableSubstitutor::FilterCore.urlsplit(text, component, alias_name)
        rescue ex : ArgumentError
          raise_urlsplit_error(ex.message || "Invalid IPv6 URL")
        end
      end

      # Jinja2's `first`/`last`/`min`/`max` on an empty sequence produce a
      # STRICT chainable undefined that fails only when USED, so
      # `([] | first).name | default('NONE')` yields the default while
      # `{{ [] | first }}` raises at render time (issue #726). min/max carry
      # Jinja's own aggregated-item wording; krikri's task-arg render is
      # lenient, so only a strict undefined here surfaces as the task failure.
      {"first" => "No first item, sequence was empty.",
       "last"  => "No last item, sequence was empty.",
       "min"   => "No aggregated item, sequence was empty.",
       "max"   => "No aggregated item, sequence was empty."}.each do |filter_name, empty_hint|
        builtin = KrikriJinja.default_engine.filters[filter_name]
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          empty = if items = KrikriJinja.sequence_items(value)
                    items.empty?
                  else
                    case raw = value.raw
                    when String then raw.empty?
                    when Hash   then raw.empty?
                    else             false
                    end
                  end
          if empty
            undefined = KrikriJinja::StrictUndefined.new(nil, chainable: true)
            undefined.hint = empty_hint
            KrikriJinja::AnyValue.new(undefined)
          else
            builtin.call(value, args, kwargs, ctx)
          end
        end
      end

      # Python's list()/set() raise TypeError for a NON-ITERABLE operand, so
      # `{{ none | list }}` and `{{ none | unique }}` fail with
      # "The filter plugin 'ansible.builtin.<name>' failed: '<type>' object
      # is not iterable" (issue #2892).
      {"list", "unique"}.each do |filter_name|
        iterable_builtin = KrikriJinja.default_engine.filters[filter_name]
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          unless iterable_filter_operand?(value)
            raise iterable_filter_failure(filter_name, value)
          end
          result = iterable_builtin.call(value, args, kwargs, ctx)
          if filter_name == "list"
            # Materializing a lazy sequence whose element is an undefined
            # marker trips ansible's marker, making the whole call result
            # that undefined: `is defined` is false, `default` rescues it,
            # and rendering names the missing attribute (live-verified vs
            # 2.21.6 with `ls | map(attribute='v') | list`).
            if items = result.raw.as?(Array)
              if item = items.find { |entry| entry.raw.is_a?(KrikriJinja::Undefined) }
                raw = item.raw.as(KrikriJinja::Undefined)
                next item if raw.strict?
                marker = KrikriJinja::StrictUndefined.new(raw.name, raw.chainable)
                marker.hint = raw.hint
                next KrikriJinja::AnyValue.new(marker)
              end
            end
          end
          result
        end
      end

      # Jinja2's sort is do_sort(value, reverse=False, case_sensitive=False,
      # attribute=None): positional slots are real, unknown keywords are
      # refused by CPython, and ordering is Python's sorted() - equal keys
      # keep their original order even when reversed, and a mixed-type list
      # names the two Python types (issue #2729).
      KrikriJinja.register_default_filter("sort") do |value, args, kwargs, ctx|
        if unknown = kwargs.keys.find { |key| !{"reverse", "case_sensitive", "attribute"}.includes?(key) }
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.sort",
              PythonKeywordSuggestion.unexpected_keyword("do_sort", unknown,
                ["environment", "value", "reverse", "case_sensitive", "attribute"])), 0)
        end
        reverse = sort_flag(args[0]?, kwargs["reverse"]?)
        case_sensitive = sort_flag(args[1]?, kwargs["case_sensitive"]?)
        attribute_value = args[2]? || kwargs["attribute"]?
        attribute = nil
        if attribute_value && !attribute_value.raw.nil?
          if (text = attribute_value.raw.as?(String)) && !Krikri.bigint_digits(text)
            attribute = text
          elsif attribute_value.raw.is_a?(KrikriJinja::Markup)
            attribute = attribute_value.raw.as(KrikriJinja::Markup).value
          end
          # Real's make_attrgetter runs per item, so a non-string attribute word is per-item (issue #3529,
          # live-verified vs 2.21.6): `object of type 'int' has no attribute 999...`, and an empty list never fails.
          unless attribute
            items_for_attr = KrikriJinja.to_iterable(value) rescue nil
            if items_for_attr && (first = items_for_attr.first?)
              first_type = attr_operand_type_name(first.raw)
              word = sort_attribute_wording(attribute_value)
              # Real's do_sort lets make_attrgetter's AttributeError surface bare (no plugin wrapper,
              # issue #3529, live-verified vs 2.21.6); the marker prefix keeps downstream wrappers off.
              raise KrikriJinja::TemplateError.new("\u0000bare:#{first_type}|#{word}", 0)
            end
          end
        end
        raise iterable_filter_failure("sort", value) unless iterable_filter_operand?(value)
        items = KrikriJinja.to_iterable(value)
        attribute_parts = attribute.try(&.split(','))
        keys = items.map do |item|
          parts = attribute_parts
          if parts && parts.size > 1
            values = parts.map do |part|
              value = item_or_attr_path(item, part) || KrikriJinja::AnyValue.new(ctx.undefined)
              sort_key_value(value, case_sensitive)
            end
            KrikriJinja::AnyValue.new(values)
          else
            key = if part = parts.try(&.first?)
                    item_or_attr_path(item, part) || KrikriJinja::AnyValue.new(ctx.undefined)
                  else
                    item
                  end
            sort_key_value(key, case_sensitive)
          end
        end
        decorated = items.map_with_index { |item, index| {keys[index], item, index} }
        # Python's sort probes `items[1] < items[0]` first, the comparison
        # whose operand types its TypeError names.
        sort_key_comparison(keys[1], keys[0]) if keys.size >= 2
        decorated.sort! do |left, right|
          comparison = sort_key_comparison(left[0], right[0])
          comparison = -comparison if reverse
          comparison == 0 ? left[2] <=> right[2] : comparison
        end
        KrikriJinja::AnyValue.new(decorated.map(&.[1]))
      end

      # community.general.version_sort (issue #3012) is shared with the
      # hand-rolled evaluator through FilterCore.
      KrikriJinjaFilters.register_json_filter("version_sort") do |value, args, kwargs|
        reverse_arg = args[0]? || kwargs["reverse"]?
        begin
          VariableSubstitutor::FilterCore.version_sort(value, reverse_arg ? py_truthy(reverse_arg) : false)
        rescue ex
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.general.version_sort", ex.message || ""), 0)
        end
      end

      # `subelements(obj, subelements, skip_missing=false)`: [element,
      # subelement] pairs, the filter form of `with_subelements`. A list of
      # field names descends through nested elements; a missing key raises
      # unless skip_missing is set. Real calls core.py's function through
      # CPython, whose binding refuses a keyword the signature does not have
      # - or one colliding with a positional - before the body runs; the
      # piped value fills `obj`, so `obj=` is a collision, never a field
      # alias (issue #3806).
      KrikriJinjaFilters.register_json_filter("subelements") do |value, args, kwargs|
        kwargs.each do |key, _|
          case key
          when "obj"
            subelements_failure("subelements() got multiple values for argument 'obj'")
          when "subelements"
            subelements_failure("subelements() got multiple values for argument 'subelements'") if args.size >= 1
          when "skip_missing"
            subelements_failure("subelements() got multiple values for argument 'skip_missing'") if args.size >= 2
          else
            subelements_failure(PythonKeywordSuggestion.unexpected_keyword("subelements", key,
              ["obj", "subelements", "skip_missing"]))
          end
        end
        if args.size > 2
          subelements_failure(
            "subelements() takes from 2 to 3 positional arguments but #{args.size + 1} were given")
        end
        field_spec = args[0]? || kwargs["subelements"]? ||
                     subelements_failure("subelements() missing 1 required positional argument: 'subelements'")
        # Real's filter body checks the obj type before the field spec, so an
        # invalid obj wins even when the field is also invalid (issue #3807:
        # `'x' | subelements(5)` reports the obj refusal, not the field one).
        element_list = case raw = value.raw
                       when Hash  then raw.values
                       when Array then raw
                       else            subelements_failure("obj must be a list of dicts or a nested dict")
                       end
        fields = subelements_fields(field_spec)
        skip_missing = py_truthy(args[1]? || kwargs["skip_missing"]? || JSON::Any.new(false))
        results = [] of JSON::Any
        element_list.each do |element|
          values = element
          subelement : JSON::Any? = nil
          missing_break = false
          fields.each do |field|
            subelement = field
            if (next_value = subelements_child(values, field, skip_missing)).nil?
              missing_break = true
              break
            end
            values = next_value
          end
          next if missing_break
          items = values.as_a? || begin
            if field = subelement
              subelements_failure(
                "the key #{ResultDisplay.python_repr(field)} should point to a list, got #{ResultDisplay.python_repr(values)}")
            end
            # Real ansible leaves `subelement` unbound when the field list is
            # empty, so the final list check's %r raises UnboundLocalError.
            subelements_failure("cannot access local variable 'subelement' where it is not associated with a value")
          end
          items.each { |item| results << JSON::Any.new([element, item]) }
        end
        JSON::Any.new(results)
      end

      # `shuffle(seed=None)`: Python's `Random(seed).shuffle`, bit for bit, so
      # a seeded shuffle (os_hardening's per-host password alphabet) gives
      # the permutation Ansible does. Real exposes core.py's
      # randomize_list(mylist, seed=None) through Python, so CPython refuses
      # unknown keywords, excess positionals and a duplicate seed (issue #3765).
      KrikriJinjaFilters.register_json_filter("shuffle") do |value, args, kwargs|
        if unknown = kwargs.keys.find { |key| key != "seed" }
          raise_plugin_failure("filter", "ansible.builtin.shuffle",
            PythonKeywordSuggestion.unexpected_keyword("randomize_list", unknown, ["mylist", "seed"]))
        end
        if args.size > 1
          raise_plugin_failure("filter", "ansible.builtin.shuffle",
            "randomize_list() takes from 1 to 2 positional arguments but #{args.size + 1} were given")
        end
        if !args.empty? && kwargs.has_key?("seed")
          raise_plugin_failure("filter", "ansible.builtin.shuffle",
            "randomize_list() got multiple values for argument 'seed'")
        end
        seed = args[0]? || kwargs["seed"]?
        items = case raw = value.raw
                when Array
                  raw.dup
                when Hash
                  raw.keys.map { |key| Krikri.key_marker_value(key) || JSON::Any.new(key) }
                when String
                  raw.chars.map { |char| JSON::Any.new(char.to_s) }
                else
                  # Non-sequence scalars pass through unchanged, like real's
                  # shuffle (only list/str/dict operands are permuted).
                  next value
                end
        # Python's `if seed:` (mathstuff.py's randomize_list) is truthiness,
        # not nil-check: 0, False, "" and the empty containers are falsy and
        # fall back to unseeded random.shuffle, so two shuffle(0) calls differ
        # run to run (issue #3668). JSON::Any(0)/false/"" are truthy objects
        # in Crystal, so the raw value's Python truthiness decides.
        rng : PyRandom? = nil
        # CPython's Random(list/dict) raises TypeError (unhashable) and real's
        # randomize_list swallows it, so a truthy list/dict seed leaves the
        # list in its original order rather than shuffling it.
        skip_shuffle = false
        if (s = seed)
          case raw_seed = s.raw
          when Nil
            # shuffle(none): no seed, like shuffle() without one.
          when Bool
            # Python's bool subclasses int, so Random(True) seeds with 1
            # rather than the string "True" (which hashes differently);
            # False is falsy, so it never seeds.
            rng = raw_seed ? PyRandom.new(1_i64) : nil
          when Int64
            rng = PyRandom.new(raw_seed) unless raw_seed == 0
          when KrikriJinja::BigIntValue
            rng = PyRandom.new(BigInt.new(raw_seed.value)) unless raw_seed.zero?
          when Float64
            # A truthy float seeds through the string form, as before.
            rng = PyRandom.new(py_str(s)) unless raw_seed == 0.0
          when String
            rng = PyRandom.new(py_str(s)) unless raw_seed.empty?
          when Array
            skip_shuffle = !raw_seed.empty?
          when Hash
            skip_shuffle = !raw_seed.empty?
          else
            rng = PyRandom.new(py_str(s))
          end
        end
        if skip_shuffle
          JSON::Any.new(items)
        elsif rng
          (items.size - 1).downto(1) do |i|
            j = rng.randbelow(i + 1)
            items[i], items[j] = items[j], items[i]
          end
          JSON::Any.new(items)
        else
          JSON::Any.new(items.shuffle)
        end
      end

      # Collection and dict filters with a single JSON-level implementation
      # in FilterCore, shared with the hand-rolled FilterEngine. combine's
      # own merge_hash validation failures are Python exceptions in real, so
      # they carry the plugin wrapper here (issue #2732) instead of
      # surfacing as the template's raw error text.
      KrikriJinjaFilters.register_json_filter("combine") do |value, args, kwargs|
        if kwargs.keys.any? { |key| !{"recursive", "list_merge"}.includes?(key) }
          raise_plugin_failure("filter", "ansible.builtin.combine",
            "'recursive' and 'list_merge' are the only valid keyword arguments")
        end
        begin
          VariableSubstitutor::FilterCore.combine(
            [value] + args, py_truthy(kwargs["recursive"]? || JSON::Any.new(false)),
            py_str(kwargs["list_merge"]? || JSON::Any.new("replace"))
          )
        rescue ex : KrikriJinja::TemplateError
          raise ex
        rescue ex
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.combine", ex.message || "filter failed"), 0)
        end
      end

      # community.general 12.5.0's lists_mergeby filter module exports only
      # `lists_mergeby`; `list_mergeby` is a Python helper function there, not
      # a registered filter, so real ansible rejects `list_mergeby` as unknown
      # (issue #3803).
      KrikriJinjaFilters.register_json_filter("lists_mergeby") do |value, args, kwargs|
        if kwargs.keys.any? { |key| !{"recursive", "list_merge"}.includes?(key) }
          raise_plugin_failure("filter", "community.general.lists_mergeby",
            "'recursive' and 'list_merge' are the only valid keyword arguments.")
        end
        # Upstream (community.general lists_mergeby.py) raises
        # AnsibleFilterError("At least one list and index are needed.")
        # when len(terms) < 2 - the piped list alone is one term with
        # no merge key (issue #3804).
        raise KrikriJinja::TemplateError.new("At least one list and index are needed.", 0) if args.empty?
        begin
          VariableSubstitutor::FilterCore.lists_mergeby(
            [value] + args[0..-2], args[-1],
            py_truthy(kwargs["recursive"]? || JSON::Any.new(false)),
            py_str(kwargs["list_merge"]? || JSON::Any.new("replace"))
          )
        rescue ex : KrikriJinja::TemplateError
          raise ex
        rescue ex
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.general.lists_mergeby", ex.message || "filter failed"), 0)
        end
      end

      {"zip" => false, "zip_longest" => true}.each do |filter_name, longest|
        KrikriJinjaFilters.register_json_filter(filter_name) do |value, args, kwargs|
          sig = filter_name == "zip" ? FilterSignatures::ZIP : FilterSignatures::ZIP_LONGEST
          if detail = FilterSignatures.error(sig, args.size, kwargs.keys)
            raise_plugin_failure("filter", "ansible.builtin.#{filter_name}", detail)
          end
          VariableSubstitutor::FilterCore.zip([value] + args, longest, kwargs["fillvalue"]? || JSON::Any.new(nil))
        end
      end

      KrikriJinjaFilters.register_json_filter("product") do |value, args, kwargs|
        if detail = FilterSignatures.error(FilterSignatures::PRODUCT, args.size, kwargs.keys)
          raise_plugin_failure("filter", "ansible.builtin.product", detail)
        end
        VariableSubstitutor::FilterCore.product([value] + args, product_repeat(kwargs["repeat"]?))
      end

      # Native, not JSON-level: the conversion would hand yaml.dump a plain
      # str where real refuses markupsafe's Markup (see
      # #reject_markup_for_yaml, issue #2890). Positional indent and the
      # yaml.dump keywords (default_flow_style, indent, sort_keys, width)
      # are honored.
      KrikriJinja.register_default_filter("to_nice_yaml") do |value, args, kwargs, _context|
        reject_markup_for_yaml(value, "to_nice_yaml")
        native = yaml_representation_value(value)
        indent = any_int(args[0]? || kwargs["indent"]?) || 4
        flow_arg = kwargs["default_flow_style"]?
        default_flow_style = if flow_arg.nil?
                               false
                             elsif flow_arg.raw.nil?
                               nil
                             else
                               KrikriJinja.truthy?(flow_arg)
                             end
        sort_arg = kwargs["sort_keys"]?
        sort_keys = sort_arg ? KrikriJinja.truthy?(sort_arg) : true
        width = any_int(kwargs["width"]?) || 80
        KrikriJinja::AnyValue.new(Krikri::PyDump.yaml(native, indent, default_flow_style, sort_keys, width))
      end

      KrikriJinjaFilters.register_json_filter("relpath") do |value, args, kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.relpath(py_str(value), py_str(args[0]? || kwargs["start"]? || JSON::Any.new("."))))
      end

      KrikriJinjaFilters.register_json_filter("log") do |value, args, kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.log(value, args[0]? || kwargs["base"]?))
      end

      KrikriJinjaFilters.register_json_filter("pow") do |value, args, kwargs|
        # Ansible's pow is CPython's power(x, y): the piped value is x and
        # the exponent y is a required positional argument, so a call with no
        # exponent fails the binding before the body runs with "power()
        # missing 1 required positional argument: 'y'" instead of defaulting
        # the exponent to 0 and rendering 1.0 (issue #3811).
        exponent = args[0]? || kwargs["y"]? ||
                   raise_plugin_failure("filter", "ansible.builtin.pow",
                     "power() missing 1 required positional argument: 'y'")
        JSON::Any.new(VariableSubstitutor::FilterCore.pow(value, exponent))
      end

      KrikriJinjaFilters.register_json_filter("combinations") do |value, args, kwargs|
        r_arg = args[0]? || kwargs["r"]? ||
                raise_plugin_failure("filter", "ansible.builtin.combinations",
                  "combinations() missing required argument 'r' (pos 2)")
        items = combinable_items(value, "combinations")
        r = itertools_r(r_arg, "combinations")
        JSON::Any.new(VariableSubstitutor::FilterCore.combinations(items, r.to_i32)
          .map { |combo| JSON::Any.new(combo) })
      end

      KrikriJinjaFilters.register_json_filter("permutations") do |value, args, kwargs|
        if unknown = kwargs.keys.find { |key| key != "r" }
          raise_plugin_failure("filter", "ansible.builtin.permutations",
            PythonKeywordSuggestion.unexpected_keyword("permutations", unknown, ["iterable", "r"]))
        end
        items = combinable_items(value, "permutations")
        r_arg = args[0]? || kwargs["r"]?
        r = r_arg ? itertools_r(r_arg, "permutations", items.size.to_i64) : items.size.to_i64
        JSON::Any.new(VariableSubstitutor::FilterCore.permutations(items, r.to_i32).map { |perm| JSON::Any.new(perm) })
      end

      KrikriJinjaFilters.register_json_filter("rekey_on_member") do |value, args, kwargs|
        if unknown = kwargs.keys.find { |k| !{"key", "duplicates"}.includes?(k) }
          raise_plugin_failure("filter", "ansible.builtin.rekey_on_member",
            PythonKeywordSuggestion.unexpected_keyword("rekey_on_member", unknown,
              ["data", "key", "duplicates"]))
        end
        member = if arg = args[0]? || kwargs["key"]?
                   py_str(arg)
                 else
                   raise_plugin_failure("filter", "ansible.builtin.rekey_on_member",
                     "rekey_on_member() missing 1 required positional argument: 'key'")
                 end
        duplicates = py_str(args[1]? || kwargs["duplicates"]? || JSON::Any.new("error"))
        begin
          VariableSubstitutor::FilterCore.rekey_on_member(value, member, duplicates)
        rescue ex : VariableSubstitutor::FilterCore::RekeyOnMemberError
          # A missing member key is raised with the offending item as `obj`,
          # so Display chains an Origin <unknown> record holding its str();
          # the other rekey errors carry no obj and stay inline (issue #3606).
          offending = ex.offending_item.try do |item|
            ResultDisplay.shorten_event_source(python_str_value(item))
          end
          raise_plugin_failure("filter", "ansible.builtin.rekey_on_member",
            ex.detail, offending: offending)
        end
      end

      KrikriJinjaFilters.register_json_filter("from_yaml_all") do |value, _args, _kwargs|
        # An already-structured value passes through unchanged (real
        # returns `data` itself) and deprecates the input, exactly like
        # from_yaml; a None input is an empty document list instead. A
        # marked bigint is an int in string-carried form, so it takes
        # this branch too rather than parsing as a one-document stream.
        if (text = value.as_s?) && !Krikri.bigint_digits(text)
          VariableSubstitutor::FilterCore.from_yaml_all(value)
        elsif value.raw.nil?
          JSON::Any.new([] of JSON::Any)
        else
          VarSubstitutor.emit_non_string_filter_deprecation("from_yaml_all", value)
          value
        end
      end

      # `extract(container, morekeys=None)`. A miss inside `hostvars` reports
      # Ansible's own HostVarsVars wrapper type rather than a plain dict.
      KrikriJinja.register_default_filter("extract") do |value, args, kwargs, ctx|
        container = args[0]? || kwargs["container"]?
        raise KrikriJinja::TemplateError.new("extract() missing required argument 'container'", 0) unless container
        hostvars = ctx["hostvars"].raw
        label = (hostvars.is_a?(Hash) && container.raw.as?(Hash).try(&.same?(hostvars))) ? "HostVarsVars" : nil
        keys = [KrikriJinja.to_json_any(value)]
        if morekeys = (args[1]? || kwargs["morekeys"]?)
          json_morekeys = KrikriJinja.to_json_any(morekeys)
          unless json_morekeys.raw.nil?
            json_morekeys.as_a? ? keys.concat(json_morekeys.as_a) : keys << json_morekeys
          end
        end
        begin
          KrikriJinja.from_json_any(VariableSubstitutor::FilterCore.extract(KrikriJinja.to_json_any(container), keys, label))
        rescue ex : KrikriJinja::TemplateError
          raise ex
        rescue ex
          # Ansible's extract is a bare `container[item]`: Jinja's getitem
          # answers the undefined MARKER on a miss, so the miss becomes a
          # strict undefined carrying that wording as its hint (issues
          # #1966 and #2340).
          undefined = KrikriJinja::StrictUndefined.new
          undefined.hint = ex.message.to_s
          KrikriJinja::AnyValue.new(undefined)
        end
      end

      # ansible's `root` is the math nth-root filter (mathstuff.inversepower:
      # math.sqrt when base==2, else x ** (1.0/base)), not a path helper;
      # its ValueError/TypeError wrapper reports "root() can only be used
      # on numbers" plus the underlying Python cause on the same line
      # (2.21.6: "root() can only be used on numbers: must be real number,
      # not str"). A bool is a Python int here, so math.sqrt accepts it.
      KrikriJinjaFilters.register_json_filter("root") do |value, args, kwargs|
        num = case raw = value.raw
              when Int64, Float64 then raw.to_f
              when Bool           then raw ? 1.0 : 0.0
              else
                # ansible rejects even numeric strings: math.sqrt("4") is a TypeError there.
                raise KrikriJinja::TemplateError.new(
                  PluginFailure.message("filter", "ansible.builtin.root",
                    "root() can only be used on numbers: must be real number, not #{lazy_container_simple_name(value)}"), 0)
              end
        base_arg = args[0]? || kwargs["base"]?
        base = if base_arg
                 case base_raw = base_arg.raw
                 when Int64, Float64
                   base_raw.to_f
                 when Bool
                   base_raw ? 1.0 : 0.0
                 when String
                   if parsed = base_raw.to_f64?
                     parsed
                   else
                     raise_plugin_failure("filter", "ansible.builtin.root",
                       "root() can only be used on numbers: could not convert string to float: " \
                       "#{KrikriJinja.py_repr_string(base_raw)}")
                   end
                 else
                   raise_plugin_failure("filter", "ansible.builtin.root",
                     "root() can only be used on numbers: float() argument must be a string or a real number, " \
                     "not '#{py_type_name(base_arg)}'")
                 end
               else
                 2.0
               end
        # Crystal's sqrt/pow return NaN instead of raising on a negative
        # base with no real root - that's the ValueError ansible wraps.
        # Python's `1.0 / base` raises ZeroDivisionError before math.pow is
        # reached, and math.pow raises OverflowError on a result beyond the
        # float range where Crystal's `**` returns Infinity.
        if base == 0.0
          raise_plugin_failure("filter", "ansible.builtin.root", "float division by zero")
        end
        exponent = 1.0 / base
        result = if base == 2.0
                   Math.sqrt(num)
                 else
                   num ** exponent
                 end
        # A NaN result is a domain error only for finite operands (negative
        # base with a non-integer exponent); CPython's sqrt/pow propagate a
        # NaN input or NaN root base unchanged (issue #3944).
        if (result.nan? && !num.nan? && !base.nan?) || (num == 0.0 && exponent < 0.0)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.root",
              "root() can only be used on numbers: math domain error"), 0)
        end
        if result.infinite? && num.finite? && exponent.finite?
          raise_plugin_failure("filter", "ansible.builtin.root", "math range error")
        end
        JSON::Any.new(result)
      end

      # Ansible's wordwrap is jinja2's: textwrap.wrap joined by the newline
      # sequence, with break_on_hyphens on by default. The shard's splitter
      # differs (see textwrap_wrap), so this registration replaces it.
      KrikriJinjaFilters.register_json_filter("wordwrap") do |value, args, kwargs|
        paragraphs = python_splitlines(py_str(value))
        width_arg = args[0]? || kwargs["width"]?
        width = if width_arg.nil?
                  79_i32
                else
                  case raw = width_arg.raw
                  when Int64
                    if raw <= 0 && !paragraphs.empty?
                      raise_plugin_failure("filter", "ansible.builtin.wordwrap",
                        "invalid width #{raw} (must be > 0)")
                    end
                    raw.clamp(1_i64, Int32::MAX.to_i64).to_i32
                  when Bool
                    if !raw && !paragraphs.empty?
                      raise_plugin_failure("filter", "ansible.builtin.wordwrap",
                        "invalid width False (must be > 0)")
                    end
                    1_i32
                  else
                    unless paragraphs.empty?
                      raise_plugin_failure("filter", "ansible.builtin.wordwrap",
                        "'<=' not supported between instances of '#{lazy_container_simple_name(width_arg)}' and 'int'")
                    end
                    1_i32
                  end
                end
        break_long_words = (arg = args[1]? || kwargs["break_long_words"]?) ? py_truthy(arg) : true
        wrap_arg = args[2]? || kwargs["wrapstring"]?
        wrapstring = if wrap_arg.nil? || wrap_arg.raw.nil?
                       "\n"
                     else
                       py_str(wrap_arg)
                     end
        break_on_hyphens = (arg = args[3]? || kwargs["break_on_hyphens"]?) ? py_truthy(arg) : true
        lines = paragraphs.flat_map do |paragraph|
          textwrap_wrap(paragraph, width, break_long_words, break_on_hyphens)
        end
        JSON::Any.new(lines.join(wrapstring))
      end

      # dict2items/items2dict are implemented here rather than delegated, so
      # they do not route back through the engine that called them.
      KrikriJinjaFilters.register_json_filter("dict2items") do |value, args, kwargs|
        validate_key_value_arguments("ansible.builtin.dict2items",
          "dict_to_list_of_dict_key_value_elements", "mydict", args, kwargs)
        hash = value.as_h?
        unless hash
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.dict2items",
              "dict2items requires a dictionary, got <class '#{lazy_container_qualified_name(value)}'> instead."), 0)
        end
        key_arg = args[0]? || kwargs["key_name"]?
        value_arg = args[1]? || kwargs["value_name"]?
        # A non-string key reaches the string-keyed JSON model as the
        # engine's type marker (a template dict literal, and any variable
        # whose YAML mapping key was not a string, issue #2801), and
        # ansible reports the Python key here - so decode it back.
        items = hash.map do |key, item|
          # Real evaluates key_name/value_name only while building each result
          # dict, so an empty input never touches an unhashable name.
          key_name = key_arg ? mapping_field_name(key_arg) : "key"
          value_name = value_arg ? mapping_field_name(value_arg) : "value"
          # Provenance for the payload-form loop item (issue #3786): the
          # key text came from a mapping key, so ansible's result payload
          # keeps it raw while the rendered item (label/args) renders it.
          Krikri::LoopItemKeys.mark_item_key(key_name, key)
          key_any = Krikri.key_marker_value(key) || JSON::Any.new(key)
          JSON::Any.new({key_name => key_any, value_name => item})
        end
        JSON::Any.new(items)
      end

      # items2dict: each entry's `key_name` field becomes the key and its
      # `value_name` field the value (live-verified against ansible-core:
      # `[{'k': 1, 'v': 'x'}] | items2dict(key_name='k', value_name='v')`
      # is `{1: 'x'}`).
      KrikriJinjaFilters.register_json_filter("items2dict") do |value, args, kwargs|
        validate_key_value_arguments("ansible.builtin.items2dict",
          "list_of_dict_key_value_elements_to_dict", "mylist", args, kwargs)
        key_name = (args[0]? || kwargs["key_name"]?).try(&.as_s?) || "key"
        value_name = (args[1]? || kwargs["value_name"]?).try(&.as_s?) || "value"
        unless items = value.as_a?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.items2dict",
              "items2dict requires a list, got <class '#{lazy_container_qualified_name(value)}'> instead."), 0)
        end
        result = {} of String => JSON::Any
        stored_keys = {} of String => String
        items.each do |entry|
          # Real builds the dict with a generator, so a non-mapping entry
          # trips TypeError ("requires a list of dictionaries") while a
          # mapping that lacks a field trips KeyError ("requires each
          # dictionary in the list to contain the keys ...") - two different
          # messages for what krikri's model can see as one shape.
          pair = entry.as_h?
          unless pair
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.items2dict",
                "items2dict requires a list of dictionaries, got #{ResultDisplay.python_repr(value)} instead."), 0)
          end
          unless pair.has_key?(key_name) && (entry_key = pair[key_name]?) &&
                 pair.has_key?(value_name) && (entry_value = pair[value_name]?)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.items2dict",
                "items2dict requires each dictionary in the list to contain the keys '#{key_name}' and " \
                "'#{value_name}', got #{ResultDisplay.python_repr(value)} instead."), 0)
          end
          # A JSON object's keys are always strings, so the Python type
          # items2dict keeps for a non-string key has to travel as the
          # engine's key marker; the renderers decode it back to the bare
          # Python key (issue #2770).
          key_text = items2dict_key_text(entry_key)
          equality = items2dict_key_equality(entry_key)
          if existing = stored_keys[equality]?
            # Python dict assignment onto an equal key updates the value but
            # keeps the first key object (True == 1 == 1.0, False == 0 ==
            # 0.0), so a bool key stays bool when an int overwrites it
            # (issue #3947).
            result[existing] = entry_value
          else
            stored_keys[equality] = key_text
            result[key_text] = entry_value
          end
        end
        JSON::Any.new(result)
      end

      # jinja2 3.1's `items` filter (do_items) words a non-mapping operand
      # without Ansible's plugin wrapper, so re-register natively over the
      # engine's own block to keep the mapping path (tuple pairs, decoded
      # integer keys) untouched (issue #2731).
      items_builtin = KrikriJinja.default_engine.filters["items"]
      KrikriJinja.register_default_filter("items") do |value, args, kwargs, ctx|
        raw = value.raw
        # do_items answers an undefined input with None rather than raising.
        next KrikriJinja::AnyValue.new(nil) if raw.is_a?(KrikriJinja::Undefined)
        unless raw.is_a?(Hash)
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.items",
              "Can only get item pairs from a mapping."), 0)
        end
        items_builtin.call(value, args, kwargs, ctx)
      end

      # Ansible's register-result tests (`{{ result_var is failed }}`): the
      # registered value lives in Krikri's variable scope, which reaches the
      # engine through the host context.
      {"failed" => "failed", "failure" => "failed", "succeeded" => "succeeded", "success" => "succeeded",
       "successful" => "succeeded", "changed" => "changed", "change" => "changed", "skipped" => "skipped",
       "skip" => "skipped", "omitted" => "omitted", "finished" => "finished"}.each do |registered_name, test_name|
        KrikriJinja.register_default_test(registered_name) do |value, args, _kwargs, ctx|
          host = ctx.host_context
          # Ansible's own signature is `failed(result)`, so the bare
          # `registered_var is failed` form passes the registered RESULT
          # itself; `is failed('name')` instead names the variable, which
          # resolves against Krikri's scope through the host context.
          result = if name = args[0]?.try(&.raw.as?(String))
                     host.is_a?(Krikri::JinjaHostContext) ? host.registered(name) : nil
                   else
                     value.raw.is_a?(KrikriJinja::Undefined) ? nil : KrikriJinja.to_json_any(value)
                   end
          next false unless result
          hash = result.as_h?
          # ansible's failed/succeeded/changed/skipped tests require a
          # MutableMapping result and raise otherwise; returning false here
          # hid a non-mapping operand (IT-022: `'x' is failed` returned
          # false where ansible failed "The 'failed' test expects a
          # dictionary"). Undefined/missing operands still answer false
          # above (result nil). succeeded calls not failed(result) in
          # ansible-core, so its error names the failed test.
          if hash.nil? && {"failed", "succeeded", "changed", "skipped", "finished"}.includes?(test_name)
            detail_name = test_name == "succeeded" ? "failed" : test_name
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("test", "ansible.builtin.#{registered_name}",
                "The '#{detail_name}' test expects a dictionary"), 0)
          end
          next false unless hash
          case test_name
          when "succeeded"
            # Ansible's success tests are `not failed(result)`; a result has
            # no "succeeded" field of its own.
            !py_truthy(hash["failed"]? || JSON::Any.new(false))
          when "finished"
            async_result_test("finished", result)
          when "changed"
            # ansible only scans loop `results` when the result itself has no
            # `changed` key, and only when the list starts with a mapping; an
            # empty list raises list index out of range before that check.
            if hash.has_key?("changed")
              py_truthy(hash["changed"])
            else
              changed = false
              if results = hash["results"]?.try(&.as_a?)
                if results.empty?
                  raise KrikriJinja::TemplateError.new(
                    PluginFailure.message("test", "ansible.builtin.#{registered_name}",
                      "list index out of range"), 0)
                end
                if results[0].as_h?
                  changed = results.any? { |item| py_truthy(item.as_h?.try(&.["changed"]?) || JSON::Any.new(false)) }
                end
              end
              changed
            end
          else
            py_truthy(hash[test_name]? || JSON::Any.new(false))
          end
        end
      end

      # The ansible.utils ipaddr family is registered under its FQCN
      # spelling only: the engine resolves a dotted name by exact key or
      # trailing segment, but the BARE spelling must NOT resolve - bare
      # `ipaddr`/`ipwrap` are not core filters (issues #335 and #134).
      # The engine's unknown-filter error flows into the renderers'
      # "No filter named" wording. The real plugins merge kwargs over
      # the positional args (`data.update(kwargs)`), so the keyword
      # spellings of the options (query/amount/index/offset/test/
      # delimiter, issue #3798) resolve here the same way the
      # FilterEngine-side registrations do.
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipaddr") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        reject_utils_unknown_kwargs!("ipaddr", kwargs)
        bound = bind_utils_options!("ipaddr", value, args, kwargs)
        IpAddrCore.ipaddr(
          bound["value"], ipaddr_query_text(bound["query"]?),
          ipaddr_option_version(bound["version"]?), ipaddr_option_alias(bound["alias"]?))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipv4") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        reject_utils_unknown_kwargs!("ipv4", kwargs)
        bound = bind_utils_options!("ipv4", value, args, kwargs)
        IpAddrCore.ipaddr(bound["value"], ipaddr_query_text(bound["query"]?), 4, "ipv4")
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipv6") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        reject_utils_unknown_kwargs!("ipv6", kwargs)
        bound = bind_utils_options!("ipv6", value, args, kwargs)
        IpAddrCore.ipaddr(bound["value"], ipaddr_query_text(bound["query"]?), 6, "ipv6")
      end

      # The ansible.netcommon spellings of this family are deliberately NOT
      # registered: the pinned 8.1.0 ships no ipaddr plugin and no onward
      # redirect, so real ansible-core fails every one of them (issues #2064
      # and #2499). A newer netcommon would resolve the FQCN through its own
      # redirect; krikri's baked tables cannot follow that either way.
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipsubnet") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("ipsubnet", kwargs)
        bound = bind_utils_options!("ipsubnet", value, args, kwargs)
        IpAddrCore.ipsubnet(bound["value"], ipaddr_query_text(bound["query"]?), ipaddr_query_text?(bound["index"]?))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipmath") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("ipmath", kwargs)
        bound = bind_utils_options!("ipmath", value, args, kwargs)
        amount_arg = bound["amount"]?
        amount = amount_arg.try(&.as_i?)
        unless amount
          shown = amount_arg ? PythonRepr.repr(amount_arg) : "None"
          raise KrikriJinja::TemplateError.new("You must pass an integer for arithmetic; #{shown} is not a valid integer", 0)
        end
        IpAddrCore.ipmath(bound["value"], amount)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.next_nth_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("next_nth_usable", kwargs)
        bound = bind_utils_options!("next_nth_usable", value, args, kwargs)
        offset = bound["offset"]?.try(&.as_i?)
        raise KrikriJinja::TemplateError.new("Must pass in an integer", 0) unless offset
        IpAddrCore.next_nth_usable(bound["value"], offset)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.previous_nth_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("previous_nth_usable", kwargs)
        bound = bind_utils_options!("previous_nth_usable", value, args, kwargs)
        offset = bound["offset"]?.try(&.as_i?)
        raise KrikriJinja::TemplateError.new("Must pass in an integer", 0) unless offset
        IpAddrCore.previous_nth_usable(bound["value"], offset)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.network_in_network") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("network_in_network", kwargs)
        bound = bind_utils_options!("network_in_network", value, args, kwargs)
        IpAddrCore.network_in_network(bound["value"], bound["test"]? || JSON::Any.new(nil))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.network_in_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("network_in_usable", kwargs)
        bound = bind_utils_options!("network_in_usable", value, args, kwargs)
        IpAddrCore.network_in_usable(bound["value"], bound["test"]? || JSON::Any.new(nil))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ip4_hex") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("ip4_hex", kwargs)
        bound = bind_utils_options!("ip4_hex", value, args, kwargs)
        IpAddrCore.ip4_hex(bound["arg"], ipaddr_query_text(bound["delimiter"]?))
      end

      # nthhost's query is a string in the plugin's argspec but real
      # ansible accepts an int too; ipaddr_query_text turns both into
      # the text the core parses (same treatment ip4_hex gets).
      KrikriJinjaFilters.register_json_filter("ansible.utils.nthhost") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        reject_utils_unknown_kwargs!("nthhost", kwargs)
        bound = bind_utils_options!("nthhost", value, args, kwargs)
        IpAddrCore.nthhost(bound["value"], ipaddr_query_text(bound["query"]?))
      end

      # Real resolves the FQCN against the installed ansible.utils
      # collection (Anthony25.postfix's postfix_mynetworks maps its
      # addresses through it, issue #1591); the bare `ipwrap` spelling
      # stays unknown, exactly like ipaddr (#134).
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipwrap") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        reject_utils_unknown_kwargs!("ipwrap", kwargs)
        bound = bind_utils_options!("ipwrap", value, args, kwargs)
        IpAddrCore.ipwrap(bound["value"], ipaddr_query_text(bound["query"]?))
      end

      # community.crypto's content-only filters (issue #2240). They run on
      # the CONTROLLER over PEM text; only the FQCN spellings resolve, like
      # the ansible.utils family above.
      KrikriJinjaFilters.register_json_filter("community.crypto.split_pem") do |value, _args, _kwargs|
        text = crypto_filter_text(value, "community.crypto.split_pem")
        JSON::Any.new(Krikri::CryptoFilterCore.split_pem(text).map { |item| JSON::Any.new(item) })
      end

      KrikriJinjaFilters.register_json_filter("community.crypto.x509_certificate_info") do |value, _args, _kwargs|
        text = crypto_filter_text(value, "community.crypto.x509_certificate_info")
        info = Krikri::CryptoFilterCore.x509_certificate_info(text)
        unless info
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.crypto.x509_certificate_info",
              Krikri::CryptoFilterCore::PEM_LOAD_ERROR), 0
          )
        end
        JSON::Any.new(info)
      end

      KrikriJinjaFilters.register_json_filter("community.crypto.openssl_privatekey_info") do |value, args, kwargs|
        name = "community.crypto.openssl_privatekey_info"
        passphrase_arg, return_flag_arg = openssl_privatekey_info_bound_options(args, kwargs)
        text = crypto_filter_text(value, name)
        passphrase = openssl_privatekey_info_passphrase(passphrase_arg)
        return_private_key_data = openssl_privatekey_info_return_flag(return_flag_arg)
        info = Krikri::CryptoFilterCore.openssl_privatekey_info(
          text,
          passphrase,
          return_private_key_data
        )
        unless info
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", name, Krikri::CryptoFilterCore::PEM_LOAD_ERROR), 0
          )
        end
        JSON::Any.new(info)
      end

      KrikriJinja.register_default_filter("json_query") do |value, args, _kwargs, _ctx|
        expression = args[0]?.try { |arg| KrikriJinja.to_json_any(VariableSubstitutor::JinjaRenderer.restore_deferred_members(arg)).as_s? } || ""
        restored = VariableSubstitutor::JinjaRenderer.restore_deferred_members(value)
        data = KrikriJinja.to_json_any(restored)
        tags = KrikriJinjaFilters.jmespath_tags(restored)
        begin
          result = Krikri::JMESPath.evaluate_json_query(expression, data, tags)
        rescue ex : Krikri::JMESPath::QueryError
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.general.json_query", ex.message || ""), 0)
        end
        KrikriJinja.from_json_any(result)
      end

      # Native for the same reason as to_nice_yaml above (issue #2890).
      # yaml.dump's keywords (default_flow_style, indent, sort_keys, width)
      # are forwarded; to_yaml ignores positional extras like real.
      KrikriJinja.register_default_filter("to_yaml") do |value, _args, kwargs, _context|
        reject_markup_for_yaml(value, "to_yaml")
        native = yaml_representation_value(value)
        indent = any_int(kwargs["indent"]?) || 2
        flow_arg = kwargs["default_flow_style"]?
        default_flow_style = if flow_arg.nil?
                               nil
                             elsif flow_arg.raw.nil?
                               nil
                             else
                               KrikriJinja.truthy?(flow_arg)
                             end
        sort_arg = kwargs["sort_keys"]?
        sort_keys = sort_arg ? KrikriJinja.truthy?(sort_arg) : true
        width = any_int(kwargs["width"]?) || 80
        KrikriJinja::AnyValue.new(Krikri::PyDump.yaml(native, indent, default_flow_style, sort_keys, width))
      end

      KrikriJinjaFilters.register_json_filter("from_json") do |value, _args, _kwargs|
        # json.loads raises TypeError on a non-string (live-verified vs
        # 2.21.6 for int/bool/None/list/dict/float AND the tagged
        # YAML-loaded int/float), which ansible wraps as this filter's
        # failure. A marked bigint can only have come from a YAML-sourced
        # wide int, so it reports the tagged class; other non-strings use
        # the shared operand type-name helper.
        if raw = value.raw.as?(String)
          if Krikri.bigint_digits(raw)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.from_json",
                "the JSON object must be str, bytes or bytearray, not _AnsibleTaggedInt"), 0)
          end
        else
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.from_json",
              "the JSON object must be str, bytes or bytearray, not #{split_operand_type(value)}"), 0)
        end
        text = value.as_s
        begin
          # BigJson, not plain JSON.parse: Python's json.loads accepts bare
          # `NaN`/`Infinity`/`-Infinity` and ints wider than Int64 (issue
          # #3111).
          parsed = Krikri::BigJson.parse(text, escape_user_strings: true)
          # A parse that SUCCEEDS still owes the decoder stage its
          # refusal: raw invalid-UTF-8 bytes and their surrogateescape
          # twins scan through any JSON parser (issue #3853).
          if refusal = Krikri::PyJson.from_json_refusal(text)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.from_json",
                refusal), 0)
          end
          parsed
        rescue ex : Krikri::BigJson::NestingTooDeepError
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.from_json",
              ex.message || "JSON nesting too deep"), 0)
        rescue JSON::ParseException
          # The failure text ansible's from_json filter surfaces for the
          # input (see Krikri::PyJson): json.loads' own wording for a
          # syntax error, else the UTF-8 refusal for lone-surrogate
          # escapes (issue #3801).
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.from_json",
              Krikri::PyJson.from_json_error(text)), 0)
        end
      end

      KrikriJinjaFilters.register_json_filter("from_yaml") do |value, _args, _kwargs|
        # An already-structured value passes through unchanged, and
        # ansible-core 2.21 deprecates being handed one at all (see
        # VarSubstitutor#emit_non_string_filter_deprecation). A None input
        # returns before the warning in real.
        # A marked bigint is a Python int parked in a string, so it
        # deprecates and passes through like any other non-string.
        unless (text = value.as_s?) && !Krikri.bigint_digits(text)
          VarSubstitutor.emit_non_string_filter_deprecation("from_yaml", value) unless value.raw.nil?
          next value
        end
        begin
          yaml_to_json(VariableSubstitutor::FilterCore.single_yaml_document(text))
        rescue ex : KrikriJinja::TemplateError
          raise ex
        rescue ex
          # The multi-document ComposerError wording is already PyYAML's;
          # real wraps any from_yaml failure in the filter-plugin stanza.
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.from_yaml", ex.message || ""), 0)
        end
      end

      # Re-registering over the engine's own `batch`: Jinja's do_batch
      # compares len(tmp) to the argument on every item, so a zero linecount
      # yields the leading empty batch then the whole input, a negative or
      # non-integer one leaves a single batch, and an empty input yields
      # nothing (live-verified vs ansible-core 2.21.6 + Jinja 3.1.6).
      KrikriJinja.register_default_filter("batch") do |value, args, kwargs, _c|
        linecount = args[0]? || kwargs["linecount"]?
        unless linecount
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.batch",
              "do_batch() missing 1 required positional argument: 'linecount'"), 0)
        end
        fill_with = args[1]? || kwargs["fill_with"]?
        fill_with = nil if fill_with && fill_with.raw.nil?
        integer = linecount.raw.as?(Int64)
        decimal = linecount.raw.as?(Float64)
        batches = [] of KrikriJinja::AnyValue
        current = [] of KrikriJinja::AnyValue
        KrikriJinja.to_iterable(value).each do |item|
          full = if size = integer
                   current.size.to_i64 == size
                 elsif size = decimal
                   current.size.to_f == size
                 else
                   false
                 end
          if full
            batches << KrikriJinja::AnyValue.new(current)
            current = [] of KrikriJinja::AnyValue
          end
          current << item
        end
        unless current.empty?
          if fill_with && (size = integer) && current.size.to_i64 < size
            (size - current.size).times { current << fill_with }
          end
          batches << KrikriJinja::AnyValue.new(current)
        end
        fill_with ? KrikriJinja::AnyValue.new(batches) : KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new(batches))
      end

      # Re-registering over the engine's own `indent` because real ansible-core
      # names the INPUT's actual Python type in the failure (`{{ none |
      # indent(2) }}` fails "unsupported operand type(s) for +=: 'NoneType'
      # and 'str'"), while the engine's guard hardcodes 'int' (issue #115).
      KrikriJinja.register_default_filter("indent") do |v, args, kwargs, _c|
        # Jinja 3 renamed do_indent's `indentfirst` keyword to `first` without
        # keeping the old name, so `indentfirst=False` is rejected by CPython
        # before do_indent's body runs. The keyword check has to precede the
        # operand check for the same reason.
        if unknown = kwargs.keys.find { |key| !{"width", "first", "blank"}.includes?(key) }
          raise KrikriJinja::TemplateError.new(
            PythonKeywordSuggestion.unexpected_keyword("do_indent", unknown,
              ["s", "width", "first", "blank"]), 0)
        end
        unless v.raw.is_a?(String) || v.raw.is_a?(KrikriJinja::Markup)
          raise KrikriJinja::TemplateError.new(
            "unsupported operand type(s) for +=: '#{py_raw_type_name(v.raw)}' and 'str'", 0)
        end
        width_arg = args[0]? || kwargs["width"]?
        indention = if width_arg.nil?
                      "    "
                    else
                      case raw = width_arg.raw
                      when String
                        raw
                      when KrikriJinja::Markup
                        raw.value
                      when Int64
                        raw > 0 ? " " * raw.to_i : ""
                      when Bool
                        raw ? " " : ""
                      else
                        raise_plugin_failure("filter", "ansible.builtin.indent",
                          "can't multiply sequence by non-int of type '#{py_raw_type_name(raw)}'")
                      end
                    end
        first_arg = args[1]? || kwargs["first"]?
        first = first_arg ? KrikriJinja.truthy?(first_arg) : false
        blank_arg = kwargs["blank"]? || args[2]?
        blank = blank_arg ? KrikriJinja.truthy?(blank_arg) : false
        text = v.raw.is_a?(KrikriJinja::Markup) ? v.raw.as(KrikriJinja::Markup).value : v.raw.as(String)
        lines = text.split('\n')
        lines_out = lines.map_with_index do |line, index|
          if index == 0
            first ? indention + line : line
          elsif blank || !line.empty?
            indention + line
          else
            line
          end
        end
        result = lines_out.join('\n')
        if v.raw.is_a?(KrikriJinja::Markup)
          KrikriJinja::AnyValue.new(KrikriJinja::Markup.new(result))
        else
          KrikriJinja::AnyValue.new(result)
        end
      end

      # Jinja's `attr` IS Python's getattr: it reads ATTRIBUTES and never
      # falls back to items. krikri-jinja resolves a mapping operand like
      # map(attribute=), so re-register with Python's per-type attribute
      # tables: dict/list attributes are METHODS (a mapping key is a miss),
      # int's real/imag/numerator/denominator are values, and a miss is the
      # STRICT marker carrying getattr's message (issue #2768).
      KrikriJinja.register_default_filter("attr") do |v, args, kwargs, ctx|
        # do_attr(environment, obj, name) is a plain Python function, so
        # CPython's call binding runs before its body: an unexpected
        # keyword, a duplicate `name`, then the positional count.
        if unknown = kwargs.keys.find { |key| key != "name" }
          attr_raise(PythonKeywordSuggestion.unexpected_keyword("do_attr", unknown,
            ["environment", "obj", "name"]))
        end
        if kwargs.has_key?("name") && !args.empty?
          attr_raise("do_attr() got multiple values for argument 'name'")
        end
        if args.size > 1
          attr_raise("do_attr() takes 3 positional arguments but #{args.size + 2} were given")
        end
        name_value = args[0]? || kwargs["name"]?
        attr_raise("do_attr() missing 1 required positional argument: 'name'") unless name_value
        name_raw = name_value.raw
        if name_raw.is_a?(KrikriJinja::Undefined)
          # do_attr's getattr_static trips the argument's marker, but real
          # reports it only when the result is CONSUMED: `attr(missing) |
          # default('y')` answers 'y' (live-verified vs 2.21.6).
          next attr_undefined(name_raw)
        end
        name = name_value.raw.as?(String) || attr_name_argument(name_value)
        operand_raw = v.raw
        if operand_raw.is_a?(KrikriJinja::Undefined)
          # Same shape for the operand: `missing | attr('x') |
          # default('y')` answers 'y' and `... is defined` answers False,
          # while a bare `{{ missing | attr('x') }}` fails with the
          # operand's own message ("'missing' is undefined").
          next attr_undefined(operand_raw)
        end
        if found = attr_attribute(v, name)
          next ctx.adopt(found)
        end
        missing = KrikriJinja::StrictUndefined.new(name, chainable: true)
        missing.hint = Krikri::AttributeMissWording.attribute_miss_wording(attr_operand_type_name(operand_raw), name)
        KrikriJinja::AnyValue.new(missing)
      end
      guard_deferred_leaf_filters
      name_unknown_argument_filters
    end

    # `value["name"]`'s order: a mapping key comes before a method of the same
    # name, which the engine's attribute lookup answers first. Jinja2's
    # make_attrgetter runs every segment through Environment.getitem, whose
    # _prepare_attribute_parts turns an ALL-DIGIT segment into an INTEGER, so
    # `sort(attribute='0')` indexes each list element and a mapping is matched
    # on its INTEGER key alone - its string key "0" is never consulted, and
    # get_attr (whose mapping fallback would consult it) stays out of an
    # all-digit segment's path (issues #3823, #3866); a segment carrying a
    # sign or a non-digit stays a name (`attribute='-1'` misses, exactly as
    # real ansible-core 2.21.6 fails it).
    private def self.item_or_attr(value : KrikriJinja::AnyValue, name : String) : KrikriJinja::AnyValue?
      if name.matches?(/\A\d+\z/)
        if idx = name.to_i64?
          if (hash = value.raw.as?(Hash))
            return KrikriJinja.dict_lookup(hash, KrikriJinja::AnyValue.new(idx))
          end
          case raw = value.raw
          when Array
            return raw[idx]?
          when String
            return KrikriJinja::AnyValue.new(raw[idx]?.to_s) if (0...raw.size).covers?(idx)
          when KrikriJinja::TupleValue
            return raw.items[idx]?
          end
        end
        return nil
      end
      value.raw.as?(Hash).try(&.[name]?) || KrikriJinja.get_attr(value, name)
    end

    private def self.item_or_attr_path(value : KrikriJinja::AnyValue, path : String) : KrikriJinja::AnyValue?
      path.split('.').reduce(value) { |current, part| item_or_attr(current, part) || return }
    end

    # A filter or test name handed to one of these fails as that filter's own
    # failure ("The filter plugin 'ansible.builtin.map' failed: No filter named
    # 'x'."). Wraps the finished registrations, so it goes last in #register.
    private def self.name_unknown_argument_filters : Nil
      %w[map select reject selectattr rejectattr].each do |name|
        next unless builtin = KrikriJinja.default_engine.filters[name]?
        KrikriJinja.default_engine.register_filter(name) do |value, args, kwargs, context|
          builtin.call(value, args, kwargs, context)
        rescue ex : KrikriJinja::TemplateError
          raise ex unless !ex.kind.syntax? && Krikri::UnknownFilter::ARGUMENT_UNKNOWN_NAME.matches?(ex.raw_message) &&
                          !ex.raw_message.starts_with?("The filter plugin ")
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.#{name}", ex.raw_message), 0)
        end
      end
    end

    # Python's non-dunder dict/list attributes - the lazy containers real
    # hands a filter are dict/list subclasses, so these are exactly what
    # getattr finds there. Everything else, a mapping KEY included, is a
    # miss.
    ATTR_DICT_ATTRIBUTES = %w[clear copy fromkeys get items keys pop popitem setdefault update values]
    ATTR_LIST_ATTRIBUTES = %w[append clear copy count extend index insert pop remove reverse sort]
    # The attributes the lazy containers define as PYTHON functions, so real
    # hands back a bound method whose repr is stable. An inherited C method
    # (dict's `keys`/`update`, list's `append`) reprs with an address that
    # changes per run, so it keeps the engine's plain callable (issue
    # #2806, live-verified vs 2.21.6).
    # Attribute names jinja invents for its own dot lookup (groupby's
    # namedtuple fields, `first`/`last`); plain str/list have none of them,
    # so attr must not resolve them.
    ATTR_NON_PYTHON_ATTRIBUTES = %w[first last grouper list]

    # A container member the lazy walk deferred (its template bottoms out at
    # an unset name) fails the filters that turn the whole container into
    # text. Wraps the finished registrations, so it goes last in #register.
    private def self.guard_deferred_leaf_filters : Nil
      VariableSubstitutor::FilterEngine::STRINGIFYING_FILTERS.each do |name|
        next unless builtin = KrikriJinja.default_engine.filters[name]?
        key_only = VariableSubstitutor::FilterEngine::KEY_ONLY_STRINGIFYING_FILTERS.includes?(name)
        KrikriJinja.default_engine.register_filter(name) do |value, args, kwargs, context|
          raise_deferred_leaf(value, skip_hash_values: key_only && value.raw.is_a?(Hash))
          args.each { |arg| raise_deferred_leaf(arg) }
          builtin.call(value, args, kwargs, context)
        end
      end
    end

    private def self.raise_deferred_leaf(value : KrikriJinja::AnyValue, member : Bool = false, skip_hash_values : Bool = false) : Nil
      case raw = value.raw
      when Array then raw.each { |item| raise_deferred_leaf(item, true) }
      when Hash
        raw.each_value { |item| raise_deferred_leaf(item, true) } unless skip_hash_values
      when KrikriJinja::TupleValue then raw.items.each { |item| raise_deferred_leaf(item, true) }
      when Krikri::DeferredUndefined
        message = raw.hint || "'undefined' is undefined"
        blamed = raw.blamed_name ||
                 Krikri.undefined_blamed_name(raw, fallback_name: raw.hint ? nil : "undefined")
        raise UndefinedVariableError.new(message, blamed)
      when String
        if member && (info = VarSubstitutor.deferred_leaf_info(raw))
          raise UndefinedVariableError.new(info[0], info[1])
        end
      end
    end

    private def self.attr_raise(detail : String) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.attr", detail), 0)
    end

    # Real's do_attr passes the name straight to getattr_static, which
    # refuses a non-str name by its Python type; a list/dict name is
    # unhashable in the same lookup (live-verified vs 2.21.6).
    private def self.attr_name_argument(value : KrikriJinja::AnyValue) : NoReturn
      case raw = value.raw
      when Array then attr_raise("unhashable type: '_AnsibleLazyTemplateList'")
      when Hash  then attr_raise("unhashable type: '_AnsibleLazyTemplateDict'")
      else            attr_raise("attribute name must be string, not '#{attr_operand_type_name(raw)}'")
      end
    end

    # The chainable marker an undefined operand/name leaves behind: real
    # defers the failure to whatever consumes it, so a tolerant consumer
    # (`default(...)`, `is defined`) answers and the rest report the
    # undefined's own message.
    private def self.attr_undefined(source : KrikriJinja::Undefined) : KrikriJinja::AnyValue
      missing = KrikriJinja::StrictUndefined.new(source.name, chainable: true)
      missing.hint = KrikriJinja.undefined_message(source)
      KrikriJinja::AnyValue.new(missing)
    end

    # The Python type getattr's miss names. Lazy containers report their
    # native type ('dict'/'list') and a safe string its Markup subclass -
    # never krikri's own class names (live-verified vs 2.21.6).
    private def self.attr_operand_type_name(raw) : String
      case raw
      when Nil                             then "NoneType"
      when Bool                            then "bool"
      when Int64, KrikriJinja::BigIntValue then "int"
      when Float64                         then "float"
      when String                          then "str"
      when KrikriJinja::Markup             then "Markup"
      when Array                           then "list"
      when Hash                            then "dict"
      when KrikriJinja::TupleValue         then "tuple"
      else                                      raw.class.name.split("::").last
      end
    end

    # What getattr finds on *value* for *name*, or nil when the type has no
    # such attribute. dict/list/str and the scalars are modelled here so
    # their item lookups and jinja-only names never leak in; anything else
    # (a host datetime, a LoopObject) keeps the engine's own lookup.
    private def self.attr_attribute(value : KrikriJinja::AnyValue, name : String) : KrikriJinja::AnyValue?
      case raw = value.raw
      when Hash
        return nil unless ATTR_DICT_ATTRIBUTES.includes?(name)
        found = name == "fromkeys" ? attr_dict_fromkeys : KrikriJinja::PyMethods.lookup(value, name)
        return nil unless found
        found
      when Array
        return nil unless ATTR_LIST_ATTRIBUTES.includes?(name)
        found = KrikriJinja.get_attr(value, name)
        return nil unless found
        found
      when String
        return nil if ATTR_NON_PYTHON_ATTRIBUTES.includes?(name)
        KrikriJinja.get_attr(value, name)
      when KrikriJinja::Markup
        return nil if ATTR_NON_PYTHON_ATTRIBUTES.includes?(name)
        KrikriJinja.get_attr(KrikriJinja::AnyValue.new(raw.value), name)
      else
        KrikriJinja.get_attr(value, name)
      end
    end

    # An instance's fromkeys delegates to the class, and real's lazy dict
    # cannot be constructed that way (live-verified vs 2.21.6).
    private def self.attr_dict_fromkeys : KrikriJinja::AnyValue
      KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("fromkeys") do |_a, _k, _c|
        raise KrikriJinja::TemplateError.new(
          "_AnsibleLazyTemplateDict.__init__() missing 1 required positional argument: 'contents'", 0)
      end)
    end
  end
end

Krikri::KrikriJinjaFilters.register
Krikri::KrikriJinjaFilters.register_tests

# The engine's registered filter-name snapshot for the registry-hygiene sync
# spec (test/unit/filter_name_sync_test.cr). Captured once at load time so
# later per-render role-local filter registrations on the shared default
# engine cannot make the baseline view non-deterministic.
module Krikri
  module KrikriJinjaFilters
    BASE_ENGINE_FILTER_NAMES = Set.new(KrikriJinja.default_engine.filters.keys)
  end
end
