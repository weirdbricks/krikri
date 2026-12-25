require "json"
require "http/client"
require "uri"
require "./inventory_pattern"
require "./file_url"
require "../plugin_helpers/tls_backend"

module Krikri
  module VariableSubstitutor
    # Scalar-returning lookups (config/env, inventory_hostnames, url, vars) -
    # extracted verbatim from expression_evaluator.cr (lookup-dispatch split).
    class ExpressionEvaluator
      private def evaluate_lookup_scalar(lookup_type : String?, parts : Array(String),
                                         kwargs : Array(String), query_mode : Bool = false,
                                         spelled_name : String? = nil) : String?
        case lookup_type
        when "first_found"
          lookup_first_found_term(parts, kwargs, spelled_name)
        when "env"
          lookup_env(parts, kwargs, query_mode)
        when "config"
          lookup_config(parts, kwargs)
        when "inventory_hostnames"
          lookup_inventory_hostnames(parts, kwargs, query_mode)
        when "url"
          lookup_url(parts, kwargs, query_mode)
        when "vars"
          lookup_vars(parts, kwargs, query_mode)
        end
      end

      # lookup('env', 'VAR_NAME') - Ansible's own env lookup
      # plugin, reads an environment variable from the CONTROLLER
      # (not the target - this always runs on the controller side,
      # same as first_found above). Entirely unimplemented before -
      # fell through to the `unless lookup_type == "first_found"`
      # guard, always "undefined" regardless of the real env var.
      # Found via ansible-community.ansible-vault's own `vault_
      # version: "{{ lookup('env', 'VAULT_VERSION') | default(
      # '2.0.3', true) }}"` - Ansible's own env lookup returns
      # an empty string for an unset var (not an error), which is
      # what makes the `default(..., true)` fallback actually kick
      # in; "undefined" is a non-empty string, so default() never
      # replaced it, leaving the literal text "undefined" as the
      # real Vault version used to build the download URL.
      # The scalar evaluator's `lookup('first_found', ...)` arm (see
      # #evaluate_lookup_scalar's own dispatch).
      private def lookup_first_found_term(parts : Array(String), kwargs : Array(String), spelled_name : String?) : String
        term = parts[1]?
        params = term.try { |part| first_found_params(part) }
        return "undefined" unless params
        begin
          # The params variable's own leaves carry their declarations
          # into this render (see #with_lookup_params_container).
          result = VarSubstitutor.with_lookup_params_container(term, @vars) do
            evaluate_first_found(params, spelled_name)
          end
        rescue ex : FirstFoundLookupError | UndefinedVariableError
          # The generic lookup `errors='ignore'` option: same
          # empty-result tolerance the query()/with_ path already
          # honors (Ansible swallows the lookup error - a plain
          # lookup renders EMPTY, not "[]").
          return "" if first_found_errors_ignore?(kwargs)
          raise ex
        end
        # first_found returns a one-element LIST; wantlist=True keeps it.
        # Ignoring the option made `lookup(..., wantlist=True)` a bare
        # path string where real hands back `['/abs/path']` (issue #2862).
        if result != "undefined" && result != "[]" &&
           kwargs.any? { |kwarg| kwarg.strip.downcase.starts_with?("wantlist=true") }
          return [result].to_json
        end
        result
      end

      private def lookup_env(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        default_kwarg = kwargs.find(&.strip.downcase.starts_with?("default="))
        lookup_terms_sequence(parts, kwargs, query_mode) do |term|
          var_name = resolve_plus_operand(term.strip).as_s?
          if var_name.nil?
            "undefined"
          else
            # ansible's env plugin reads only `term.split()[0]`, so a term
            # carrying trailing words still names its first word.
            name = var_name.split(' ', remove_empty: true).first? || var_name
            if (value = ENV[name]?)
              value
            elsif default_kwarg
              # Ansible's env lookup falls back to its `default=` option for a
              # missing variable, and the option value is TEMPLATED like the
              # vars lookup's (`lookup('env', 'X', default='fallback')`
              # renders "fallback", live-verified vs 2.19.11). The
              # `default=undef()` shape evaluates to ansible's undefined
              # marker with the plugin's own hint ("The environment variable
              # 'X' is not set."): a strict consumer fails the task with it
              # and `is defined` answers False - philnewm.houdini probes its
              # download credentials with `lookup('env', 'SIDEFX_CLIENT_ID',
              # default=undef()) is defined` and must fail the play when the
              # env vars are absent. The lenient "undefined" sentinel alone
              # cannot express the strict side, so the provenance rides in
              # @lookup_undef_default for the bare-call renderers to raise
              # with (see evaluate_bare_lookup_call).
              evaluated = evaluate(default_kwarg.split("=", 2)[1].strip)
              @lookup_undef_default = name if evaluated == "undefined"
              evaluated
            else
              ""
            end
          end
        end
      end

      private def lookup_config(parts : Array(String), kwargs : Array(String)) : String
        # lookup('config', 'OPTION'[, 'OPTION2', ...], wantlist=True) -
        # Ansible's own config lookup plugin, returns the current
        # value of one or more ansible.cfg / ANSIBLE_* settings from the
        # CONTROLLER. Multi-arg form with wantlist=True returns a real
        # list (buluma.multi's own `loop: "{{ lookup('config', 'COLOR_OK',
        # 'COLOR_CHANGED', 'COLOR_SKIP', wantlist=True) }}"`, round 190 -
        # previously unimplemented, fell through to "undefined", so the
        # loop bound `item` to nothing and the debug failed with
        # `'item' is undefined`). Defaults match ansible-core 2.19's own
        # DEFAULT_*/COLOR_* constants when no ansible.cfg override is set.
        # Plugin-scoped options (`q('config', 'remote_tmp',
        # plugin_type='shell', plugin_name='sh')` - real fails with "No
        # config definition exists" WITHOUT the plugin kwargs) and
        # pathspec options (DEFAULT_ROLES_PATH comes back as a real
        # home-expanded list, not the colon-joined string) both resolve
        # with ansible's own type casting through the shared
        # LookupPlugins.ansible_config_typed_value.
        wantlist = kwargs.any? { |part| part.strip.downcase.starts_with?("wantlist=true") }
        names = parts[1..].compact_map { |part|
          quoted_string_literal(part.strip).try(&.as_s?) || evaluate(part.strip).presence
        }
        return "undefined" if names.empty?
        plugin_kwargs = {} of String => String
        kwargs.each do |part|
          key, sep, val = part.strip.partition('=')
          next if sep.empty?
          plugin_kwargs[key] = quoted_string_literal(val.strip).try(&.as_s?) || val.strip
        end
        values = names.map { |nval| LookupPlugins.ansible_config_typed_value(nval, plugin_kwargs) }
        if wantlist || names.size > 1
          values.to_json
        else
          # A definition whose value is None (DEFAULT_REMOTE_USER with no
          # remote_user set) has no text in a concatenation: real's Jinja
          # renders it as the empty string, so JSON's "null" must not leak
          # into the span (issue #2860).
          values[0].as_s? || (values[0].raw.nil? ? "" : values[0].to_json)
        end
      end

      private def lookup_inventory_hostnames(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('inventory_hostnames', pattern[, pattern2, ...],
        # wantlist=True) - Ansible's own inventory_hostnames lookup
        # plugin. Previously unimplemented (fell through to "undefined"),
        # the standard cross-group orchestration idiom (`delegate_to:
        # "{{ lookup('inventory_hostnames', 'kube-master[0]') }}"`,
        # building a peer list into a fact, running one task against
        # another group's members).
        # Faithful to the real plugin's own implementation, which builds
        # a throwaway InventoryManager purely from variables['groups'] -
        # NOT from the full inventory - and runs the standard
        # host-pattern machinery over it; the machinery lives in
        # InventoryPatterns, shared with the krikri-jinja engine's
        # own lookup/query (the route legacy `with_inventory_hostnames:`
        # loop sources take - see that arm for why).
        terms = parts[1..].compact_map do |part|
          evaluate(part.strip).presence
        end
        return "undefined" if terms.empty?

        groups = @vars["groups"]?.try(&.as_h?)
        return "undefined" unless groups
        named = InventoryPatterns.groups_from_vars(groups)
        hosts = InventoryPatterns.pattern_hosts(terms, named)
        lookup_scalar_result(hosts.map { |host| JSON::Any.new(host) }, kwargs, query_mode)
      end

      private def lookup_url(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('url', url_expr, wantlist=True) - Ansible's own
        # url lookup plugin, fetching a URL from the CONTROLLER (same
        # controller-side rule as env/first_found above). Entirely
        # unimplemented before - fell through to "undefined", so
        # cloudalchemy.prometheus's own checksum-pinning idiom
        # (`lookup('url', '.../sha256sums.txt', wantlist=True) |
        # list`, then looping over each line to find the right
        # architecture's checksum) never populated a real checksum -
        # `checksum:` on the subsequent get_url: task compared against
        # the literal string "undefined", always failing. The url_expr
        # itself is commonly a `+`-concatenation of literals and
        # variables (`'https://...v' + prometheus_version + '/...'`),
        # so it's rendered via the full #evaluate (not
        # #resolve_plus_operand, which only understands a single
        # operand) rather than a bare variable/literal lookup.
        return "undefined" if parts.size < 2

        # Ansible's `lookup()` Jinja function only returns a real
        # LIST when the call site explicitly passes `wantlist=True` -
        # otherwise it comma-joins the plugin's own (always-list)
        # result into a single plain STRING. `fetch_url_lines` always
        # returned the JSON-array form unconditionally (right for
        # cloudalchemy.prometheus's own `wantlist=True) | list` idiom,
        # which this was originally added for), so a call with no
        # `wantlist=True` at all - robertdebock.kubectl's own
        # `kubectl_url: ".../release/{{ lookup('url',
        # kubectl_version_url) }}/bin/..."`, fetching a single-line
        # version file - got the literal text `["v1.31.0"]` spliced
        # into the URL instead of the plain string `v1.31.0`, a 404.
        # split_lines=False (Ansible's own url lookup option, type: bool)
        # returns the WHOLE response body as one untouched string -
        # diodonfrost.puppet_agent feeds a PGP key through it into
        # apt_key, and the default stripped/comma-joined line handling
        # breaks the armor. Same boolean conversion table as Ansible
        # AnsibleModule's bool type ('false'/'no'/'0'/'off' => false).
        split_lines = kwargs.none? do |part|
          key, sep, value = part.strip.downcase.partition('=')
          sep.empty? ? false : key == "split_lines" && value.in?("false", "no", "0", "off", "")
        end
        lines = [] of JSON::Any
        parts[1..].each do |part|
          url = evaluate(part.strip)
          lines.concat(fetch_url_lines(url, split_lines: split_lines).map { |line| JSON::Any.new(line) })
        end
        # The plugin returns one entry per line of every term;
        # query()/wantlist=True keep that list, a plain lookup()
        # comma-joins it and an empty response stays an empty list - all
        # of it ansible's _invoke_lookup convention, which a query() call
        # used to miss (it came back as the joined STRING wrapped in a
        # one-element list).
        lookup_scalar_result(lines, kwargs, query_mode)
      end

      private def lookup_vars(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('vars', 'variable_name'[, 'other_name', ...]) - Ansible's own
        # vars lookup plugin: an INDIRECT variable lookup, the name itself
        # coming from an expression (commonly a computed string, e.g.
        # `lookup('vars', 'nginx_' + ansible_distribution)`) rather
        # than being written as a literal `{{ }}` reference. Entirely
        # unimplemented before, fell through to "undefined".
        return "undefined" if parts.size < 2
        default_kwarg = kwargs.find(&.strip.downcase.starts_with?("default="))
        values = [] of JSON::Any
        parts[1..].each do |part|
          var_name = evaluate(part.strip)
          resolved = @lookup.resolve(var_name)
          if resolved
            # Ansible's vars lookup runs the found value through the templar
            # before returning it, so a lazily-templated role var
            # (`vars/main.yml: "_quiet: '{{ ext_quiet | default(...) }}'"`)
            # renders AT the lookup instead of surfacing as raw `{{ }}` text -
            # the direct `{{ _quiet }}` reference path already re-rendered,
            # only the by-name fetch skipped it (round 5250000,
            # sscheib.openwrt_extroot's assert loop validating
            # `lookup('ansible.builtin.vars', '_ext_quiet_assert')`).
            values << @lookup.rerender_var_value(resolved, var_name)
          elsif default_kwarg
            # `lookup('vars', key, default=...)` - the real plugin's own
            # escape hatch for a missing key: an explicit default is
            # rendered (Ansible templates the option value through
            # the templar) and used INSTEAD of raising, so the common
            # `lookup('vars', 'pkg_' ~ distro, default='http://...')`
            # idiom keeps working. Only a missing key WITH a default
            # takes this branch - an existing key never gets here.
            values << JSON::Any.new(evaluate(default_kwarg.split("=", 2)[1].strip))
          else
            # Ansible's own vars lookup plugin raises
            # AnsibleUndefinedVariable for a missing key with no default -
            # it does NOT fall back to a placeholder - so the whole
            # enclosing task fails right at the lookup instead of splicing
            # the literal text "undefined" into a fact and letting the play
            # sail on with a bogus value (found via galaxyproject.
            # galaxy's `set_fact: "{{ item }}": "{{ lookup('vars',
            # '__' ~ item) }}"`, where the bogus value silently
            # poisoned 20+ downstream tasks before the engines
            # diverged anywhere visible). Raising UndefinedVariableError
            # (not a bare Exception) routes through the same
            # degrade-to-failed-task handling as the evaluator's other
            # strict-undefined violations. The message text is
            # ansible-core 2.21.6's own vars.py wording, live-verified.
            raise UndefinedVariableError.new("No variable named '#{var_name}' was found.")
          end
        end
        # Preserve the single-term rendering exactly; multiple terms follow
        # ansible's `",".join` over the plugin's per-term value sequence.
        if values.size == 1
          return @lookup.format_value(values[0])
        end
        return values.to_json if query_mode || kwargs.any? { |part| part.strip.downcase.starts_with?("wantlist=true") }
        if values.all? { |value| value.raw.is_a?(String) }
          values.map { |value| @lookup.format_value(value) }.join(",")
        else
          values.to_json
        end
      end

      # Fetches *url* through LookupPlugins.fetch_url_lines, the one
      # implementation both engines share (redirects, the redirect budget,
      # the file: branch and ansible's failure wording). A failure raises
      # the hand-rolled arm's own LookupPluginError.
      private def fetch_url_lines(url : String, split_lines : Bool = true) : Array(String)
        LookupPlugins.fetch_url_lines(url, split_lines)
      rescue ex : PythonLookupRunner::LookupError
        raise LookupPluginError.new(ex.message.to_s)
      end
    end
  end
end
