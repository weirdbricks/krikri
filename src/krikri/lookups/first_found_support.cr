require "json"
require "../ansible_splitter"
require "../task_executor/result_display"

module Krikri
  module Lookups
    # Option coercion and the deprecated automatic string splitting shared
    # by first_found's hand-rolled and krikri-jinja arms.
    module FirstFoundSupport
      REMOVAL_SENTENCE = "This feature will be removed from lookup plugin 'first_found' in ansible-core version 2.23."

      # The config manager's `type: list` coercion for a first_found option
      # value: arrays stay as-is, a string splits on ',' with each item
      # stripped and unquoted, anything else wraps as one item.
      def self.option_list(value : JSON::Any?) : Array(String)
        return [] of String unless value
        case raw = value.raw
        when Array
          raw.map { |item| json_item_text(item) }
        when String
          raw.split(',').map { |part| AnsibleSplitter.unquote(part.strip) }
        when Nil
          [] of String
        else
          [json_item_text(value)]
        end
      end

      private def self.json_item_text(item : JSON::Any) : String
        if text = item.as_s?
          text
        elsif item.raw.nil?
          ""
        else
          item.to_s
        end
      end

      # _split_on: split each string item on any of *splitters*, emitting
      # real's deprecation once per item that carries one.
      def self.split_items(items : Array(String), target : String,
                           splitters : String, splitters_repr : String,
                           origin_for : String -> String?) : Array(String)
        items.flat_map do |item|
          if item.empty? || !item.each_char.any? { |char| splitters.includes?(char) }
            [item]
          else
            emit_deprecation(item, target, splitters_repr, origin_for.call(item))
            split_string(item, splitters)
          end
        end
      end

      private def self.split_string(item : String, splitters : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        item.each_char do |char|
          if splitters.includes?(char)
            parts << current.to_s
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s
        parts
      end

      private def self.emit_deprecation(item : String, target : String,
                                        splitters_repr : String,
                                        origin : String?) : Nil
        text = "Automatic splitting of #{target} on #{splitters_repr} is deprecated. #{REMOVAL_SENTENCE}"
        help = "Provide a list of paths for #{target} instead."
        block = if origin && !origin.empty?
                  "#{origin}\n\n#{help}"
                else
                  "Origin: <unknown>\n\n#{item}\n\n#{help}"
                end
        ResultDisplay.emit_deprecation_with_source_block(text, block)
      end
    end
  end
end
