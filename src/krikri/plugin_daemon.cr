require "json"
require "./bigint_json"
require "./shell_env_state"
require "./plugin_stdio"

module Krikri
  # Perf items 1-3 (formerly
  # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #15, a doc since
  # deleted) - the persistent
  # remote executor. Today's per-task remote path forks a local `ssh`
  # client, a remote `bash -s`, and `exec`s a fresh plugin process for
  # EVERY task (`PluginManager.execute_remote_plugin`) - real work
  # already banked (ControlMaster reuse, task batching, the fat plugin
  # binary) hasn't removed that per-task fork/exec cost. This module is
  # the remote HALF of the fix: started via `<fat-plugin> --daemon`
  # (see `build.sh`'s generated dispatcher), it stays resident over ONE
  # long-lived SSH session and serves every subsequent eligible task for
  # that host as a plain read+write on an already-open pipe - no new
  # process on either end. The controller half lives in
  # `ssh_manager.cr`'s `daemon_send`.
  #
  # Deliberately opt-in and narrowly scoped - see this class's own
  # design notes (perf items 1-5) for
  # what remains out of scope (batching, remote async:, vars-context
  # residency; become: is no longer - see item 1). Nothing here changes
  # default behavior: this module is only ever invoked by `--daemon`,
  # which nothing reaches unless `--persistent-daemon` was passed on the
  # controller.
  module PluginDaemon
    # 4-byte big-endian length prefix per message, not newline-delimited
    # framing - real `to_json` output never contains a raw unescaped
    # newline (JSON string encoding always escapes control characters),
    # so a delimiter would also technically work, but a true byte-count
    # prefix doesn't lean on that invariant holding forever. Symmetric
    # on both directions: a request and a response are framed the exact
    # same way.
    private def self.read_frame(io : IO) : Bytes
      length = io.read_bytes(UInt32, IO::ByteFormat::BigEndian)
      raise "frame too large (#{length} bytes)" if length.to_u64 > 256_u64 * 1024 * 1024
      bytes = Bytes.new(length)
      io.read_fully(bytes)
      bytes
    end

    private def self.write_frame(io : IO, payload : String) : Nil
      bytes = payload.to_slice
      io.write_bytes(bytes.size.to_u32, IO::ByteFormat::BigEndian)
      io.write(bytes)
      io.flush
    end

    # Serves requests off STDIN/STDOUT until STDIN closes (the
    # controller closing its write end of the pipe - see
    # `SSHManager.close_all_daemons` - is the clean-shutdown signal,
    # mirroring the one-shot path's own `STDIN.gets_to_end`-until-EOF
    # termination; no explicit "goodbye" message needed). Each request
    # is `{"module": "<simple plugin name>", "config": <original task
    # config, same shape #execute_remote_plugin already builds>}`; the
    # response is the *dispatch block's* raw return value (the same
    # JSON String `BasePlugin#run_and_capture` already produces) written
    # back framed, unchanged - callers on the controller side get
    # exactly the plugin's own JSON result, nothing wrapped around it.
    #
    # One request in flight at a time, by construction: a single SSH
    # session/pipe pair serves exactly one host's tasks, and this
    # codebase's own `--forks` model runs a given host's own tasks
    # sequentially on one fiber (verified directly - `executor.cr`'s
    # `run_task_for_hosts_in_parallel` spawns one fiber PER HOST, not
    # per task) - so there is never a second request racing this one on
    # the same daemon connection, no correlation ID needed.
    @@startup_env_signature : String? = nil

    private def self.capture_startup_env_signature : Nil
      @@startup_env_signature = ShellEnvState.ssh_session? ? ShellEnvState.fingerprint : nil
    end

    private def self.startup_env_stale? : Bool
      signature = @@startup_env_signature
      return false unless signature
      ShellEnvState.fingerprint != signature
    end

    def self.serve(& : String, JSON::Any -> String) : Nil
      PluginStdio.configure_log
      capture_startup_env_signature
      # Greeting before the first read, so the controller can tell this
      # daemon from a plugin binary that merely accepts `--daemon`. Ansible
      # never needs this: it runs every task as a fresh one-shot process and
      # never waits on a resident one. Krikri does - a binary without this
      # entry point reads stdin to EOF and stays silent, and the only way to
      # separate that from a slow first request is a frame it must send first.
      write_frame(STDOUT, {"daemon" => "ready"}.to_json)
      loop do
        frame = read_frame(STDIN)
        result = PluginStdio.with_stdout_on_stderr do
          dispatch_frame(frame) { |name, config| yield name, config }
        end
        write_frame(STDOUT, result)
      end
    rescue IO::EOFError
      # STDIN closed - clean shutdown.
    end

    # Controller side of the greeting above. Bounded on a fiber, like
    # SSHManager's run_io_with_timeout, because a silent process would
    # otherwise block the controller until the request timeout (an hour by
    # default). The fiber may outlive a timeout; the channel is buffered so
    # its send still completes once the caller has killed the process.
    #
    # 60 s covers ssh connect, auth and remote sudo, not just the daemon's
    # own start-up, and a failure here only costs the one fallback to the
    # per-task path - nothing has been dispatched yet.
    HANDSHAKE_TIMEOUT_SECONDS = 60

    def self.await_ready(io : IO, timeout_seconds : Int32 = HANDSHAKE_TIMEOUT_SECONDS) : Nil
      frame_channel = Channel(Bytes).new(1)
      error_channel = Channel(Exception).new(1)

      spawn do
        begin
          frame_channel.send(read_frame(io))
        rescue ex
          error_channel.send(ex)
        end
      end

      select
      when frame = frame_channel.receive
        greeting = JSON.parse(String.new(frame))
        raise "daemon greeting was not 'ready' (got #{greeting.to_json})" unless greeting["daemon"]?.try(&.as_s?) == "ready"
      when ex = error_channel.receive
        raise ex
      when timeout(timeout_seconds.seconds)
        raise "daemon did not greet within #{timeout_seconds}s (not a --daemon plugin, or the host is unreachable)"
      end
    end

    # One request's dispatch, isolated: a module handler that RAISES (a
    # Crystal-level bug in the module, an unexpected nil, anything
    # fail_json never got a chance to report) used to propagate out of
    # `serve`'s loop and kill the whole daemon process, taking every
    # later task for that host down with it and forcing a full daemon
    # respawn mid-play. The controller's one-shot path catches the same
    # class of exception and turns it into a failed-task JSON (see
    # `PluginManager`'s "Execution failed" rescue) - this returns the
    # SAME shape so the daemon transport stays result-compatible with
    # every other transport, and the daemon itself lives on to serve the
    # next request. Frame-level corruption (from `read_frame` itself)
    # still kills the process: that is a broken pipe/protocol, not a
    # module failure.
    private def self.dispatch_frame(frame : Bytes, & : String, JSON::Any -> String) : String
      request = JSON.parse(String.new(frame))

      if batch = request["batch"]?
        run_batch(batch) { |name, config| yield name, config }
      elsif startup_env_stale?
        {"__krikri_env_stale" => true}.to_json
      else
        yield request["module"].as_s, request["config"]
      end
    rescue ex
      {
        "changed"             => false,
        "failed"              => true,
        "msg"                 => "Plugin execution failed: #{ex.message}",
        "exception_class"     => ex.class.name,
        "_connection_failure" => true,
      }.to_json
    end

    # Perf item 3: a batch request carries a
    # LIST of steps and runs them all in this one process, in order,
    # before replying once. Batching and the daemon used to be mutually
    # exclusive PER TASK - a batched group went out as a fresh `ssh` +
    # `bash` + base64 script, the daemon served only solo tasks - so
    # every task took exactly one of the two optimizations and forfeited
    # the other.
    #
    # The fail-fast rule is deliberately the same one `BatchScript`
    # implements script-side, so which transport ran a group is not
    # observable in the result: a step whose result is `"failed": true`
    # stops the batch unless that step set `ignore_errors`. Steps that
    # never ran are simply ABSENT from the reply, exactly as an absent
    # index means "never ran" in `BatchScript.parse`.
    #
    # Unlike the script transport there is no exit code to arbitrate
    # against - the dispatch block's return value IS the plugin's own
    # JSON, same as the solo daemon path. That is true of the EXIT-CODE
    # arbitration, but it does NOT exempt the response from the
    # failed/changed backfill every other transport's interpretation
    # applies (see the normalize step inside the loop below - skipping
    # it is what broke round 813096).
    private def self.run_batch(batch : JSON::Any, & : String, JSON::Any -> String) : String
      results = {} of String => JSON::Any

      batch.as_a.each_with_index do |step, index|
        if startup_env_stale?
          body = Hash(String, JSON::Any).new
          body["results"] = JSON::Any.new(results)
          body["__krikri_env_stale"] = JSON::Any.new(true)
          body["__krikri_env_resume"] = JSON::Any.new(index.to_i64)
          return body.to_json
        end
        raw = yield step["module"].as_s, step["config"]

        parsed = begin
          BigJson.parse(raw, escape_user_strings: true)
        rescue
          JSON.parse({
            "changed"             => false,
            "failed"              => true,
            "msg"                 => "Failed to parse plugin output in batch",
            "stdout"              => raw,
            "_connection_failure" => true,
          }.to_json)
        end

        # Backfill `failed`/`changed` exactly like the controller-side
        # PluginManager.normalize_module_result does for every OTHER
        # transport (local exec, one-shot ssh, the batch script's
        # interpret_remote_result, the solo daemon response): a
        # successful module's wire JSON carries neither key (BasePlugin
        # #to_json omits `failed` on success, mimicking Ansible's
        # module protocol, where the controller - not the module -
        # backfills), so this batch response is the one result shape in
        # the codebase a registered variable could be missing `failed`
        # from. Round 813096 hit exactly that (also 813254/813290/813354,
        # same root cause): a daemon-batched successful slurp: registered
        # a dict with no "failed" key, and elan.monitoring_blackbox_
        # exporter's sibling block condition `when: registered["failed"]
        # or ...` then raised "object of type 'dict' has no attribute
        # 'failed'" once per loop item on the warm run, where
        # ansible-playbook skips the whole block. run_batch's own
        # transport-parity promise ("which transport ran a group is not
        # observable in the result") covers the result SHAPE too. Keep in
        # lockstep with normalize_module_result: an absent rc means
        # failed: false, not unknown - most read-only modules emit no rc.
        if hash = parsed.as_h?
          unless hash.has_key?("failed")
            rc = hash["rc"]?.try(&.as_i?) || hash["rc"]?.try(&.as_s?).try(&.to_i?)
            hash["failed"] = JSON::Any.new(!(rc.nil? || rc == 0))
          end
          hash["changed"] = JSON::Any.new(false) if !hash.has_key?("changed") && !hash["failed"].as_bool?
          project_batch_exception(hash)
        end

        results[index.to_s] = parsed

        next if step["ignore_errors"]?.try(&.as_bool?)
        break if parsed["failed"]?.try(&.as_bool?)
      end

      {"results" => results}.to_json
    end

    # The caught-exception projection normalize_module_result does
    # controller-side must happen here too: the controller re-
    # normalizes daemon-batch results (executor_run_loop's
    # try_daemon_batch), but a STALE pre-fix daemon binary resident
    # on a remote host would otherwise hand the raw OSError text
    # back and the controller's re-normalization is the only thing
    # standing between it and register:. Projecting in the daemon
    # makes the batch wire itself carry real's shape whoever
    # parsed it (issue #2671).
    private def self.project_batch_exception(hash : Hash(String, JSON::Any)) : Nil
      return unless hash["failed"]?.try(&.as_bool?)
      detail = hash["exception"]?.try(&.as_s?)
      return unless detail && !detail.empty? && detail != "(traceback unavailable)"

      hash["_ansible_error_exception"] = JSON::Any.new(detail)
      hash["exception"] = JSON::Any.new("(traceback unavailable)")
    end
  end
end
