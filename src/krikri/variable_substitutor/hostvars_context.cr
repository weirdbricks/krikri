require "./quote_scan_state"
require "json"

module Krikri
  module VariableSubstitutor
    # Per-host variable context for `hostvars[<other host>]` values.
    #
    # Ansible renders a value read through `hostvars['other']` with
    # THAT host's own templar (HostVarsVars): the value's `{{ myname }}`
    # resolves against the other host's inventory vars/facts/registered
    # vars/inventory_hostname, never the reading host's. This engine's
    # re-render funnels (Rerender, ExpressionEvaluator's plain-lookup
    # re-render, the span re-pass, JinjaRenderer.prepare_hostvars) all
    # rendered with the CURRENT host's scope - found via a two-host
    # inventory where `who: "{{ myname }}"` read through
    # `hostvars['h2'].who` came back with the reading host's `myname`.
    #
    # The rendering scope built here is the other host's own hostvars
    # entry ALONE (inventory vars + facts + registered/set_facts +
    # inventory_hostname + the entry magic vars, as assembled by
    # TaskExecutor#build_hostvars). Ansible's HostVars.raw_get() calls
    # get_vars(host=host, include_hostvars=False) with no play/task, so
    # play/role/task vars, task-layer magic vars and hostvars itself are
    # NOT in the other host's rendering scope - a host_vars template
    # `x: "{{ pvar }}"` read through hostvars['h2'] is undefined even
    # though the reading host has a play var `pvar`. Lookups are
    # unaffected: `hostvars['h2'].missing_key` resolves against the raw
    # entry alone (undefined), exactly like before - only the re-render
    # of a value that WAS found uses this scope.
    #
    # Unsafe-data semantics stay per host: the scope's inventory_hostname
    # (and therefore its resolved-var-name registry via
    # VarSubstitutor.host_from_vars) is the OTHER host's, so its own
    # registered results/set_facts stay execution-resolved (never
    # re-rendered) while the reading host's registry does not silence
    # the other host's author vars. The value-level registry
    # (UnsafeValues.unsafe_text?) is process-global text matching and
    # already guards hostile content relayed through hostvars either way.
    module HostvarsContext
      # Identity-keyed cache: raw entry hash -> the entry's own rendering
      # scope. The entry object is rebuilt by the executor whenever the
      # underlying hostvars change (per hv_generation), so a stale entry
      # can never be served: the cache holds a strong reference and
      # validates identity on every hit. Capped because the entry is
      # rebuilt per task/generation - a long run would otherwise
      # accumulate dead keys; clearing just costs one rebuild.
      @@cache = {} of UInt64 => Tuple(Hash(String, JSON::Any), Hash(String, JSON::Any))
      MAX_CACHE_ENTRIES = 256

      # Whether *source_expr* reads a hostvars entry key that is
      # execution-resolved for the OWNING host (its registered results /
      # set_facts / facts) - such values are execution data and must
      # never be re-rendered, even though the READING host's own registry
      # knows nothing of the name.
      def self.origin_unsafe?(vars : Hash(String, JSON::Any)?, source_expr : String?) : Bool
        return false unless hk = origin_host_and_key(vars, source_expr)
        VarSubstitutor.resolved_var_name?(hk[0], hk[1])
      end

      # #origin_host plus the first ENTRY-LEVEL key the expression reads
      # (`hostvars['h2'].r.stdout` -> {"h2", "r"}) - the name the OTHER
      # host's unsafe-name registry is consulted on, since registered
      # results/set_facts are execution data and must never be re-rendered
      # no matter which host reads them.
      def self.origin_host_and_key(vars : Hash(String, JSON::Any)?, source_expr : String?) : {String, String}?
        host_text, rest = access_head(vars, source_expr) || return nil
        host = validated_host(host_text, vars) || return nil

        rest = rest.lstrip
        key = if rest.starts_with?('[')
                close = matching_bracket_close(rest, 0) || return {host, ""}
                inner = rest[1...close].strip
                quoted_literal(inner) || resolve_key_expr(inner, vars) || ""
              elsif rest.starts_with?('.')
                attr_key(rest)
              else
                ""
              end
        {host, key || ""}
      end

      # The other host whose entry *source_expr* reads through, when the
      # expression is rooted at the hostvars magic variable:
      # `hostvars['h2'].who`, `hostvars[item]['nm']`, `hostvars.h2.nm`.
      # The first bracket/attr key is resolved (a quoted literal directly,
      # anything else through the evaluator, so `hostvars[item]` in a loop
      # works), then validated against the actual hostvars hash - a plain
      # variable the play happens to name "hostvars" is not treated as
      # the magic (its entries would not carry the inventory_hostname
      # marker the executor always writes). nil for every other shape:
      # those keep the pre-existing current-scope rendering.
      def self.origin_host(vars : Hash(String, JSON::Any)?, source_expr : String?) : String?
        origin_host_and_key(vars, source_expr).try(&.[0])
      end

      # Splits a hostvars-rooted expression into its first access key's
      # source text and the remainder of the expression - nil unless the
      # expression really is `hostvars` followed by a bracket index or an
      # attribute access.
      private def self.access_head(vars : Hash(String, JSON::Any)?, source_expr : String?) : {String, String}?
        return nil unless vars && source_expr
        expr = source_expr.strip
        expr = FilterEngine.split_chain(expr).first? || return nil
        return nil unless expr.starts_with?("hostvars")
        rest = expr[8..]?.try(&.lstrip) || return nil

        if rest.starts_with?('[')
          close = matching_bracket_close(rest, 0) || return nil
          {rest[1...close].strip, rest[(close + 1)..]}
        elsif rest.starts_with?('.')
          host_text = attr_key(rest)
          return nil if host_text.empty?
          {host_text, rest[(1 + host_text.size)..]}
        end
      end

      # The dotted-attribute spelling of a key (`hostvars.h2`) - up to the
      # next `.` or `[`.
      private def self.attr_key(rest : String) : String
        rest[1..].each_char.take_while { |char| char != '.' && char != '[' }.join.strip
      end

      # Resolves the host key text and validates the entry it names is the
      # hostvars magic's own (the inventory_hostname marker).
      private def self.validated_host(key_text : String, vars : Hash(String, JSON::Any)) : String?
        return nil if key_text.empty?
        host = quoted_literal(key_text) || resolve_key_expr(key_text, vars) || return nil
        entry = vars["hostvars"]?.try(&.as_h?).try(&.[host]?).try(&.as_h?) || return nil
        return nil unless entry.has_key?("inventory_hostname") || entry.has_key?("ansible_facts")
        host
      end

      # The other host's rendering scope: its own raw entry, with
      # inventory_hostname pinned to the other host so the per-host
      # unsafe-name registry resolves correctly even for an entry that
      # lacks the marker. nil when *host* has no hostvars entry (the
      # caller then keeps the current scope, the pre-existing behavior).
      def self.merged_vars(host : String, vars : Hash(String, JSON::Any)) : Hash(String, JSON::Any)?
        entry = vars["hostvars"]?.try(&.as_h?).try(&.[host]?).try(&.as_h?) || return nil

        key = entry.object_id
        if (cached = @@cache[key]?) && cached[0].same?(entry)
          return cached[1]
        end
        @@cache.clear if @@cache.size >= MAX_CACHE_ENTRIES

        scope = entry.dup
        scope["inventory_hostname"] ||= JSON::Any.new(host)
        @@cache[key] = {entry, scope}
        scope
      end

      # A VarSubstitutor rendering as the other host - same merged scope,
      # with the substitutor's own host identity (and therefore its
      # unsafe-name registry lookups) pointed at the other host.
      def self.substitutor_for(host : String, vars : Hash(String, JSON::Any)) : VarSubstitutor
        if merged = merged_vars(host, vars)
          VarSubstitutor.new(vars: merged, host_name: host)
        else
          VarSubstitutor.new(vars: vars, host_name: host)
        end
      end

      # The same, but nil when *host* has no hostvars entry - for call
      # sites that must fall back to their pre-existing behavior instead
      # of rendering in a guessed scope.
      def self.substitutor_for?(host : String, vars : Hash(String, JSON::Any)?) : VarSubstitutor?
        return nil unless vars
        return nil unless merged_vars(host, vars)
        substitutor_for(host, vars)
      end

      private def self.quoted_literal(text : String) : String?
        if text.size >= 2 && ((text[0] == '\'' && text[-1] == '\'') || (text[0] == '"' && text[-1] == '"'))
          text[1...-1]
        end
      end

      # A dynamic host key (`hostvars[item]`, `hostvars[groups['db'][0]]`)
      # - evaluated against the reading host's scope. A key that does not
      # evaluate to a string yields nil and the caller falls back to
      # current-scope rendering. An error the evaluation itself RAISES
      # (filter/test plugin failure, undefined name) is not a fallback
      # case: real ansible fails the task when the key expression raises
      # (live-verified vs 2.21.6: `hostvars['abc' is search('[')].who`
      # dies with "The test plugin 'ansible.builtin.search' failed"), so
      # those propagate like the other evaluators' errors do.
      private def self.resolve_key_expr(key_text : String, vars : Hash(String, JSON::Any)) : String?
        rendered = begin
          ExpressionEvaluator.new(vars).evaluate(key_text)
        rescue e : Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::UndefinedVariableError
          raise e
        rescue e
          VariableSubstitutor::Rerender.re_raise_recursion(e)
          return nil
        end
        parsed = Krikri.parse_json_or_python_literal(rendered)
        parsed.as_s? || rendered.strip
      end

      private def self.matching_bracket_close(text : String, open_pos : Int32) : Int32?
        depth = 0
        quote_state = QuoteScanState.new

        (open_pos...text.size).each do |i|
          char = text[i]
          if quote_state.quoted?
            quote_state.feed(char)
          elsif quote_state.enter(char)
          elsif "([{".includes?(char)
            depth += 1
          elsif ")]}".includes?(char)
            depth -= 1
            return i if depth == 0 && char == ']'
          end
        end

        nil
      end
    end
  end
end
