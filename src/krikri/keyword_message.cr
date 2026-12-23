module Krikri
  # The single spelling of ansible-core's keyword post-validation failure
  # wording. Every keyword failure krikri prints - task keywords, play
  # keywords, type conversions, block names, gather-facts keywords - is
  # built here, so no emitter can drift from ansible's "Error processing
  # keyword '<kw>'." middle link or its collapsed brief.
  module KeywordMessage
    def self.middle(keyword : String) : String
      "Error processing keyword '#{keyword}'."
    end

    def self.bare(keyword : String, conversion : String? = nil) : String
      "#{middle(keyword).chomp('.')}: #{conversion || ""}"
    end

    def self.brief(keyword : String, conversion : String? = nil) : String
      "Task failed: #{bare(keyword, conversion)}"
    end

    def self.middle_prefix : String
      "Error processing keyword '"
    end

    def self.bare_prefix(keyword : String) : String
      "#{middle(keyword).chomp('.')}: "
    end

    def self.brief_prefix(keyword : String) : String
      "Task failed: #{bare_prefix(keyword)}"
    end

    def self.conversion(value_repr : String, isa : String) : String
      "The value #{value_repr} could not be converted to '#{isa}'."
    end
  end
end
