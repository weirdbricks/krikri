# TaskExecutor - Main entry point
# This file maintains backward compatibility by importing the refactored components
#
# TaskExecutor is one class reopened across the files under task_executor/:
# - executor.cr              - the class itself and its state
# - executor_*.cr            - run loop, task execution, blocks/includes,
#                              loops, handlers, facts/register, display
# - executor_vars_context.cr - vars context building; requires its parts in
#   vars_context/ (magic and connection vars, hostvars views, keyword
#   resolvers, param templating) and error_text/ (source origins and the
#   [ERROR] / deprecation / warning text)
# - result_display.cr        - result display and formatting
# - handler_runner.cr        - handler notification and execution

require "./output_banner"
require "./profile_tasks"
require "./whole_run_load_refusal"
require "./raw_command_runner"
require "./task_executor/executor"
require "./task_executor/executor_run_loop"
require "./task_executor/executor_task_exec"
require "./task_executor/executor_blocks_includes"
require "./task_executor/executor_loops"
require "./task_executor/executor_handlers"
require "./task_executor/executor_vars_context"
require "./task_executor/executor_facts_register"
require "./task_executor/executor_display_misc"
require "./task_executor/result_display"
require "./task_executor/handler_runner"
require "./ssh_unreachable_msg"
