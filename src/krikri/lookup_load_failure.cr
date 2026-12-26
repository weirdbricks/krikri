module Krikri
  # ansible-core raises "The lookup plugin 'x' failed to load." FROM the
  # plugin's own error, and its Display folds the two into one "failed to
  # load: <reason>" line only for the header and fatal msg. Inside the
  # [ERROR] chain they stay two records whenever the plugin's error carried
  # a chain of its own (hashi_vault's wrapped hvac import).
  #
  # Every place that renders a chain only has the folded message by then,
  # so the exception to the rule is remembered here rather than carried
  # through each of the error types in between: a plugin file whose import
  # raised a bare ImportError has nothing to chain and stays folded
  # (issue #2496).
  module LookupLoadFailure
    FOLDED_SHAPE = /\A(.*?The lookup plugin '[^']+' failed to load): (.+)\z/m

    @@inline = Set(String).new

    def self.keep_inline(message : String) : Nil
      @@inline << message
    end

    # {record message, caused-by message} for a chain record holding a
    # folded load failure, nil when the record prints as it is. Callers may
    # have prefixed their own wording ("A 'when' expression failed: ").
    def self.split(record : String) : {String, String}?
      return unless match = record.match(FOLDED_SHAPE)
      return if @@inline.any? { |message| record.ends_with?(message) }
      {"#{match[1]}.", match[2]}
    end
  end
end
