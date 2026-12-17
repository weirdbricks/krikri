module Krikri
  # Raised by the runtime include_tasks:/include_role: depth guards when a
  # playbook recurses through dynamic includes past MAX_RUNTIME_INCLUDE_DEPTH
  # (a task file or role that includes itself, directly or through a chain).
  # ansible-core has no cycle guard there either: CPython's recursion limit
  # eventually trips and the run dies with "[ERROR]: Unexpected Exception,
  # this is probably a bug: maximum recursion depth exceeded" and rc=250
  # (live-verified vs 2.21.6 on RC-006); the same visible [ERROR] line and
  # exit code as ImportPlaybookRecursionError, without a Crystal stack
  # overflow/SIGSEGV.
  class RuntimeRecursionError < Exception
    getter render : String
    getter exit_code : Int32

    def initialize
      message = "Unexpected Exception, this is probably a bug: maximum recursion depth exceeded"
      super(message)
      @render = "[ERROR]: #{message}\n"
      @exit_code = 250
    end
  end

  # ansible-core's strategy re-raises AnsibleParserError straight out of
  # _load_included_file/_load_included_role instead of turning it into a
  # host result (linear.py and free.py both build per-host results for
  # the `except AnsibleError` arm and end with `except AnsibleParserError:
  # raise`), so a file a dynamic include_tasks:/include_role: reaches at
  # RUN time takes the whole run down exactly like the same file parsed at
  # load time: the [ERROR] + Origin block, no result line, no PLAY RECAP,
  # rc=4.
  #
  # Every krikri error class modelling one of those refusals is listed
  # HERE, once, and both decisions read that one list: the executor's
  # runtime-load rescue chains let such an exception through instead of
  # degrading it to a per-task "Failed to load included tasks"/"Failed to
  # load role" (rethrow), and the play loop prints it and exits (exit_with)
  # - at load time or from that same runtime raise. Keeping both on one
  # list is what stops a modelled refusal from being handled on the load
  # path and swallowed on a runtime one: ConflictingActionStatementsError
  # was, for Synehan.os_update's `command:` + `warn:` task in the
  # update-redhat.yml that include_tasks reaches on Rocky (issue #2386:
  # real printed only the [ERROR] block and exited 4 where krikri failed
  # the include, printed a recap and exited 2).
  module WholeRunLoadRefusal
    # True for the exceptions real refuses the whole run for. The set is
    # ansible-core's own AnsibleParserError family: the module-args
    # conflicts and type errors, the attribute validations, the
    # vars/loop_control loads, an unresolvable module name, and a file
    # that is not valid YAML.
    def self.handles?(ex : Exception) : Bool
      # The file-load refusals (a missing import target, one the loader
      # cannot read, an empty one, a vault blob with no secret) are at the
      # end of the list; they reach the same whole-run refusal from a
      # playbook/import load before any play content is parsed.
      case ex
      when ConflictingActionStatementsError,
           InvalidTaskAttributeError,
           InvalidPlayAttributeError,
           PlayHostsRequiredError,
           MetaActionTypeError,
           PlaybookParser::InvalidIncludeAttributeError,
           IncludeDirectiveError,
           PlaybookParser::NonDictVarsError,
           PlaybookParser::LoopControlError,
           KeywordValueTypeError,
           RoleVarsNotDictError,
           UnresolvedModuleError,
           YamlSyntaxError,
           ImportedPlaybookFileNotFoundError,
           ImportedPlaybookUnreadableError,
           EmptyPlaybookError,
           ImportPlaybookEntryError,
           ImportPlaybookRecursionError,
           RuntimeRecursionError
        true
      else
        false
      end
    end

    # A runtime-load rescue chain's side: raise the refusal out of the
    # include statement so exit_with decides the whole run's fate, rather
    # than the chain's own per-host failure display.
    def self.rethrow(ex : Exception) : Nil
      raise ex if handles?(ex)
    end

    # The play loop's side: print what real prints and exit with its
    # parser-error code. Each class carries the [ERROR] + Origin render
    # built at its raise site, where the source map lives; the classes
    # without one for a particular raise fall back to the bare [ERROR]
    # line real writes when it has no source position.
    def self.exit_with(ex : Exception) : NoReturn
      if render = refusal_render(ex)
        STDERR.print render
      elsif ex.is_a?(UnresolvedModuleError)
        # A module name that resolves nowhere can be raised with no
        # source position at all, and real writes that bare line to
        # stdout rather than stderr (see UnresolvedModuleError's own
        # comment).
        puts "[ERROR]: #{ex.message}".colorize(:red)
      else
        STDERR.puts "[ERROR]: #{ex.message}".colorize(:red)
      end
      # A playbook file real's DataLoader simply cannot find is the
      # generic-error rc=1, and the import-entry refusals carry real's own
      # code (the conflicting-spellings AnsibleError is 1, an entry that
      # imports itself takes the run down with 250); every other refusal
      # here is a parser error.
      exit(case ex
      when ImportedPlaybookFileNotFoundError then 1
      when ImportPlaybookEntryError          then ex.exit_code
      when ImportPlaybookRecursionError      then ex.exit_code
      when RuntimeRecursionError             then ex.exit_code
      when KeywordValueTypeError             then ex.exit_code
      else                                        4
      end)
    end

    private def self.refusal_render(ex : Exception) : String?
      case ex
      when ConflictingActionStatementsError             then ex.render
      when InvalidTaskAttributeError                    then ex.render
      when InvalidPlayAttributeError                    then ex.render
      when MetaActionTypeError                          then ex.render
      when PlaybookParser::InvalidIncludeAttributeError then ex.render
      when IncludeDirectiveError                        then ex.render
      when PlaybookParser::NonDictVarsError             then ex.render
      when PlaybookParser::LoopControlError             then ex.render
      when RoleVarsNotDictError                         then ex.render
      when UnresolvedModuleError                        then ex.render
      when YamlSyntaxError                              then ex.render
      else
        load_refusal_render(ex)
      end
    end

    # The file-load refusals a playbook/import reaches before parsing its
    # content, plus the keyword-value type refusals; split out only to keep
    # each case ladder small.
    private def self.load_refusal_render(ex : Exception) : String?
      case ex
      when ImportedPlaybookFileNotFoundError then ex.render
      when ImportedPlaybookUnreadableError   then ex.render
      when PlayHostsRequiredError            then ex.render
      when EmptyPlaybookError                then ex.render
      when ImportPlaybookEntryError          then ex.render
      when ImportPlaybookRecursionError      then ex.render
      when RuntimeRecursionError             then ex.render
      when KeywordValueTypeError             then ex.render
      end
    end
  end
end
