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

  # krikri-jinja wraps every non-TemplateError raised by a registered
  # lookup function into a generic TemplateError, dropping the exception
  # type, Origin path and innermost record. A side-effecting expression
  # must not fall back to the hand-rolled evaluator after that failure
  # (that re-runs the lookup), so the original domain error is stashed per
  # fiber here before the engine wraps it and re-raised instead.
  module EngineErrorStash
    extend self

    @@errors = {} of Fiber => Exception

    def clear : Nil
      @@errors.delete(Fiber.current)
    end

    def record(error : Exception) : Nil
      @@errors[Fiber.current] = error
    end

    def take : Exception?
      @@errors.delete(Fiber.current)
    end
  end
end
