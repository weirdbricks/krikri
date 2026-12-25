require "krikri-jinja/krikri_jinja"

module KrikriJinja
  # Whether this engine value came from an ansible YAML/CLI variable and so
  # carries a Python _AnsibleTagged*/_AnsibleLazyTemplate* class when a filter
  # inspects type(value).__name__ (community.general.json_query, issue #3511).
  class AnyValue
    property? ansible_tagged : Bool = false
  end
end

module Krikri
  module AnsibleValueTags
    def self.copy_tag(source : KrikriJinja::AnyValue, dest : KrikriJinja::AnyValue) : Nil
      dest.ansible_tagged = source.ansible_tagged?
    end

    def self.mark(value : KrikriJinja::AnyValue, tagged : Bool) : Nil
      case raw = value.raw
      when Nil, Bool, KrikriJinja::Undefined
        value.ansible_tagged = false
      when Array
        value.ansible_tagged = tagged
        raw.each { |item| mark(item, tagged) }
      when Hash
        value.ansible_tagged = tagged
        raw.each_value { |item| mark(item, tagged) }
      when KrikriJinja::TupleValue
        value.ansible_tagged = tagged
        raw.items.each { |item| mark(item, tagged) }
      else
        value.ansible_tagged = tagged
      end
    end
  end
end
