require "log"

lib LibC
  fun dup(oldfd : Int32) : Int32
end

module Krikri
  # Keeps plugin process output streams separated: STDOUT is the wire the
  # controller parses as either the one-shot result JSON or the daemon's
  # length-prefixed frames, and STDERR is for diagnostics.
  #
  # WHY: Crystal's default `Log::IOBackend` writes to STDOUT, and Beryl's TLS
  # handshake logs a `Log.warn` whenever an HTTPS peer negotiates a key
  # exchange without ML-KEM (github.com negotiates X25519). That line landed
  # ahead of the plugin's JSON/frame bytes, so the controller failed with
  # "Failed to parse plugin output" or read the warning's first four bytes as
  # a huge frame length ("daemon frame too large"). Ansible's module protocol
  # reserves module stdout for the result JSON and sends library diagnostics
  # to stderr; do the same and keep stray writes off the wire even if a
  # future library puts directly to STDOUT.
  module PluginStdio
    @@log_configured = false

    def self.configure_log : Nil
      return if @@log_configured
      @@log_configured = true
      Log.setup(:info, Log::IOBackend.new(STDERR, dispatcher: Log::DispatchMode::Sync))
    end

    # Runs *block* with STDOUT pointed at STDERR, restoring STDOUT
    # afterwards. Covers Crystal puts/print, Log's backend, and child
    # processes that inherit stdout.
    def self.with_stdout_on_stderr(&)
      saved_fd = LibC.dup(STDOUT.fd)
      raise IO::Error.from_errno("dup STDOUT") if saved_fd < 0
      saved = IO::FileDescriptor.new(saved_fd)
      begin
        STDOUT.flush
        detach_stdout_from_event_loop
        STDOUT.reopen(STDERR)
        yield
      ensure
        begin
          STDOUT.flush
        rescue IO::Error
        end
        detach_stdout_from_event_loop
        STDOUT.reopen(saved)
        saved.close
      end
    end

    # Crystal's IO::FileDescriptor#reopen calls event_loop.reopened AFTER
    # dup3 already replaced the descriptor, and that resumes the fd's poll
    # descriptor by running epoll_ctl(EPOLL_CTL_DEL) on the new file. Once
    # STDOUT has been registered with the event loop - a write that hit
    # EAGAIN on a full pipe, which a large daemon response does under load -
    # that DEL fails with ENOENT and its unhandled RuntimeError kills the
    # resident plugin daemon mid-request, so the controller sees EOF instead
    # of the result (issue #3122). Detaching the registration first and
    # invalidating its arena slot makes Crystal's reopened hook a no-op.
    private def self.detach_stdout_from_event_loop : Nil
      Crystal::EventLoop.remove(STDOUT)
      STDOUT.__evloop_data = Crystal::EventLoop::Polling::Arena::INVALID_INDEX
    end
  end
end
