module Krikri
  # Ansible's module-interpreter-not-found surface: a module payload is
  # launched under an interpreter the machine doing the work does not have,
  # the shell answers "not found", the payload's stdout is therefore not
  # module JSON, and plugins/action/__init__.py's `_parse_returned_data`
  # turns that deserialization failure into
  #
  #   [ERROR]: Task failed: Action failed: The module interpreter 'X' was not found.
  #   ...
  #   fatal: [host]: FAILED! => {"changed": false, "module_stderr": ...,
  #                              "msg": "The module interpreter 'X' was not found.",
  #                              "rc": 127}
  #
  # (live-captured vs 2.21.6). Every interpreter krikri can name fails
  # through this one wording: the host's python interpreter, a role-private
  # module source's own shebang line, the PowerShell interpreter a win_*
  # module payload runs under, and gather_facts' own setup bootstrap - so
  # the message, the help text and the rc-127 capture cannot drift apart per
  # call site. Deliberately dependency-free (no ansible-side requires): the
  # plugins that emit it are standalone binaries.
  module InterpreterNotFound
    def self.message(interpreter : String) : String
      "The module interpreter '#{interpreter}' was not found."
    end

    def self.help_text : String
      "Consider overriding the configured interpreter path for this host. See stdout/stderr for the returned output."
    end

    # The [ERROR] header text real's action layer prefixes the message with.
    def self.action_failure_detail(interpreter : String) : String
      "Action failed: #{message(interpreter)}"
    end

    # The module capture real's payload carries, as {module_stderr,
    # module_stdout}. Over ssh the module run is a non-pipelined session, so
    # a `-tt` pty carries the shell's own not-found line on stdout and
    # leaves only the client's close notice on stderr (live-verified vs
    # 2.21.6 - the shape issue #1646's round captured from
    # t_woerner.ipareplica), worded by the target's own /bin/sh: dash says
    # "1: X: not found" while bash says "line 1: X: No such file or
    # directory". A controller-side run has no ssh session to close, so the
    # shell's line is the stderr and stdout stays empty.
    def self.capture(interpreter : String, remote_addr : String?, dash_shell : Bool) : {String, String}
      unless remote_addr
        return {"/bin/sh: 1: #{interpreter}: not found\n", ""}
      end
      {"Shared connection to #{remote_addr} closed.\r\n",
       dash_shell ? "/bin/sh: 1: #{interpreter}: not found\r\n" : "/bin/sh: line 1: #{interpreter}: No such file or directory\r\n"}
    end
  end
end
