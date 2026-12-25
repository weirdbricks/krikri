module Krikri
  module VariableSubstitutor
    # Shared quote-state for the hand-rolled expression scanners.
    #
    # A backslash inside a quoted literal escapes the next character, so an
    # escaped quote never closes the literal: real ansible-core 2.21.6 reads
    # `s["a\"]b"] | default("D")` with `s: "xyz"` as a missing-key
    # Undefined the default consumes, while a scanner that closes at the
    # escaped quote sees the `]` inside the key as the subscript close and
    # fails with a str-attribute miss (issue #3530, the same rule #3307
    # applied to VarSubstitutor.top_level_keyword_index). Every scanner that
    # tracks whether it is inside a quote must route through this one state
    # so `\"`, `\\` and `\'` behave identically everywhere.
    struct QuoteScanState
      property? in_quote = false
      property? escaped = false
      property quote : Char? = nil

      def enter(char : Char) : Bool
        return false unless char == '\'' || char == '"'
        @in_quote = true
        @quote = char
        true
      end

      # Feeds *char* while in a quote; returns true when still quoted after
      # (the closing quote ends the span). The char that opened the quote
      # is consumed by #enter, never fed here.
      def feed(char : Char) : Bool
        return false unless @in_quote
        if @escaped
          @escaped = false
        elsif char == '\\'
          @escaped = true
        elsif char == @quote
          @in_quote = false
        end
        @in_quote
      end

      def quoted? : Bool
        @in_quote
      end
    end
  end
end
