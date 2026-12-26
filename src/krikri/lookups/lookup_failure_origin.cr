module Krikri
  # Included by every error a lookup dispatch can raise, so an enclosing
  # lookup can tell a nested failure from its own (see LookupErrorsOption).
  module LookupFailureOrigin
    property? left_a_lookup : Bool = false
  end
end
