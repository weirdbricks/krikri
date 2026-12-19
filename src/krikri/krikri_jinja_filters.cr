require "json"
require "krikri-jinja/krikri_jinja"
require "./attribute_miss_wording"
require "./no_else_undefined"
require "./plugin_failure"
require "./variable_substitutor/filter_core"
require "./ipaddr_core"
require "./crypto_filter_core"
require "./jmespath"
require "./python_lookup_runner"
require "./python_test_runner"
require "./jinja_host_context"
require "./variable_substitutor/filter_engine"
require "./py_random"
require "./random_filter"
require "./vault"
require "./task_executor/result_display"
require "./krikri_jinja_lookups"
require "./jinja_datetime"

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
  end

  # Real's getattr on a lazy container hands back a genuine Python bound
  # method. ansible refuses to store one: rendering or storing it fails the
  # task with "Type 'method' is unsupported for variable storage." and the
  # chain's innermost record prints the method's repr, while `| string`
  # prints that same repr. The repr is stable only for the methods the lazy
  # subclass defines in Python (`items`, `values`, `get`, `pop`, `popitem`,
  # `setdefault`); the inherited C methods report an address instead, so
  # only the Python ones become this type (live-verified vs 2.21.6, issue
  # #2806).
  class BoundMethodValue < KrikriJinja::Callable
    getter name : String
    getter owner_repr : String

    def initialize(@owner_class : String, @owner_repr : String, @name : String,
                   @target : KrikriJinja::Callable)
    end

    def call(args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
             ctx : KrikriJinja::Context) : KrikriJinja::AnyValue
      @target.call(args, kwargs, ctx)
    end

    # Python's bound-method repr: `<bound method OWNER.name of RECEIVER>`,
    # with the receiver printed the way Python reprs it.
    def repr : String
      "<bound method #{@owner_class}.#{@name} of #{@owner_repr}>"
    end

    def to_s(io : IO) : Nil
      io << repr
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
    def initialize(repr : String)
      super("method", repr)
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

  # Real's `undef` global is the Python function `_undef` itself, so using
  # the NAME without calling it hands the function object on: the render
  # finalization refuses to store it, and `| string` prints Python's own
  # `<function _undef at 0x...>` repr. A plain registered block would be an
  # anonymous SimpleCallable with neither shape (issue #2815, live-verified
  # vs 2.21.6).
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
    def initialize
      super("Object of type 'method' is not JSON serializable by the 'tagless' profile.", 0)
    end
  end
end

module KrikriJinja
  # The engine resolves tuple attribute access by numeric index only. Real
  # Jinja's _GroupTuple also exposes its namedtuple field names, so resolve
  # them for the pair type before falling back to the engine's own lookup.
  def self.get_attr(obj : AnyValue, name : String?) : AnyValue?
    if (raw = obj.raw).is_a?(::Krikri::GroupTupleValue) && (name == "grouper" || name == "list")
      return raw.items[name == "grouper" ? 0 : 1]
    end
    previous_def
  end
end

module KrikriJinja
  # ansible-core's AnsibleEnvironment is built WITH its None->'' finalize, so
  # every `{{ }}` node it compiles renders through it - a macro body's own
  # nodes included.
  ANSIBLE_OUTPUT_FINALIZE = ->(value : AnyValue) { Krikri::KrikriJinjaFilters.ansible_finalize(value) }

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

  class Evaluator
    # A macro body is rendered by an evaluator the engine builds WITHOUT its
    # host engine (MacroCallable#call, which passes neither engine nor the
    # caller's finalize), so a None coming back from a macro call reached
    # `{{ }}` unfinalized there and printed as Python's repr: the "None" line
    # jonaspammer.apache2 wrote into its vhosts.conf, where real ansible wrote
    # an empty line and `apache2ctl -t` passed (#2205). Real ansible carries
    # the finalize on the environment itself, so every output node has it.
    def initialize(@ctx, engine : Engine? = nil, buf : ::IO? = nil)
      previous_def
      @engine.finalize = ANSIBLE_OUTPUT_FINALIZE if @engine.finalize.nil?
    end
  end
end

