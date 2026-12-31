require "./variable_substitutor/templated_origin_span"

module Krikri
  class UndefinedVariableError < Exception
    include TemplatedOriginSpan

    # The name ansible's strict-undefined failure blames (a missing root
    # variable, missing dict key, or unset subscript key), when the raise
    # site knows it structurally. Callers that classify a failure against
    # an expression (the task-name marker's conditional check, dotted-leaf
    # attribution) compare this instead of re-parsing the message text
    # (#3476).
    property blamed_name : String?

    # Whether the failure is a consumed dict/attribute/subscript miss
    # (ansible's "has no attribute" wording) rather than an unset root
    # variable - the strict-span demotion reads this instead of scanning
    # the message text (#3449).
    property? attribute_miss : Bool

    # Whether this error is the param-level wrapper resolving_value_error
    # builds ("Error while resolving value for 'KEY': ..."), set so callers
    # re-raise it unchanged instead of wrapping it twice without sniffing
    # the message prefix (#3301).
    property? value_resolution_wrapped : Bool = false

    property recursion_origin : String?

    def initialize(message : String, @blamed_name : String? = nil, @attribute_miss : Bool = false)
      super(message)
    end

    # The template FILE a `lookup('template', ...)` render was reading
    # when it consumed the undefined value, set on the param-level wrapper
    # (see Executor#resolving_value_error) so the finalization chain's
    # innermost stanza points there instead of at the calling task param.
    property template_origin : String?

    # The LINE inside template_origin the failure happened on, when the
    # raise site knows it (a lookup('template') render's unknown-test
    # failure, issue #3796): the finalization chain's innermost stanza
    # then Origins at the file's line WITH the caret excerpt
    # (ErrorBlock.line_origin_context) instead of the path-only Origin an
    # undefined-variable miss carries.
    property template_origin_line : Int32?

    # The refused object's Python repr for the storage refusal ansible
    # raises when a `{{ }}` result is a method or a function (issues #2806
    # and #2815): real's chain prints it as the innermost record's value,
    # after `Origin: <unknown>`.
    property storage_refusal_repr : String?

    # Wraps a krikri-jinja variable-storage refusal (a method, function,
    # range, namespace, ... reaching variable storage) in ansible's
    # template-render wording, keeping the object's repr for the finalization
    # chain's innermost record.
    def self.storage_refusal(error : Krikri::VariableStorageError) : UndefinedVariableError
      wrapped = UndefinedVariableError.new("Error rendering template: #{error.raw_message}")
      wrapped.storage_refusal_repr = error.repr
      wrapped
    end
  end

  # TaskArgsChainTemplar's key sort dies when the task args mapping mixes
  # a string key with a non-string YAML key (issue #3627): Python raises
  # "'<' not supported between instances of '_AnsibleTaggedStr' and
  # '<type>'". Carried as a finalization failure so the task fails with
  # real's two-link Origin chain.
  class TaskArgsKeySortError < UndefinedVariableError
    getter detail : String

    def initialize(@detail : String)
      super(@detail)
    end
  end

  module VariableSubstitutor
    # Lives here rather than in jinja_renderer.cr so conditional_evaluator.cr
    # can ask for it when jinja_renderer.cr is the compilation entry point
    # and the two files require each other.
    #
    # Raised for an unknown `is <test>` TEST name - the test-side sibling
    # of FilterEngine::UnknownFilterError. Jinja2/ansible-core
    # validates test names against the registered test set at template
    # COMPILE time and refuses the task with "No test named 'x'." (a
    # TemplateAssertionError, verified against ansible-core 2.19 via
    # sunfoxcz.dkim's own `dkim_domains is not list` - there is a `list`
    # FILTER and an `is iterable` test, but no `is list` TEST).
    class UnknownTestError < Exception
      include TemplatedOriginSpan

      # The unresolved test name, when the raise site knows it
      # structurally (see UndefinedVariableError#blamed_name, #3476).
      property blamed_name : String?

      # The template FILE a `lookup('template', ...)` render's unknown
      # test failed in, set by the lookup layer (issue #3796) so the
      # param-level wrapper hands it to the finalization chain, whose
      # innermost stanza Origins at the file instead of the calling task
      # param.
      property template_origin : String?

      # The engine error's LINE inside template_origin (issue #3796):
      # the renderer sets it when it raises, the lookup layer pairs it
      # with template_origin, and the chain renders the file's line+caret
      # stanza.
      property template_origin_line : Int32?

      def initialize(message : String, @blamed_name : String? = nil)
        super(message)
      end
    end
  end
end
