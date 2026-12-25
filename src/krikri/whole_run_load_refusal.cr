require "./ansible_install"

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

    def initialize(kind : String = "tasks")
      message = "Unexpected Exception, this is probably a bug: maximum recursion depth exceeded"
      super(message)
      @render = if kind == "tasks"
                  include_tasks_traceback_render(message)
                else
                  "[ERROR]: #{message}\n"
                end
      @exit_code = 250
    end

    # ansible-core 2.21.6 / Python 3.13's stderr for self-recursive
    # include_tasks: the first traceback compressed with Python's
    # "[Previous line repeated N more times]" run, then the chained
    # AnsibleError (live-captured RC-006). The install and stdlib paths
    # follow AnsibleInstall so the block names the host's own layout
    # without consulting any installed ansible tree.
    private def include_tasks_traceback_render(event : String) : String
      pkg = AnsibleInstall.package_path
      stdlib = AnsibleInstall.stdlib_path
      String.build do |io|
        io << "[ERROR]: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 663, "cli_executor",
          "exit_code = cli.run()")
        io << trace_frame(pkg, "cli/playbook.py", 152, "run",
          "results = pbex.run()")
        io << trace_frame(pkg, "executor/playbook_executor.py", 179, "run",
          "result = self._tqm.run(play=play)")
        io << trace_frame(pkg, "executor/task_queue_manager.py", 403, "run",
          "play_return = strategy.run(iterator, play_context)")
        io << trace_frame(pkg, "plugins/strategy/linear.py", 334, "run",
          "iterator.add_tasks(host, all_blocks[host])",
          "    ~~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^")
        io << trace_frame(pkg, "executor/play_iterator.py", 629, "add_tasks",
          "self.set_state_for_host(host.name, self._insert_tasks_into_state(self.get_host_state(host), task_list))",
          "                                       ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^")
        insert_frame = trace_frame(pkg, "executor/play_iterator.py", 604, "_insert_tasks_into_state",
          "state.tasks_child_state = self._insert_tasks_into_state(state.tasks_child_state, task_list)",
          "                              ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^")
        io << insert_frame << insert_frame << insert_frame
        io << "  [Previous line repeated 244 more times]\n"
        io << trace_frame(pkg, "executor/play_iterator.py", 606, "_insert_tasks_into_state",
          "target_block = state._blocks[state.cur_block].copy(exclude_tasks=True)")
        block_frame = trace_frame(pkg, "playbook/block.py", 184, "copy",
          "new_me._parent = self._parent.copy(exclude_tasks=True)",
          "                     ~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^")
        include_frame = trace_frame(pkg, "playbook/task_include.py", 102, "copy",
          "new_me = super(TaskInclude, self).copy(exclude_parent=exclude_parent, exclude_tasks=exclude_tasks)")
        task493_frame = trace_frame(pkg, "playbook/task.py", 493, "copy",
          "new_me._parent = self._parent.copy(exclude_tasks=exclude_tasks)",
          "                     ~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^")
        245.times do
          io << block_frame << include_frame << task493_frame
        end
        io << block_frame << include_frame
        io << trace_frame(pkg, "playbook/task.py", 489, "copy",
          "new_me = super(Task, self).copy()")
        io << trace_frame(pkg, "playbook/base.py", 436, "copy",
          "setattr(new_me, name, shallowcopy(getattr(self, f'_{name}', Sentinel)))",
          "                          ~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^")
        io << trace_frame(stdlib, "copy.py", 80, "copy", "return copier(x)")
        io << trace_frame(pkg, "module_utils/_internal/_datatag/__init__.py", 878, "__copy__",
          "return super()._copy_collection()",
          "           ~~~~~~~~~~~~~~~~~~~~~~~~^^")
        io << trace_frame(pkg, "module_utils/_internal/_datatag/__init__.py", 719, "_copy_collection",
          "return AnsibleTagHelper.tag_copy(self, type(self)._item_source(self), value_type=type(self))  # type: ignore[misc]",
          "           ~~~~~~~~~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^")
        io << trace_frame(pkg, "module_utils/_internal/_datatag/__init__.py", 139, "tag_copy",
          "src_tags = AnsibleTagHelper.tags(src)")
        io << trace_frame(pkg, "module_utils/_internal/_datatag/__init__.py", 83, "tags",
          "tags = _try_get_internal_tags_mapping(value)")
        io << "RecursionError: maximum recursion depth exceeded\n\n"
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 672, "cli_executor",
          "raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex")
        io << "ansible.errors.AnsibleError: " << event << "\n\n"
      end
    end

    private def trace_frame(root : String, rel : String, line : Int32, fn : String,
                            source : String, caret : String? = nil) : String
      frame = "  File \"#{root}/#{rel}\", line #{line}, in #{fn}\n    #{source}\n"
      caret ? frame + caret + "\n" : frame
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
           InvalidReservedParamError,
           InvalidPlayAttributeError,
           PlayHostsRequiredError,
           MetaActionTypeError,
           PlaybookParser::InvalidIncludeAttributeError,
           IncludeDirectiveError,
           PlaybookParser::NonDictVarsError,
           InvalidVarsFileError,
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
      when InvalidReservedParamError         then ex.exit_code
      else                                        4
      end)
    end

    private def self.refusal_render(ex : Exception) : String? # ameba:disable Metrics/CyclomaticComplexity
      case ex
      when ConflictingActionStatementsError             then ex.render
      when InvalidTaskAttributeError                    then ex.render
      when InvalidPlayAttributeError                    then ex.render
      when MetaActionTypeError                          then ex.render
      when PlaybookParser::InvalidIncludeAttributeError then ex.render
      when IncludeDirectiveError                        then ex.render
      when PlaybookParser::NonDictVarsError             then ex.render
      when InvalidVarsFileError                         then ex.render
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
      when InvalidReservedParamError         then ex.render
      end
    end
  end
end
