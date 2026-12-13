module Krikri
  # The shape ansible gives a conditional failure whose missing name it only
  # met INSIDE a value: the middle link of the [ERROR] chain collapses to the
  # bare period form, and the bare missing-name record follows at that value's
  # own defining site (live-verified against 2.21.6 on
  # ansibleguy.sw_nextcloud's `assert: that: [NC_CONFIG.hostnames | length >
  # 0]`, whose role default reads an undefined `nextcloud` - issue #2417).
  # A name the condition's own source spells out as a whole identifier is a
  # DIRECT reference instead: ansible fails on that reference and keeps the
  # two-record block.
  #
  # Both conditional emitters print this shape - the when:/until: chain in
  # TaskExecutor#emit_when_error_chain and assert's that: chain in
  # ResultDisplay - so the wording and the "did the condition name it
  # itself?" gate live here rather than in each of them.
  module ConditionalUndefinedCause
    extend self

    # The middle link of the shortened chain: real drops the name the
    # two-record form still carries after the period.
    BARE_MIDDLE = "Error while evaluating conditional."

    # The bare missing-name record the shortened chain ends with.
    def record(missing : String) : String
      "'#{missing}' is undefined"
    end

    # The missing name `inner` reports, or nil when the failure is not this
    # shape at all, or when the condition's own `raw` source names it
    # directly - the two-record block ansible keeps for a direct reference.
    def missing_name(inner : String, raw : String?) : String?
      m = inner.match(/\AError while evaluating conditional: '([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/) || return nil
      name = m[1]
      return nil if raw && raw.match(/\b#{Regex.escape(name)}\b/)
      name
    end
  end
end
