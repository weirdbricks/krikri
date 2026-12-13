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
  # Transfers stream base64 in pty-safe 3000-byte lines, written several
  # lines per session write so the agent's frames fill up. Upload probes the
  # target once per session for a decompressor and compresses to a
  # controller temp file (zstd when both ends have it, else gzip when the
  # target has it, else raw; see #compress_for_upload for why xz is not used
  # locally); download picks zstd, gzip or raw the same way and streams the
  # target's `base64` output straight to disk. Every stdin bootstrap waits for a split READY marker
  # before writing bytes, because the pty's canonical buffer is ~4KB and a
  # payload written before the shell reaches `head` would be dropped.
  module SsmTransport
    extend self

    alias Result = NamedTuple(exit_code: Int32, stdout: String, stderr: String)

    DEFAULT_TIMEOUT = 3600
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
    # Lines per session write: 21 * 3000 chars (47250 raw bytes) is ~63 KB,
    # a whole number of lines, so the newline-wrapped stream is byte-for-byte
    # what a line-per-write loop produced and wrapped_base64_size stays exact.
    LINES_PER_WRITE = 21
    BATCH_RAW_BYTES = RAW_CHUNK_BYTES * LINES_PER_WRITE

    # The SSM service limits MESSAGES per second (~1000-1500 frames/s
    # measured live against agent 3.3.5828.0), not bytes, so the shard's
    # default 1 KiB frames cap throughput. 16 KiB frames with a 256 KiB
    # window, deadline-driven retransmission and a 10 ms RTO floor measured
    # ~2.2x on a home uplink and ~30x in-region. Older agents may not accept
    # them: KRIKRI_SSM_LEGACY_FRAMES=1 keeps the shard defaults.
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

    record TransferCapabilities, decoder : String, gzip : Bool, zstd : Bool = false
    record UploadSource, path : String, decoder : String, cleanup : Proc(Nil)

    PROBE_COMMAND = %q{if command -v xz >/dev/null 2>&1; then d=xz; elif command -v gzip >/dev/null 2>&1; then d=gzip; else d=raw; fi; if command -v gzip >/dev/null 2>&1; then g=gzip; else g=no; fi; if command -v zstd >/dev/null 2>&1; then z=zstd; else z=no; fi; printf '%s %s %s\n' "$d" "$g" "$z"}

    @@capability_mutex = Mutex.new
    @@capabilities = Hash(UInt64, TransferCapabilities).new

    # Last-progress clock for the pipe's idle cap. Touched by traffic in
    # both directions (rsync's own --timeout counts reads and writes too).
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

      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          result = exec_locked(conn, session, settings, command, timeout)
          SsmRegistry.end_operation(session, result[:exit_code] != 255)
          result
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    rescue ex
      failure(ex)
    end

    def exec_script(conn : ConnectionSettings, script : String,
                    timeout : Int32 = DEFAULT_TIMEOUT) : Result
      settings = settings_for(conn)
      return windows_result if settings.windows_target?

      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          result = exec_script_locked(session, settings, script, timeout)
          SsmRegistry.end_operation(session, result[:exit_code] != 255)
          result
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    rescue ex
      failure(ex)
    end

    # Mirrors SSHManager.upload's contract: returns Nil, raises on
    # failure. Directory uploads are left to a later workstream.
    def upload(conn : ConnectionSettings, local_path : String, remote_path : String,
               mode : Int32? = 0o644, recursive : Bool = false) : Nil
      settings = settings_for(conn)
      raise Error.new(settings.windows_unsupported_message) if settings.windows_target?
      validate_upload_source(local_path, recursive)
      perform_upload(conn, settings, local_path, remote_path, mode)
    end

    # Mirrors SSHManager.download's contract: returns Nil, raises on
    # failure. *gzip* true insists on a gzip stream (an error when the target
    # has no gzip); false lets the transport pick zstd, gzip or raw from what
    # both ends have (see #download_mode). The controller decompresses locally.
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
    # The command's status is not taken from the agent's ExitCode (the real
    # agent does not deliver one for every session): the runner writes it to
    # *status_path*, which the caller reads over a fresh session after this
    # returns. Result[:exit_code] is only a fallback.
    #
    # A transport failure is the usual 255/SsmUnreachableMsg shape. The
    # session is NOT reused after a pipe (the script has replaced the shell),
    # so the caller terminates it (see SsmRsyncRsh).
    def pipe(conn : ConnectionSettings, remote_script : String, status_path : String,
             stderr_path : String, input : IO, output : IO,
             timeout : Int32 = DEFAULT_TIMEOUT) : Result
      settings = settings_for(conn)
      if settings.windows_target?
        return Result.new(exit_code: 255, stdout: "", stderr: settings.windows_unsupported_message)
      end

      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          raise Error.new(prep_failure[:stderr]) unless prepare_locked(session, settings)
          result = pipe_locked(session, settings, remote_script, status_path, stderr_path,
            input, output, timeout)
          SsmRegistry.end_operation(session, false)
          result
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    rescue ex
      failure(ex)
    end

    # --- op-locked implementations ----------------------------------------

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
      sleep 50.milliseconds
      write_payload(session, payload, timeout)
      collect_after_ready(session, markers.finish, timeout)
    end

    private def self.perform_upload(conn : ConnectionSettings, settings : SsmSettings,
                                    local_path : String, remote_path : String,
                                    mode : Int32?) : Nil
      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          raise Error.new(prep_failure[:stderr]) unless prepare_locked(session, settings)
          capabilities = capabilities_locked(conn, session, settings, DEFAULT_TIMEOUT)
          source = compress_for_upload(local_path, capabilities)
          begin
            result = stream_upload_locked(session, source, remote_path, mode)
            unless result[:exit_code] == 0
              detail = result[:stderr].strip
              detail = "no output" if detail.empty?
              raise Error.new("Failed to upload #{local_path} to #{settings.target}:#{remote_path}: #{detail}")
            end
          ensure
            source.cleanup.call
          end
          SsmRegistry.end_operation(session, true)
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    rescue ex : KrikriAwsSsm::Error
      raise Error.new(SsmUnreachableMsg.unreachable_text(ex))
    rescue ex : Error
      raise ex
    rescue ex
      raise Error.new("Failed to upload #{local_path} to #{remote_path}: #{ex.message}")
    end

    private def self.perform_download(conn : ConnectionSettings, settings : SsmSettings,
                                      remote_path : String, local_path : String,
                                      timeout : Int32, gzip : Bool) : Nil
      session = SsmRegistry.get_or_open(conn.host_name, settings)
      SsmRegistry.operation_lock(session).synchronize do
        SsmRegistry.begin_operation(session)
        begin
          raise Error.new(prep_failure[:stderr]) unless prepare_locked(session, settings)
          capabilities = capabilities_locked(conn, session, settings, timeout)
          if gzip && !capabilities.gzip
            raise Error.new("#{SsmUnreachableMsg::PREFIX}target has no gzip for a compressed download")
          end
          local_zstd = Process.find_executable("zstd")
          mode = download_mode(gzip, capabilities, local_zstd)
          download_locked(session, remote_path, local_path, timeout, mode, local_zstd)
          SsmRegistry.end_operation(session, true)
        rescue ex
          SsmRegistry.end_operation(session, false)
          raise ex
        end
      end
    rescue ex : KrikriAwsSsm::Error
      raise Error.new(SsmUnreachableMsg.unreachable_text(ex))
    rescue ex : Error
      raise ex
    rescue ex
      raise Error.new("Failed to download #{remote_path} to #{local_path}: #{ex.message}")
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
        if mode != "raw"
          File.open(raw_tmp, "wb") do |sink|
            result = receive_base64_stream(session, markers, timeout, sink)
            raise Error.new(download_failure_text(result, remote_path, local_path)) unless result[:exit_code] == 0
          end
          if mode == "zstd"
            decompress_zstd_locally(local_zstd, raw_tmp, final_tmp, remote_path)
          else
            File.open(raw_tmp, "rb") do |input|
              Compress::Gzip::Reader.open(input) do |reader|
                File.open(final_tmp, "wb") { |output| IO.copy(reader, output) }
              end
            end
          end
        else
          File.open(final_tmp, "wb") do |sink|
            result = receive_base64_stream(session, markers, timeout, sink)
            raise Error.new(download_failure_text(result, remote_path, local_path)) unless result[:exit_code] == 0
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
      detail = result[:stderr].strip
      detail = "no output" if detail.empty?
      "Failed to download #{remote_path} to #{local_path}: #{detail}"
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
      # SSM_PIPE_STDERR is the bridge shard's own name for the file the target
      # command's stderr is written to: it must never share the pty with the
      # protocol, and the bridge creates that file 0600. The runner's own
      # variables keep the KRIKRI_ prefix, since they are krikri's script.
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

      # The runner switches the pty to raw mode and only then prints the
      # start marker; binary input written before that would sit in the
      # canonical queue (truncated at MAX_CANON, split at every LF). The
      # writer therefore waits for the reader to see the marker.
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

    # *timeout* is an IDLE cap, like rsync's own --timeout: traffic in EITHER
    # direction resets it. It cannot be a total-transfer cap - the same value
    # comes from the task's rsync_timeout, and a 30-second idle timeout must
    # not kill a transfer that is still moving data.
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
          Result.new(exit_code: 255, stdout: "",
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
        # 124 (timeout(1)) lets the caller tell a stalled pipe from the
        # ordinary "no ExitCode from the agent" close, where the status file
        # still has the answer.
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
      prefix = ""
      start_seen = false
      decoder = SsmPipeFrame::Decoder.new

      while output_item = session.read?
        progress.touch
        next if output_item.stream == KrikriAwsSsm::Stream::Stderr

        if start_seen
          drain_pipe_frames(decoder, output_item.bytes, output)
          next
        end

        prefix += String.new(output_item.bytes)
        if (index = prefix.index(start_marker))
          after = index + start_marker.size
          if (newline = prefix.index('\n', after))
            start_seen = true
            started_signal.send(nil) unless started_signal.closed?
            remainder = prefix[(newline + 1)..]
            drain_pipe_frames(decoder, remainder.to_slice, output) unless remainder.empty?
            prefix = ""
          end
        end
      end

      # The session closed before the bridge started. Whatever the target
      # wrote (a missing /bin/bash, an exec-format error from a foreign-arch
      # bridge, ...) is the only diagnostic there is; keep it instead of
      # reporting just "connection closed".
      unless start_seen || prefix.empty?
        detail = prefix.delete('\r').strip
        detail = detail[0, 4000] if detail.size > 4000
        return Result.new(exit_code: session.exit_code || 255, stdout: "",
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

    # No message: the caller has the runner's status file and reports a
    # problem itself only when that is missing too.
    private def self.pipe_closed_result(session : SsmRegistry::SessionHandle) : Result
      Result.new(exit_code: session.exit_code || 255, stdout: "", stderr: "")
    end

    # Feeds *input* to the bridge once the runner has put the pty in raw
    # mode. Each chunk is framed with a 4-byte big-endian length and a
    # zero-length frame marks end of input: the bridge closes the command's
    # stdin on it, which is how rsync's server learns the client is done (a
    # pty has no EOF to send).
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
                when "xz"   then "xz -dc"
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
        # once `head` is reading; see exec_script_locked for the live reason.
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
      sleep 50.milliseconds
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
        # Every line the session types is a line at an interactive shell, and
        # the shell would record all of them in ~/.bash_history -- base64
        # payloads included -- pushing the target user's own commands out. A
        # variable assignment is understood by every shell, where `set +o
        # history` is bash's and would print an error into the pty elsewhere.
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

    private def self.capabilities_locked(conn : ConnectionSettings,
                                         session : SsmRegistry::SessionHandle,
                                         settings : SsmSettings,
                                         timeout : Int32) : TransferCapabilities
      @@capability_mutex.synchronize do
        if cached = @@capabilities[session.object_id]?
          return cached
        end
      end

      result = exec_locked(conn, session, settings, PROBE_COMMAND, timeout)
      capabilities = parse_capabilities(result)
      @@capability_mutex.synchronize { @@capabilities[session.object_id] = capabilities }
      capabilities
    end

    # Public as a spec seam.
    def self.parse_capabilities(result : Result) : TransferCapabilities
      return TransferCapabilities.new("raw", false) unless result[:exit_code] == 0
      parts = result[:stdout].strip.split(/\s+/)
      decoder = parts[0]? || "raw"
      decoder = "raw" unless {"xz", "gzip", "raw"}.includes?(decoder)
      gzip = parts[1]? == "gzip"
      zstd = parts[2]? == "zstd"
      TransferCapabilities.new(decoder, gzip, zstd)
    end

    private def self.wait_for_marker(session : SsmRegistry::SessionHandle, marker : String,
                                     timeout : Int32) : Bool
      done = Channel(Bool).new(1)
      buffer = ""
      spawn do
        found = false
        while output = session.read?
          next unless output.stream == KrikriAwsSsm::Stream::Stdout
          buffer += String.new(output.bytes)
          if buffer.includes?(marker)
            found = true
            break
          end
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
      done = Channel(Result?).new(1)
      spawn do
        raw_stdout = ""
        raw_stderr = ""
        result = nil
        while output = session.read?
          text = String.new(output.bytes)
          if output.stream == KrikriAwsSsm::Stream::Stderr
            raw_stderr += text
            next
          end

          raw_stdout += text
          if raw_stdout.includes?(markers.finish)
            result = parse_exec_output(raw_stdout, raw_stderr, markers.start, markers.finish) ||
                     Result.new(exit_code: 255, stdout: "", stderr: "#{SsmUnreachableMsg::PREFIX}command result did not contain an exit code")
            break
          end
        end
        done.send(result)
      end

      select
      when result = done.receive
        result || closed_result(session)
      when timeout(timeout.seconds)
        session.terminate
        Result.new(exit_code: 255, stdout: "", stderr: "#{SsmUnreachableMsg::PREFIX}command timed out after #{timeout} second(s)")
      end
    end

    # The READY-wait consumes the bootstrap's START/READY output, so the
    # body collector that follows has no start marker to seek: it starts
    # at the first command byte and only looks for the end marker.
    private def self.collect_after_ready(session : SsmRegistry::SessionHandle,
                                         end_marker : String, timeout : Int32) : Result
      done = Channel(Result?).new(1)
      raw_stdout = ""
      raw_stderr = ""
      spawn do
        result = nil
        while output = session.read?
          text = String.new(output.bytes)
          if output.stream == KrikriAwsSsm::Stream::Stderr
            raw_stderr += text
            next
          end

          raw_stdout += text
          if raw_stdout.includes?(end_marker)
            result = parse_tail(raw_stdout, raw_stderr, end_marker) ||
                     Result.new(exit_code: 255, stdout: "", stderr: "#{SsmUnreachableMsg::PREFIX}command result did not contain an exit code")
            break
          end
        end
        done.send(result)
      end

      select
      when result = done.receive
        result || closed_result(session)
      when timeout(timeout.seconds)
        session.terminate
        Result.new(exit_code: 255, stdout: "", stderr: "#{SsmUnreachableMsg::PREFIX}command timed out after #{timeout} second(s)")
      end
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
    # holding the whole encoded payload in memory. The command must print
    # START, then base64 data, then END followed by the exit code:
    #   printf '\n%s\n' START; base64 < src; printf '\n%s\n%s\n' END "$?"
    # Returns the command's exit code (or a 255 transport result).
    private def self.receive_base64_stream(session : SsmRegistry::SessionHandle,
                                           markers : Markers, timeout : Int32,
                                           sink : IO) : Result
      done = Channel(Result?).new(1)
      spawn do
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

      select
      when result = done.receive
        result || closed_result(session)
      when timeout(timeout.seconds)
        session.terminate
        Result.new(exit_code: 255, stdout: "", stderr: "#{SsmUnreachableMsg::PREFIX}transfer timed out after #{timeout} second(s)")
      end
    end

    # The state machine for a streamed download: discard until START,
    # decode until END, then read the `\n<code>\n` tail. Split from the
    # session loop so each stage stays small and testable.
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

    # Stream a base64 string in pty-safe 3000-byte lines. A single large
    # write can lose bytes to the pty's canonical buffer/read-ahead, so
    # scripts use the same line-at-a-time path as transfers.
    # LINES_PER_WRITE lines go out per session write; the bytes are the same.
    def self.write_payload(session : SsmRegistry::SessionHandle, payload : String,
                           timeout : Int32) : Nil
      done = Channel(Exception?).new(1)
      spawn do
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
        done.send(nil)
      rescue ex
        done.send(ex)
      end
      select
      when error = done.receive
        raise error if error
      when timeout(timeout.seconds)
        session.terminate
        raise Error.new("#{SsmUnreachableMsg::PREFIX}transfer timed out after #{timeout} second(s)")
      end
    end

    # Read the compressed source in exact 2250-byte chunks (base64 3000
    # bytes each), so `head -c N` sees exactly the bytes
    # wrapped_base64_size computed.
    # Up to LINES_PER_WRITE lines are batched per session write (one frame
    # stream of full frames instead of a 3000-byte write per line).
    # Public as a spec seam.
    def self.write_stream_payload(session : SsmRegistry::SessionHandle,
                                  path : String, timeout : Int32) : Nil
      done = Channel(Exception?).new(1)
      spawn do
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
        done.send(nil)
      rescue ex
        done.send(ex)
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

    # Never a local xz. The pinned xz shard (naqvis/xz.cr) truncates
    # multi-megabyte streams: its Writer#close can stop before the stream
    # footer is emitted, so the target's `xz -dc` exits 1 after writing the
    # full payload and the upload fails. That is exactly the 42 MB fat
    # plugin binary krikri uploads per host. The target-side `xz` probe stays
    # because an xz-only image still needs the raw fallback, and the
    # capability is recorded per session.
    #
    # Preference: zstd -3 (local `zstd` binary) when the target has zstd too,
    # measured ~1.4-2x faster than gzip -6 end to end; else gzip at
    # BEST_SPEED (level 1 beats level 6 on the wire once the message-rate
    # limit, not bandwidth, is the bottleneck) when the target has gzip;
    # else raw. A failing local zstd falls back to gzip.
    #
    # Public as a spec seam; *local_zstd* is the controller's zstd path.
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
      Result.new(exit_code: 255, stdout: "",
        stderr: SsmUnreachableMsg.for_close(session.close_reason, session.error))
    end

    private def self.prep_failure : Result
      Result.new(exit_code: 255, stdout: "",
        stderr: "#{SsmUnreachableMsg::PREFIX}transport could not prepare the session shell")
    end

    private def self.bootstrap_failure : Result
      Result.new(exit_code: 255, stdout: "",
        stderr: "#{SsmUnreachableMsg::PREFIX}transport could not start the stdin bootstrap")
    end

    private def self.windows_result : Result
      Result.new(exit_code: 255, stdout: "", stderr: SsmUnreachableMsg::WINDOWS_UNSUPPORTED)
    end

    private def self.failure(ex : Exception) : Result
      Result.new(exit_code: 255, stdout: "", stderr: SsmUnreachableMsg.unreachable_text(ex))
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
    # CR/LF are dropped; complete batches are decoded and handed to the
    # sink, so a 40MB download never holds its encoded form in memory.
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
