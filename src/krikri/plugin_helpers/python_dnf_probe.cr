require "./python_lib_gate"
require "./run_command_failure"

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
    #
    # The one exception: when NO candidate imports dnf, real's dnf4 module
    # (2.21's DnfModule._probe_interpreters) never reaches its transaction
    # at all - it fail_jsons "Could not import the dnf python module.
    # Please install `python3-dnf` package. (attempted [...])" with
    # results=[] before run() (live-verified vs 2.21.6 on this Debian dev
    # host, issue #2538: every post-validation dnf task failed there while
    # krikri shelled a missing `dnf` binary and reported its own CLI
    # failure). #python_dnf_bindings_gate reproduces that verdict: it
    # collects the ladder's outcome (the tracebacks already on stderr are
    # unchanged, #2122) and, when every candidate failed, returns the
    # fail_json shape. Specs force the verdict with the `_dnf_probe` seam
    # ("present"/"absent", mirroring dnf5's `_libdnf5_probe`): the probe
    # walks absolute interpreter paths a spec cannot shim, and most specs
    # run on hosts without python3-dnf - without the seam they would all
    # die at the gate instead of reaching the CLI paths they exercise.
    module PythonDnfProbe
      # Real's AnsibleModule.__init__ runs _check_locale before the dnf
      # module body, so the interpreter probe and every dnf CLI child
      # inherit a usable LANG/LC_ALL instead of the task's possibly
      # ungenerated locale. Without the same fallback libdnf's own
      # "Failed to set locale, defaulting to C.UTF-8" warning lands on the
      # module's stderr and an async result carries it where real's does
      # not (issue #2973). Every dnf-capable plugin includes this module.
      protected def module_locale_fallback? : Bool
        true
      end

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
        python_dnf_bindings_present?
      end

      # The ladder's verdict + stderr combined (see the module comment):
      # true when some candidate imports dnf, false when every candidate
      # that exists failed. The spec seam short-circuits the walk.
      private def python_dnf_bindings_present? : Bool
        case @params["_dnf_probe"]?
        when "present" then return true
        when "absent"  then return false
        end
        candidates = [Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python]
        candidates.concat(INTERPRETERS)
        # The probe subprocess inherits the module process's environment;
        # real's probe runs after _check_locale fixed it, so apply the same
        # usable-locale overlay remote_exec children get.
        probe_env = task_environment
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
              output: Process::Redirect::Close, error: Process::Redirect::Inherit, env: probe_env)
            return true if status.success?
          rescue IO::Error
            # A candidate that cannot be executed prints nothing for real's
            # probe either; it simply does not count as importing.
          end
        end
        false
      end

      # dnf.py's _probe_interpreters terminal failure (see above). The
      # attempted list is the module's own interpreter first, then the
      # three system candidates - never deduplicated, exactly as real
      # builds it. The result carries dnf4's fail_json shape
      # (msg/results/rc/failed in the module wrapper's key order).
      # fail_json(msg=, results=) only: no rc key in real's dict.
      DNF_BINDINGS_FAILURE_ORDER = %w[msg results failed]

      # ----- libdnf5 python-bindings bootstrap (shared with dnf5.cr) -----

      # The _ensure_dnf ladder dnf5.py runs at module start, shared by the
      # dnf5 plugin and by dnf: with use_backend: dnf5, which real's action
      # plugin dispatches to the dnf5 MODULE (issue #2538: a dnf task on a
      # libdnf5-less host died in that bootstrap while this engine shelled
      # a missing `dnf` binary instead). dnf5.cr keeps its own copy of the
      # identical ladder; this one serves the dnf plugin's dnf5 backend.
      LIBDNF5_PROBE_CMD = "/usr/libexec/platform-python -c 'import libdnf5' 2>/dev/null || " \
                          "/usr/bin/python3 -c 'import libdnf5' 2>/dev/null || " \
                          "/usr/bin/python -c 'import libdnf5' 2>/dev/null"
      LIBDNF5_AUTO_INSTALL_CMD = "dnf install -y python3-libdnf5"
      LIBDNF5_CHECK_MODE_MSG   = "python3-libdnf5 must be installed to use check mode. " \
                                 "If run normally this module can auto-install it, " \
                                 "see the auto_install_module_deps option."
      LIBDNF5_BOOTSTRAP_FAILURE_ORDER = %w[changed msg rc stdout stderr cmd stdout_lines stderr_lines]
      # The one-liner real's fail_json derives its `using <exe> (<version>)`
      # from: dnf5.py names `sys.executable` and `sys.version` of the
      # interpreter the MODULE runs under (the pinned or discovered one),
      # NOT the first import candidate of the probe ladder - live-captured
      # vs 2.21.6 on the kpg Rocky golden (issue #3119): real prints
      # /usr/bin/python3 there while /usr/libexec/platform-python also
      # exists, and this engine used to name the ladder's first hit.
      LIBDNF5_INTERPRETER_PROBE_CMD = %{import sys; sys.stdout.write(sys.executable + " (" + sys.version.replace(chr(10), "") + ")")}

      # The interpreter the module runs under - the same source the dnf4
      # gate's attempted list uses (real's sys.executable).
      private def module_interpreter_path : String
        Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python || "/usr/bin/python3"
      end

      private def libdnf5_probe_says_present?(attempt : Int32) : Bool
        case @params["_libdnf5_probe"]?
        when "present"             then true
        when "absent"              then false
        when "absent-then-present" then attempt >= 2
        else                            remote_exec(LIBDNF5_PROBE_CMD)[:exit_code] == 0
        end
      end

      private def libdnf5_import_gate : PluginResult?
        return nil if libdnf5_probe_says_present?(1)

        if true?(@params["_ansible_check_mode"]?)
          return PluginResult.new(changed: false, failed: true, msg: LIBDNF5_CHECK_MODE_MSG)
        end

        if true?(@params["auto_install_module_deps"]?, true)
          if failure = PluginHelpers::RunCommandFailure.exec_check("dnf")
            return PluginHelpers::RunCommandFailure.exec_failure_detail("dnf", failure[0], LIBDNF5_AUTO_INSTALL_CMD,
              key_order: LIBDNF5_BOOTSTRAP_FAILURE_ORDER)
          end
          result = remote_exec(LIBDNF5_AUTO_INSTALL_CMD)
          unless result[:exit_code] == 0
            failed = PluginHelpers::RunCommandFailure.nonzero_exit(LIBDNF5_AUTO_INSTALL_CMD, result[:exit_code], result[:stdout], result[:stderr])
            failed.key_order = LIBDNF5_BOOTSTRAP_FAILURE_ORDER
            return failed
          end
          return nil if libdnf5_probe_says_present?(2)
        end

        raw = remote_exec("#{shell_single_quote(module_interpreter_path)} -c #{shell_single_quote(LIBDNF5_INTERPRETER_PROBE_CMD)}")[:stdout].strip
        exe, version = if idx = raw.index(" (")
                         {raw[0...idx], raw[(idx + 2)..].rstrip(")")}
                       else
                         {module_interpreter_path, ""}
                       end
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Could not import the libdnf5 python module using #{exe} (#{version}). " \
               "Ensure python3-libdnf5 package is installed (either manually or via the auto_install_module_deps option) " \
               "or that you have specified the correct ansible_python_interpreter. " \
               "(attempted ['/usr/libexec/platform-python', '/usr/bin/python3', '/usr/bin/python']).",
          failures: [] of String
        )
      end

      private def python_dnf_bindings_gate : PluginResult?
        return nil if python_dnf_bindings_present?

        module_interpreter = Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python || ""
        attempted = ([module_interpreter] + INTERPRETERS).map { |path| "'#{path}'" }.join(", ")
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Could not import the dnf python module. Please install `python3-dnf` package. (attempted [#{attempted}])",
          results: [] of String,
          key_order: DNF_BINDINGS_FAILURE_ORDER
        )
      end
    end
  end
end
