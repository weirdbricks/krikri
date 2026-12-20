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
        STDOUT.reopen(STDERR)
        yield
      ensure
        begin
          STDOUT.flush
        rescue IO::Error
        end
        STDOUT.reopen(saved)
        saved.close
      end
    end
  end
end
