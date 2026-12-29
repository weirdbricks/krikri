require "yaml"
require "./param_sentinels"

module Krikri
  # Escapes marker-namespace characters in user-authored YAML documents
  # before they enter the engine's internal string world (issue #3622).
  # Called by every user-file YAML parse (playbooks, roles, vars files,
  # inventory, extra vars, include_tasks); the matching decode happens at
  # the final display/module/plugin boundaries.
  module YamlUserData
    def self.parse(text : String) : YAML::Any
      escape_tree(Krikri.with_yaml_bigint_marker { YAML.parse(text) })
    end

    def self.parse_all(text : String) : Array(YAML::Any)
      Krikri.with_yaml_bigint_marker { YAML.parse_all(text) }.map { |node| escape_tree(node) }
    end

    def self.escape_tree(node : YAML::Any) : YAML::Any
      case raw = node.raw
      when String
        if raw.starts_with?(Krikri::YAML_BIGINT_SENTINEL_PREFIX)
          return YAML::Any.new(Krikri::BIGINT_SENTINEL_PREFIX + raw[Krikri::YAML_BIGINT_SENTINEL_PREFIX.size..])
        end
        escaped = Krikri.escape_user_markers(raw)
        escaped == raw ? node : YAML::Any.new(escaped)
      when Array(YAML::Any)
        YAML::Any.new(raw.map { |item| escape_tree(item) })
      when Hash(YAML::Any, YAML::Any)
        result = Hash(YAML::Any, YAML::Any).new(initial_capacity: raw.size)
        raw.each do |key, value|
          escaped_key = escape_tree(key)
          result[escaped_key] = escape_tree(value)
        end
        YAML::Any.new(result)
      else
        node
      end
    end
  end
end
