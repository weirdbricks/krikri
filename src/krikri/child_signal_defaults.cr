# ansible's module process (CPython) ignores SIGPIPE, but
# AnsibleModule.run_command spawns with subprocess.Popen's default
# restore_signals=True, which resets SIGPIPE/SIGXFSZ to SIG_DFL in the
# child: `yes | head -n 1`'s yes dies silently on the broken pipe and a
# `set -o pipefail` pipeline exits 141 with empty stderr. POSIX keeps an
# ignored signal across exec, so Crystal's own ignored SIGPIPE
# (stdio_pipe_guard.cr) otherwise reaches every spawned command and makes
# it print EPIPE chatter and exit 1 instead (issues #3184, #3191).
#
# Reset in the forked child right before exec, not in the parent:
# output_routing.cr explains why the parent must keep SIGPIPE ignored.
{% unless flag?(:win32) %}
  require "process"
  require "c/signal"

  struct Crystal::System::Process
    private def self.try_replace(prepared_args, envp, input, output, error, chdir)
      restore_child_signal_defaults
      previous_def(prepared_args, envp, input, output, error, chdir)
    end

    private def self.restore_child_signal_defaults : Nil
      LibC.signal(LibC::SIGPIPE, LibC::SIG_DFL)
      LibC.signal(LibC::SIGXFSZ, LibC::SIG_DFL)
      {% if LibC.has_constant?(:SIGXFZ) %}
        LibC.signal(LibC::SIGXFZ, LibC::SIG_DFL)
      {% end %}
    end
  end
{% end %}
