module Krikri
  # AnsibleModule's top-level exception handler is real ansible's ONE place
  # that turns an uncaught module exception into a task result: the
  # controller rebuilds the dict as failed/exception/changed/msg with the
  # exception's own str() as the brief. That wording has to match byte for
  # byte - the display layer keys its crash rendering off the prefix, and
  # `_text_utils`-style consumers strip it back off - so it is spelled here
  # once and nothing else in the engine repeats the literal.
  #
  # A message-less exception (dnspython's bare ValueError, firewalld's
  # re-raised FirewallError) keeps the bare brief with no colon at all.
  module ModuleCrashWording
    PREFIX = "Task failed: Module failed: "
    BARE   = "Task failed: Module failed."

    # The whole brief for an exception whose str() is *detail*.
    def self.brief(detail : String) : String
      detail.empty? ? BARE : "#{PREFIX}#{detail}"
    end

    # Whether *msg* is that brief - the one test every consumer of the
    # crash shape (deprecation suppression, the [ERROR] block's own crash
    # chain) asks before treating a failure as a module crash.
    def self.crash_msg?(msg : String) : Bool
      msg.starts_with?(PREFIX)
    end

    # The exception's own str() back out of a crash brief, for the [ERROR]
    # block to re-render from the bare detail rather than echoing the
    # prefix twice.
    def self.detail(msg : String) : String
      crash_msg?(msg) ? msg[PREFIX.size..] : msg
    end
  end
end
