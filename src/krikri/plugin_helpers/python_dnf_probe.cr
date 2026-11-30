require "./python_lib_gate"

module Krikri
  module PluginHelpers
    # The python-dnf import probe ansible's dnf module (dnf4 backend) runs in
    # DnfModule.__init__, before any transaction.
    #
    # dnf.py walks `[sys.executable, '/usr/libexec/platform-python',
    # '/usr/bin/python3', '/usr/bin/python']` through
    # respawn.probe_interpreters_for_module, which runs `<python> -c 'import
    # dnf'` for each and stops at the first success, skipping a path that
    # does not exist. That probe does NOT capture the subprocess's stderr, so
    # every failing candidate leaves its traceback on the MODULE's own
    # stderr; async_wrapper folds a module's stderr into the job file
    # (`if stderr: result['stderr'] = stderr`), which is why real's async dnf
    # result carries tracebacks a sync run discards (issue #2122,
    # pacifica.ansible_pacifica: the discovered /usr/bin/python3.12 could not
    # import dnf while platform-python could, and that leaked traceback was the
    # round's only remaining difference).
    #
    # krikri talks to the dnf CLI rather than libdnf, so the ladder's VERDICT
    # decides nothing here: it is run for the stderr it prints, which a sync
    # task drops exactly as real drops its module stderr and an async one
    # carries into the result. The interpreter paths themselves are never
    # echoed by a traceback, so only which candidates exist on the target and
    # which can import dnf change what is printed.
    module PythonDnfProbe
      # respawn.probe_interpreters_for_module's system candidates, in dnf.py's
      # own order - sys.executable is tried first and is never deduplicated
      # against these (a task pinning /usr/bin/python3 makes real probe that
      # same path twice, and both tracebacks show).
      INTERPRETERS = ["/usr/libexec/platform-python", "/usr/bin/python3", "/usr/bin/python"]

      # Included into a plugin class, so @vars is the task's variable context
      # and the module interpreter is the one ansible_python_interpreter or
      # discovery selects - the same interpreter real would run the module
      # under, and therefore the same sys.executable.
      private def probe_python_dnf_bindings : Nil
        candidates = [Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python]
        candidates.concat(INTERPRETERS)
        candidates.each do |interpreter|
          next unless interpreter
          # sys.executable is always absolute while a pinned
          # ansible_python_interpreter may be a bare command name; resolve
          # that the way the target's PATH would and skip a candidate that
          # resolves nowhere (os.path.exists in real).
          path = File.exists?(interpreter) ? interpreter : Process.find_executable(interpreter)
          next unless path
          begin
            status = Process.run(path, {"-c", "import dnf"},
              output: Process::Redirect::Close, error: Process::Redirect::Inherit)
            return if status.success?
          rescue IO::Error
            # A candidate that cannot be executed prints nothing for real's
            # probe either, and the verdict is unused here.
          end
        end
      end
    end
  end
end
