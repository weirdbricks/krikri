require "base64"
require "compress/gzip"
require "random/secure"
require "krikri-aws-ssm"
require "ssm-pipe-bridge"
require "./shell"
require "./connection_settings"
require "./ssm_settings"
require "./ssm_registry"
require "./ssm_unreachable_msg"

module Krikri
  # The controller-side SSM transport seam.
  #
  # SSHManager's four entry points (exec, exec_script, upload, download)
  # delegate here whenever ConnectionSettings resolved the dispatch to one
  # of the SSM aliases. The session itself comes from SsmRegistry, keyed
  # by host name + SsmSettings identity; this module drives one serialized
  # shell inside it.
  #
  # One operation at a time per session (SsmRegistry#operation_lock): the
  # marker protocol is not reentrant, so a second command's begin/end
  # markers would otherwise interleave with the first's. The public entry
  # points take the lock; the internal `_locked` helpers assume it and are
  # how upload runs its chmod/rename without deadlocking.
  #
  # Transfers stream base64 in pty-safe 3000-byte lines, batched several
  # lines per session write. Upload probes the target once per session for a
  # decompressor and compresses to a controller temp file (see
  # #compress_for_upload); download picks zstd, gzip or raw the same way and
  # streams the target's `base64` output straight to disk. Every stdin
  # bootstrap waits for a split READY marker before writing bytes, because
  # the pty's canonical buffer is ~4KB and a payload written before the
  # shell reaches `head` would be dropped. See #3384.
  module SsmTransport
    extend self

    alias Result = NamedTuple(exit_code: Int32, stdout: String, stderr: String)

    DEFAULT_TIMEOUT = 3600
    # Ansible's "unreachable" exit code for a transport that produced no
    # remote result (no exit line parsed, session closed, timeout).
    TRANSPORT_FAILURE = 255
    # Settle delay after READY so the consumer is reading before the first
    # payload lines are written into the pty.
    BOOTSTRAP_SETTLE = 50.milliseconds
    # Linux MAX_CANON is 4096; keep a conservative margin for the marker
    # and printf scaffolding around the command itself.
    MAX_COMMAND_BYTES = 3500
    # pty canonical input line limit (4096) with margin.
    BASE64_LINE_BYTES = 3000
    # A raw chunk whose base64 is exactly one 3000-byte line. A multiple of
    # 3 means no padding except on the final chunk, so the streamed
    # payload's total size can be computed from the file size alone.
    RAW_CHUNK_BYTES    = 2250
    DECODE_BATCH_BYTES = 4096
    # Lines per session write; the newline-wrapped stream is identical to
    # one line per write, so wrapped_base64_size stays exact.
    LINES_PER_WRITE = 21
    BATCH_RAW_BYTES = RAW_CHUNK_BYTES * LINES_PER_WRITE

    # The SSM service limits messages per second, not bytes, so the shard's
    # default 1 KiB frames cap throughput. KRIKRI_SSM_LEGACY_FRAMES=1 keeps
    # the shard defaults for agents that reject the larger frames (#3384).
    SSM_CHUNK_SIZE                 =      16_384
    SSM_SEND_WINDOW_BYTES          = 262_144_i64
    SSM_MIN_RETRANSMISSION_TIMEOUT = 10.milliseconds
    LEGACY_FRAMES_ENV              = "KRIKRI_SSM_LEGACY_FRAMES"

    ZSTD_UPLOAD_LEVEL = "-3"

    class Error < Exception
    end

    private record Markers, start : String, finish : String,
      ready_first : String, ready_second : String do
      # Printed as two quoted words so an echoed command line can never
      # contain this concatenated marker.
      def ready : String
        ready_first + ready_second
      end
    end

    # The capability record lives in the registry (it caches it per
    # dispatch key, #3514); this alias keeps existing references valid.
    alias TransferCapabilities = SsmRegistry::TransferCapabilities
    record UploadSource, path : String, decoder : String, cleanup : Proc(Nil)

    PROBE_COMMAND = %q{if command -v gzip >/dev/null 2>&1; then g=gzip; else g=no; fi; if command -v zstd >/dev/null 2>&1; then z=zstd; else z=no; fi; printf '%s %s\n' "$g" "$z"}

    # Last-progress clock for the pipe's idle cap; traffic in either
    # direction resets it.
    private class PipeProgress
      def initialize
        @mutex = Mutex.new
        @last = Time.instant
      end

      def touch : Nil
        @mutex.synchronize { @last = Time.instant }
      end

      def idle : Time::Span
        @mutex.synchronize { Time.instant - @last }
      end
    end

    # --- public operations -------------------------------------------------

    def exec(conn : ConnectionSettings, command : String,
             timeout : Int32 = DEFAULT_TIMEOUT) : Result
      settings = settings_for(conn)
      return windows_result if settings.windows_target?

      with_operation(conn, settings) do |session|
        result = exec_locked(conn, session, settings, command, timeout)
        SsmRegistry.end_operation(session, result[:exit_code] != TRANSPORT_FAILURE)
        result
      end
    rescue ex
      failure(ex)
    end

    def exec_script(conn : ConnectionSettings, script : String,
                    timeout : Int32 = DEFAULT_TIMEOUT) : Result
      settings = settings_for(conn)
      return windows_result if settings.windows_target?

      with_operation(conn, settings) do |session|
        result = exec_script_locked(session, settings, script, timeout)
        SsmRegistry.end_operation(session, result[:exit_code] != TRANSPORT_FAILURE)
        result
      end
    rescue ex
      failure(ex)
    end

    # Mirrors SSHManager.upload's contract: returns Nil, raises on failure.
    def upload(conn : ConnectionSettings, local_path : String, remote_path : String,
               mode : Int32? = 0o644, recursive : Bool = false) : Nil
      settings = settings_for(conn)
      raise Error.new(settings.windows_unsupported_message) if settings.windows_target?
      validate_upload_source(local_path, recursive)
      perform_upload(conn, settings, local_path, remote_path, mode)
    end

    # Mirrors SSHManager.download's contract: returns Nil, raises on failure.
    # *gzip* true insists on a gzip stream (an error when the target has no
    # gzip); false lets the transport pick (see #download_mode).
    def download(conn : ConnectionSettings, remote_path : String, local_path : String,
                 timeout : Int32 = DEFAULT_TIMEOUT, gzip : Bool = false) : Nil
      settings = settings_for(conn)
      raise Error.new(settings.windows_unsupported_message) if settings.windows_target?
      perform_download(conn, settings, remote_path, local_path, timeout, gzip)
    end

    # Runs the uploaded *remote_script* on the target with its stdin/stdout
    # moved as a raw byte stream: *input* is fed to the remote command's
    # stdin and *output* receives its stdout. The script puts the pty in raw
    # mode and prints one start marker; after that line every byte is
    # protocol data.
    #
    # The command's status is not taken from the agent's ExitCode: the
    # runner writes it to *status_path* for the caller to read over a fresh
    # session. Result[:exit_code] is only a fallback.
    #
    # A transport failure is the usual 255/SsmUnreachableMsg shape. The
    # session is NOT reused after a pipe (the script has replaced the shell),
    # so the caller terminates it (see SsmRsyncRsh).
    def pipe(conn : ConnectionSettings, remote_script : String, status_path : String,
             stderr_path : String, input : IO, output : IO,
             timeout : Int32 = DEFAULT_TIMEOUT) : Result
      settings = settings_for(conn)
      return windows_result if settings.windows_target?

      with_operation(conn, settings) do |session|
        raise Error.new(prep_failure[:stderr]) unless prepare_locked(session, settings)
        result = pipe_locked(session, settings, remote_script, status_path, stderr_path,
          input, output, timeout)
        SsmRegistry.end_operation(session, false)
        result
      end
    rescue ex
      failure(ex)
    end

    # The op-lock bracket shared by exec/exec_script/pipe and, via
    # with_transfer, upload/download: open the session, serialize on its
    # operation lock, and end the operation (unsafe on raise) around the
    # block.
    private def self.with_operation(conn : ConnectionSettings, settings : SsmSettings, &)
      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          yield session
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    end

    # --- locked implementations -------------------------------------------

    private def self.exec_locked(conn : ConnectionSettings, session : SsmRegistry::SessionHandle,
                                 settings : SsmSettings, command : String,
                                 timeout : Int32) : Result
      return prep_failure unless prepare_locked(session, settings)
      # A command longer than the pty's canonical line limit is silently
      # truncated by the line discipline. Run it through the stdin-fed
      # bootstrap instead.
      return exec_script_locked(session, settings, command, timeout) if command.bytesize > MAX_COMMAND_BYTES

      markers = new_markers
      line = String.build do |io|
        io << "printf '\\n%s\\n' " << Shell.quote_arg(markers.start)
        io << "; /bin/bash -c " << Shell.quote_arg(command)
        io << "; printf '\\n%s\\n%s\\n' \"$?\" " << Shell.quote_arg(markers.finish)
      end
      # Quote every command byte, not the raw command: a shell-quoted single
      # quote expands to three bytes, so a short command full of quotes can
      # still overflow MAX_CANON and truncate the end marker.
      return exec_script_locked(session, settings, command, timeout) if line.bytesize > MAX_COMMAND_BYTES

      session.write(line + "\n")
      collect(session, markers, timeout)
    end

    private def self.exec_script_locked(session : SsmRegistry::SessionHandle,
                                        settings : SsmSettings, script : String,
                                        timeout : Int32) : Result
      return prep_failure unless prepare_locked(session, settings)

      payload = Base64.strict_encode(script)
      markers = new_markers
      line = String.build do |io|
        io << "printf '\\n%s\\n' " << Shell.quote_arg(markers.start)
        # READY comes from inside the consumer: on a live agent, printing it
        # before the pipeline starts let the first ~200 KiB be written before
        # `head` was reading, and the agent dropped it.
        io << "; ( printf '%s%s\\n' " << Shell.quote_arg(markers.ready_first) << ' '
        io << Shell.quote_arg(markers.ready_second) << " >&2; exec head -c "
        io << wrapped_encoded_size(payload.bytesize.to_i64) << " ) | base64 -d | bash"
        io << "; printf '\\n%s\\n%s\\n' \"$?\" " << Shell.quote_arg(markers.finish)
      end
      session.write(line + "\n")
      return bootstrap_failure unless wait_for_marker(session, markers.ready, timeout)
      sleep BOOTSTRAP_SETTLE
      write_payload(session, payload, timeout)
      collect_after_ready(session, markers.finish, timeout)
    end

    private def self.perform_upload(conn : ConnectionSettings, settings : SsmSettings,
                                    local_path : String, remote_path : String,
                                    mode : Int32?) : Nil
      with_transfer(conn, settings, "Failed to upload #{local_path} to #{remote_path}") do |session|
        capabilities = capabilities_locked(conn, session, settings, DEFAULT_TIMEOUT)
        source = compress_for_upload(local_path, capabilities)
        begin
          result = stream_upload_locked(session, source, remote_path, mode)
          unless result[:exit_code] == 0
            raise Error.new("Failed to upload #{local_path} to #{settings.target}:#{remote_path}: #{error_detail(result[:stderr])}")
          end
        ensure
          source.cleanup.call
        end
      end
    end

    # The transfer bracket shared by upload and download: the op-locked,
    # prepared session (ended cleanly on success), with failures mapped to
    # the unreachable line for shard errors and *failure_prefix* otherwise.
    private def self.with_transfer(conn : ConnectionSettings, settings : SsmSettings,
                                   failure_prefix : String, &) : Nil
      with_operation(conn, settings) do |session|
        raise Error.new(prep_failure[:stderr]) unless prepare_locked(session, settings)
        yield session
        SsmRegistry.end_operation(session, true)
      end
    rescue ex : KrikriAwsSsm::Error
      raise Error.new(SsmUnreachableMsg.unreachable_text(ex))
    rescue ex : Error
      raise ex
    rescue ex
      raise Error.new("#{failure_prefix}: #{ex.message}")
    end

    private def self.perform_download(conn : ConnectionSettings, settings : SsmSettings,
                                      remote_path : String, local_path : String,
                                      timeout : Int32, gzip : Bool) : Nil
      with_transfer(conn, settings, "Failed to download #{remote_path} to #{local_path}") do |session|
        capabilities = capabilities_locked(conn, session, settings, timeout)
        if gzip && !capabilities.gzip
          raise Error.new("#{SsmUnreachableMsg::PREFIX}target has no gzip for a compressed download")
        end
        local_zstd = Process.find_executable("zstd")
        mode = download_mode(gzip, capabilities, local_zstd)
        download_locked(session, remote_path, local_path, timeout, mode, local_zstd)
      end
    end

    private def self.download_locked(session : SsmRegistry::SessionHandle,
                                     remote_path : String, local_path : String,
                                     timeout : Int32, mode : String, local_zstd : String?) : Nil
      markers = new_markers
      source = download_source_command(remote_path, mode)
      line = String.build do |io|
        io << "printf '\\n%s\\n' " << Shell.quote_arg(markers.start)
        io << "; " << source
        io << "; printf '\\n%s\\n%s\\n' " << Shell.quote_arg(markers.finish) << " \"$?\""
      end
      session.write(line + "\n")

      final_tmp = local_temp_path(local_path)
      raw_tmp = local_temp_path(local_path, mode == "zstd" ? ".zst" : ".gz")
      begin
        File.open(mode == "raw" ? final_tmp : raw_tmp, "wb") do |sink|
          result = receive_base64_stream(session, markers, timeout, sink)
          raise Error.new(download_failure_text(result, remote_path, local_path)) unless result[:exit_code] == 0
        end
        case mode
        when "zstd"
          decompress_zstd_locally(local_zstd, raw_tmp, final_tmp, remote_path)
        when "gzip"
          File.open(raw_tmp, "rb") do |input|
            Compress::Gzip::Reader.open(input) do |reader|
              File.open(final_tmp, "wb") { |output| IO.copy(reader, output) }
            end
          end
        end
        File.rename(final_tmp, local_path)
      ensure
        File.delete(raw_tmp) if File.exists?(raw_tmp)
        File.delete(final_tmp) if File.exists?(final_tmp)
      end
    end

    # The target-side command that writes *remote_path* to stdout as base64.
    # The wrapper reports `$?`, and a pipeline's status is its last command's,
    # so `zstd < missing | base64` would exit 0 with an empty stream. An
    # unreadable path therefore takes the plain `base64 <` branch, which fails
    # with the shell's own error and a non-zero status. Public as a spec seam.
    def self.download_source_command(remote_path : String, mode : String) : String
      quoted = Shell.quote_arg(remote_path)
      raw = "base64 < #{quoted}"
      compressor = case mode
                   when "zstd" then "zstd #{ZSTD_UPLOAD_LEVEL} -q -c"
                   when "gzip" then "gzip -c"
                   else             return raw
                   end
      "if [ -r #{quoted} ] && [ ! -d #{quoted} ]; then #{compressor} < #{quoted} | base64; else #{raw}; fi"
    end

    # Which stream a download asks the target for: "gzip" when the caller
    # insisted, else "zstd" when both ends have it, else "gzip" when the
    # target has it, else "raw". Public as a spec seam.
    def self.download_mode(explicit_gzip : Bool, capabilities : TransferCapabilities,
                           local_zstd : String?) : String
      return "gzip" if explicit_gzip
      return "zstd" if capabilities.zstd && local_zstd
      capabilities.gzip ? "gzip" : "raw"
    end

    private def self.decompress_zstd_locally(local_zstd : String?, input_path : String,
                                             output_path : String, remote_path : String) : Nil
      raise Error.new("local zstd is unavailable to decode #{remote_path}") unless local_zstd
      status = File.open(output_path, "wb") do |output|
        Process.run(local_zstd, ["-dcq", input_path], output: output, error: Process::Redirect::Close)
      end
      raise Error.new("Failed to decompress the zstd download of #{remote_path}") unless status.success?
    end

    private def self.download_failure_text(result : Result, remote_path : String,
                                           local_path : String) : String
      "Failed to download #{remote_path} to #{local_path}: #{error_detail(result[:stderr])}"
    end

    private def self.error_detail(stderr : String) : String
      detail = stderr.strip
      detail.empty? ? "no output" : detail
    end

    # --- rsync pipe -------------------------------------------------------

    private def self.pipe_locked(session : SsmRegistry::SessionHandle, settings : SsmSettings,
                                 remote_script : String, status_path : String, stderr_path : String,
                                 input : IO, output : IO, timeout : Int32) : Result
      token = Random::Secure.hex(10)
      start_head = "!KRIKRI-SSM-PIPE-"
      start_tail = "START-#{token}"
      start_marker = start_head + start_tail
      # The marker's two halves travel separately so an echoed launch line can
      # never contain the concatenated marker (the same reason Markers prints
      # READY as two quoted words).
      #
      # SSM_PIPE_STDERR is the bridge shard's own name for its stderr file
      # (must never share the pty with the protocol); the runner's own
      # variables keep the KRIKRI_ prefix.
      line = String.build do |io|
        io << "KRIKRI_SSM_PIPE_START_A=" << Shell.quote_arg(start_head) << ' '
        io << "KRIKRI_SSM_PIPE_START_B=" << Shell.quote_arg(start_tail) << ' '
        io << "KRIKRI_SSM_PIPE_STATUS=" << Shell.quote_arg(status_path) << ' '
        io << "SSM_PIPE_STDERR=" << Shell.quote_arg(stderr_path) << ' '
        io << "exec /bin/bash " << Shell.quote_arg(remote_script)
      end
      if line.bytesize > MAX_COMMAND_BYTES
        raise Error.new("rsync pipe launch line exceeds the pty canonical line limit")
      end
      session.write(line + "\n")

      # Binary input written before the runner switches the pty to raw mode
      # would sit in the canonical queue; the writer waits for the marker.
      started = Channel(Nil).new(1)
      progress = PipeProgress.new
      spawn do
        pipe_input(session, input, started, progress)
      rescue
        # The reader reports the pipe's outcome; a write that loses the race
        # with session termination (the remote command failed early) is
        # expected and must not take the process down.
      end

      begin
        read_pipe_output(session, start_marker, output, started, timeout, progress)
      ensure
        started.close unless started.closed?
      end
    end

    # *timeout* is an IDLE cap, like rsync's own --timeout: traffic in
    # either direction resets it (it cannot be a total-transfer cap).
    private def self.read_pipe_output(session : SsmRegistry::SessionHandle,
                                      start_marker : String, output : IO,
                                      started : Channel(Nil), timeout : Int32,
                                      progress : PipeProgress) : Result
      done = Channel(Result).new(1)
      finished = false
      finished_mutex = Mutex.new
      timed_out = Atomic(Bool).new(false)

      spawn do
        result = begin
          read_pipe_stream(session, start_marker, output, started, progress) ||
          pipe_closed_result(session)
        rescue ex
          Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
            stderr: "#{SsmUnreachableMsg::PREFIX}rsync pipe failed: #{ex.message}")
        ensure
          # Mark finished before publishing: the monitor must not turn a clean
          # completion into a timeout in the window between these two steps.
          finished_mutex.synchronize { finished = true }
        end
        done.send(result)
      end

      spawn do
        loop do
          sleep 1.second
          break if finished_mutex.synchronize { finished }
          if timeout > 0 && progress.idle > timeout.seconds
            timed_out.set(true)
            session.terminate
            break
          end
        end
      end

      result = done.receive
      if timed_out.get
        # 124 lets the caller tell a stalled pipe from an ordinary close,
        # where the status file still has the answer.
        return Result.new(exit_code: 124, stdout: "",
          stderr: "#{SsmUnreachableMsg::PREFIX}rsync pipe timed out after #{timeout} second(s) without output")
      end
      result
    end

    # The runner prints one start-marker line and then execs the remote
    # command with the pty in raw mode, so every byte after that line is
    # protocol data: the bridge frames it (SsmPipeFrame), so decode the
    # frames and copy the payloads to *output* until the session closes.
    # The command's status comes from the runner's status file, not from the
    # agent's ExitCode.
    private def self.read_pipe_stream(session : SsmRegistry::SessionHandle,
                                      start_marker : String, output : IO,
                                      started_signal : Channel(Nil),
                                      progress : PipeProgress) : Result?
      # Only a bounded tail is retained while looking for the marker (the
      # same capped- diagnostic text is rebuilt from it), so a target that
      # never sends the marker costs linear work and constant memory
      # instead of an ever-growing prefix rescanned from position 0 (#3515).
      prefix = ByteTail.new(marker: start_marker.bytesize,
        cap: 4016, prefix_tail: true)
      scanner = MarkerScanner.new(start_marker)
      marker_seen = false
      start_seen = false
      decoder = SsmPipeFrame::Decoder.new

      while output_item = session.read?
        progress.touch
        next if output_item.stream == KrikriAwsSsm::Stream::Stderr

        if start_seen
          drain_pipe_frames(decoder, output_item.bytes, output)
          next
        end

        if marker_seen
          # The marker line's newline can itself arrive in a later chunk;
          # bytes up to it belong to the line, not to the bridge frames.
          if newline = output_item.bytes.index('\n'.ord.to_u8)
            start_seen = true
            started_signal.send(nil) unless started_signal.closed?
            remainder = output_item.bytes[(newline + 1)..]
            drain_pipe_frames(decoder, remainder, output) unless remainder.empty?
            prefix.clear
          end
          next
        end

        if scanner.feed(output_item.bytes)
          marker_seen = true
          # Bytes before the marker were diagnostics only; drop them so a
          # closed-before-newline stream reports no stale prefix.
          prefix.clear
          if newline = scanner.remainder.index('\n'.ord.to_u8)
            start_seen = true
            started_signal.send(nil) unless started_signal.closed?
            remainder = scanner.remainder[(newline + 1)..]
            drain_pipe_frames(decoder, remainder, output) unless remainder.empty?
            prefix.clear
          end
        else
          prefix.push(output_item.bytes)
        end
      end

      # Closed before the bridge started: whatever the target wrote is the
      # only diagnostic there is; keep it.
      unless start_seen || prefix.empty?
        detail = String.new(prefix.to_slice).delete('\r').strip
        detail = detail[0, 4000] if detail.size > 4000
        return Result.new(exit_code: session.exit_code || TRANSPORT_FAILURE, stdout: "",
          stderr: "rsync pipe closed before the target started the bridge: #{detail}")
      end

      nil
    end

    # Pushes *bytes* into *decoder* and forwards every completed frame's
    # payload to *output*.
    private def self.drain_pipe_frames(decoder : SsmPipeFrame::Decoder,
                                       bytes : Bytes, output : IO) : Nil
      decoder.push(bytes)
      while payload = decoder.next_payload
        write_pipe_output(output, payload)
      end
    end

    # Crystal's STDOUT is buffered when it is a pipe, and this is a live
    # protocol: rsync waits for these bytes before it says anything else.
    private def self.write_pipe_output(output : IO, bytes : Bytes) : Nil
      return if bytes.empty?
      output.write(bytes)
      output.flush
    rescue IO::Error
      # Local rsync exited first; its own error is the caller's result.
    end

    # No message: the caller has the runner's status file.
    private def self.pipe_closed_result(session : SsmRegistry::SessionHandle) : Result
      Result.new(exit_code: session.exit_code || TRANSPORT_FAILURE, stdout: "", stderr: "")
    end

    # Feeds *input* to the bridge once the runner has put the pty in raw
    # mode. Each chunk is framed with a 4-byte big-endian length; a
    # zero-length frame marks end of input (a pty has no EOF to send).
    private def self.pipe_input(session : SsmRegistry::SessionHandle, input : IO,
                                started_signal : Channel(Nil), progress : PipeProgress) : Nil
      started_signal.receive?
      chunk = Bytes.new(RAW_CHUNK_BYTES)
      header = Bytes.new(4)
      while (count = input.read(chunk)) > 0
        IO::ByteFormat::BigEndian.encode(count.to_u32, header)
        session.write_raw(header)
        session.write_raw(chunk[0, count])
        progress.touch
      end
      IO::ByteFormat::BigEndian.encode(0_u32, header)
      session.write_raw(header)
    end

    private def self.stream_upload_locked(session : SsmRegistry::SessionHandle,
                                          source : UploadSource, remote_path : String,
                                          mode : Int32?) : Result
      size = File.size(source.path).to_i64
      payload_size = wrapped_base64_size(size)
      remote_tmp = remote_temp_path(remote_path)
      q_tmp = Shell.quote_arg(remote_tmp)
      q_dest = Shell.quote_arg(remote_path)
      decoder = case source.decoder
                when "gzip" then "gzip -dc"
                when "zstd" then "zstd -dcq"
                else             "cat"
                end
      chmod = mode && mode != 0o644 ? "chmod #{mode.to_s(8)} #{q_tmp} && " : ""
      markers = new_markers
      line = String.build do |io|
        io << "printf '\\n%s\\n' " << Shell.quote_arg(markers.start)
        io << "; rm -f " << q_tmp << " 2>/dev/null"
        # READY is printed by the consumer itself, so streaming only starts
        # once `head` is reading.
        io << "; ( printf '%s%s\\n' " << Shell.quote_arg(markers.ready_first) << ' '
        io << Shell.quote_arg(markers.ready_second) << " >&2; exec head -c " << payload_size
        io << " ) | base64 -d | " << decoder << " > " << q_tmp
        io << " && " << chmod << "mv -f " << q_tmp << ' ' << q_dest
        io << "; rc=$?"
        io << "; [ $rc -eq 0 ] || rm -f " << q_tmp << " 2>/dev/null"
        io << "; printf '\\n%s\\n%s\\n' \"$rc\" " << Shell.quote_arg(markers.finish)
      end
      session.write(line + "\n")
      return bootstrap_failure unless wait_for_marker(session, markers.ready, DEFAULT_TIMEOUT)
      sleep BOOTSTRAP_SETTLE
      write_stream_payload(session, source.path, DEFAULT_TIMEOUT)
      collect_after_ready(session, markers.finish, DEFAULT_TIMEOUT)
    end

    # --- shared shell helpers ---------------------------------------------

    private def self.prepare_locked(session : SsmRegistry::SessionHandle,
                                    settings : SsmSettings) : Bool
      return true if SsmRegistry.prepared?(session)

      marker = "KRIKRI-SSM-#{Random::Secure.hex(10)}"
      first = "#{marker}-"
      second = "KRIKRI"
      line = String.build do |io|
        # Keep typed lines (base64 payloads included) out of ~/.bash_history.
        # A variable assignment is understood by every shell, unlike bash's
        # `set +o history`, which would print an error into the pty elsewhere.
        io << "HISTFILE=/dev/null; "
        io << "stty -echo 2>/dev/null; unset PROMPT_COMMAND; PS1=''; export TERM=dumb; "
        io << "stty -onlcr 2>/dev/null; "
        io << "printf '%s%s\\n' " << Shell.quote_arg(first) << ' ' << Shell.quote_arg(second)
      end
      session.write(line + "\n")
      return false unless wait_for_marker(session, first + second, settings.timeout)

      SsmRegistry.mark_prepared(session)
      true
    end

    # Not private: specs exercise the cache-hit path (point 7) directly.
    def self.capabilities_locked(conn : ConnectionSettings,
                                 session : SsmRegistry::SessionHandle,
                                 settings : SsmSettings,
                                 timeout : Int32) : TransferCapabilities
      # Keyed by the registry's dispatch identity and evicted with the
      # session (see SsmRegistry), never by object_id: a garbage-collected
      # session's id can be reused by a later session, which must not
      # inherit another target's probed capabilities (#3514).
      key = SsmRegistry.key_for(conn.host_name, settings)
      if cached = SsmRegistry.capabilities_for(key)
        # A cache hit is only trusted while the registry still holds this
        # exact session under the key: after a drop/reopen the entry was
        # evicted with the old session, and a hit here would be stale.
        if SsmRegistry.key_for(session) == key
          return cached
        end
        SsmRegistry.forget_capabilities(key)
      end

      result = exec_locked(conn, session, settings, PROBE_COMMAND, timeout)
      capabilities = parse_capabilities(result)
      stored_key = SsmRegistry.key_for(session) || key
      SsmRegistry.store_capabilities(stored_key, capabilities)
      capabilities
    end

    # Public as a spec seam. Current probe: "<gzip|no> <zstd|no>"; a legacy
    # three-field "<decoder> <gzip|no> <zstd|no>" answer is still accepted.
    def self.parse_capabilities(result : Result) : TransferCapabilities
      return TransferCapabilities.new(false) unless result[:exit_code] == 0
      parts = result[:stdout].strip.split(/\s+/)
      if parts.size >= 3
        TransferCapabilities.new(parts[1] == "gzip", parts[2] == "zstd")
      else
        TransferCapabilities.new(parts[0]? == "gzip", parts[1]? == "zstd")
      end
    end

    private def self.wait_for_marker(session : SsmRegistry::SessionHandle, marker : String,
                                     timeout : Int32) : Bool
      done = Channel(Bool).new(1)
      spawn do
        # Byte-based tail search: only the marker-sized tail is retained, so
        # a marker that never comes costs linear work and bounded memory,
        # and a multi-byte character split across chunks cannot corrupt
        # the search (String#size would count characters, not bytes).
        scanner = MarkerScanner.new(marker)
        found = false
        while output = session.read?
          next unless output.stream == KrikriAwsSsm::Stream::Stdout
          found = scanner.feed(output.bytes)
          break if found
        end
        done.send(found)
      end
      select
      when found = done.receive
        found
      when timeout(timeout.seconds)
        session.terminate
        false
      end
    end

    private def self.collect(session : SsmRegistry::SessionHandle, markers : Markers,
                             timeout : Int32) : Result
      await_result(session, timeout, "command") do |done|
        # Accumulate bytes in buffers and search only the new chunk plus
        # the marker-sized tail each time, instead of rescanning the whole
        # output after every chunk (quadratic for large output, #3516).
        # Bytes (not String) so a character split across chunks is only
        # decoded once the full output is in hand; parse_exec_output then
        # applies the exact same CR stripping and marker split as before.
        stdout_io = IO::Memory.new
        stderr_io = IO::Memory.new
        scanner = MarkerScanner.new(markers.finish)
        result = nil
        while output = session.read?
          if output.stream == KrikriAwsSsm::Stream::Stderr
            stderr_io.write(output.bytes)
            next
          end

          stdout_io.write(output.bytes)
          if scanner.feed(output.bytes)
            result = parse_exec_output(String.new(stdout_io.to_slice),
              String.new(stderr_io.to_slice), markers.start, markers.finish) ||
                     missing_exit_result
            break
          end
        end
        done.send(result)
      end
    end

    # The READY-wait consumes the bootstrap's START/READY output, so the
    # body collector that follows has no start marker to seek: it starts
    # at the first command byte and only looks for the end marker.
    private def self.collect_after_ready(session : SsmRegistry::SessionHandle,
                                         end_marker : String, timeout : Int32) : Result
      await_result(session, timeout, "command") do |done|
        stdout_io = IO::Memory.new
        stderr_io = IO::Memory.new
        scanner = MarkerScanner.new(end_marker)
        result = nil
        while output = session.read?
          if output.stream == KrikriAwsSsm::Stream::Stderr
            stderr_io.write(output.bytes)
            next
          end

          stdout_io.write(output.bytes)
          if scanner.feed(output.bytes)
            result = parse_tail(String.new(stdout_io.to_slice),
              String.new(stderr_io.to_slice), end_marker) || missing_exit_result
            break
          end
        end
        done.send(result)
      end
    end

    # Runs the *reader* fiber and races it against *timeout*: on expiry the
    # session is terminated and a *kind* timeout result is returned; a
    # reader that ends with no result falls back to closed_result.
    private def await_result(session : SsmRegistry::SessionHandle, timeout : Int32,
                             kind : String, &reader : Channel(Result?) -> Nil) : Result
      done = Channel(Result?).new(1)
      spawn { reader.call(done) }
      select
      when result = done.receive
        result || closed_result(session)
      when timeout(timeout.seconds)
        session.terminate
        Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
          stderr: "#{SsmUnreachableMsg::PREFIX}#{kind} timed out after #{timeout} second(s)")
      end
    end

    private def missing_exit_result : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
        stderr: "#{SsmUnreachableMsg::PREFIX}command result did not contain an exit code")
    end

    private def self.parse_tail(raw_stdout : String, raw_stderr : String,
                                end_marker : String) : Result?
      out = raw_stdout.gsub('\r', "")
      finish_at = out.index(end_marker)
      return nil unless finish_at
      body = out[0...finish_at]
      if match = body.match(/\n(\d+)\n\z/)
        Result.new(exit_code: match[1].to_i, stdout: body[0, match.begin(0)],
          stderr: raw_stderr.gsub('\r', ""))
      end
    end

    # Stream a `base64`-producing command's output into *sink* without
    # holding the encoded payload in memory. The command prints START, then
    # base64, then END and the exit code.
    private def self.receive_base64_stream(session : SsmRegistry::SessionHandle,
                                           markers : Markers, timeout : Int32,
                                           sink : IO) : Result
      await_result(session, timeout, "transfer") do |done|
        raw_stderr = ""
        reader = TransferStreamReader.new(markers) { |bytes| sink.write(bytes) }
        result = nil
        while output = session.read?
          text = String.new(output.bytes).gsub('\r', "")
          if output.stream == KrikriAwsSsm::Stream::Stderr
            raw_stderr += text
            next
          end

          if code = reader.feed(text)
            result = Result.new(exit_code: code.to_i, stdout: "", stderr: raw_stderr)
            break
          end
        end
        done.send(result)
      end
    end

    # The state machine for a streamed download: discard until START,
    # decode until END, then read the `\n<code>\n` tail.
    private class TransferStreamReader
      def initialize(@markers : Markers, &@sink : Bytes -> Nil)
        @pending = ""
        @tail = ""
        @stage = 0
        @decoder = Base64StreamDecoder.new { |bytes| @sink.call(bytes) }
      end

      # Returns the exit-code text once the end marker and its trailing
      # exit line are complete, else nil.
      def feed(text : String) : String?
        unless @stage == 2
          @pending += text
          return nil if @stage == 0 && !consume_start
          return nil unless consume_body
        else
          @tail += text
        end

        if match = @tail.match(/\A\n(\d+)\n/)
          @decoder.finish
          match[1]
        end
      end

      private def consume_start : Bool
        if index = @pending.index(@markers.start)
          @stage = 1
          @pending = @pending[(index + @markers.start.size)..]
          true
        else
          keep = @markers.start.size - 1
          @pending = @pending[-(keep)..] if @pending.size > keep
          false
        end
      end

      private def consume_body : Bool
        if index = @pending.index(@markers.finish)
          @decoder.feed(@pending[0, index])
          @tail = @pending[(index + @markers.finish.size)..]
          @pending = ""
          @stage = 2
          true
        else
          keep = @markers.finish.size - 1
          if @pending.size > keep
            @decoder.feed(@pending[0, @pending.size - keep])
            @pending = @pending[(@pending.size - keep)..]
          end
          false
        end
      end
    end

    # Incremental byte search for one marker across chunk boundaries.
    # Each chunk is searched together with only the marker-sized tail of
    # everything before it, so a marker split at any position is still
    # found while the work per chunk is proportional to the chunk, not to
    # the output so far. Bytes rather than String: a multi-byte character
    # split across chunks stays valid bytes here (String#size counts
    # characters, bytesize counts bytes).
    # Not private: specs construct it directly for the bounded-tail checks.
    class MarkerScanner
      getter remainder = Bytes.empty

      def initialize(marker : String)
        @marker = marker.to_slice
        @tail = Bytes.empty
      end

      # True once the marker has completed in the bytes seen so far;
      # *remainder* then holds whatever followed it in the final chunk
      # plus the retained tail before it.
      def feed(bytes : Bytes) : Bool
        return false if bytes.empty?
        window = @tail.size > 0 ? (@tail + bytes) : bytes
        if index = find_bytes(window, @marker)
          @remainder = window[(index + @marker.size)..]
          @tail = Bytes.empty
          true
        else
          keep_tail(window)
          false
        end
      end

      # Bytes retained for the boundary search (spec seam: bounded-tail
      # assertions read this instead of timing anything).
      def tail_size : Int32
        @tail.size
      end

      private def keep_tail(window : Bytes) : Nil
        keep = @marker.size - 1
        return if keep <= 0
        @tail = window.size > keep ? window[(window.size - keep)..].dup : window.dup
      end

      private def find_bytes(haystack : Bytes, needle : Bytes) : Int32?
        return 0 if needle.empty?
        return nil if haystack.size < needle.size
        last = haystack.size - needle.size
        index = 0
        while index <= last
          if haystack[index, needle.size] == needle
            return index
          end
          index += 1
        end
        nil
      end
    end

    # A byte buffer that retains at most *capacity* bytes (the last ones
    # seen) plus, when *prefix_tail* is set, the head of the stream. The
    # pipe prefix before the start marker is diagnostics only: the
    # closed-before-start error is built from its first 4000 characters
    # (after CR stripping), so keeping the head preserves that text
    # exactly while the total stays bounded (#3515).
    # Not private: specs construct it directly for the bounded-tail checks.
    class ByteTail
      def initialize(marker : Int32, cap : Int32, prefix_tail : Bool = false)
        @capacity = cap
        @prefix_tail = prefix_tail
        @marker_size = marker
        @head_size = @capacity - marker
        @bytes = Bytes.empty
      end

      def push(bytes : Bytes) : Nil
        combined = @bytes.size > 0 ? (@bytes + bytes) : bytes
        if combined.size <= @capacity
          @bytes = combined.dup
        elsif @prefix_tail && @head_size > 0
          head = combined[0, @head_size]
          tail = combined[(combined.size - @marker_size)..]
          @bytes = head + tail
        else
          @bytes = combined[(combined.size - @capacity)..].dup
        end
      end

      def clear : Nil
        @bytes = Bytes.empty
      end

      def empty? : Bool
        @bytes.empty?
      end

      def size : Int32
        @bytes.size
      end

      def to_slice : Bytes
        @bytes
      end
    end

    # Stream a base64 string in pty-safe 3000-byte lines, LINES_PER_WRITE
    # lines per session write; the bytes are the same as one line per write.
    def self.write_payload(session : SsmRegistry::SessionHandle, payload : String,
                           timeout : Int32) : Nil
      with_write_timeout(session, timeout) do
        offset = 0
        batch_bytes = BASE64_LINE_BYTES * LINES_PER_WRITE
        while offset < payload.bytesize
          batch_end = Math.min(offset + batch_bytes, payload.bytesize)
          session.write(String.build do |io|
            while offset < batch_end
              length = Math.min(BASE64_LINE_BYTES, batch_end - offset)
              io << payload.byte_slice(offset, length) << '\n'
              offset += length
            end
          end)
        end
      end
    end

    # Read the compressed source in exact 2250-byte chunks (base64 3000
    # bytes each), batched LINES_PER_WRITE lines per session write, so
    # `head -c N` sees exactly wrapped_base64_size bytes.
    # Public as a spec seam.
    def self.write_stream_payload(session : SsmRegistry::SessionHandle,
                                  path : String, timeout : Int32) : Nil
      with_write_timeout(session, timeout) do
        File.open(path, "rb") do |input|
          buffer = Bytes.new(BATCH_RAW_BYTES)
          while (count = input.read_greedy(buffer)) > 0
            session.write(String.build do |io|
              offset = 0
              while offset < count
                length = Math.min(RAW_CHUNK_BYTES, count - offset)
                io << Base64.strict_encode(buffer[offset, length]) << '\n'
                offset += length
              end
            end)
          end
        end
      end
    end

    # Runs the *writer* fiber and races it against *timeout*: on expiry the
    # session is terminated and the transfer-timeout error is raised; a
    # writer exception is re-raised on the caller's fiber.
    private def with_write_timeout(session : SsmRegistry::SessionHandle, timeout : Int32,
                                   &writer : -> Nil) : Nil
      done = Channel(Exception?).new(1)
      spawn do
        begin
          writer.call
          done.send(nil)
        rescue ex
          done.send(ex)
        end
      end
      select
      when error = done.receive
        raise error if error
      when timeout(timeout.seconds)
        session.terminate
        raise Error.new("#{SsmUnreachableMsg::PREFIX}transfer timed out after #{timeout} second(s)")
      end
    end

    # Total bytes written by write_stream_payload for a *size*-byte source:
    # base64 length (4 chars per 3 bytes) plus one newline per 3000-byte
    # line. RAW_CHUNK_BYTES is a multiple of 3, so chunk padding never
    # changes this total.
    def self.wrapped_base64_size(size : Int64) : Int64
      wrapped_encoded_size(4_i64 * ((size + 2_i64) // 3_i64))
    end

    # Newline-wrapped size of an already-base64-encoded stream (used by
    # the script bootstrap, whose payload is encoded in memory).
    def self.wrapped_encoded_size(encoded : Int64) : Int64
      return 0_i64 if encoded == 0
      line = BASE64_LINE_BYTES.to_i64
      encoded + (encoded + line - 1_i64) // line
    end

    # --- compression -------------------------------------------------------

    # Never a local xz: the pinned xz shard truncates multi-megabyte
    # streams before the footer, so `xz -dc` exits 1 on a full payload
    # (#3384). Preference: zstd -3 when both ends have it, else gzip at
    # BEST_SPEED when the target has it, else raw. A failing local zstd
    # falls back to gzip. Public as a spec seam; *local_zstd* is the
    # controller's zstd path.
    def self.compress_for_upload(local_path : String,
                                 capabilities : TransferCapabilities,
                                 local_zstd : String? = Process.find_executable("zstd")) : UploadSource
      if capabilities.zstd && local_zstd
        begin
          return compress_with_zstd(local_path, local_zstd)
        rescue
          # local zstd failed - fall through to gzip
        end
      end
      if capabilities.gzip
        begin
          return compress_with(local_path, "gzip", ".gz")
        rescue
          # local gzip unavailable/failed - fall back to the raw payload
        end
      end
      UploadSource.new(local_path, "raw", -> { nil })
    end

    private def self.compress_with_zstd(local_path : String, local_zstd : String) : UploadSource
      path = File.tempname("krikri-ssm-upload", ".zst")
      begin
        status = File.open(path, "wb") do |output|
          Process.run(local_zstd, [ZSTD_UPLOAD_LEVEL, "-q", "-c", local_path],
            output: output, error: Process::Redirect::Close)
        end
        raise Error.new("local zstd failed") unless status.success?
      rescue ex
        File.delete(path) if File.exists?(path)
        raise ex
      end
      UploadSource.new(path, "zstd", -> { File.delete(path) if File.exists?(path); nil })
    end

    private def self.compress_with(local_path : String, kind : String, suffix : String) : UploadSource
      path = File.tempname("krikri-ssm-upload", suffix)
      begin
        File.open(local_path, "rb") do |input|
          File.open(path, "wb") do |output|
            Compress::Gzip::Writer.open(output, level: Compress::Gzip::BEST_SPEED) { |writer| IO.copy(input, writer) }
          end
        end
      rescue ex
        File.delete(path) if File.exists?(path)
        raise ex
      end
      UploadSource.new(path, kind, -> { File.delete(path) if File.exists?(path); nil })
    end

    # --- markers / parsing -------------------------------------------------

    # Pure marker parser, exposed for specs: strips CRs, discards the
    # banner before the start marker, splits stderr, and lifts the exit
    # code off the `\n<code>\n<end>` tail. nil when the markers are not
    # both present.
    def parse_exec_output(raw_stdout : String, raw_stderr : String,
                          start_marker : String, end_marker : String) : Result?
      out = raw_stdout.gsub('\r', "")
      err = raw_stderr.gsub('\r', "")
      start_at = out.index(start_marker)
      return nil unless start_at
      finish_at = out.index(end_marker, start_at + start_marker.size)
      return nil unless finish_at

      body = out[(start_at + start_marker.size)...finish_at]
      body = body[1..] if body.starts_with?('\n')
      if match = body.match(/\n(\d+)\n\z/)
        Result.new(exit_code: match[1].to_i, stdout: body[0, match.begin(0)], stderr: err)
      end
    end

    private def self.new_markers : Markers
      seed = Random::Secure.hex(12)
      Markers.new(
        start: "KRIKRI-SSM-BEGIN-#{seed}",
        finish: "KRIKRI-SSM-END-#{seed}",
        ready_first: "KRIKRI-SSM-READY-#{seed}-",
        ready_second: "READY"
      )
    end

    # --- paths -------------------------------------------------------------

    private def self.remote_temp_path(remote_path : String) : String
      File.join(File.dirname(remote_path), ".krikri-upload-#{Random::Secure.hex(8)}")
    end

    private def self.local_temp_path(local_path : String, suffix : String = "") : String
      File.join(File.dirname(local_path), ".krikri-download-#{Random::Secure.hex(8)}#{suffix}")
    end

    # --- results -----------------------------------------------------------

    private def self.closed_result(session : SsmRegistry::SessionHandle) : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
        stderr: SsmUnreachableMsg.for_close(session.close_reason, session.error))
    end

    private def self.prep_failure : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
        stderr: "#{SsmUnreachableMsg::PREFIX}transport could not prepare the session shell")
    end

    private def self.bootstrap_failure : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "",
        stderr: "#{SsmUnreachableMsg::PREFIX}transport could not start the stdin bootstrap")
    end

    private def self.windows_result : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "", stderr: SsmUnreachableMsg::WINDOWS_UNSUPPORTED)
    end

    private def self.failure(ex : Exception) : Result
      Result.new(exit_code: TRANSPORT_FAILURE, stdout: "", stderr: SsmUnreachableMsg.unreachable_text(ex))
    end

    # --- settings / factory ------------------------------------------------

    private def self.settings_for(conn : ConnectionSettings) : SsmSettings
      conn.ssm || raise Error.new("SSM transport requested for a non-SSM connection")
    end

    private def self.validate_upload_source(local_path : String, recursive : Bool) : Nil
      if recursive && Dir.exists?(local_path)
        raise Error.new("SSM upload of directories is not implemented yet: #{local_path}")
      end
      raise "Local file not found: #{local_path}" unless File.exists?(local_path)
    end

    # True when KRIKRI_SSM_LEGACY_FRAMES=1 asks for the shard's default
    # (1 KiB frame) tuning, for agents that reject the larger frames.
    def legacy_frames? : Bool
      ENV[LEGACY_FRAMES_ENV]? == "1"
    end

    # Builds the KrikriAwsSsm::Settings for one resolved SsmSettings.
    def shard_settings(settings : SsmSettings) : KrikriAwsSsm::Settings
      credentials = settings.static_credentials
      result = KrikriAwsSsm::Settings.new(
        target: settings.target,
        region: settings.region,
        profile: settings.profile,
        endpoint_url: settings.endpoint_url,
        allow_insecure_endpoint: settings.insecure_endpoint?,
        document: settings.document,
        connect_timeout: settings.timeout.seconds,
        read_timeout: settings.timeout.seconds,
        retries: settings.retries,
        credentials: credentials.try { |creds| KrikriAwsSsm::Credentials.new(creds[:access_key], creds[:secret_key], creds[:session_token]) }
      )
      unless legacy_frames?
        result.chunk_size = SSM_CHUNK_SIZE
        result.send_window_bytes = SSM_SEND_WINDOW_BYTES
        result.retransmit_on_deadline = true
        result.min_retransmission_timeout = SSM_MIN_RETRANSMISSION_TIMEOUT
      end
      result
    end

    # The shard-backed default session factory, installed here so
    # ssm_registry.cr stays usable with an injected factory in specs.
    def open_session(settings : SsmSettings) : SsmRegistry::SessionHandle
      KrikriAwsSsm::Session.open(shard_settings(settings))
    end

    # Incremental base64 decoder for a streamed download. Whitespace and
    # CR/LF are dropped; complete batches are decoded to the sink, so a
    # large download never holds its encoded form in memory.
    private class Base64StreamDecoder
      def initialize(&@sink : Bytes -> Nil)
        @buffer = ""
      end

      def feed(text : String) : Nil
        clean = text.gsub(/[^A-Za-z0-9+\/=]/, "")
        return if clean.empty?
        @buffer += clean
        drain(final: false)
      end

      def finish : Nil
        drain(final: true)
      end

      private def drain(final : Bool) : Nil
        loop do
          available = @buffer.size
          break if available == 0
          take = final ? available : (available // DECODE_BATCH_BYTES) * DECODE_BATCH_BYTES
          break if take == 0
          chunk = @buffer[0, take]
          @buffer = @buffer[take..]
          @sink.call(Base64.decode(chunk))
        end
      end
    end
  end
end

Krikri::SsmRegistry.default_factory =
  ->(settings : Krikri::SsmSettings) : Krikri::SsmRegistry::SessionHandle {
    Krikri::SsmTransport.open_session(settings)
  }
