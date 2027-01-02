require "json"
require "./templated_origin_span"
require "../unsafe_values"
require "krikri-jinja/krikri_jinja"
require "../krikri_jinja_filters"
require "../jinja_host_context"
require "./filter_core"
require "time"
require "base64"
require "uri"
require "uuid"
require "openssl/digest"
require "../vault"
require "../py_random"
require "../python_filter_runner"
require "../ipaddr_core"
require "../jmespath"
require "./variable_lookup"
require "./expression_evaluator"
require "../variable_substitutor"
require "../filters/filter_names"
require "../filters/filter_dispatch"
require "../filters/filter_args"
require "../filters/filter_values"
require "../filters/filter_select"
require "../filters/filter_datetime"
require "../filters/filter_python"

module Krikri
  module VariableSubstitutor
    # FilterEngine - Applies Ansible/Jinja2-style filters to values.
    #
    # Operates on JSON::Any rather than String so a filter chain
    # (`{{ x | sort | join(',') }}`) can carry real array/hash structure
    # from one filter to the next - only the *final* result of the whole
    # chain gets stringified for template interpolation (by the caller, via
    # VariableLookup#format_value). Before this, the pipeline collapsed to a
    # String after every single filter and only ever split on the *first*
    # `|`, so `sort`'s own string-only output (`"[\"b\",\"a\"]"` as a JSON
    # string, not a real array) fed straight into `join`, which had no
    # array to actually join - chained filters were silently broken.
    class FilterEngine
      # Raised when a filter name is not implemented here (and, since
      # this engine is only ever the fallback path, not implemented by
      # the Jinja engine either) - Ansible's own "Syntax error in template:
      # No filter named 'x'." (verified against ansible-core 2.19),
      # which fails the task.
      class UnknownFilterError < Exception
        include TemplatedOriginSpan

        # The unresolved filter name, when the raise site knows it
        # structurally (see UndefinedVariableError#blamed_name, #3476).
        property blamed_name : String?

        def initialize(message : String, @blamed_name : String? = nil)
          super(message)
        end
      end

      # Raised when a role-local `filter_plugins/*.py` filter WAS found
      # and dispatched but the invocation itself failed (an exception
      # raised inside the filter). Subclasses UnknownFilterError so every
      # existing "rescue ex : UnknownFilterError" clean-task-failure site
      # catches it unchanged - but the message carries the filter's own
      # failure rather than the misleading "No filter named 'X'.":
      # Ansible fails the task with "The filter plugin 'xrt_latest'
      # failed: No XRT version found for this OS" (live-verified against
      # ansible-core 2.19, Accelize.aws_fpga round 83177), never with an
      # unknown-filter error for a filter it just successfully ran.
      class FilterFailureError < UnknownFilterError
      end

      # Raised for an `extract` getitem miss. Ansible's extract is a bare
      # `container[item]`, so Jinja's Environment.getitem swallows the
      # LookupError and answers the undefined MARKER: the miss only fails
      # where the value is CONSUMED, and a consumer that tolerates
      # undefined (`select('defined')`, `default`) drops it (issue #2340,
      # chrisvanmeer.certmonitor: `map('extract', hostvars,
      # 'expiring_certs') | select('defined') | flatten | list` renders
      # `[]` in ansible-core 2.21.6). This engine's pipeline is
      # JSON::Any-valued and cannot carry a marker through it, so the
      # miss raises here with the wording a consuming span must report
      # verbatim (issue #1966); spans whose consumer tolerates undefined
      # are refereed on the strict engine instead (see
      # VarSubstitutor#extract_miss_tolerant_value).
      class ExtractMissError < FilterFailureError
      end

      # Every filter name the hand-rolled dispatch implements, derived from
      # the ONE shared table in filters/filter_names.cr. ConditionalEvaluator's
      # compile-time filter-name pre-pass checks against this set (a `when:`
      # must hard-fail an unknown filter even when short-circuiting never
      # reaches the clause that uses it - real Jinja resolves every filter
      # name in the whole expression at compile time, before any and/or
      # evaluation). The sync spec pins this set, the dispatch branches and
      # the engine registrations to the same table.
      KNOWN_FILTER_NAMES = Krikri::FilterNames::DISPATCH_SET

      # The pre-pass's name check: true for a name this engine's own
      # dispatch implements. The caller (ConditionalEvaluator) ORs this
      # with the engine's own filter library, since #apply is only ever the
      # fallback path after the Jinja engine-native filters have had their chance.
      def self.known_filter_name?(name : String) : Bool
        KNOWN_FILTER_NAMES.includes?(name)
      end

      # The compiled-regex cache itself lives in FilterCore (both
      # evaluators share it); this delegates so every existing
      # FilterEngine.cached_regex call site keeps working.
      def self.cached_regex(pattern : String, options : Regex::Options = Regex::Options::None) : Regex
        FilterCore.cached_regex(pattern, options)
      end

      # Optional variable context, needed only to resolve a `default(...)`
      # filter's argument when it's itself a variable reference rather
      # than a literal (see the "default" case in #apply below) - every
      # other filter here is a pure JSON::Any -> JSON::Any transform with
      # no variable lookups of its own.
      def initialize(@vars : Hash(String, JSON::Any)? = nil)
      end

      # The root identifier of the filter-chain head currently being
      # evaluated (set at every chain entry point, see
      # VarSubstitutor.unsafe_root?): the unsafe gate for the leaf-level
      # renders below (strict_render_deferred_leaves, map/selectattr
      # attribute extraction) - a value resolved through an
      # execution-resolved root (registered result / set_fact / fact /
      # loop item) is never re-rendered, exactly like ansible-core's
      # AnsibleUnsafe marking. Chain argument sub-resolutions overwrite it
      # for their own (self-contained) scope; the next chain entry always
      # overwrites it before any leaf render can observe a stale value.
      @chain_root : String? = nil

      private def chain_root_unsafe? : Bool
        root = @chain_root || return false
        VarSubstitutor.resolved_var_name?(VarSubstitutor.host_from_vars(@vars), root)
      end

      # Audit pass (2026-08-11, following the ansible-vault/prometheus/
      # grafana rounds finding 5 independent copies of this exact bug):
      # re-renders *value* if its raw form is still a String containing
      # `{{` - Ansible's recursive re-templating applied to
      # whatever a plain-lookup fallback already resolved. Now a thin
      # delegate to the ONE shared implementation
      # (VariableSubstitutor::Rerender) - the multi-span and block-tag
      # fixes this copy used to re-discover independently land there
      # once for every caller.
      private def rerender_if_templated(value : JSON::Any, source_expr : String? = nil) : JSON::Any
        Rerender.if_templated(@vars, value, source_expr) || value
      end

      # A serializer reads every container member, so a leaf the lazy
      # container walk deferred because its template bottoms out at a
      # name set nowhere fails here with that missing name (Ansible's
      # whole-container consumption half of issue #422, spec'd in
      # test/unit/nested_container_undefined_filter_test.cr). A member
      # the walk already rendered - or a plain string the expression
      # produced - is finished text: ansible-core renders a lazy member
      # once and never re-templates the produced output, so it passes
      # through verbatim even when it contains `{{` (issue #2933).
      # Filters that turn a whole container into text, so they read every
      # member of it (#2966). Shared with the engine's own registrations.
      STRINGIFYING_FILTERS = %w(
        string upper lower capitalize title trim replace center format
        regex_replace urlencode pprint tojson to_json to_nice_json to_yaml
        to_nice_yaml b64encode hash checksum md5 sha1 to_uuid quote comment
        escape e forceescape wordcount truncate join
      )

      # `join` turns an iterable into text by stringifying each ITEM; for a
      # dict that iterates its keys only (Python/Jinja), so its values are
      # never read (issue #3948/#3904).
      KEY_ONLY_STRINGIFYING_FILTERS = %w(join)

      private def strict_render_deferred_leaves(value : JSON::Any, skip_hash_values : Bool = false) : JSON::Any
        return value unless value.raw.is_a?(Array) || value.raw.is_a?(Hash)
        return value if chain_root_unsafe?
        return value if skip_hash_values && value.raw.is_a?(Hash)
        raise_deferred_member(value)
        value
      end

      private def raise_deferred_member(value : JSON::Any) : Nil
        case raw = value.raw
        when Array
          raw.each { |item| raise_deferred_member(item) }
        when Hash
          raw.each_value { |item| raise_deferred_member(item) }
        when String
          if info = VarSubstitutor.deferred_leaf_info(raw)
            raise Krikri::UndefinedVariableError.new(info[0], info[1])
          end
        end
      end

      # Splits a `|`-joined filter chain into its individual filter
      # expressions, ignoring any `|` inside a quoted string or a
      # bracketed/parenthesized argument list - `replace('a|b', 'c')` is one filter,
      # not two split on the `|` inside its own argument.
      #
      # Tracks square/curly brackets too, not just parens: a `|` INSIDE a
      # list literal belongs to that element's own chain, never to the
      # outer one - claranet.mariadb's
      # `[users, patch | d([])] | community.general.lists_mergeby(...)`
      # split on the inner `|` and dispatched the mangled remainder
      # `d([])]` as a filter name ("No filter named 'd([])]'.", issue
      # #455). Jinja's grammar gives the list literal precedence over the
      # pipe, so `[...]`/`{...}` are boundaries exactly like `(...)`.
      def self.split_chain(expr : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        depth = 0
        quote : Char? = nil
        escaped = false

        expr.each_char do |char|
          if escaped
            escaped = false
            current << char
          elsif q = quote
            current << char
            # A backslash inside a quoted literal escapes the character
            # after it (Jinja/Python lexing), so `"a\"|b"` is ONE literal
            # whose `|` must not split the chain - the same rule
            # #split_top_level_args applies to filter arguments.
            if char == '\\'
              escaped = true
            elsif char == q
              quote = nil
            end
          elsif char == '\'' || char == '"'
            quote = char
            current << char
          elsif char == '(' || char == '[' || char == '{'
            depth += 1
            current << char
          elsif char == ')' || char == ']' || char == '}'
            depth -= 1
            current << char
          elsif char == '|' && depth == 0
            parts << current.to_s.strip
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s.strip
        parts.reject(&.empty?)
      end

      # Applies a `|`-joined chain of filters to *value* in order.
      def apply_chain(value : JSON::Any, chain : String) : JSON::Any
        # The hand-rolled evaluator's filter-dispatch entry is the same
        # trigger the bridge's parse-level scan_for_filter_use gates are:
        # real Ansible loads every filter_plugins file of the loaded
        # roles (+ the playbook-adjacent dir) the first time a template
        # using a filter is compiled, so the first `|` application warns
        # about an unloadable file exactly there (issue #307).
        Krikri::PythonFilterRunner.scan_unloadable_plugins(@vars.try { |vars| vars["playbook_dir"]?.try(&.as_s?) })
        @chain_root = VarSubstitutor.expression_root(chain)
        self.class.split_chain(chain).reduce(value) { |acc, filter_expr| apply(acc, filter_expr) }
      end
    end
  end
end
