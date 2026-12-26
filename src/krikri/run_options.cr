require "json"

module Krikri
  # Command-line facts exposed to playbooks as magic vars
  # (ansible_run_tags, ansible_skip_tags, ansible_forks).
  module RunOptions
    class_property run_tags : Array(String) = [] of String
    class_property skip_tags : Array(String) = [] of String
    class_property play_name : String = ""
    class_property inventory_sources : Array(String) = [] of String
    # The effective fork count: seeded from ANSIBLE_FORKS (DEFAULT_FORKS)
    # at startup and overridden by -f/--forks. Ansible's own default is 5.
    class_property forks : Int32? = nil
    # Numeric -v/-vv/... verbosity, readable from output paths that don't
    # carry the executor (HandlerRunner, ResultDisplay).
    class_property verbosity : Int32 = 0
    # The parsed -e/--extra-vars values. The eager plugin pre-upload pass
    # runs before any TaskExecutor context exists; without this view an
    # `-e ansible_connection=...` would be invisible there and the pass
    # could dial SSH at an SSM/local target.
    class_property extra_vars : Hash(String, JSON::Any) = {} of String => JSON::Any
    # The parsed -u/--user value. Ansible treats it as only the DEFAULT of
    # the remote_user keyword (playbook/base.py's
    # `context.cliargs_deferred_get('remote_user')`), so every variable -
    # the inventory's ansible_user included - wins over it (live-verified vs
    # 2.21.6, issue #2876). ConnectionSettings consults it after the
    # variable ladder, and the executor's legacy-alias synthesis fills
    # `{{ ansible_user }}`/`{{ ansible_ssh_user }}` from it when no variable
    # defines a user, exactly like PlayContext.update_vars.
    class_property remote_user : String? = nil
    # The parsed -c/--connection value. Ansible treats it as the DEFAULT of
    # the play's connection: keyword, which outranks nothing but the ssh
    # fallback and is inherited by delegated tasks whose delegate defines no
    # ansible_connection variable of its own (issue #3590).
    class_property connection_override : String? = nil
  end
end
