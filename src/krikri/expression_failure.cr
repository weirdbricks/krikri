module Krikri
  # The base of the errors ansible's own lookup, filter and test plugins
  # raise while an expression is evaluated. Real fails the one task for
  # these, whichever keyword held the expression, so a keyword site rescues
  # this base instead of naming classes: a site that named only some of them
  # let the rest end the whole run (issue #3570).
  #
  # Only plugin failures belong under it. An error from krikri's own code
  # must not, or a bug would be reported as the user's failed task.
  # FilterEngine::FilterFailureError is a plugin failure too, but keeps its
  # UnknownFilterError parent, so sites that need it name it beside this.
  class ExpressionFailure < Exception
  end
end
