require "json"
require "krikri-jinja/krikri_jinja"
require "../unsafe_values"

module Krikri
  # ansible-core templates every `lookup()`/`query()` TERM, RECURSIVELY,
  # before the plugin runs (Templar#_lookup -> listify_lookup_plugin_terms
  # -> templar.template). A container term's nested template leaves are
  # therefore rendered too, and a leaf whose render consumes an undefined
  # value fails the task's own templating - the plugin's `errors=` option
  # never covers it. miteshget.satellite_installation's
  # `query('first_found', satellite_pre_installation_task_files |
  # d('/no/file/provided'), errors='ignore')` over a defaults entry
  # `../configs/{{ env_type }}/satellite_pre_installation.yml`, with
  # `env_type` set nowhere, made real ansible fail the task; every
  # evaluator here handed the still-raw leaf to first_found, which missed
  # the file, and `errors='ignore'` turned that miss into an empty list, so
  # the includes were skipped and the play reported success.
  #
  # This walk is that rule, in one place: both lookup routes (the
  # hand-rolled ExpressionEvaluator dispatch and the krikri-jinja engine's
  # own term preparation) route their container terms through it.
  module LookupTerms
    # Every leaf that a recursive template would still render, replaced by
    # *render*'s result (which raises when the leaf consumes an undefined
    # value). Dict KEYS stay verbatim - ansible's own _template_dict walk
    # templates values only.
    def self.deep_render(value : KrikriJinja::AnyValue, &render : String -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      case raw = value.raw
      when Array
        KrikriJinja::AnyValue.new(raw.map { |item| deep_render(item) { |leaf| render.call(leaf) } })
      when Hash
        rendered = {} of String => KrikriJinja::AnyValue
        raw.each { |key, item| rendered[key] = deep_render(item) { |leaf| render.call(leaf) } }
        KrikriJinja::AnyValue.new(rendered)
      when String
        templated_leaf?(raw) ? render.call(raw) : value
      else
        value
      end
    end

    # Whether *value* holds any leaf a recursive template would render.
    # Lets a caller skip the walk (and the container rebuild it costs) for
    # the overwhelmingly common plain-data term.
    def self.templated_leaves?(value : KrikriJinja::AnyValue) : Bool
      case raw = value.raw
      when Array  then raw.any? { |item| templated_leaves?(item) }
      when Hash   then raw.any? { |_key, item| templated_leaves?(item) }
      when String then templated_leaf?(raw)
      else             false
      end
    end

    # Host-derived text (register results, `!unsafe` scalars, anything the
    # taint registry tracks) is verbatim DATA, never template source - the
    # same gate every other re-render path in this codebase consults, so a
    # hostile target's `{{ lookup('pipe', ...) }}`-shaped stdout flowing
    # into a lookup term prints verbatim instead of executing.
    def self.templated_leaf?(raw : String) : Bool
      return false if UnsafeValues.verbatim?(raw)
      raw.includes?("{{") || raw.includes?("{%")
    end

    # The defining Origin block of a string VALUE a plugin option
    # deprecated with obj=value. Real tags every stored YAML scalar with
    # its declaration site; scan the variable scope for an unambiguous
    # matching leaf and ask the executor's published-origin resolver.
    def self.string_value_origin(value : String, vars : Hash(String, JSON::Any), host_name : String?) : String?
      return nil unless host_name
      origins = [] of String
      vars.each do |name, node|
        collect_string_value_origins(host_name, name, node, value, [] of String, origins)
      end
      origins.size == 1 ? origins[0] : nil
    end

    private def self.collect_string_value_origins(host_name : String, name : String,
                                                  node : JSON::Any, target : String,
                                                  path : Array(String),
                                                  origins : Array(String)) : Nil
      case raw = node.raw
      when String
        return unless raw == target
        if origin = VarSubstitutor.published_var_origin(host_name, name, path)
          origins << origin unless origins.includes?(origin)
        end
      when Array
        raw.each_with_index do |item, index|
          collect_string_value_origins(host_name, name, item, target, path + [index.to_s], origins)
        end
      when Hash
        raw.each do |key, item|
          collect_string_value_origins(host_name, name, item, target, path + [key], origins)
        end
      end
    end
  end
end