module Krikri
  # Ansible's own filters, registered directly on the krikri-jinja engine
  # shared by the module-level `render` / `evaluate_expression` helpers, so
  # expression evaluation and template rendering resolve the same names with
  # the same semantics. This is the first batch: the filters whose behavior is
  # pure value shaping and is already implemented against JSON::Any in
  # FilterCore, with no Ansible-lookup or register-result dependencies.
  module KrikriJinjaFilters
    # A deferred container member reaches the engine as DeferredUndefined
    # (see JinjaRenderer.engine_value_from_json); JSON-level filters and
    # tests see the raw template text the lazy container used to expose, so
    # an untouched member stays lazy and any real consumption is caught by
    # the existing deferred-leaf leak guards (issue #3075).
    private def self.jsonify_deferred(value : KrikriJinja::AnyValue) : JSON::Any
      KrikriJinja.to_json_any(VariableSubstitutor::JinjaRenderer.restore_deferred_members(value))
    end

    def self.register_json_filter(name : String, &block : KrikriJinja::JsonFilterFn) : KrikriJinja::Engine
      KrikriJinja.register_default_filter(name) do |value, args, kwargs, _ctx|
        result = block.call(
          jsonify_deferred(value),
          args.map { |arg| jsonify_deferred(arg) },
          kwargs.transform_values { |arg| jsonify_deferred(arg) }
        )
        KrikriJinja.from_json_any(result)
      end
    end

    def self.register_json_test(name : String, &block : KrikriJinja::JsonTestFn) : KrikriJinja::Engine
      KrikriJinja.register_default_test(name) do |value, args, kwargs, _ctx|
        block.call(
          jsonify_deferred(value),
          args.map { |arg| jsonify_deferred(arg) },
          kwargs.transform_values { |arg| jsonify_deferred(arg) }
        )
      end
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

    def self.any_list(items : Array(String)) : Array(JSON::Any)
      items.map { |item| JSON::Any.new(item) }
    end

    # uri.py's is_uri/is_urn/is_url verdicts over Python's own urlparse
    # semantics (see the register_tests comment for the live-verified
    # shape matrix). *want* is the test name asked: "uri" accepts any
    # parseable string, "urn" additionally filters the lowercased `urn`
    # scheme, and "url" requires a non-empty netloc or a `file` scheme.
    # *schemes* is the optional first argument (Python's `in` check).
    def self.uri_test(name : String, value : JSON::Any, schemes : JSON::Any?) : Bool
      text = case raw = value.raw
             when Nil    then ""
             when String then raw
             else             return false
             end
      parsed = uri_test_parse(text)
      return false unless parsed
      scheme, netloc = parsed
      if schemes
        member = case wanted = schemes.raw
                 when String then wanted.includes?(scheme) # Python `in` on a string is substring
                 when Array  then wanted.any? { |entry| entry.raw.as?(String) == scheme }
                 else             return false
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
    # urlparse raises (the two shapes that actually do: an unbracketed
    # IPv6 netloc and an NFKC-invalid character in one). ASIIC tab/CR/LF
    # are stripped throughout first, like urllib does since its CVE fix.
    def self.uri_test_parse(text : String) : {String, String}?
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
      return nil if netloc.includes?('[') && !netloc.includes?(']')
      return nil if netloc.each_char.any? { |char| char.to_s.unicode_normalize(:nfkc) != char.to_s }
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
    # own engine - the test-side twin of Krikri::UnknownFilter (Aisbergg.
    # networkmanager's `value is list`, round 2300110).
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

    private def self.subelements_walk(elements : Array(JSON::Any), fields : Array(String),
                                      skip_missing : Bool, results : Array(JSON::Any)) : Nil
      field = fields[0]? || return
      elements.each do |element|
        found = element.as_h?.try(&.[field]?)
        unless found
          next if skip_missing
          raise KrikriJinja::TemplateError.new("subelements: element missing key '#{field}': #{element.to_json}", 0)
        end
        if fields.size > 1
          subelements_walk(found.as_a? || [] of JSON::Any, fields[1..], skip_missing, results)
        elsif items = found.as_a?
          items.each { |item| results << JSON::Any.new([element, item]) }
        else
          results << JSON::Any.new([element, found])
        end
      end
    end

    # The test name a krikri-jinja "unknown test" error names, if any.
    def self.unknown_test_name(error : KrikriJinja::TemplateError) : String?
      message = error.message || return nil
      return nil unless message.includes?("unknown test")
      message.split('"')[1]?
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
    # report it.
    def self.py_type_name(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then Krikri.bigint_digits(raw) ? "int" : "str"
      when Array   then "list"
      else              "dict"
      end
    end

    # ansible's task-argument templating hands every collection operand to a
    # filter as a lazy container, so a filter's own TypeError names that
    # class where krikri's JSON model has only the plain collection:
    # `[1] | dict2items` reports _AnsibleLazyTemplateList in 2.21.6, never
    # list (issue #2731). Scalars keep their plain Python type name.
    private def self.lazy_container_simple_name(value : JSON::Any) : String
      case value.raw
      when Array then "_AnsibleLazyTemplateList"
      when Hash  then "_AnsibleLazyTemplateDict"
      else            py_type_name(value)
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
    # true/false keyword sets - bools are ints in Python, so `str(True)`
    # lands on "true" - and anything else is matched as the raw object in
    # `v in {set}` / `v == 1`, where only a float equal to 1 satisfies the
    # fallback (1.0 -> True) and a list raises TypeError in the set
    # membership check (caught as False). Every value that reaches the
    # fallback instead of an early keyword return ALSO emits core's
    # deprecation (removed in ansible-core 2.23), observed against real
    # ansible-playbook 2.19: `{{ 1 | bool }}` -> True, `{{ 1.0 | bool }}`
    # -> True with "coerced invalid value 1.0 (float)".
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
      when Nil                     then "NoneType"
      when Bool                    then "bool"
      when Int64                   then "int"
      when Float64                 then "float"
      when String                  then "str"
      when Array                   then "list"
      when Hash                    then "dict"
      when KrikriJinja::TupleValue then "tuple"
      else                              raw.class.to_s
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
      when BoundMethodValue                then "method"
      when KrikriJinja::SimpleCallable     then raw.name
      when JinjaDateTime::DateTime         then "datetime"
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
    # the task fails inside the filter with the RepresenterError's own
    # two-argument repr, so `{{ '<b>' | safe | to_nice_yaml }}` never
    # renders. A Markup nested anywhere in the structure fails the same way
    # (live-verified vs 2.21.6, issue #2890), which is why the whole boxed
    # value is walked - the JSON-level registration could only ever see the
    # demoted plain str.
    private def self.reject_markup_for_yaml(value : KrikriJinja::AnyValue, name : String) : Nil
      markup = first_markup(value) || return
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", default_plugin_name(name),
          "('cannot represent an object', Markup(#{Krikri::PythonRepr.string(markup.value)}))"), 0)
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

    # Jinja2's do_filesizeformat body: `float(value)` is done by the caller
    # (string operands), and ints keep the operand's own text there. The
    # byte count is compared as a float, so `1.5` reports "1 Bytes" while a
    # literal `1` reports "1 Byte" - the exact split real has.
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
          raise KrikriJinja::TemplateError.new(
            "The filter plugin '#{default_plugin_name(name)}' failed: " \
            "#{default_boolean_failure(boolean.raw)}", 0)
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

    # str.split's own TypeError/ValueError surface wrapped the way
    # ansible names the filter plugin (issue #2724).
    private def self.raise_split_error(detail : String) : NoReturn
      raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", "ansible.builtin.split", detail), 0)
    end

    private def self.split_maxsplit(value : JSON::Any?) : Int64
      return -1_i64 unless value
      case raw = value.raw
      when Nil     then -1_i64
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
    # wrapper for a list/dict value (live-verified vs 2.21.6).
    private def self.split_operand_type(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "_AnsibleTaggedFloat"
      when Array   then "_AnsibleLazyTemplateList"
      when Hash    then "_AnsibleLazyTemplateDict"
      when String  then Krikri.bigint_digits(raw) ? "int" : "str"
      else              py_type_name(value)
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
      case raw = value.raw
      when String
        # A BIGINT_SENTINEL_PREFIX-marked string is an integer too wide for
        # Int64 (issue #699); Python str(int) is the bare decimal digits, and
        # real's string/hash filters (to_uuid, md5, sha1, quote, b64encode,
        # human_to_bytes, checksum, ...) pass the int through str()/to_text()
        # before hashing or quoting it (issue #3041).
        Krikri.bigint_digits(raw) || raw
      when Nil            then "None"
      when Bool           then raw ? "True" : "False"
      when Int64, Float64 then raw.to_s
      else                     value.to_json
      end
    end

    # ansible-core's mandatory() uses its msg argument verbatim when it is
    # truthy, and otherwise quotes the UNDEFINED variable's name - for a
    # missing attribute that is the attribute, not the root object
    # (`d.nope` reports "'nope'", live-verified vs 2.21.6).
    private def self.mandatory_message(undefined : KrikriJinja::Undefined,
                                       msg : KrikriJinja::AnyValue?) : String
      if (given = msg.try(&.raw)) &&
         !(given.nil? || given == false || (given.is_a?(String) && given.empty?))
        return given.to_s
      end
      "Mandatory variable '#{mandatory_undefined_name(undefined)}' not defined."
    end

    # The name to quote: the undefined's own, or - for a deferred leaf the
    # template scope loaded with a full message as its hint - the name that
    # hint names.
    private def self.mandatory_undefined_name(undefined : KrikriJinja::Undefined) : String
      if (name = undefined.name)
        return name
      end
      if (hint = undefined.hint) && (match = hint.match(/\A'([^']*)' is undefined\z/))
        return match[1]
      end
      "value"
    end

    # LooseVersion component parse for the `version` test -
    # ansible-core's version comparison walks distutils LooseVersion's
    # component list: digit runs become ints, [a-z]+ runs stay strings,
    # literal dots are kept as components, and EVERYTHING else is
    # dropped. List comparison: prefix-exhaustion is less, and the first
    # int-vs-str mismatch is a TypeError ("'<' not supported between
    # instances of 'str' and 'int'" - always '<', Python list ordering
    # bottoms out in __lt__ no matter which operator was asked for).
    def self.loose_version_components(s : String) : Array(Int64 | String)
      parts = [] of Int64 | String
      s.scan(/\d+|[a-z]+|\./).each do |match|
        text = match[0]
        parts << (text.matches?(/\d+/) ? text.to_i64 : text)
      end
      parts
    end

    def self.compare_versions(a : String, b : String) : Int32
      a_parts = loose_version_components(a)
      b_parts = loose_version_components(b)
      Math.max(a_parts.size, b_parts.size).times do |i|
        x = a_parts[i]?
        y = b_parts[i]?
        return -1 if x.nil?
        return 1 if y.nil?
        x_int = x.is_a?(Int64)
        y_int = y.is_a?(Int64)
        cmp = if x_int == y_int
                x_int ? (x.as(Int64) <=> y.as(Int64)) : (x.as(String) <=> y.as(String))
              else
                raise KrikriJinja::TemplateError.new(
                  "Version comparison failed: '<' not supported between instances of '#{x_int ? "int" : "str"}' and '#{y_int ? "int" : "str"}'", 0
                )
              end
        return cmp unless cmp == 0
      end
      0
    end

    def self.version_test(target : String, compare_to : String, operator : String) : Bool
      cmp = compare_versions(target, compare_to)
      case operator
      when "==", "=", "eq"  then cmp == 0
      when "!=", "<>", "ne" then cmp != 0
      when "<", "lt"        then cmp < 0
      when "<=", "le"       then cmp <= 0
      when ">", "gt"        then cmp > 0
      when ">=", "ge"       then cmp >= 0
      else                       false
      end
    end

    # A registered async/connection result's integer-or-bool flag.
    def self.async_field_truthy?(value : JSON::Any, field : String) : Bool
      case raw = value.as_h?.try(&.[field]?).try(&.raw)
      when Bool         then raw
      when Int64, Int32 then raw != 0
      else                   false
      end
    end

    def self.mountpoint?(path : String) : Bool
      Process.run("mountpoint", ["-q", path]).success?
    rescue
      false
    end

    URN_PATTERN = /^urn:[a-zA-Z0-9][a-zA-Z0-9-]{0,31}:[a-zA-Z0-9()+,\-.:=@;$_!*'%\/?#]+$/i
    URL_PATTERN = /\A[a-zA-Z][a-zA-Z0-9+.\-]*:\/\/\S+\z/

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

    private def self.divisibleby_truthy?(raw_value : KrikriJinja::AnyValue,
                                         raw_args : Array(KrikriJinja::AnyValue),
                                         raw_kwargs : Hash(String, KrikriJinja::AnyValue)) : Bool
      return false if raw_value.raw.is_a?(KrikriJinja::Undefined)
      divisor = (raw_args[0]? || raw_kwargs["num"]? || KrikriJinja::AnyValue.new(nil)).raw
      value = raw_value.raw
      if value.is_a?(String) || value.is_a?(KrikriJinja::Markup)
        text = value.is_a?(KrikriJinja::Markup) ? value.value : value.as(String)
        if text.scan(/(?<!%)%(?!%)/).empty?
          raise KrikriJinja::TemplateError.new("not all arguments converted during string formatting", 0)
        end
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

    # Ansible's own tests (ansible.builtin), which Jinja2 does not ship.
    def self.register_tests : Nil
      KrikriJinja.register_default_test("divisibleby") do |raw_value, raw_args, raw_kwargs, _ctx|
        divisibleby_truthy?(raw_value, raw_args, raw_kwargs)
      end
      {"version", "version_compare"}.each do |test_name|
        # Raw-value registration instead of register_default_json_test: the
        # JSON wrapper coerces a lenient Undefined operand to null, so the test
        # could only report it as "Input version value cannot be empty". Real
        # ansible-playbook 2.19 names the missing variable instead: for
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
            # the full validation-order pinning against 2.19.11): trailing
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
            fail_test.call("version_compare() got an unexpected keyword argument '#{unknown}'") if unknown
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
            left = value.raw.is_a?(Hash) || value.raw.is_a?(Array) ? ResultDisplay.python_repr(value) : py_str(value)
            fail_test.call("Version parameter to compare against cannot be empty") unless py_truthy(compare_to)
            compare_text = py_str(compare_to)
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

      # `regex`/`search` match anywhere, `match` anchors at the start
      # (Python's re.search / re.match).
      {"regex", "search", "match"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, args, kwargs|
          pattern = py_str(args[0]? || kwargs["pattern"]? || JSON::Any.new(""))
          options = Regex::Options::None
          options |= Regex::Options::IGNORE_CASE if (args[1]? || kwargs["ignorecase"]?).try { |flag| py_truthy(flag) }
          # Python's re.M (what Ansible's test kwargs build) only moves
          # ^/$ to line boundaries; `.` must NOT cross newlines. Crystal's
          # Regex::Options::MULTILINE maps to PCRE MULTILINE|DOTALL (Ruby
          # semantics), so MULTILINE_ONLY is the Python-equivalent here.
          options |= Regex::Options::MULTILINE_ONLY if (args[2]? || kwargs["multiline"]?).try { |flag| py_truthy(flag) }
          # re.match only ever anchors the START of the subject, even under
          # re.M - an outer `^` would become "any line start" once the
          # multiline flag is set, so this wrap has to be `\A`.
          pattern = "\\A(?:#{pattern})" if test_name == "match"
          !!(py_str(value) =~ VariableSubstitutor::FilterEngine.cached_regex(pattern, options))
        end
      end

      KrikriJinjaFilters.register_json_test("any") { |value, _args, _kwargs| (value.as_a? || [] of JSON::Any).any? { |item| py_truthy(item) } }
      KrikriJinjaFilters.register_json_test("all") { |value, _args, _kwargs| (value.as_a? || [] of JSON::Any).all? { |item| py_truthy(item) } }
      KrikriJinjaFilters.register_json_test("truthy") { |value, _args, _kwargs| py_truthy(value) }
      KrikriJinjaFilters.register_json_test("falsy") { |value, _args, _kwargs| !py_truthy(value) }

      {"subset", "issubset"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, args, _kwargs|
          other = args[0]?.try(&.as_a?) || [] of JSON::Any
          (value.as_a? || [] of JSON::Any).all? { |item| other.includes?(item) }
        end
      end
      {"superset", "issuperset"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, args, _kwargs|
          target = value.as_a? || [] of JSON::Any
          (args[0]?.try(&.as_a?) || [] of JSON::Any).all? { |item| target.includes?(item) }
        end
      end

      # `contains(item)`: Python's `item in value` for the value's shape.
      KrikriJinjaFilters.register_json_test("contains") do |value, args, _kwargs|
        other = args[0]? || JSON::Any.new(nil)
        case raw = value.raw
        when Array  then raw.includes?(other)
        when Hash   then raw.has_key?(py_str(other))
        when String then raw.includes?(py_str(other))
        else             false
        end
      end

      # Path tests run against the controller's filesystem, like Ansible's
      # own os.path wrappers.
      KrikriJinjaFilters.register_json_test("exists") { |value, _args, _kwargs| File.exists?(py_str(value)) }
      {"file", "is_file"}.each { |name| KrikriJinjaFilters.register_json_test(name) { |value, _args, _kwargs| File.file?(py_str(value)) } }
      {"directory", "is_dir"}.each { |name| KrikriJinjaFilters.register_json_test(name) { |value, _args, _kwargs| Dir.exists?(py_str(value)) } }
      KrikriJinjaFilters.register_json_test("is_abs") { |value, _args, _kwargs| py_str(value).starts_with?("/") }
      {"link", "is_link"}.each { |name| KrikriJinjaFilters.register_json_test(name) { |value, _args, _kwargs| File.symlink?(py_str(value)) } }
      {"mount", "is_mount"}.each { |name| KrikriJinjaFilters.register_json_test(name) { |value, _args, _kwargs| mountpoint?(py_str(value)) } }
      KrikriJinjaFilters.register_json_test("link_exists") { |value, _args, _kwargs| !!File.info?(py_str(value), follow_symlinks: false) }
      {"same_file", "is_same_file"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) do |value, args, _kwargs|
          path1 = py_str(value)
          path2 = py_str(args[0]? || JSON::Any.new(""))
          File.exists?(path1) && File.exists?(path2) && File.same?(path1, path2)
        end
      end

      KrikriJinjaFilters.register_json_test("vault_encrypted") { |value, _args, _kwargs| Krikri::Vault.encrypted?(py_str(value)) }
      KrikriJinjaFilters.register_json_test("vaulted_file") do |value, _args, _kwargs|
        # Real opens the file and re-raises any OSError as its filter error
        # ("Cannot test if the file ... is a vault"), so a missing path is a
        # task failure rather than `false` (issue #2873).
        path = py_str(value)
        begin
          Krikri::Vault.encrypted?(File.read(path))
        rescue File::NotFoundError
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("test", "ansible.builtin.vaulted_file",
              "Cannot test if the file '#{path}' is a vault: " \
              "[Errno 2] No such file or directory: b'#{path}'"), 0)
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
      # Python way (`x.scheme in schemes`).
      {"uri", "urn", "url"}.each do |name|
        KrikriJinjaFilters.register_json_test(name) do |value, args, kwargs|
          KrikriJinjaFilters.uri_test(name, value, args[0]? || kwargs["schemes"]?)
        end
      end

      {"started", "timedout", "unreachable"}.each do |test_name|
        KrikriJinjaFilters.register_json_test(test_name) { |value, _args, _kwargs| async_field_truthy?(value, test_name) }
      end
      KrikriJinjaFilters.register_json_test("reachable") { |value, _args, _kwargs| !async_field_truthy?(value, "unreachable") }

      # `abs` is Ansible's path test (os.path.isabs), not a number check:
      # live-verified, `'/etc/x' is abs` is True and `5 is abs` fails the
      # task ("expected str, bytes or os.PathLike object, not int").
      KrikriJinjaFilters.register_json_test("abs") do |value, _args, _kwargs|
        unless path = value.as_s?
          raise KrikriJinja::TemplateError.new(
            "expected str, bytes or os.PathLike object, not #{value.raw.is_a?(Int64) ? "int" : value.raw.class.name.downcase}", 0
          )
        end
        path.starts_with?("/")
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
      when Array                   then KrikriJinja::AnyValue.new(raw.map { |item| tuples_to_lists(item) })
      when Hash                    then KrikriJinja::AnyValue.new(raw.transform_values { |item| tuples_to_lists(item) })
      else                              value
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
    # real netaddr accepts an int query (`| ansible.utils.ipaddr(1)` =
    # "the first usable address of the network", live-verified), so the
    # integer must reach IpAddrCore as "1" text - `&.as_s` on it was the
    # "Cast from Int64 to String failed" crash of the bersace.dockerdns
    # round (issue #335).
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

    # The community.crypto info filters take PEM TEXT; the collection's own
    # Python refuses anything else up front with "The <fqcn> input must be a
    # text type, not <python type>" before it ever looks at the PEM.
    private def self.crypto_filter_text(value : JSON::Any, name : String) : String
      value.as_s? || raise KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", name, "The #{name} input must be a text type"), 0
      )
    end

    # ansible-core 2.21's Jinja2Loader re-runs PluginLoader#__init__ with the
    # loader's own (empty) alias mapping whenever the templating engine is
    # deep-copied, so Display deprecates the instantiation of BOTH the filter
    # and test loaders. The ansible.utils filters reach that copy by handing
    # their parameters to AnsibleArgSpecValidator, whose ValidationResult
    # deep-copies them: a list/dict argument is ansible's lazy container
    # wrapper, and its __deepcopy__ copies the templar it carries - with both
    # Jinja2Loaders hanging off it. Live-verified against ansible-core 2.21.6
    # with the pinned ansible.utils 6.0.0: a list argument (from a variable or
    # a template literal) warns, a str/int one never does, and repeated calls
    # still print the pair once per run because Display dedupes identical
    # deprecation text.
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
      raise ex
    end

    # Python's TypeError names the operand's own class. Every list/dict
    # ansible hands a filter is a lazy container, so a collection operand
    # is named by that private class (live-verified vs 2.21.6 for both
    # sort and groupby, issues #2729 and #2805).
    private def self.sort_comparison_type_name(crystal_class : String) : String
      case name = crystal_class.split('(').first.strip.split("::").last
      when "String", "Markup"              then "str"
      when "Int64", "Int32", "BigIntValue" then "int"
      when "Float64"                       then "float"
      when "Bool"                          then "bool"
      when "Array"                         then "_AnsibleLazyTemplateList"
      when "TupleValue", "GroupTupleValue" then "tuple"
      when "Hash"                          then "_AnsibleLazyTemplateDict"
      when "Nil"                           then "NoneType"
      else                                      name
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

    def self.register : Nil
      KrikriJinja.default_engine.finalize = ->(value : KrikriJinja::AnyValue) { ansible_finalize(value) }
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
      # context (_jinja_bits.py passes `omit=Omit` into the Jinja globals),
      # so a `.j2` template file's `val != omit` / `x | default(omit)`
      # resolves - live-verified against 2.19.11. The expression and
      # task-param paths already resolve the name themselves
      # (JinjaVarResolver, ExpressionEvaluator, JinjaHostContext), but the
      # template ACTION plugin renders through `Engine#render_string` with
      # no resolver, so the name was simply undefined there:
      # "Failed to render template: line 0: 'omit' is undefined"
      # (Turgon37.sudoers' templates/_macros.j2, galaxyproject.slurm's
      # slurm.conf.j2/generic.conf.j2). Registered as the same sentinel
      # every other path compares against, so `val != omit` behaves the
      # same everywhere; derive_engine copies it into the template
      # plugin's own derived engine.
      KrikriJinja.default_engine.register_global("omit", Krikri::OMIT_SENTINEL)
      # `undef(hint=...)` is a Jinja GLOBAL in every templating context
      # (ansible/template/__init__.py passes it into the globals), NOT a
      # variable: roles use it as a deliberately-failing default
      # (`cert_checker_email: "{{ undef(hint='You must specify an email
      # to receive reports.') }}"`, deekayen.cert_checker, round 5460361).
      # It RETURNS a strict undefined carrying the hint as its failure
      # message - `| default('x')` still catches it ("x" renders) and
      # `is defined` is false (live-verified against 2.19.11); only a
      # bare use fails, with the hint verbatim ("Error while resolving
      # value for 'msg': You must specify an email..."), and the no-hint
      # form fails with "Mandatory variable has not been overridden".
      # Without this registration the name fell through to a missing
      # VARIABLE ("'undef' is undefined") and the role's real hint text
      # never surfaced anywhere. The value is UndefFunction (not a plain
      # registered block) because `{% set x = undef %}` stores the FUNCTION
      # itself on real - the render then refuses to finalize it - and
      # `| string` of it prints Python's function repr (issue #2815).
      KrikriJinja.default_engine.register_global("undef", KrikriJinja::AnyValue.new(UndefFunction.new))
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
      # ansible-core fails `{% for k, v in some_dict %}`, but roles that
      # pass on it in practice (jtyr.motd, jtyr.nsswitch) reach this form
      # with values Ansible keeps as pairs; keep it working.
      KrikriJinja.default_engine.dict_pair_unpacking = true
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
      # Environment.getitem, which retries an all-digit segment as an
      # INTEGER INDEX after the string lookup fails. krikri-jinja's
      # engine-side get_attr only knows dict keys and method names, so
      # map(attribute='1') over groupby's [grouper, list] pairs yielded
      # undefined for every item - and Xenion1987.user_management's
      # vars/main.yml merges its layered user lists through exactly that
      # chain, so its strict loop-source templating failed with
      # "'missing' is undefined" while ansible ran the USER task ok
      # (issue #389). Resolve segments here: engine get_attr first (dict
      # key "1", method names), then int indexing on lists and strings.
      map_attr_segment = ->(current : KrikriJinja::AnyValue, part : String) : KrikriJinja::AnyValue? do
        found = KrikriJinja.get_attr(current, part)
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

      # A missing path segment is Jinja2's undefined MARKER, and
      # ansible-core 2.19+ makes that marker STRICT: any consumer needing
      # the value (a test such as eq, bare truthiness, `| list`) fails the
      # task with the marker's own hint, "object of type '<type>' has no
      # attribute '<part>'", while `defined`/`undefined` and map's
      # `default=` still answer without touching it (live-verified vs
      # 2.21.6 for selectattr with and without a test, rejectattr,
      # map(attribute=), and dotted paths). Handing krikri-jinja's bare
      # context.undefined here instead loses both the hint and the
      # strictness, so a `selectattr('status', 'eq', 200)` over a
      # check-mode loop result - whose entries have no `status` at all,
      # uri being a module that does not support check mode - silently
      # matched nothing and the following `first` failed with "No first
      # item, sequence was empty." where real names the missing attribute
      # (issue #2380, sig-ansible.tomcat).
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
          if missing_part.matches?(/\A\d+\z/)
            context.undefined_named(missing_part, "'#{KrikriJinja.type_label(owner)} object' has no attribute #{missing_part}")
          else
            context.missing_attribute(owner, missing_part)
          end
        else
          current
        end
      end

      # map(attribute='a.b') resolves the dotted path through nested dicts:
      # Ansible gives the nested value, where krikri-jinja's map looked up
      # the literal key "a.b" and yielded undefined for every item
      # (ansible_facts.q through a registered result list, triplepoint's
      # secure_device ufw policies). The attribute forms are intercepted
      # (see attr_path_lookup for why the miss carries the marker); a
      # filter/test/none form keeps krikri-jinja's own implementation.
      original_map = KrikriJinja::BUILTIN_FILTERS["map"]
      KrikriJinja.default_engine.register_filter("map") do |value, args, kwargs, context|
        attr = kwargs["attribute"]?
        if shortcut = non_iterable_generator_result("map", value)
          shortcut
        elsif attr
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
        else
          original_map.call(value, args, kwargs, context)
        end
      end

      # selectattr/rejectattr resolve a dotted attribute path through
      # nested dicts and list indices, exactly like map's attribute form:
      # krikri-jinja's builtins looked up the literal key "a.b" and never
      # matched, so a following `first` failed with "No first item,
      # sequence was empty." (issue #127, zabbix-agent2's
      # zip-then-selectattr shape). Jinja2's make_attrgetter turns an
      # all-digit segment into an integer list index, so '1.rc' reads the
      # second list element's "rc" rather than a dict key "1". An
      # all-digit attribute on its own is just as much an index, and
      # krikri-jinja's engine-side get_attr only knows dict keys and
      # method names: `zip | selectattr('0', 'match', '^pub:')` never
      # matched, leaving buluma.zabbix_repository's verified key list
      # empty and its assertion failing (issue #2087).
      attr_path_select = ->(value : KrikriJinja::AnyValue, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue), context : KrikriJinja::Context, keep : Bool) do
        attr = args[0]?.try(&.raw.as?(String)) ||
               raise KrikriJinja::TemplateError.new("selectattr/rejectattr requires an attribute", 0)
        items = KrikriJinja.to_iterable(value)
        fname = args[1]?.try(&.raw.as?(String)) || kwargs["test"]?.try(&.raw.as?(String))
        if fname
          test = context.test(fname)
          raise KrikriJinja::TemplateError.new("unknown test #{fname.inspect}", 0) unless test
          rest = args.size > 2 ? args[2..] : [] of KrikriJinja::AnyValue
          items.select do |item|
            val = attr_path_lookup.call(item, attr, context)
            result = test.call(val, rest, kwargs, context)
            keep ? result : !result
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
            select_builtin.call(value, args, kwargs, context)
          end
        end
      end

      # sum(attribute=) resolves each item's attribute through Jinja2's
      # make_attrgetter and CONSUMES it in the reduction, so a miss fails
      # with ansible-core's marker hint rather than an operand error: real
      # 2.21.6 reports "object of type 'dict' has no attribute 'n'" for
      # `[{'n': 1}, {'m': 2}] | sum(attribute='n')` where the engine
      # reduced a bare undefined and answered "unsupported operand
      # type(s) for +" (issue #2772).
      #
      # The reduction itself is CPython's builtin sum(), i.e. operator.add
      # from the start value, so a LIST start concatenates (the shape
      # openstack.ansible-hardening's `sum(attribute='packages',
      # start=[])` relies on), a STRING start is refused by sum() itself,
      # and a DICT start has no + at all. The engine's implementation only
      # adds numbers, so a container start fell through to the hand-rolled
      # fallback and reached the task argument as JSON text where real keeps
      # the list (issue #2803).
      builtin_sum = KrikriJinja.default_engine.filters["sum"]
      KrikriJinja.register_default_filter("sum") do |value, args, kwargs, context|
        attr = kwargs["attribute"]?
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
        reduction_kwargs = attr ? kwargs.reject { |key, _| key == "attribute" } : kwargs
        start = reduction_kwargs["start"]? || args[0]?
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
        builtin_sum.call(KrikriJinja::AnyValue.new(items), args, reduction_kwargs, context)
      end

      # Jinja2's do_join is `sep.join(map(str, value))`, so a non-iterable
      # operand raises Python's TypeError, which ansible reports as the
      # filter plugin's own failure: real 2.21.6 fails `{{ 5 | join(',') }}`
      # with "The filter plugin 'ansible.builtin.join' failed: 'int' object
      # is not iterable". The engine words it with Crystal's class name and
      # no wrapper, so a template FILE render reported "Failed to render
      # template: line 0: Int64 object is not iterable" instead (issue
      # #2772). Iterables keep the engine's own implementation.
      builtin_join = KrikriJinja.default_engine.filters["join"]
      KrikriJinja.register_default_filter("join") do |value, args, kwargs, context|
        case value.raw
        when Array, KrikriJinja::GeneratorValue, String, KrikriJinja::Markup,
             KrikriJinja::TupleValue, Hash, KrikriJinja::Undefined
          builtin_join.call(value, args, kwargs, context)
        else
          raise KrikriJinja::TemplateError.new(
            "The filter plugin 'ansible.builtin.join' failed: " \
            "'#{KrikriJinja.type_label(value)}' object is not iterable", 0)
        end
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

      # Jinja2's do_groupby (ansible.builtin.groupby is sync_do_groupby) is
      # do_groupby(environment, value, attribute, default=None,
      # case_sensitive=False): the pairs are _GroupTuple namedtuples and the
      # attribute is a make_attrgetter path whose dot-separated segments each
      # go through Environment.getitem. krikri-jinja's builtin emitted plain
      # [grouper, list] lists and looked the attribute up literally, so a
      # rendered pair read "[['a', ...]]" instead of "[('a', ...)]" and
      # `groupby('n.x')` failed "'missing' is undefined" (issue #2730).
      KrikriJinja.default_engine.register_filter("groupby") do |value, args, kwargs, context|
        if unknown = kwargs.keys.find { |key| !{"attribute", "default", "case_sensitive"}.includes?(key) }
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.groupby",
              "sync_do_groupby() got an unexpected keyword argument '#{unknown}'"), 0)
        end
        if args.size > 3
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.groupby",
              "sync_do_groupby() takes from 3 to 5 positional arguments but #{args.size + 2} were given"), 0)
        end
        {"attribute" => 0, "default" => 1, "case_sensitive" => 2}.each do |name, position|
          if args[position]? && kwargs[name]?
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.groupby",
                "sync_do_groupby() got multiple values for argument '#{name}'"), 0)
          end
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
                    # fallback: the marker names the CONTAINER's internal
                    # class and says "has no element N" (live-verified vs
                    # 2.21.6, issue #2805).
                    context.undefined_named(index.to_s,
                      "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict object has no element #{index}")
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
        iterable = raw_items.is_a?(Array) || raw_items.is_a?(KrikriJinja::GeneratorValue) ||
                   raw_items.is_a?(String) || raw_items.is_a?(KrikriJinja::Markup) ||
                   raw_items.is_a?(KrikriJinja::TupleValue) || raw_items.is_a?(Hash) ||
                   raw_items.is_a?(KrikriJinja::Undefined)
        unless iterable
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

      # ansible validates default()'s `boolean` flag (jinja2's third parameter)
      # as a real bool before it does anything else
      # (`validate_arg_type('boolean', boolean, bool)` in ansible_default), so
      # a role that puts its intended fallback in that slot -
      # michaelsjp.ansible_role_bootstrap's
      # `bootstrap_hc_utils_version|default('', '0.0.3-1_all')` in its
      # hc-utils URL - fails the task with the argument's own type name
      # instead of quietly rendering the empty-string fallback (issue #2487).
      # The engine's builtin still answers every other call, so the
      # undefined/falsy rules stay the engine's own.
      override_default_filter("default")
      override_default_filter("d")

      # ternary is a PASS-THROUGH filter in real Jinja2/Ansible: the filter
      # receives its arguments as Python objects and returns one of them
      # verbatim, so an argument that is a strict Undefined (a registered
      # skipped task's missing `.stdout`, say) flows through UNCONSUMED and
      # only raises if the selection actually lands on it - verified against
      # ansible-core 2.19.11: `{{ false | ternary(skipped.stdout, 'hello') }}`
      # renders "hello", `{{ true | ternary(skipped.stdout, 'hi') }}` fails
      # with "object of type 'dict' has no attribute 'stdout'" (the same
      # laziness the `X if COND else Y` expression already has). The JSON
      # wrapper raised the moment the undefined argument crossed into the
      # filter, failing the taken-branch case (adfinis-sygroup.motd's own
      # `{{ motd_cowsay | ternary(motd_cowsay_message.stdout, motd_message) }}`
      # with motd_cowsay false). Registered as a NATIVE filter so the
      # AnyValue arguments (undefined ones included) pass through untouched;
      # only the CONDITION is consumed, exactly like real's bool(value).
      KrikriJinja.register_default_filter("ternary") do |value, args, kwargs, _ctx|
        # CPython's own signature check, with the argument names and the
        # plugin wrapper real prints: a filter that never ran is still a
        # filter PLUGIN that failed, so the task-arg chain and a .j2 template
        # alike report "The filter plugin 'ansible.builtin.ternary' failed:
        # ternary() missing 1 required positional argument: 'false_val'"
        # (issue #2771, live-verified vs 2.21.6).
        missing = [] of String
        {"true_val", "false_val"}.each_with_index do |name, index|
          missing << "'#{name}'" if args.size <= index && !kwargs.has_key?(name)
        end
        unless missing.empty?
          detail = if missing.size == 1
                     "ternary() missing 1 required positional argument: #{missing[0]}"
                   else
                     "ternary() missing 2 required positional arguments: #{missing[0]} and #{missing[1]}"
                   end
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.ternary", detail), 0)
        end
        # A LENIENT undefined condition keeps the old JSON-wrapper behavior
        # (it crossed into the filter as JSON null: the none_val branch won
        # when one was given); a STRICT one raises right here, matching
        # real's bool(undefined) inside the filter.
        lenient_undefined = value.raw.is_a?(KrikriJinja::Undefined) &&
                            !value.raw.as(KrikriJinja::Undefined).strict?
        true_val = args[0]? || kwargs["true_val"]? || KrikriJinja::AnyValue.new(nil)
        false_val = args[1]? || kwargs["false_val"]? || KrikriJinja::AnyValue.new(nil)
        none_arg = args[2]?
        next none_arg if (value.raw.nil? || lenient_undefined) && none_arg
        KrikriJinja.truthy?(value) ? true_val : false_val
      end

      # Ansible's own `comment` filter: renders a shell/config comment block
      # into the rendered output, per the chosen style (os_hardening's
      # `{{ ansible_managed | comment }}` headers are the common case).
      KrikriJinjaFilters.register_json_filter("comment") do |value, args, kwargs|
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
        style = (args[0]? || kwargs["style"]? || JSON::Any.new("plain")).as_s
        beginning, decoration, ending = case style
                                        when "erlang" then {"", "% ", ""}
                                        when "c"      then {"", "// ", ""}
                                        when "cblock" then {"/*", " * ", " */"}
                                        when "xml"    then {"<!--", " - ", "-->"}
                                        else               {"", "# ", ""}
                                        end
        decoration = (kwargs["decoration"]? || JSON::Any.new(decoration)).as_s
        beginning = (kwargs["beginning"]? || JSON::Any.new(beginning)).as_s
        ending = (kwargs["end"]? || JSON::Any.new(ending)).as_s
        prefix = (kwargs["prefix"]? || JSON::Any.new(decoration.rstrip)).as_s
        postfix = (kwargs["postfix"]? || JSON::Any.new(decoration.rstrip)).as_s
        prefix_count = (kwargs["prefix_count"]? || JSON::Any.new(1)).as_i
        postfix_count = (kwargs["postfix_count"]? || JSON::Any.new(1)).as_i

        str_beginning = beginning.empty? ? "" : "#{beginning}\n"
        str_prefix = prefix.empty? ? "" : (["#{prefix}"] * prefix_count).join('\n') + "\n"
        lines = text.split('\n')
        str_text = lines.map { |line| line.empty? ? decoration.rstrip : "#{decoration}#{line}" }.join('\n')
        str_postfix = postfix_count > 0 ? ("\n" + (["#{postfix}"] * postfix_count).join('\n')) : ""
        str_end = ending.empty? ? "" : "\n#{ending}"
        JSON::Any.new("#{str_beginning}#{str_prefix}#{str_text}#{str_postfix}#{str_end}")
      end

      # xmlattr is Jinja2's do_xmlattr (ansible.builtin.xmlattr): every value
      # that is neither None nor undefined becomes ` key="escaped"`, joined
      # by spaces and prefixed with one space unless autospace is false.
      # Never registered before, so the engine's own builtin leaked AnyValue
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

      KrikriJinjaFilters.register_json_filter("to_nice_json") do |value, _args, kwargs|
        sort_keys = kwargs["sort_keys"]? ? py_truthy(kwargs["sort_keys"]) : true
        indent = kwargs["indent"]?.try(&.as_i?) || 4
        JSON::Any.new(Krikri::PyDump.json(value, indent, sort_keys))
      end

      # lower/upper/trim/replace are krikri-jinja builtins; re-register them
      # with a strict-undefined pass-through (same interception shape as
      # selectattr/rejectattr above): Ansible passes an undefined value
      # through string filters unconsumed (verified live against 2.19 - a
      # discarded ternary branch never fails, the error only surfaces if the
      # value is actually rendered), while register_default_json_filter's
      # own to_json_any conversion would raise on the spot. A `default`
      # further down the same chain still consumes the passing undefined.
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
      # defaults a missing new to "", so `'abc' | replace('b')` silently
      # deleted the character, where real raises Python's own TypeError
      # (issue #2732). The strict-undefined pass-through above still
      # applies.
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

      # Second batch: pure string/collection shaping filters whose JSON-level
      # implementations already live in FilterCore.
      #
      # These filters read their operand through Python's str() (to_text /
      # to_bytes with nonstring='simplerepr'), so a bool has to arrive as
      # "True"/"False" and None as "None" - JSON's "true"/"false"/"" hashes
      # to a different digest and encodes to different base64 (issue #2745).
      #
      # Ansible passes an undefined value through these string filters
      # unconsumed (verified live against 2.19 with an undefined input
      # inside an unselected ternary branch), so the strict-undefined error
      # only surfaces if the value is actually rendered or consumed by a
      # later `default`. register_default_json_filter's own to_json_any
      # conversion raises for a strict Undefined before the filter body
      # runs, so the guard has to sit at the AnyValue level.
      undefined_passthrough_string_filters = Set{
        "b64encode", "basename", "dirname", "md5", "normpath", "quote",
      }
      {
        "b64encode"    => ->(s : String) { VariableSubstitutor::FilterCore.b64encode(s) },
        "urldecode"    => ->(s : String) { VariableSubstitutor::FilterCore.urldecode(s) },
        "normpath"     => ->(s : String) { VariableSubstitutor::FilterCore.normpath(s) },
        "basename"     => ->(s : String) { VariableSubstitutor::FilterCore.basename(s) },
        "dirname"      => ->(s : String) { VariableSubstitutor::FilterCore.dirname(s) },
        "win_basename" => ->(s : String) { VariableSubstitutor::FilterCore.win_basename(s) },
        "win_dirname"  => ->(s : String) { VariableSubstitutor::FilterCore.win_dirname(s) },
        "to_uuid"      => ->(s : String) { VariableSubstitutor::FilterCore.to_uuid(s) },
        "md5"          => ->(s : String) { VariableSubstitutor::FilterCore.md5(s) },
        "sha1"         => ->(s : String) { VariableSubstitutor::FilterCore.sha1(s) },
        "quote"        => ->(s : String) { Process.quote(s) },
      }.each do |name, handler|
        if undefined_passthrough_string_filters.includes?(name)
          KrikriJinja.default_engine.register_filter(name) do |value, _args, _kwargs, _ctx|
            raw = value.raw
            next value if raw.is_a?(KrikriJinja::Undefined) && raw.strict?
            KrikriJinja.from_json_any(
              JSON::Any.new(handler.call(py_str(KrikriJinja.to_json_any(value))))
            )
          end
        else
          KrikriJinjaFilters.register_json_filter(name) do |value, _args, _kwargs|
            JSON::Any.new(handler.call(py_str(value)))
          end
        end
      end

      # filesizeformat/dictsort/round are Jinja2 builtins registered for
      # their natural operand type only: a string filesizeformat or a
      # wrong-type dictsort/round made the engine raise, and the hand-rolled
      # fallback then reported "No filter named 'X'" instead of real's value
      # or plugin failure (issue #2869). Each is wrapped: filesizeformat
      # accepts a float-convertible string (Jinja's `float(value)`), while
      # dictsort/round keep the builtin for valid operands and raise real's
      # own plugin error for the rest.
      filesizeformat_builtin = KrikriJinja::BUILTIN_FILTERS["filesizeformat"]
      KrikriJinja.register_default_filter("filesizeformat") do |value, args, kwargs, context|
        if (text = value.raw.as?(String))
          bytes = text.strip.to_f64? || raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.filesizeformat",
              "could not convert string to float: #{KrikriJinja.py_repr_string(text)}"), 0)
          binary = (kwargs["binary"]? || args[0]?).try { |flag| KrikriJinja.truthy?(flag) } || false
          KrikriJinja::AnyValue.new(filesizeformat_text(bytes, binary))
        else
          filesizeformat_builtin.call(value, args, kwargs, context)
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
      # default sha1), so `'hello' | checksum('sha256')` calls a str and
      # fails with Python's "'str' object is not callable" where this
      # handler map silently ignored the argument (issue #2732). Every
      # extra argument is non-callable in template space.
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
      KrikriJinjaFilters.register_json_filter("b64decode") do |value, _args, _kwargs|
        begin
          JSON::Any.new(VariableSubstitutor::FilterCore.b64decode(py_str(value)))
        rescue ex
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.b64decode", ex.message || ""), 0)
        end
      end

      KrikriJinjaFilters.register_json_filter("expanduser") do |value, _args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.expanduser(value.to_s))
      end

      # to_uuid's namespace: positional or keyword (`to_uuid(x, ns)` /
      # `to_uuid(x, namespace=ns)` - real filter_plugin's plain second
      # parameter). Registered AFTER the batch above so this kwargs-aware
      # handler is the one the engine sees.
      KrikriJinjaFilters.register_json_filter("to_uuid") do |value, args, kwargs|
        namespace = kwargs["namespace"]? || args[0]? || JSON::Any.new("361E6D51-FAEC-444A-9079-341386DA8E2E")
        JSON::Any.new(VariableSubstitutor::FilterCore.to_uuid(py_str(value), py_str(namespace)))
      end

      # human_readable(isbits=False, unit=None) and
      # human_to_bytes(default_unit=None, isbits=False) are ports of
      # ansible-core's formatters (issue #2725): a string/None size is
      # bytes_to_human's own TypeError, a unit's first letter selects the
      # 1024 power, and human_to_bytes returns a real int.
      KrikriJinjaFilters.register_json_filter("human_readable") do |value, args, kwargs|
        isbits = py_truthy(args[1]? || kwargs["isbits"]? || JSON::Any.new(false))
        unit = (args[2]? || kwargs["unit"]?).try(&.as_s?)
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
        JSON::Any.new(VariableSubstitutor::FilterCore.commonpath(value.as_a.map(&.to_s)))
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

      # Third batch: collection filters plus Ansible's omit/mandatory/type_debug.
      KrikriJinjaFilters.register_json_filter("omit") do |value, args, _kwargs|
        drop = args.map(&.to_s)
        case raw = value.raw
        when Hash
          JSON::Any.new(raw.reject { |key, _| drop.includes?(key) })
        else
          value
        end
      end

      # A pass-through that only ever fails on a genuinely UNDEFINED value,
      # and native rather than JSON-level because a JSON filter can never see
      # that value: the conversion finalizes the undefined ("'x' is
      # undefined") before the body runs. Real hands the AnsibleUndefined to
      # the filter, whose AnsibleFilterError gets the engine's plugin wrapper
      # - a .j2 `{{ x | mandatory }}` (clutterbox.dehydrated's config.j2,
      # issue #2226) fails with "The filter plugin
      # 'ansible.builtin.mandatory' failed: Mandatory variable 'x' not
      # defined." as both the task error and its cause, never the bare
      # undefined.
      #
      # A DEFINED null still passes through and renders as an empty string
      # (issue #132): only an undefined value fails. Acceptance is limited to
      # a STRICT undefined - the lenient engine renders (variable
      # re-templating) rely on an unresolvable value staying unresolvable,
      # and their callers word the failure themselves.
      KrikriJinja.register_default_filter("mandatory") do |value, args, kwargs, _ctx|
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
      # key list rather than an empty list.
      KrikriJinjaFilters.register_json_filter("union") do |value, args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.union(VariableSubstitutor::FilterCore.to_set_items(value), args[0]?.try { |arg| VariableSubstitutor::FilterCore.to_set_items(arg) } || [] of JSON::Any))
      end

      KrikriJinjaFilters.register_json_filter("intersect") do |value, args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.intersect(VariableSubstitutor::FilterCore.to_set_items(value), args[0]?.try { |arg| VariableSubstitutor::FilterCore.to_set_items(arg) } || [] of JSON::Any))
      end

      KrikriJinjaFilters.register_json_filter("difference") do |value, args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.difference(VariableSubstitutor::FilterCore.to_set_items(value), args[0]?.try { |arg| VariableSubstitutor::FilterCore.to_set_items(arg) } || [] of JSON::Any))
      end

      KrikriJinjaFilters.register_json_filter("symmetric_difference") do |value, args, _kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.symmetric_difference(VariableSubstitutor::FilterCore.to_set_items(value), args[0]?.try { |arg| VariableSubstitutor::FilterCore.to_set_items(arg) } || [] of JSON::Any))
      end

      # path_join takes a list of components; an absolute one resets. Native
      # (not JSON-wrapped) because ansible's own path_join hands a TUPLE
      # operand straight to os.path.join: a strict undefined inside one
      # crosses the filter unconsumed and fails THERE, TypeError included in
      # the plugin wrapper ("The filter plugin 'ansible.builtin.path_join'
      # failed: expected str, bytes or os.PathLike object, not
      # UndefinedMarker", live-verified vs 2.21.6, issue #1853). The JSON
      # wrapper finalized the undefined on the way in, so the task reported
      # the attribute miss instead. A LIST literal keeps the old behavior on
      # purpose: real consumes a list literal's elements before the filter
      # runs, so there the attribute miss IS the message (also live-verified).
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
                    else
                      separator_arg.as_s? || raise_split_error(
                        "must be str or None, not #{py_type_name(separator_arg)}")
                    end
        maxsplit = split_maxsplit(args[1]? || kwargs["maxsplit"]?)
        text = value.as_s? || raise_split_error(
          "descriptor 'split' for 'str' objects doesn't apply to a '#{split_operand_type(value)}' object")
        begin
          JSON::Any.new(any_list(VariableSubstitutor::FilterCore.split_string(text, separator, maxsplit)))
        rescue ex : ArgumentError
          raise_split_error(ex.message || "empty separator")
        end
      end

      # Fourth batch: the ansible.utils ipaddr family, jmespath, and the
      # YAML/JSON conversion filters, all of which already have JSON-level
      # implementations shared with the hand-rolled FilterEngine.

      # The remaining Ansible filters keep Krikri's own JSON-level
      # implementations (FilterEngine) as the single source of truth, reached
      # through the host context's variable scope so a registered filter and
      # a hand-rolled one can never drift apart.
      %w(
        fileglob flatten
        regex_replace regex_search regex_findall regex_escape
        vault unvault splitlines
        expandvars
        map_format password_hash realpath to_json
      ).each do |filter_name|
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          host = ctx.host_context
          vars = host.is_a?(Krikri::JinjaHostContext) ? host.vars : {} of String => JSON::Any
          # ansible's to_json wraps the serializer's rejection in its own
          # filter-plugin wording, not the generic "not JSON compatible"
          # wording every other JSON-level filter failure keeps (issue
          # #2806, live-verified vs 2.21.6).
          if filter_name == "to_json" && value.raw.is_a?(Krikri::BoundMethodValue)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.to_json",
                "Object of type 'method' is not JSON serializable by the 'tagless' profile."), 0)
          end
          if filter_name == "to_json" && value.raw.is_a?(KrikriJinja::CondExprUndefined)
            raise KrikriJinja::TemplateError.new(
              PluginFailure.message("filter", "ansible.builtin.to_json",
                "Object of type 'Undefined' is not JSON serializable by the 'tagless' profile."), 0)
          end
          json_value = KrikriJinja.to_json_any(value)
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
        text = value.as_s? || raise_urlsplit_error("#{py_type_name(value).inspect} object has no attribute 'decode'")
        begin
          VariableSubstitutor::FilterCore.urlsplit(text, component, alias_name)
        rescue ex : ArgumentError
          raise_urlsplit_error(ex.message || "Invalid IPv6 URL")
        end
      end

      # Jinja2's `first`/`last`/`min`/`max` on an empty sequence produce a
      # STRICT undefined that fails only when it is USED, not when it is
      # produced - so `([] | first).name | default('NONE')` yields the
      # default instead of failing (philnewm.blender, issue #726). A
      # chainable strict undefined keeps both halves of that: `{{ [] |
      # first }}` still raises at render time, while a `.name` chain and a
      # consuming `default(...)` stay lazy. min/max carry Jinja's own
      # aggregated-item wording (krikri#2697); the engine returns the same
      # hint, but krikri's task-arg render is lenient, so only a strict
      # undefined here surfaces as the `Task failed: ...` real reports.
      {"first" => "No first item, sequence was empty.",
       "last"  => "No last item, sequence was empty.",
       "min"   => "No aggregated item, sequence was empty.",
       "max"   => "No aggregated item, sequence was empty."}.each do |filter_name, empty_hint|
        builtin = KrikriJinja.default_engine.filters[filter_name]
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          empty = case raw = value.raw
                  when Array  then raw.empty?
                  when String then raw.empty?
                  when Hash   then raw.empty?
                  else             false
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
      # real 2.21.6 fails `{{ none | list }}` and `{{ none | unique }}` with
      # "The filter plugin 'ansible.builtin.<name>' failed: 'NoneType'
      # object is not iterable". The engine's list raised a bare
      # Crystal-classed error and its unique answered an EMPTY sequence
      # (lazily, through a failing generator), both of which the task-arg
      # render's lenient retry turned into a value where real fails the
      # task (issue #2892, live-verified).
      {"list", "unique"}.each do |filter_name|
        iterable_builtin = KrikriJinja.default_engine.filters[filter_name]
        KrikriJinja.register_default_filter(filter_name) do |value, args, kwargs, ctx|
          unless iterable_filter_operand?(value)
            raise iterable_filter_failure(filter_name, value)
          end
          iterable_builtin.call(value, args, kwargs, ctx)
        end
      end

      # Jinja2's join, but with the TypeError wording ansible's filter plugin
      # reports and the plugin wrapper around it. The engine's iteration
      # guard names Crystal's class ("Nil object is not iterable") where
      # CPython says "'NoneType' object is not iterable", and a .j2 render
      # turned that into the generic "Failed to render template" instead of
      # real's crash shape (issue #2771, live-verified vs 2.21.6). Only that
      # guard is re-worded; attribute=/d= keep the engine builtin's handling.
      join_builtin = KrikriJinja.default_engine.filters["join"]
      KrikriJinja.register_default_filter("join") do |value, args, kwargs, ctx|
        begin
          join_builtin.call(value, args, kwargs, ctx)
        rescue ex : KrikriJinja::TemplateError
          unless (m = ex.raw_message.match(/\A'?([A-Za-z0-9]+)'? object is not iterable\z/))
            raise ex
          end
          python_name = case m[1]
                        when "Nil"     then "NoneType"
                        when "Bool"    then "bool"
                        when "Float64" then "float"
                        when "Int64"   then "int"
                        else                m[1]
                        end
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.join",
              "'#{python_name}' object is not iterable"), 0)
        end
      end

      # Jinja2's sort is do_sort(value, reverse=False, case_sensitive=False,
      # attribute=None), and ansible.builtin.sort exposes that signature
      # verbatim: the positional slots are real, and an unknown keyword is
      # refused by CPython before do_sort's body runs (issue #2729,
      # live-verified vs 2.21.6: `sort(by='value')` fails "do_sort() got an
      # unexpected keyword argument 'by'"). The engine builtin reads only the
      # keyword forms. The ordering is Python's sorted() too: equal keys keep
      # their original order even when reversed, and a mixed-type list is
      # refused with Python's TypeError instead of being ordered by Crystal's
      # class names (issue #2729: `[3,'a',1,'B'] | sort` fails "'<' not
      # supported between instances of 'str' and 'int'").
      KrikriJinja.register_default_filter("sort") do |value, args, kwargs, ctx|
        if unknown = kwargs.keys.find { |key| !{"reverse", "case_sensitive", "attribute"}.includes?(key) }
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.sort",
              "do_sort() got an unexpected keyword argument '#{unknown}'"), 0)
        end
        reverse = sort_flag(args[0]?, kwargs["reverse"]?)
        case_sensitive = sort_flag(args[1]?, kwargs["case_sensitive"]?)
        attribute = (args[2]? || kwargs["attribute"]?).try(&.raw.as?(String))
        items = case value.raw
                when Array, KrikriJinja::GeneratorValue, String, KrikriJinja::Markup,
                     KrikriJinja::TupleValue, Hash, KrikriJinja::Undefined
                  KrikriJinja.to_iterable(value)
                else
                  raise KrikriJinja::TemplateError.new(
                    PluginFailure.message("filter", "ansible.builtin.sort",
                      "'#{KrikriJinja.type_label(value)}' object is not iterable"), 0)
                end
        keys = items.map do |item|
          key = attribute ? (KrikriJinja.get_attr(item, attribute) || KrikriJinja::AnyValue.new(ctx.undefined)) : item
          if !case_sensitive && (text = key.raw.as?(String))
            KrikriJinja::AnyValue.new(text.downcase)
          else
            key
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

      # `subelements(obj, 'key', skip_missing=false)`: [element, subelement]
      # pairs, the filter form of `with_subelements`. A list of field names
      # descends through nested elements; a missing key raises unless
      # skip_missing is set.
      KrikriJinjaFilters.register_json_filter("subelements") do |value, args, kwargs|
        field_spec = args[0]? || kwargs["subfields"]? || JSON::Any.new(nil)
        fields = if text = field_spec.as_s?
                   [text]
                 else
                   (field_spec.as_a? || [] of JSON::Any).map { |field| field.raw.as?(String) || field.to_s }
                 end
        skip_missing = py_truthy(args[1]? || kwargs["skip_missing"]? || JSON::Any.new(false))
        results = [] of JSON::Any
        subelements_walk(value.as_a? || [] of JSON::Any, fields, skip_missing, results)
        JSON::Any.new(results)
      end

      # `shuffle(seed=None)`: Python's `Random(seed).shuffle`, bit for bit, so
      # a seeded shuffle (os_hardening's per-host password alphabet) gives
      # the permutation Ansible does.
      KrikriJinjaFilters.register_json_filter("shuffle") do |value, args, kwargs|
        items = (value.as_a? || (value.as_s? || "").chars.map { |char| JSON::Any.new(char.to_s) }).dup
        seed = args[0]? || kwargs["seed"]?
        if seed && !seed.raw.nil?
          rng = (int_seed = seed.raw.as?(Int64)) ? PyRandom.new(int_seed) : PyRandom.new(py_str(seed))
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

      {"lists_mergeby", "list_mergeby"}.each do |filter_name|
        KrikriJinjaFilters.register_json_filter(filter_name) do |value, args, kwargs|
          raise KrikriJinja::TemplateError.new("lists_mergeby: missing merge key argument", 0) if args.empty?
          VariableSubstitutor::FilterCore.lists_mergeby(
            [value] + args[0..-2], py_str(args[-1]),
            py_truthy(kwargs["recursive"]? || JSON::Any.new(false)),
            py_str(kwargs["list_merge"]? || JSON::Any.new("replace"))
          )
        end
      end

      {"zip" => false, "zip_longest" => true}.each do |filter_name, longest|
        KrikriJinjaFilters.register_json_filter(filter_name) do |value, args, kwargs|
          VariableSubstitutor::FilterCore.zip([value] + args, longest, kwargs["fillvalue"]? || JSON::Any.new(nil))
        end
      end

      KrikriJinjaFilters.register_json_filter("product") do |value, args, _kwargs|
        VariableSubstitutor::FilterCore.product([value] + args)
      end

      # Native, not JSON-level: the conversion would hand yaml.dump a plain
      # str where real refuses markupsafe's Markup (see
      # #reject_markup_for_yaml, issue #2890).
      KrikriJinja.register_default_filter("to_nice_yaml") do |value, _args, kwargs, _context|
        native = KrikriJinja.to_json_any(value)
        sort_keys = kwargs["sort_keys"]?.try { |flag| py_truthy(KrikriJinja.to_json_any(flag)) }
        indent = kwargs["indent"]?.try { |arg| KrikriJinja.to_json_any(arg).as_i? } || 4
        reject_markup_for_yaml(value, "to_nice_yaml")
        KrikriJinja::AnyValue.new(Krikri::PyDump.yaml(native, indent, false, sort_keys.nil? ? true : sort_keys))
      end

      KrikriJinjaFilters.register_json_filter("relpath") do |value, args, kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.relpath(py_str(value), py_str(args[0]? || kwargs["start"]? || JSON::Any.new("."))))
      end

      KrikriJinjaFilters.register_json_filter("log") do |value, args, kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.log(value, args[0]? || kwargs["base"]?))
      end

      KrikriJinjaFilters.register_json_filter("pow") do |value, args, kwargs|
        JSON::Any.new(VariableSubstitutor::FilterCore.pow(value, args[0]? || kwargs["x"]? || JSON::Any.new(0_i64)))
      end

      KrikriJinjaFilters.register_json_filter("combinations") do |value, args, kwargs|
        n = (args[0]? || kwargs["n"]?).try(&.as_i64?) || 2_i64
        JSON::Any.new(VariableSubstitutor::FilterCore.combinations(value.as_a? || [] of JSON::Any, n.to_i32)
          .map { |combo| JSON::Any.new(combo) })
      end

      KrikriJinjaFilters.register_json_filter("permutations") do |value, args, kwargs|
        items = value.as_a? || [] of JSON::Any
        n = (args[0]? || kwargs["n"]?).try(&.as_i64?) || items.size.to_i64
        JSON::Any.new(VariableSubstitutor::FilterCore.permutations(items, n.to_i32).map { |perm| JSON::Any.new(perm) })
      end

      KrikriJinjaFilters.register_json_filter("rekey_on_member") do |value, args, kwargs|
        VariableSubstitutor::FilterCore.rekey_on_member(
          value, py_str(args[0]? || kwargs["member"]? || JSON::Any.new("")),
          py_str(args[1]? || kwargs["duplicates"]? || JSON::Any.new("error"))
        )
      end

      KrikriJinjaFilters.register_json_filter("from_yaml_all") do |value, _args, _kwargs|
        # An already-structured value passes through unchanged (real
        # returns `data` itself) and deprecates the input, exactly like
        # from_yaml; a None input is an empty document list instead.
        if text = value.as_s?
          VariableSubstitutor::FilterCore.from_yaml_all(text)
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
          # Ansible's extract is a bare `container[item]`: Jinja's own
          # Environment.getitem swallows the LookupError and answers the
          # undefined MARKER, so a miss only fails the task where the value
          # is CONSUMED (`| join(',')` reports the getitem wording, issue
          # #1966) while a consumer that tolerates undefined drops it -
          # `map('extract', hostvars, 'expiring_certs') | select('defined')
          # | flatten | list` is `[]` and `ok` in ansible-core 2.21.6
          # (chrisvanmeer.certmonitor, issue #2340). The miss therefore
          # becomes a strict undefined carrying that wording as its hint,
          # the same shape the `undef()` global returns.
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
        base = (args[0]? || kwargs["base"]?).try do |arg|
          case arg_raw = arg.raw
          when Int64, Float64 then arg_raw.to_f
          when String         then arg_raw.to_f?
          end
        end || 2.0
        # Crystal's sqrt/pow return NaN instead of raising on a negative
        # base with no real root - that's the ValueError ansible wraps.
        result = if base == 2.0
                   Math.sqrt(num)
                 else
                   num ** (1.0 / base)
                 end
        if result.nan?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.root",
              "root() can only be used on numbers: math domain error"), 0)
        end
        JSON::Any.new(result)
      end

      # Ansible's wordwrap is jinja2's: textwrap.wrap joined by the newline
      # sequence, with break_on_hyphens on by default. The shard's splitter
      # differs (see textwrap_wrap), so this registration replaces it.
      KrikriJinjaFilters.register_json_filter("wordwrap") do |value, args, kwargs|
        width = (args[0]? || kwargs["width"]?).try(&.raw.as?(Int64)) || 79_i64
        unless width > 0
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.wordwrap",
              "invalid width #{width} (must be > 0)"), 0)
        end
        break_long_words = (arg = args[1]? || kwargs["break_long_words"]?) ? py_truthy(arg) : true
        wrapstring = (arg = args[2]? || kwargs["wrapstring"]?) ? py_str(arg) : ""
        wrapstring = "\n" if wrapstring.empty?
        break_on_hyphens = (arg = args[3]? || kwargs["break_on_hyphens"]?) ? py_truthy(arg) : true
        lines = textwrap_wrap(py_str(value), width.clamp(1_i64, Int32::MAX.to_i64).to_i32, break_long_words, break_on_hyphens)
        JSON::Any.new(lines.join(wrapstring))
      end

      # dict2items/items2dict are implemented here rather than delegated, so
      # they do not route back through the engine that called them.
      KrikriJinjaFilters.register_json_filter("dict2items") do |value, args, kwargs|
        hash = value.as_h?
        unless hash
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.dict2items",
              "dict2items requires a dictionary, got <class '#{lazy_container_qualified_name(value)}'> instead."), 0)
        end
        key_name = (args[0]? || kwargs["key_name"]?).try(&.as_s?) || "key"
        value_name = (args[1]? || kwargs["value_name"]?).try(&.as_s?) || "value"
        # A non-string key reaches the string-keyed JSON model as the
        # engine's type marker (a template dict literal, and any variable
        # whose YAML mapping key was not a string, issue #2801), and
        # ansible reports the Python key here - so decode it back.
        items = hash.map do |key, item|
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
        key_name = (args[0]? || kwargs["key_name"]?).try(&.as_s?) || "key"
        value_name = (args[1]? || kwargs["value_name"]?).try(&.as_s?) || "value"
        unless items = value.as_a?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.items2dict",
              "items2dict requires a list, got <class '#{lazy_container_qualified_name(value)}'> instead."), 0)
        end
        result = {} of String => JSON::Any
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
          # A JSON object's keys are always strings, so the integer type
          # Python keeps for `{1: 'x'}` has to travel as the engine's key
          # marker; the renderers decode it back to a bare int while JSON
          # wire output still quotes it (issue #2770). Other key types keep
          # their previous text form.
          key_text = if entry_key.raw.is_a?(Int64) || Krikri.bigint_digits(entry_key)
                       KrikriJinja.dict_key(KrikriJinja.from_json_any(entry_key))
                     else
                       py_str(entry_key)
                     end
          result[key_text] = entry_value
        end
        JSON::Any.new(result)
      end

      # jinja2 3.1's own `items` filter (do_items) is registered on the
      # engine but words a non-mapping operand its own way, so the failure
      # never carried Ansible's plugin wrapper and the task-argument
      # evaluator fell back to the hand-rolled chain, which does not know
      # the name and reported "No filter named 'items'." instead (issue
      # #2731). Re-registered natively over the engine's own block so the
      # mapping path (tuple pairs, decoded integer keys) stays untouched.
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
          if hash.nil? && {"failed", "succeeded", "changed", "skipped"}.includes?(test_name)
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
            async_field_truthy?(result, "finished")
          when "changed"
            # A looped result is changed when any of its items is.
            py_truthy(hash["changed"]? || JSON::Any.new(false)) ||
              (hash["results"]?.try(&.as_a?) || [] of JSON::Any).any? { |item| py_truthy(item.as_h?.try(&.["changed"]?) || JSON::Any.new(false)) }
          else
            py_truthy(hash[test_name]? || JSON::Any.new(false))
          end
        end
      end

      # The ansible.utils ipaddr family is registered under its FQCN
      # spelling only. The engine resolves a dotted filter name both by
      # exact key and (2+ dots) by its trailing segment, but the BARE
      # spelling must NOT resolve: bare `ipaddr` is not a core filter, and
      # real ansible-core fails it ("Syntax error in template: No filter
      # named 'ipaddr'.") even with ansible.utils installed - bersace.dockerdns
      # round, issue #335. Same treatment ipwrap's bare spelling gets
      # (issue #134). The engine's own unknown-filter error flows into
      # JinjaRenderer/template_action_plugin's "No filter named" wording,
      # so no krikri-side gate is needed here.
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipaddr") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        IpAddrCore.ipaddr(value, ipaddr_query_text(args[0]?))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipv4") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        IpAddrCore.ipaddr(value, ipaddr_query_text(args[0]?), 4, "ipv4")
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipv6") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        IpAddrCore.ipaddr(value, ipaddr_query_text(args[0]?), 6, "ipv6")
      end

      # The ansible.netcommon spellings of this family are deliberately NOT
      # registered: the release krikri pins (8.1.0) ships no ipaddr plugin
      # and no onward redirect to ansible.utils, so real ansible-core fails
      # every one of them - including a name its compiler resolves inside a
      # never-executed for loop, which is how udienz.bind's
      # etc_named.conf.j2 failed where krikri rendered (issues #2064 and
      # #2499). A controller carrying a newer netcommon resolves the FQCN
      # through that release's own redirect; that is a controller-version
      # difference krikri's baked tables cannot follow either way.
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipsubnet") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        IpAddrCore.ipsubnet(value, ipaddr_query_text(args[0]?), ipaddr_query_text?(args[1]?))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ipmath") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        amount = args[0]?.try(&.as_i?)
        raise KrikriJinja::TemplateError.new("You must pass an integer for arithmetic", 0) unless amount
        IpAddrCore.ipmath(value, amount)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.next_nth_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        offset = args[0]?.try(&.as_i?)
        raise KrikriJinja::TemplateError.new("Must pass in an integer", 0) unless offset
        IpAddrCore.next_nth_usable(value, offset)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.previous_nth_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        offset = args[0]?.try(&.as_i?)
        raise KrikriJinja::TemplateError.new("Must pass in an integer", 0) unless offset
        IpAddrCore.previous_nth_usable(value, offset)
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.network_in_network") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        IpAddrCore.network_in_network(value, args[0]? || JSON::Any.new(nil))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.network_in_usable") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        IpAddrCore.network_in_usable(value, args[0]? || JSON::Any.new(nil))
      end

      KrikriJinjaFilters.register_json_filter("ansible.utils.ip4_hex") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        IpAddrCore.ip4_hex(value, ipaddr_query_text(args[0]?))
      end

      # nthhost's query is a string in the plugin's argspec but real
      # ansible accepts an int too; ipaddr_query_text turns both into
      # the text the core parses (same treatment ip4_hex gets).
      KrikriJinjaFilters.register_json_filter("ansible.utils.nthhost") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: false)
        IpAddrCore.nthhost(value, ipaddr_query_text(args[0]?))
      end

      # Real resolves the FQCN against the installed ansible.utils
      # collection (Anthony25.postfix's postfix_mynetworks maps its
      # addresses through it, issue #1591); the bare `ipwrap` spelling
      # stays unknown, exactly like ipaddr (#134).
      KrikriJinjaFilters.register_json_filter("ansible.utils.ipwrap") do |value, args, kwargs|
        emit_loader_alias_deprecations(value, args, kwargs, mapping_value_rejected: true)
        IpAddrCore.ipwrap(value, ipaddr_query_text(args[0]?))
      end

      # community.crypto's content-only filters (issue #2240). They run on
      # the CONTROLLER over PEM text, so unlike the collection's modules
      # there is nothing to upload - the values come from the same
      # X509CertInfo helper the info modules use (see crypto_filter_core).
      # Only the FQCN spellings resolve, exactly like the ansible.utils
      # family above: real 2.21.6 with community.crypto 3.1.1 installed
      # refuses a bare `split_pem` with "No filter named 'split_pem'.".
      KrikriJinjaFilters.register_json_filter("community.crypto.split_pem") do |value, _args, _kwargs|
        unless text = value.as_s?
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.crypto.split_pem",
              "The community.crypto.split_pem input must be a text type"), 0
          )
        end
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

      KrikriJinjaFilters.register_json_filter("community.crypto.openssl_privatekey_info") do |value, _args, kwargs|
        name = "community.crypto.openssl_privatekey_info"
        text = crypto_filter_text(value, name)
        info = Krikri::CryptoFilterCore.openssl_privatekey_info(
          text,
          kwargs["passphrase"]?.try(&.as_s?),
          kwargs["return_private_key_data"]?.try(&.raw) == true
        )
        unless info
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", name, Krikri::CryptoFilterCore::PEM_LOAD_ERROR), 0
          )
        end
        JSON::Any.new(info)
      end

      KrikriJinjaFilters.register_json_filter("json_query") do |value, args, _kwargs|
        expression = args[0]?.try(&.as_s) || ""
        begin
          Krikri::JMESPath.evaluate_json_query(expression, value)
        rescue ex : Krikri::JMESPath::QueryError
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "community.general.json_query", ex.message || ""), 0)
        end
      end

      # Native for the same reason as to_nice_yaml above (issue #2890).
      KrikriJinja.register_default_filter("to_yaml") do |value, _args, _kwargs, _context|
        reject_markup_for_yaml(value, "to_yaml")
        KrikriJinja::AnyValue.new(Krikri::PyDump.yaml(KrikriJinja.to_json_any(value), 2, nil))
      end

      KrikriJinjaFilters.register_json_filter("from_json") do |value, _args, _kwargs|
        text = value.to_s
        begin
          # BigJson, not plain JSON.parse: Python's json.loads accepts
          # the bare `NaN`/`Infinity`/`-Infinity` constants and integers
          # wider than Int64, and the hand-rolled FilterCore.from_json
          # already parses both - a strict parse here made the STRUCTURED
          # evaluation bail to the text fallback mid-template (issue
          # #3111: `{{ '{"a": Infinity}' | from_json }}` ended up as
          # sentinel text instead of a dict of floats).
          Krikri::BigJson.parse(text)
        rescue JSON::ParseException
          # json.loads' own wording, so the failure reads the same as
          # ansible's from_json filter (see Krikri::PyJson).
          raise KrikriJinja::TemplateError.new(Krikri::PyJson.error_message(text), 0)
        end
      end

      KrikriJinjaFilters.register_json_filter("from_yaml") do |value, _args, _kwargs|
        # An already-structured value passes through unchanged, and
        # ansible-core 2.21 deprecates being handed one at all (see
        # VarSubstitutor#emit_non_string_filter_deprecation). A None input
        # returns before the warning in real.
        unless text = value.as_s?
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

      # Re-registering over the engine's own `batch`: its Array#each_slice
      # grouping cannot reproduce Jinja's do_batch, which compares
      # len(tmp) to the argument on every item. A zero linecount therefore
      # yields the leading empty batch and then the whole input, while a
      # negative or non-integer one never matches and leaves a single
      # batch - and an empty input yields nothing at all (live-verified
      # against ansible-core 2.21.6 + Jinja 3.1.6, where the issue's
      # negative-size expectation does not hold either).
      KrikriJinja.register_default_filter("batch") do |value, args, kwargs, _c|
        linecount = args[0]? || kwargs["linecount"]?
        unless linecount
          raise KrikriJinja::TemplateError.new(
            PluginFailure.message("filter", "ansible.builtin.batch",
              "do_batch() missing 1 required positional argument: 'linecount'"), 0)
        end
        fill_with = args[1]? || kwargs["fill_with"]?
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

      # Re-registering over the engine's own `indent` (whose non-string guard
      # hardcodes 'int' as the failing operand type) because real ansible-core
      # 2.19 names the INPUT's actual Python type in the failure: `{{ none |
      # indent(2) }}` fails "unsupported operand type(s) for +=: 'NoneType'
      # and 'str'", a number fails 'int'/'float', a container 'list'/'dict'
      # (live-verified against 2.19.11). The success path below stays
      # identical to the engine's own filter; only the failure's type name
      # changes (issue #115).
      KrikriJinja.register_default_filter("indent") do |v, args, kwargs, _c|
        # Jinja 3 (the release ansible-core 2.21 ships) renamed do_indent's
        # `indentfirst` keyword to `first` without keeping the old name, so
        # `indent(width=2, indentfirst=False)` never reaches do_indent's
        # body: CPython rejects the call itself and real fails the task
        # with that TypeError (round 29936591,
        # Rheinwerk.update_consul_config's services.json.j2). The keyword
        # check has to come before the operand check for the same reason -
        # the call is refused before any of its body runs.
        if unknown = kwargs.keys.find { |key| !{"width", "first", "blank"}.includes?(key) }
          raise KrikriJinja::TemplateError.new("do_indent() got an unexpected keyword argument '#{unknown}'", 0)
        end
        unless v.raw.is_a?(String) || v.raw.is_a?(KrikriJinja::Markup)
          raise KrikriJinja::TemplateError.new(
            "unsupported operand type(s) for +=: '#{py_raw_type_name(v.raw)}' and 'str'", 0)
        end
        amount = (args[0]?.try(&.raw.as?(Int64)) || kwargs["width"]?.try(&.raw.as?(Int64)))
        if args[0]? && amount.nil?
          raise KrikriJinja::TemplateError.new("can't multiply sequence by non-int of type '#{args[0].raw.class}'", 0) unless args[0].raw.is_a?(String)
          next v if v.raw.is_a?(KrikriJinja::Markup)
          next KrikriJinja::AnyValue.new(KrikriJinja.stringify(v))
        end
        amount ||= 4i64
        first = (kwargs["first"]? || KrikriJinja::AnyValue.new(false)).raw == true || args[1]?.try(&.raw) == true
        blank = (kwargs["blank"]? || args[2]? || KrikriJinja::AnyValue.new(false)).raw == true
        if amount <= 0
          KrikriJinja::AnyValue.new(KrikriJinja.stringify(v))
        else
          prefix = first ? " " * amount : ""
          lines = KrikriJinja.stringify(v).split('\n')
          lines_out = [prefix + lines[0]]
          lines_out.concat(lines[1..].map { |line| (!blank && line.empty?) ? line : (" " * amount) + line })
          KrikriJinja::AnyValue.new(lines_out.join('\n'))
        end
      end

      # Jinja's `attr` IS Python's getattr: it reads the object's
      # ATTRIBUTES and never falls back to its items. The engine's own
      # registration resolves a mapping operand like `map(attribute=)`, so
      # `{{ {'a': {'b': 1}} | attr('a') | attr('b') }}` answered undefined
      # where real 2.21.6 fails the task with "object of type 'dict' has no
      # attribute 'a'" (issue #2768). Re-registered with Python's own
      # per-type attribute tables: a dict/list attribute is one of its
      # METHODS (so a mapping key is a miss, and `attr('items')` yields the
      # bound method real hands back), int's real/imag/numerator/
      # denominator are plain values, and a miss is the STRICT marker
      # carrying getattr's message, so `| default(...)` and `is defined`
      # still answer without consuming it (live-verified vs 2.21.6).
      KrikriJinja.register_default_filter("attr") do |v, args, kwargs, _c|
        # do_attr(environment, obj, name) is a plain Python function, so
        # CPython's call binding runs before its body: an unexpected
        # keyword, a duplicate `name`, then the positional count.
        if unknown = kwargs.keys.find { |key| key != "name" }
          attr_raise("do_attr() got an unexpected keyword argument '#{unknown}'")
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
          next found
        end
        missing = KrikriJinja::StrictUndefined.new(name, chainable: true)
        missing.hint = Krikri::AttributeMissWording.attribute_miss_wording(attr_operand_type_name(operand_raw), name)
        KrikriJinja::AnyValue.new(missing)
      end
      guard_deferred_leaf_filters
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
    ATTR_DICT_BOUND_METHODS = %w[get items pop popitem setdefault values]
    ATTR_LIST_BOUND_METHODS = %w[pop]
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
        KrikriJinja.default_engine.register_filter(name) do |value, args, kwargs, context|
          raise_deferred_leaf(value)
          args.each { |arg| raise_deferred_leaf(arg) }
          builtin.call(value, args, kwargs, context)
        end
      end
    end

    private def self.raise_deferred_leaf(value : KrikriJinja::AnyValue, member : Bool = false) : Nil
      case raw = value.raw
      when Array                   then raw.each { |item| raise_deferred_leaf(item, true) }
      when Hash                    then raw.each_value { |item| raise_deferred_leaf(item, true) }
      when KrikriJinja::TupleValue then raw.items.each { |item| raise_deferred_leaf(item, true) }
      when Krikri::DeferredUndefined
        raise UndefinedVariableError.new(raw.hint || "'undefined' is undefined")
      when String
        if member && (message = VarSubstitutor.deferred_leaf_message(raw))
          raise UndefinedVariableError.new(message)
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
        found = attr_dict_method(raw, name) || KrikriJinja.get_attr(value, name)
        return nil unless found
        ATTR_DICT_BOUND_METHODS.includes?(name) ? attr_bound_method(value, found, name) : found
      when Array
        return nil unless ATTR_LIST_ATTRIBUTES.includes?(name)
        found = attr_list_method(raw, name) || KrikriJinja.get_attr(value, name)
        return nil unless found
        ATTR_LIST_BOUND_METHODS.includes?(name) ? attr_bound_method(value, found, name) : found
      when String
        return nil if ATTR_NON_PYTHON_ATTRIBUTES.includes?(name)
        KrikriJinja.get_attr(value, name)
      when KrikriJinja::Markup
        return nil if ATTR_NON_PYTHON_ATTRIBUTES.includes?(name)
        KrikriJinja.get_attr(KrikriJinja::AnyValue.new(raw.value), name)
      when Int64
        attr_int_attribute(KrikriJinja::AnyValue.new(raw), name)
      when Bool
        # bool is an int subclass in Python, so `true | attr('real')` is 1.
        attr_int_attribute(KrikriJinja::AnyValue.new(raw ? 1_i64 : 0_i64), name)
      when KrikriJinja::BigIntValue
        case name
        when "real", "numerator" then value
        when "imag"              then KrikriJinja::AnyValue.new(0i64)
        when "denominator"       then KrikriJinja::AnyValue.new(1i64)
        end
      when Float64
        case name
        when "real" then value
        when "imag" then KrikriJinja::AnyValue.new(0.0)
        end
      when Nil
        nil
      else
        KrikriJinja.get_attr(value, name)
      end
    end

    # A Python-defined method of a lazy container is getattr's bound method;
    # wrapping it gives the stable repr (and the storage refusal) real
    # reports, while the call itself still forwards to the engine's own
    # implementation (issue #2806).
    private def self.attr_bound_method(value : KrikriJinja::AnyValue, found : KrikriJinja::AnyValue,
                                       name : String) : KrikriJinja::AnyValue
      target = found.raw
      return found unless target.is_a?(KrikriJinja::Callable)
      owner = value.raw.is_a?(Hash) ? "_AnsibleLazyTemplateDict" : "_AnsibleLazyTemplateList"
      KrikriJinja::AnyValue.new(
        BoundMethodValue.new(owner, KrikriJinja.stringify(value), name, target)
      )
    end

    # The dict methods the engine's attribute lookup does not implement;
    # the rest (keys/values/items/get/pop/copy/update) come from it.
    private def self.attr_dict_method(raw : Hash(String, KrikriJinja::AnyValue), name : String) : KrikriJinja::AnyValue?
      case name
      when "clear"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("clear") do |_a, _k, _c|
          raw.clear
          KrikriJinja::AnyValue.new(nil)
        end)
      when "popitem"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("popitem") do |_a, _k, _c|
          raise KrikriJinja::TemplateError.new("popitem(): dictionary is empty", 0) if raw.empty?
          key = raw.keys.last
          removed = raw.delete(key) || KrikriJinja::AnyValue.new(nil)
          pair = KrikriJinja::TupleValue.new([KrikriJinja.decode_key(key), removed])
          KrikriJinja::AnyValue.new(pair)
        end)
      when "setdefault"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("setdefault") do |call_args, _k, _c|
          raise KrikriJinja::TemplateError.new("setdefault expected at least 1 argument, got 0", 0) if call_args.empty?
          found = KrikriJinja.dict_lookup(raw, call_args[0])
          if found
            found
          else
            default = call_args[1]? || KrikriJinja::AnyValue.new(nil)
            raw[KrikriJinja.dict_key(call_args[0])] = default
            default
          end
        end)
      when "fromkeys"
        # An instance's fromkeys delegates to the class, and real's lazy
        # dict cannot be constructed that way (live-verified vs 2.21.6).
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("fromkeys") do |_a, _k, _c|
          raise KrikriJinja::TemplateError.new(
            "_AnsibleLazyTemplateDict.__init__() missing 1 required positional argument: 'contents'", 0)
        end)
      end
    end

    private def self.attr_list_method(raw : Array(KrikriJinja::AnyValue), name : String) : KrikriJinja::AnyValue?
      case name
      when "clear"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("clear") do |_a, _k, _c|
          raw.clear
          KrikriJinja::AnyValue.new(nil)
        end)
      when "copy"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("copy") do |_a, _k, _c|
          KrikriJinja::AnyValue.new(raw.dup)
        end)
      end
    end

    # int's data descriptors are values, not methods: real renders
    # `5 | attr('real')` as 5 and `5 | attr('imag')` as 0.
    private def self.attr_int_attribute(value : KrikriJinja::AnyValue, name : String) : KrikriJinja::AnyValue?
      case name
      when "real", "numerator" then value
      when "imag"              then KrikriJinja::AnyValue.new(0i64)
      when "denominator"       then KrikriJinja::AnyValue.new(1i64)
      when "bit_length"
        KrikriJinja.get_attr(value, name)
      when "conjugate"
        KrikriJinja::AnyValue.new(KrikriJinja::SimpleCallable.new("conjugate") { |_a, _k, _c| value })
      end
    end
  end
end

module KrikriJinja
  # Real prints a bound method's repr wherever the value is stringified -
  # `| string` and the storage-failure chain's innermost record alike. The
  # engine's own stringify only knows its own callable marker (<callable>),
  # so the bound-method type answers before it (issue #2806).
  def self.stringify(value : AnyValue, escape : Bool = false) : String
    if (raw = value.raw).is_a?(::Krikri::BoundMethodValue)
      return escape ? escape_html(raw.repr) : raw.repr
    end
    previous_def
  end

  # A Python method never crosses into JSON: ansible's to_json filter and
  # every storage conversion report it with the profile's own wording
  # (issue #2806, live-verified vs 2.21.6).
  def self.to_json_any(value : AnyValue) : JSON::Any
    if value.raw.is_a?(::Krikri::BoundMethodValue)
      raise ::Krikri::MethodJsonError.new
    end
    previous_def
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
