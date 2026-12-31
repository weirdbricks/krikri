require "json"
require "system/user"
require "./ansible_config"
require "./plugin_helpers/ansible_splitlines"
# AsyncJobs#python_repr_string delegates the escaping to ResultDisplay, so
# the dependency has to be declared here: ResultDisplay requires this file,
# and an entry point that reaches async_jobs first (a spec requiring one
# plugin helper, a bare `crystal build plugins/...`) would otherwise fail
# to compile with "undefined constant ResultDisplay".
require "./task_executor/result_display"

module Krikri
  # AsyncJobs - shared job-status-file conventions for async:/poll:/
  # async_status:. A background job (spawned as a separate, detached OS
  # process by TaskExecutor#execute_async, not a Fiber - so it keeps
  # running even if it outlives the poll loop or the whole playbook run)
  # writes its result here; async_status: (plugins/async_status.cr) reads
  # it back. Mirrors Ansible's own ~/.ansible_async/<jid> convention. The
  # local path resolves the dir on this controller; the remote path (ssh
  # and aws_ssm) resolves ~ on the target and reports the absolute path
  # back as results_file.
  module AsyncJobs
    class InvalidJidError < Exception; end

    # Ansible joins the jid straight onto the async dir (os.path.join in
    # async_status.py, the shell's join_path in its action plugin - an
    # absolute jid REPLACES the dir, and a traversal jid resolves outside
    # it), so the predicates below deliberately accept every string,
    # empty included: real answers an empty jid with a still-running
    # shape (the dir itself "exists" and its read fails as running) and
    # a "../sentinel" cleanup only deletes that file when it exists.
    # The guard stays only because the internal writers (launch stub,
    # __async_run, gather_facts) must never be handed a path-shaped jid
    # by a bug in this engine - and it names the INTERNAL set it guards,
    # not the user-facing lookup, which goes through `join_path`.
    JID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/

    def self.valid_jid?(jid : String) : Bool
      !jid.empty? && JID_PATTERN.matches?(jid)
    end

    # The shell plugin's `async_dir` option as this process resolves it:
    # the ANSIBLE_ASYNC_DIR env (empty counts as unset, still outranking
    # the ini), then [defaults] async_dir, then ~/.ansible_async - each
    # with a leading ~ expanded against HOME, the way the remote
    # expand_user the action plugin runs does it for a local connection.
    # A relative value stays relative (real reports "relasync/<jid>"
    # verbatim for a relative ansible_async_dir), unlike the ini tier's
    # path resolution against the config file's directory.
    def self.dir : String
      if configured = configured_dir
        return expand_home(configured)
      end
      File.join(ENV["HOME"]? || "/tmp", ".ansible_async")
    end

    # The configured async dir before ~ expansion, or nil for the
    # ~/.ansible_async default. The local become path lets the become
    # shell expand ~ against the become user's HOME (the way ansible's
    # async_wrapper does inside the become-wrapped module), so it needs
    # the raw value rather than this controller's expansion.
    def self.configured_dir : String?
      if configured = ENV["ANSIBLE_ASYNC_DIR"]?
        return configured unless configured.empty?
      end
      if configured = AnsibleConfig.get("defaults", "async_dir").try(&.strip).try { |v| v.empty? ? nil : v }
        return AnsibleConfig.resolve_ini_path(configured)
      end
      nil
    end

    # The async dir the async_status ACTION plugin would report for this
    # host: an explicit `_async_dir` wire param (the executor resolved
    # the task's ansible_async_dir var, which outranks the env/ini
    # tiers) wins verbatim, else the process resolution above. Local
    # connection only - a remote async_status task runs the join on the
    # target, where the same param already carries the target-expanded
    # dir the executor computed there.
    def self.dir_for(configured : String?) : String
      if configured && !configured.empty?
        return expand_home(configured)
      end
      dir
    end

    # os.path.expanduser on the controller: "~" and "~/..." expand
    # against HOME (left literal when HOME is unset, as expanduser does
    # with no pw_dir fallback in a bare environment); "~user" resolves
    # through the passwd entry like the shell expand the action plugin
    # runs on the target, staying literal when the user does not exist.
    def self.expand_home(path : String) : String
      if expanded = expand_tilde_user(path)
        return expanded
      end
      home = ENV["HOME"]?
      return path if home.nil? || home.empty?
      return home if path == "~"
      return File.join(home, path.lchop("~/")) if path.starts_with?("~/")
      path
    end

    private def self.expand_tilde_user(path : String) : String?
      return nil unless path.starts_with?('~') && path.size > 1 && path[1] != '/'
      slash = path.index('/')
      username = slash ? path[1...slash] : path[1..]
      return nil if username.empty?
      user = System::User.find_by?(name: username) rescue nil
      return nil unless user
      rest = slash ? path[(slash + 1)..] : ""
      rest.empty? ? user.home_directory : File.join(user.home_directory, rest)
    end

    # Python's os.path.join(async_dir, jid): an absolute jid replaces
    # the dir wholesale, an empty one leaves the trailing separator
    # (which real prints as "<dir>/" in results_file).
    def self.join_path(base : String, jid : String) : String
      return jid if jid.starts_with?('/')
      return "#{base}/" if jid.empty?
      File.join(base, jid)
    end

    def self.status_path(jid : String, base : String? = nil) : String
      raise InvalidJidError.new("invalid jid: #{jid}") unless valid_jid?(jid)
      base ? join_path(base, jid) : File.join(dir, jid)
    end

    # The user-facing lookup path: no validity guard, because real
    # joins whatever jid the playbook wrote (live-verified: an absolute
    # jid reads that very file, a traversal jid resolves outside the
    # dir, and an empty one names the dir itself).
    def self.lookup_path(jid : String, base : String? = nil) : String
      join_path(base || dir, jid)
    end

    def self.config_path(jid : String) : String
      raise InvalidJidError.new("invalid jid: #{jid}") unless valid_jid?(jid)
      File.join(dir, "#{jid}.config.json")
    end

    # Where the REMOTE async worker keeps the module process's own stderr
    # (issue #2122): its launch script hands the module a stderr file of its
    # own instead of merging both streams into the result stream, and the
    # reader that turns the finished job into a result folds it in
    # afterwards.
    def self.stderr_path(jid : String) : String
      raise InvalidJidError.new("invalid jid: #{jid}") unless valid_jid?(jid)
      File.join(dir, "#{jid}.err")
    end

    # ansible's async_wrapper folds a module process's captured stderr into
    # the job result whenever the stream is non-empty (`if stderr:
    # result['stderr'] = stderr`). The controller's as_result_dict derives
    # `stderr_lines` from that text when the result carries no lines of its
    # own; a result that already has lines keeps them. Shared by
    # `__async_run`'s local job file, the remote poll wrapper and
    # async_status's sidecar fold so the three paths cannot drift (issue
    # #2973: the remote wrapper set `stderr` but left the wrapped base
    # dict's empty `stderr_lines: []` in place).
    def self.merge_module_stderr(result : Hash(String, JSON::Any), captured : String, *, preserve_lines : Bool) : Nil
      return if captured.empty?
      result["stderr"] = JSON::Any.new(captured)
      return if preserve_lines
      result["stderr_lines"] = JSON::Any.new(
        PluginHelpers::AnsibleSplitlines.split(captured).map { |line| JSON::Any.new(line) })
    end

    # That sidecar's content, or nil when the job has none. Only a remote
    # job writes one - the local path's __async_run already merges the
    # module's stderr into the status file itself, exactly as async_wrapper
    # merges it into the job file.
    def self.read_module_stderr(jid : String) : String?
      path = stderr_path(jid)
      return nil unless File.exists?(path)
      File.read(path)
    rescue File::Error
      nil
    end

    # Atomic (write-then-rename) so a concurrent reader never sees a
    # half-written file. Written 0600 - status payloads can carry module
    # output, and the dir path is predictable.
    def self.write_status(jid : String, data : JSON::Any) : Nil
      Dir.mkdir_p(dir)
      path = status_path(jid)
      tmp = "#{path}.tmp"
      # chmod BEFORE writing: a chmod-after-write leaves the tmp file
      # 0644 (umask-dependent) while it already holds the payload.
      File.open(tmp, "w") do |io|
        io.chmod(0o600)
        io.write(data.to_json.to_slice)
      end
      File.rename(tmp, path)
    end

    SIDECAR_MARKER_KEY = "__krikri_async_sidecar"

    # Marks the job config file written for a krikri-launched async job so
    # async_status mode: cleanup can remove krikri's own sidecar files
    # (config/err/run/tmp) while leaving any unrelated files a playbook
    # seeded beside the status file, as real ansible's cleanup does.
    def self.mark_sidecar_config(config_json : String) : String
      return config_json if config_json.includes?(SIDECAR_MARKER_KEY)
      trimmed = config_json.rstrip
      return config_json unless trimmed.ends_with?('}')
      body = trimmed[0...-1]
      comma = body.strip == "{" ? "" : ","
      "#{body}#{comma}\"#{SIDECAR_MARKER_KEY}\":true}"
    end

    # Whether *config_path* is one of krikri's marked async job configs.
    def self.sidecar_config?(config_path : String) : Bool
      return false unless File.file?(config_path)
      parsed = JSON.parse(File.read(config_path))
      parsed.as_h?.try(&.has_key?(SIDECAR_MARKER_KEY)) == true
    rescue
      false
    end

    # Config counterpart to write_status: the full module params the
    # background process will execute. Unlike the status file there's no
    # concurrent reader, so no tmp+rename - but the same 0600-at-creation
    # rule applies, and more so: this payload IS the params, secrets
    # included. chmod BEFORE writing so the file never exists with the
    # payload at umask-default perms.
    def self.write_config(jid : String, data : String) : Nil
      Dir.mkdir_p(dir)
      File.open(config_path(jid), "w") do |file|
        file.chmod(0o600)
        file.write(data.to_slice)
      end
    end

    # The internal writers' read: nil for a missing file AND for one
    # whose bytes do not parse, because the poll loops treat both as
    # "not final yet" (the launch stub is the only running signal they
    # trust). The user-facing async_status lookup reads raw bytes
    # instead (see `read_job_file`) because real answers an unparsable
    # file with a still-running shape rather than "could not find job".
    def self.read_status(jid : String) : JSON::Any?
      path = status_path(jid)
      return nil unless File.exists?(path)
      JSON.parse(File.read(path))
    rescue
      nil
    end

    # What a job-file lookup sees, split the way async_status.py splits
    # it: the file's existence first (a directory exists - real's
    # status mode then fails to read it as running, its cleanup mode
    # dies unlinking it), then its raw bytes. `exists` carries the
    # first half so a not-found answer never has to re-stat.
    def self.read_job_file(path : String) : {Bool, String}
      return {false, ""} unless File.exists?(path)
      return {true, ""} if File.directory?(path)
      {true, File.read(path)}
    rescue
      {true, ""}
    end

    # Python truthiness of a JSON value: null/false/0/0.0/""/[]/{} are
    # falsy, everything else - any non-empty string (even "false"),
    # any non-zero number - truthy. The async_status action plugin
    # coerces started/finished through bool() exactly this way, so a
    # job file's "yes"/2/0.5 all read finished, and its `changed:`
    # verdict display follows the same rule.
    def self.python_truthy?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil                     then false
      when Bool                    then raw
      when Int64                   then raw != 0
      when Float64                 then raw != 0.0
      when String                  then !raw.empty?
      when Array(JSON::Any)        then !raw.empty?
      when Hash(String, JSON::Any) then !raw.empty?
      else                              false
      end
    end

    # Python str() of a JSON scalar as real's result export renders it
    # inside another value (the warnings list's per-item conversion):
    # bare numbers, True/False/None for the literals.
    def self.python_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when String  then raw
      else              python_repr(value)
      end
    end

    # Python repr() of a JSON value (the container warnings items and
    # the non-list `warnings` type name both spell containers this way).
    def self.python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when String  then python_repr_string(raw)
      when Hash(String, JSON::Any)
        if rendered = plugin_info_marker_repr(raw)
          return rendered
        end
        "{" + raw.map { |key, entry| "#{python_repr_string(key)}: #{python_repr(entry)}" }.join(", ") + "}"
      when Array(JSON::Any)
        "[" + raw.map { |entry| python_repr(entry) }.join(", ") + "]"
      else "None"
      end
    end

    private def self.plugin_info_marker_repr(raw : Hash(String, JSON::Any)) : String?
      return nil unless raw.size == 1 && (marker = raw["__krikri_plugin_info__"]?)
      info = marker.as_h? || return nil
      resolved = info["resolved_name"]?
      type_repr = if (type = info["type"]?) && !type.raw.nil?
                    "PluginType.#{type.as_s? || type.to_s}"
                  else
                    "None"
                  end
      "PluginInfo(resolved_name=#{resolved ? python_repr(resolved) : "None"}, type=#{type_repr})"
    end

    # Python escapes control characters in repr, so a raw newline in a
    # container member cannot leak into the one-line failure text.
    def self.python_repr_string(raw : String) : String
      ResultDisplay.python_repr_string(raw)
    end

    # native_type_name() for a JSON value: the spelling real's field
    # conversion warnings and its `was <class '...'>` messages use.
    def self.type_name(value : JSON::Any) : String
      case value.raw
      when Nil                     then "NoneType"
      when Bool                    then "bool"
      when Int64                   then "int"
      when Float64                 then "float"
      when String                  then "str"
      when Array(JSON::Any)        then "list"
      when Hash(String, JSON::Any) then "dict"
      else                              "NoneType"
      end
    end

    # Whether the module's printed text becomes a module result at
    # all: the controller's stdout filter accepts only a line starting
    # with '{', EXCEPT it also accepts a one-line print it already
    # parsed - a bare scalar/list print parses as JSON on the first
    # pass and reaches the module body, which crashes on its key
    # handling (`crash_detail`). The deserialization failure carrying
    # module_stdout is reserved for a print whose lines contain BOTH
    # "started" and "finished" as substrings (live-verified: each key
    # name alone still crashes in the module, both together never
    # become a result).
    def self.module_stdout_unparsable?(text : String) : Bool
      text.includes?("started") && text.includes?("finished") &&
        !text.lines.any? { |line| line.strip.starts_with?('{') }
    end

    # The uncaught-exception str() async_status.py's key handling
    # raises on a non-dict job file, keyed on which branch of its
    # `'started' not in data` / `data['finished'] = ...` dance the
    # value takes: a list holding either key name (or a string
    # containing either) passes the membership test and dies on item
    # assignment, every other scalar dies on the membership test
    # itself - the exact messages real prints for each (live-verified
    # vs 2.21.6).
    def self.crash_detail(data : JSON::Any) : String
      case data.raw
      when Array(JSON::Any) then "list indices must be integers or slices, not str"
      when String           then "'str' object does not support item assignment"
      else                       "argument of type '#{type_name(data)}' is not iterable"
      end
    end

    # The one finished verdict every consumer of a job file agrees on:
    # a file WITHOUT `started` is forced finished (and its
    # ansible_job_id overwritten with the lookup jid), a file with
    # `started` but no `finished` is forced not-finished, and a file
    # with both keeps bool(finished) - Python truthiness, the action
    # plugin's coercion, never a warning (live-verified vs 2.21.6 for
    # int/str/float/list/dict/null finished values alike).
    def self.module_finished?(data : JSON::Any) : Bool
      hash = data.as_h?
      return true unless hash
      return true unless hash.has_key?("started")
      return false unless hash.has_key?("finished")
      python_truthy?(hash["finished"])
    end

    # The started verdict twin: a file without `started` still reports
    # started (the action base dict seeds it true in status mode), one
    # with it reports bool(started).
    def self.module_started?(data : JSON::Any) : Bool
      hash = data.as_h?
      return true unless hash
      return true unless hash.has_key?("started")
      python_truthy?(hash["started"])
    end

    # What ansible-core's async_wrapper leaves in the job file when a job
    # outlives its async: budget: it SIGKILLs the module's whole process
    # group and then writes this record, so a later async_status: (or the
    # poll loop's final read) reports the timeout instead of a missing or
    # still-starting job. Live-verified against 2.21.6: the
    # ~/.ansible_async file an un-polled `async: 1, poll: 0` job leaves on
    # the target holds exactly {"msg": "Timeout exceeded", "failed": true,
    # "child_pid": <module pid>}. Both execution paths write it through
    # here so the payload can never drift between them.
    def self.timeout_record(child_pid : Int64) : JSON::Any
      JSON.parse({
        "msg"       => "Timeout exceeded",
        "failed"    => true,
        "child_pid" => child_pid,
      }.to_json)
    end

    # Ansible's async jid is "j<random digits>.<pid>" (action plugin
    # makes j<random>, async_wrapper appends the pid), and that exact
    # string shows up in the ASYNC POLL/OK output lines and as the
    # registered ansible_job_id - so generate_jid follows the same
    # shape for byte-level output parity. Random::Secure keeps it
    # unpredictable like Ansible's secrets.randbelow.
    def self.generate_jid : String
      "j#{Random::Secure.rand(999_999_999_999_i64)}.#{Random::Secure.rand(1..4_194_304)}"
    end

    def self.finished?(status : JSON::Any) : Bool
      # The remote async launch runs the module binary directly and
      # collects its stdout into the status file via tmp+mv - the file's
      # APPEARANCE is the completion signal, so a status WITHOUT a
      # "finished" key is the FINAL module result (Ansible's own
      # async_wrapper writes started/finished around the module result;
      # the mv'd module output legitimately carries no such key). Only
      # the explicit stub ({"started": true, "finished": false, ...} written
      # synchronously at launch) means "still running". Both keys
      # present reads bool(finished) with Python truthiness, so a
      # stub-shaped "0" string or 0.0 float still counts as running
      # while an unrelated module result carrying started+finished
      # only as data follows the module's own rule (module_finished?).
      hash = status.as_h?
      return true unless hash
      return true unless hash.has_key?("started")
      return true unless hash.has_key?("finished")
      python_truthy?(hash["finished"])
    end

    # Whether a job file's own verdict already failed it the way real's
    # task-result property reads it: an explicit `failed:` wins by
    # Python truthiness (a null failed is NO verdict, so rc decides),
    # and only a missing/null failed falls through to `rc != 0` - with
    # rc compared natively, so "0" != 0 fails while 0.0/False pass
    # (live-verified vs 2.21.6). Shared by the poll wrapper's ASYNC
    # FAILED line and the async_status plugin's failed verdict.
    def self.job_failed?(status : JSON::Any) : Bool
      hash = status.as_h?
      return false unless hash
      if (failed = hash["failed"]?) && !failed.raw.nil?
        return python_truthy?(failed)
      end
      return false unless hash.has_key?("rc")
      rc = hash["rc"]
      case raw = rc.raw
      when Nil     then true
      when Bool    then raw
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      else              true
      end
    end

    # The controller's splitlines derivation crash detail for a job
    # FILE (not the merged dict: the derivation keys on companions the
    # file itself carried), or nil when it would not crash: a
    # stdout/stderr that is neither a string nor falsy (null/False/0/
    # 0.0/""/[]/{} all read as the empty text) with no *_lines
    # companion in the file crashes with
    # "'<type>' object has no attribute 'splitlines'" - stdout first,
    # matching the export order (live-verified vs 2.21.6). A file
    # stdout with NO file stdout at all cannot crash (the seeded ""
    # derives fine), so absence is safe.
    def self.splitlines_crash(file : Hash(String, JSON::Any)) : String?
      %w[stdout stderr].each do |key|
        next unless file.has_key?(key)
        next if file.has_key?("#{key}_lines")
        value = file[key]
        next if value.raw.is_a?(String) || !python_truthy?(value)
        return "'#{type_name(value)}' object has no attribute 'splitlines'"
      end
      nil
    end

    # Removes every job file in the async dir - the suite's sweep
    # helper (real has no such operation: its cleanup unlinks exactly
    # one joined path, ALL included). Stray .tmp leftovers from a
    # crashed write are swept too. Returns the number of files removed.
    def self.cleanup_all : Int32
      dir = self.dir
      return 0 unless Dir.exists?(dir)
      removed = 0
      Dir.each_child(dir) do |name|
        begin
          File.delete(File.join(dir, name))
          removed += 1
        rescue File::Error
          # A concurrent job's transient file - leave it.
        end
      end
      removed
    end

    # Deletes one job's status, config and launch sidecar files
    # (`async_status: mode: cleanup` for a single jid). The remote launch
    # owns five paths beside each other: the status file, the args file
    # (<jid>.config.json), a become-password wrapper (<jid>.run), a
    # transient result (<jid>.tmp) and the module's stderr (<jid>.err); all
    # five are removed so a play that cleanups its jobs leaves nothing
    # behind. Cleanup is meant for a finished or abandoned job: removing
    # <jid>.tmp under a still-running worker drops that job's result rather
    # than keeping it. The status file goes through the UNGUARDED join
    # (real unlinks whatever path the jid resolves to, traversal
    # included), while the krikri-only sidecars can only ever exist for
    # a bare job id, so they keep the guard's path forms. Returns true
    # when anything was removed.
    def self.cleanup_paths(jid : String, base : String? = nil) : Array(String)
      status = lookup_path(jid, base)
      sidecar_dir = base || dir
      paths = [status]
      if valid_jid?(jid)
        paths << File.join(sidecar_dir, "#{jid}.config.json")
        paths << File.join(sidecar_dir, "#{jid}.err")
        paths << "#{status}.run"
        paths << "#{status}.tmp"
      end
      paths
    end

    def self.cleanup(jid : String, base : String? = nil) : Bool
      removed = false
      cleanup_paths(jid, base).each do |path|
        next unless File.exists?(path)
        begin
          File.delete(path)
          removed = true
        rescue File::Error
          # Vanished between the exists? check and the delete - counts
          # as cleaned up either way.
        end
      end
      removed
    end
  end
end
