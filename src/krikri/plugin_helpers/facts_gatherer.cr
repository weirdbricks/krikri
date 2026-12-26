require "json"
require "../async_jobs"
require "../in_process_module_dispatch"
require "../param_sentinels"
require "../version"
require "./distribution_facts"
require "./interpreter_fallback"
require "./pkg_mgr_fact"
require "./service_mgr_fact"
require "./getfqdn"
require "./controlling_tty"
require "./darwin_facts"
require "../interpreter_not_found"
require "c/pwd"

# The C bindings stay at TOP level, outside the module below, and have to:
# nesting them makes `lib LibC` a brand-new lib rather than a re-opening of
# the stdlib's, which loses `GidT` (and everything else the stdlib declares).
# Several other plugins in the fat binary already re-open `lib LibC` the same
# way - `openssl_csr`/`x509_certificate` both add `umask` - and nothing else
# in the tree declares `uname` or `getgid`, so there is no collision to avoid
# here.

# uname(2) and getgid(2) aren't bound by Crystal's stdlib (only getuid is),
# so they're declared here directly to avoid forking `uname`/`id -g`.
lib LibC
  # Darwin's struct utsname has 256-byte fields (_SYS_NAMELEN) while glibc
  # uses 65. uname(2) copies out the kernel's own struct size, so a
  # glibc-shaped buffer on Darwin is overrun by that call.
  {% if flag?(:darwin) %}
    UTSNAME_LENGTH = 256
  {% else %}
    UTSNAME_LENGTH = 65
  {% end %}

  struct Utsname
    sysname : StaticArray(UInt8, UTSNAME_LENGTH)
    nodename : StaticArray(UInt8, UTSNAME_LENGTH)
    release : StaticArray(UInt8, UTSNAME_LENGTH)
    version : StaticArray(UInt8, UTSNAME_LENGTH)
    machine : StaticArray(UInt8, UTSNAME_LENGTH)
    domainname : StaticArray(UInt8, UTSNAME_LENGTH)
  end

  fun uname(buf : Utsname*) : Int32
  fun getgid : GidT
  fun geteuid : UidT
  fun getegid : GidT
  # os.getloadavg() is what ansible's LoadAvgFactCollector reports, so this
  # is the same double-precision source rather than /proc/loadavg's
  # two-decimal text (issue #2290).
  fun getloadavg(loadavg : Float64*, nelem : Int32) : Int32

  # statvfs(2) replaces the old per-mount `stat -f` subprocess in the
  # mount-space facts (same numbers, no fork). Darwin's fsblkcnt_t and
  # fsfilcnt_t are unsigned int (xnu bsd/sys/_types.h), so the glibc/musl
  # x86_64 + aarch64 layout would read every count from the wrong offset
  # there. glibc's trailing __f_spare padding is declared so the libc write
  # never runs past the allocation.
  {% if flag?(:darwin) %}
    struct Statvfs
      f_bsize : ULong
      f_frsize : ULong
      f_blocks : UInt32
      f_bfree : UInt32
      f_bavail : UInt32
      f_files : UInt32
      f_ffree : UInt32
      f_favail : UInt32
      f_fsid : ULong
      f_flag : ULong
      f_namemax : ULong
    end
  {% else %}
    struct Statvfs
      f_bsize : ULong
      f_frsize : ULong
      f_blocks : ULong
      f_bfree : ULong
      f_bavail : ULong
      f_files : ULong
      f_ffree : ULong
      f_favail : ULong
      f_fsid : ULong
      f_flag : ULong
      f_namemax : ULong
      __f_spare : StaticArray(UInt32, 6)
    end
  {% end %}

  fun statvfs(path : Char*, buf : Statvfs*) : Int32
end

{% if flag?(:darwin) %}
  # Nothing runs the macOS build before a release, so pin the hand-written
  # layout where `crystal build --no-codegen --target *-apple-darwin` sees
  # it: a size other than sys/statvfs.h's 64 bytes matches no overload.
  private def check_darwin_statvfs_size(size : StaticArray(UInt8, 64)); end

  check_darwin_statvfs_size(StaticArray(UInt8, sizeof(LibC::Statvfs)).new(0_u8))
{% end %}

module Krikri
  # The fact-gathering body, wrapped in a module (`extend self` keeps
  # every internal call site - `capture`, `gather_facts`, the
  # `gather_*_facts` family - resolving at module level). Wrapping
  # matters: merged into one binary with 80+ other plugins, top-level
  # `def capture` and a top-level re-opened `lib LibC` would share a
  # namespace with every one of them.
  #
  # Deliberately NOT a `BasePlugin` subclass: `BasePlugin#run_and_
  # capture`'s `PluginResult.to_json` round-trips every extra field
  # through `JSON.parse(value.to_json)` - a serialize-then-reparse of
  # the whole fact dict on this hot path - and adds an always-empty
  # `msg` key this payload has never carried.
  module FactsGatherer
    extend self

    # Whether *path* cannot be executed on this machine - the check
    # Ansible's interpreter discovery effectively performs before
    # failing with rc 127. A leading "~/" is the invoking user's home;
    # anything containing "/" must exist as an executable file, while a
    # bare name must resolve on PATH. The discovery modes (auto,
    # auto_silent, or an empty value) are not paths - Ansible never reports
    # them missing; the removed auto_legacy* names are ordinary paths.
    def interpreter_missing?(path : String) : Bool
      return false if Krikri.python_interpreter_discovery_mode?(path)
      if path.starts_with?("~/") && (home = ENV["HOME"]?)
        path = "#{home}/#{path[2..]}"
      end
      if path.includes?('/')
        !File::Info.executable?(path)
      else
        Process.find_executable(path).nil?
      end
    end

    # dash words a missing command as "/bin/sh: 1: X: not found" while
    # bash words it as "/bin/sh: line 1: X: No such file or directory" -
    # ansible shows whichever of the two the target's /bin/sh really is,
    # so the flavour has to be detected on the machine running this code.
    def dash_shell? : Bool
      return false unless File.exists?("/bin/sh")
      File.basename(File.realpath("/bin/sh")) == "dash"
    rescue
      # Unreadable /bin/sh (denied realpath) reads as "not dash".
      false
    end

    # The rc-127 interpreter-not-found failure the module bootstrap
    # produces when the resolved interpreter cannot be executed - the
    # same payload whether the path came from the host's configured
    # ansible_python_interpreter or from discovery's fallback (the
    # executor renders the pretty fatal block from the
    # interpreter_missing marker either way).
    private def missing_interpreter_failure(interpreter : String) : String
      {
        "changed" => false,
        "failed"  => true,
        "msg"     => "#{Krikri::InterpreterNotFound.message(interpreter)} #{Krikri::InterpreterNotFound.help_text}",
        "stderr"  => "/bin/sh: 1: #{interpreter}: not found",
        "rc"      => 127,
        # Not an ansible result key - a marker for the executor, which
        # needs the configured path itself to reproduce ansible's
        # interpreter-not-found fatal block (the msg alone only carries
        # it embedded in prose). shell_dash lets the executor pick the
        # remote shell-error wording the target's own /bin/sh prints.
        "interpreter_missing" => interpreter,
        "shell_dash"          => dash_shell?,
      }.to_json
    end

    # The forbidden parameter names in a fact-module invocation, sorted the
    # way Ansible's UnsupportedError lists them (empty when the task only
    # passed setup's own options). Leading-underscore keys are the
    # executor's internal wire bookkeeping (_module_name, _first_gather,
    # _ansible_*, _remote_connection, ...) and never task args - real
    # strips that namespace before any argument-spec check.
    private def unsupported_setup_params(params : JSON::Any?, invoked_as : String) : Array(String)
      action = invoked_as.split('.').last
      consumed = [] of String
      consumed += GATHER_FACTS_CONSUMED_PARAMS if action == "gather_facts"
      # The implicit Gathering Facts call reaches this plugin with no
      # _module_name at all (the executor builds its params itself).
      consumed += FACTS_CONSUMED_PARAMS if action == "facts" || invoked_as.empty?
      hash = params.try(&.as_h?) || return [] of String
      hash.keys.reject do |key|
        SETUP_OPTIONS.includes?(key) ||
          consumed.includes?(key) ||
          key.starts_with?('_') ||
          # The gather_facts action strips every task arg whose value is
          # None before it runs the fact module (`mod_args = dict((k, v)
          # for k, v in mod_args.items() if v is not None)`), so a null
          # `parallel_bogus:` never reaches setup's spec - live-verified vs
          # 2.21.6: the null form runs ok while `parallel_bogus: true`
          # fails.
          python_none_param?(hash[key])
      end.sort!
    end

    private def python_none_param?(value : JSON::Any) : Bool
      value.raw.nil? || value.as_s? == Krikri::NONE_SENTINEL
    end

    # Ansible leaves this job file behind for every parallel gather: its
    # async_wrapper writes the finished module result into the async dir
    # the shell plugin's `async_dir` option names (~/.ansible_async by
    # default, ANSIBLE_ASYNC_DIR when the play sets it) - AsyncJobs.dir
    # already resolves both the same way. 0644 rather than the 0600 an
    # async: task's status file gets: async_wrapper's worker daemonizes
    # under umask 022 whatever the login umask was, while krikri's own
    # launch script opens its sidecars 0600.
    private def write_async_job_file(jid : String, payload : String) : Nil
      Dir.mkdir_p(AsyncJobs.dir)
      File.open(AsyncJobs.status_path(jid), "w") do |file|
        file.chmod(0o644)
        file.write(payload.to_slice)
      end
    rescue ex
      # Host state, not this gather's result: a read-only async dir must
      # not fail a gather whose facts are already in hand.
      STDERR.puts "failed to write the parallel gather's async job file: #{ex.message}"
    end

    # The failure Ansible's fact module produces for an unknown parameter,
    # and - when the gather_facts action is the caller - the failed_modules
    # wrapper it puts around it (see #module_failure_result for the shapes).
    private def unsupported_params_failure(
      unsupported : Array(String),
      invoked_as : String,
      async : Bool,
      jid : String?,
      discovered : String?,
      warnings : Array(String),
      discovery_warnings : Array(String),
      wrapper_key : String? = nil,
    ) : String
      # The gather_facts action runs the fact module under its FACTS_MODULES
      # entry as written (the smart expansion's ansible.legacy.setup
      # included), and that is the name the module's Unsupported-parameters
      # message and the wrapper's failed_modules key carry; a direct setup:
      # task prints the name it was invoked by.
      print_name = if wrapper_key
                     wrapper_key
                   elsif invoked_as.empty?
                     "ansible.builtin.setup"
                   else
                     invoked_as
                   end
      message = "Unsupported parameters for (#{print_name}) module: #{unsupported.join(", ")}. " \
                "Supported parameters include: #{SETUP_OPTIONS.join(", ")}."
      module_failure_result(message, async: async, jid: jid, discovered: discovered,
        warnings: warnings, discovery_warnings: discovery_warnings, wrapper_key: wrapper_key)
    end

    # The result of a fact module that FAILED. Whatever killed it - an
    # argument spec rejection, a gather_subset token get_collector_names
    # refuses, a gather_timeout that cannot be converted - real's setup
    # module reports it as its own failed module result, and the
    # gather_facts ACTION books that under `failed_modules` with "The
    # following modules failed to execute: ansible.legacy.setup." instead
    # of surfacing the module's fail_json (live-verified vs 2.21.6 on an
    # explicit gather_facts: task, serial and in check mode; issue #933
    # covered the argument-spec half, issue #2551 the rest).
    #
    # The module result carries changed/failed/msg plus the
    # always-present deprecations/exception/warnings keys, the discovery
    # note in `warnings` and the discovered interpreter in `ansible_facts`
    # when this gather ran discovery; only the async (parallel) copy adds
    # the job id and the async-status `finished` flag. A direct setup:
    # task is the module itself, so it gets the bare module payload
    # instead: the discovery stamp and warnings when it ran discovery,
    # changed/failed/msg, and none of the async or action-level keys.
    private def module_failure_result(
      message : String,
      async : Bool,
      jid : String?,
      discovered : String?,
      warnings : Array(String),
      discovery_warnings : Array(String),
      wrapper_key : String? = nil,
    ) : String
      wrapper = !wrapper_key.nil?

      module_result = {} of String => JSON::Any
      if path = discovered
        module_result["ansible_facts"] = JSON.parse({"discovered_interpreter_python" => path}.to_json)
      end
      if async && (job_id = jid)
        # async_wrapper writes the module's own fail_json into this job
        # file before the action reads it back through async_status, so
        # a play that resolves the reported jid finds exactly this
        # payload.
        write_async_job_file(job_id, {"failed" => true, "msg" => message}.to_json)
        module_result["ansible_job_id"] = JSON::Any.new(job_id)
      end
      module_result["changed"] = JSON::Any.new(false)
      module_result["deprecations"] = JSON::Any.new([] of JSON::Any)
      module_result["exception"] = JSON::Any.new("(traceback unavailable)")
      module_result["failed"] = JSON::Any.new(true)
      module_result["finished"] = JSON::Any.new(true) if async
      module_result["msg"] = JSON::Any.new(message)
      module_result["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) })

      unless wrapper
        # Live-verified vs 2.21.6: a direct `setup: {bogus: true}` task with
        # discovery still to do dumps {"ansible_facts":
        # {"discovered_interpreter_python": ...}, "changed": false,
        # "msg": ..., "warnings": [...]} - the registered result keeps both
        # the discovery stamp and the bare discovery note (the displayed
        # fatal line pops `warnings`), and none of the async-status or
        # action-level keys.
        direct = {} of String => JSON::Any
        direct["ansible_facts"] = module_result["ansible_facts"] if module_result.has_key?("ansible_facts")
        direct["changed"] = JSON::Any.new(false)
        direct["failed"] = JSON::Any.new(true)
        direct["msg"] = JSON::Any.new(message)
        direct["warnings"] = module_result["warnings"] unless warnings.empty?
        direct["_ansible_discovery_warning"] = JSON.parse(discovery_warnings.to_json) unless discovery_warnings.empty?
        return direct.to_json
      end

      wrapper_name = wrapper_key || "ansible.legacy.setup"
      failed_modules_msg = "The following modules failed to execute: #{wrapper_name}."
      result = {} of String => JSON::Any
      result["ansible_facts"] = JSON::Any.new({} of String => JSON::Any)
      result["changed"] = JSON::Any.new(false)
      result["failed"] = JSON::Any.new(true)
      result["failed_modules"] = JSON::Any.new({wrapper_name => JSON::Any.new(module_result)})
      result["msg"] = JSON::Any.new(failed_modules_msg)
      # The action's own result keeps the failed module's warnings - real's
      # display lifts them onto the task result too - while the
      # controller-side [WARNING] line with its doclink rides the marker.
      result["warnings"] = module_result["warnings"] unless warnings.empty?
      unless discovery_warnings.empty?
        result["_ansible_discovery_warning"] = JSON.parse(discovery_warnings.to_json)
      end
      result.to_json
    end

    # The shared shape of a gather that died unexpectedly: log the
    # backtrace, report the fact module's own failure payload.
    private def gather_failure_result(ex : Exception) : String
      STDERR.puts ex.backtrace.join("\n")
      {
        "changed" => false,
        "failed"  => true,
        "msg"     => "Facts gathering failed: #{ex.message}",
      }.to_json
    end

    # The exact block ansible-playbook prints when the implicit setup
    # module dies with rc 127 on a missing interpreter (live-verified
    # output): the failed-task banner, the cause chain, the sub-event
    # box carrying the module's own message, and the fatal line with
    # ansible's failed_modules payload. The fatal line is returned
    # uncoloured as its last line - the executor applies the red tint
    # there, like every other fatal line, without touching the rest.
    #
    # module_stdout/module_stderr differ by transport AND by target
    # shell: over a real SSH round trip the interpreter error is the
    # remote shell's (dash says "/bin/sh: 1: ... not found", bash says
    # "/bin/sh: line 1: ... No such file or directory") and the
    # connection-closed notice lands in stderr, while on
    # ansible_connection=local the controller's own /bin/sh raises
    # "not found" on stderr and stdout is empty.
    #
    # The JSON's key order follows ansible's observed failed_modules
    # payload exactly, so it is written with JSON.build in that order
    # rather than left to a hash's iteration - the escaped \r\n inside
    # the shell strings is how ansible displays them inside the JSON.
    def interpreter_missing_report(host_name : String, interpreter : String, connection_addr : String, remote : Bool, dash_shell : Bool = false) : String
      module_stderr, module_stdout = Krikri::InterpreterNotFound.capture(interpreter, remote ? connection_addr : nil, dash_shell)
      not_found_msg = Krikri::InterpreterNotFound.message(interpreter)
      failed_modules_msg = "The following modules failed to execute: ansible.legacy.setup."
      sub_event_msg = "#{not_found_msg} #{Krikri::InterpreterNotFound.help_text}"

      # Ansible's fatal line prints the failed_modules payload with a
      # space after every ':' and ',' - JSON.build emits compact JSON,
      # so the payload is assembled by hand in ansible's observed key
      # order, with each value escaped by String#to_json (the \r\n
      # inside the shell strings stays escaped exactly as ansible
      # displays it).
      #
      # The inner setup result is a module result, so ansible's
      # UnifiedTaskResult always carries that kind's default keys too:
      # changed/deprecations at the front and warnings at the end, even
      # for a module that never ran (live-verified vs 2.21.6: the
      # deserialization failure still yields {"changed": false,
      # "deprecations": [], ... "rc": 127, "warnings": []}).
      fatal_json = %({"ansible_facts": {}, "changed": false, "failed_modules": {"ansible.legacy.setup": {"changed": false, "deprecations": [], "exception": "(traceback unavailable)", "failed": true, "module_stderr": #{module_stderr.to_json}, "module_stdout": #{module_stdout.to_json}, "msg": #{not_found_msg.to_json}, "rc": 127, "warnings": []}}, "msg": #{failed_modules_msg.to_json}})

      [
        "[ERROR]: Task failed: Action failed: #{failed_modules_msg}",
        "",
        "Task failed: Action failed.",
        "",
        "<<< caused by >>>",
        "",
        failed_modules_msg,
        "",
        "+--[ Sub-Event 1 of 1 ]---",
        "| ",
        "| #{sub_event_msg}",
        "| ",
        "+--[ End Sub-Event ]---",
        "",
        "fatal: [#{host_name}]: FAILED! => #{fatal_json}",
      ].join("\n")
    end

    # Runs *command* with *args* directly (no shell), capturing stdout only
    # (stderr discarded) - equivalent to `` `command 2>/dev/null` `` but without
    # forking an intermediate `/bin/sh -c`. Returns "" if the binary can't be
    # found or execution otherwise fails, matching the empty-output behavior a
    # missing command produces under the shell.
    def capture(command : String, args : Array(String) = [] of String) : String
      output = IO::Memory.new
      Process.run(command, args, output: output, error: Process::Redirect::Close)
      output.to_s.strip
    rescue
      ""
    end

    # Same as `capture`, but merges stderr into stdout - equivalent to
    # `` `command 2>&1` ``. Used for `python --version`, which some Python
    # builds print to stderr instead of stdout.
    def capture_merged(command : String, args : Array(String) = [] of String) : String
      output = IO::Memory.new
      Process.run(command, args, output: output, error: output)
      output.to_s.strip
    rescue
      ""
    end

    # `capture` with the exit status: {true, raw stdout} only when the
    # process ran and succeeded, {false, ""} otherwise.
    private def capture_with_status(command : String, args : Array(String) = [] of String) : {Bool, String}
      output = IO::Memory.new
      status = Process.run(command, args, output: output, error: Process::Redirect::Close) rescue nil
      {!status.nil? && status.success?, output.to_s}
    end

    private def capture_bytes_with_status(command : String, args : Array(String) = [] of String) : {Bool, Bytes}
      output = IO::Memory.new
      status = Process.run(command, args, output: output, error: Process::Redirect::Close) rescue nil
      {!status.nil? && status.success?, output.to_slice.dup}
    end

    {% if flag?(:darwin) %}
      private def darwin_fact_value(value : JSON::Any) : FactValue
        case raw = value.raw
        when String                  then raw
        when Int64                   then raw
        when Bool                    then raw
        when Hash(String, JSON::Any) then raw
        when Array(JSON::Any)
          strings = raw.compact_map(&.as_s?)
          strings.size == raw.size ? strings : [] of String
        else
          value.to_s
        end
      end

      private def gather_darwin_network_facts(facts)
        ifconfig = find_fact_binary("ifconfig")
        route = find_fact_binary("route")
        return unless ifconfig && route
        _, default_v4 = capture_with_status(route, ["-n", "get", "default"])
        _, default_v6 = capture_with_status(route, ["-n", "get", "-inet6", "default"])
        _, ifconfig_output = capture_with_status(ifconfig, ["-a"])
        PluginHelpers::DarwinFacts.network_facts(default_v4, default_v6, ifconfig_output).each do |key, value|
          facts["ansible_#{key}"] = darwin_fact_value(value)
        end
      end

      private def gather_darwin_hardware_facts(facts)
        sysctl = find_fact_binary("sysctl")
        return unless sysctl
        sysctl_ok, sysctl_output = capture_with_status(sysctl, ["hw", "machdep", "kern", "hw.model"])
        return unless sysctl_ok

        vm_stat_output : String? = nil
        if vm_stat = find_fact_binary("vm_stat")
          ok, output = capture_with_status(vm_stat, [] of String)
          vm_stat_output = output if ok
        end

        profile_output : String? = nil
        parsed = PluginHelpers::DarwinFacts.parse_sysctl(sysctl_output)
        unless parsed.has_key?("machdep.cpu.brand_string")
          ok, output = capture_with_status("/usr/sbin/system_profiler", ["SPHardwareDataType"])
          profile_output = output if ok
        end

        boot_ok, boot_raw = capture_bytes_with_status(sysctl, ["-b", "kern.boottime"])
        boot_seconds = boot_ok ? PluginHelpers::DarwinFacts.parse_boottime_bytes(boot_raw) : nil

        PluginHelpers::DarwinFacts.hardware_facts(
          sysctl_output, vm_stat_output, profile_output, boot_seconds, Time.utc.to_unix.to_f64
        ).each do |key, value|
          facts["ansible_#{key}"] = darwin_fact_value(value)
        end
      end
    {% end %}

    # The discovery candidate list is Krikri::INTERPRETER_FALLBACK
    # (plugin_helpers/interpreter_fallback.cr, ansible-core 2.21.6):
    # one `command -v` per candidate through the connection's /bin/sh,
    # first absolute path wins, /usr/bin/python3 when nothing does.
    # Runs ansible's discovery bootstrap on THIS machine (the plugin
    # executes on the target for a remote gather, so "this machine" is
    # the target there, exactly like real's `_low_level_execute_command`
    # through the connection). Returns {interpreter, found_any}:
    # found_any distinguishes ansible's two fallback shapes - "no
    # interpreters found" (warning, early return, no second warning)
    # from "unexpected bootstrap output" (which real treats as the
    # fallback with the ordinary discovered-interpreter warning).
    def discover_python_interpreter(fallback : Array(String)? = nil) : {String, Bool}
      fallback ||= Krikri::INTERPRETER_FALLBACK
      bootstrap = "echo FOUND; #{fallback.map { |python| "command -v '#{python}'" }.join("; ")}; echo ENDFOUND"
      parse_discovery_output(capture_merged("/bin/sh", ["-c", bootstrap]))
    end

    # The {result-warnings, display-warnings} pair for one discovery run:
    # the result copy is the bare message, the display copy carries the
    # doclink help text, and an `auto_silent` run warns in neither shape.
    def discovery_warning_messages(host_name : String, interpreter : String, found_any : Bool, silent : Bool,
                                   fallback : Array(String)? = nil) : {Array(String), Array(String)}
      return {[] of String, [] of String} if silent
      unless found_any
        message = "No python interpreters found for host '#{host_name}' (tried #{interpreter_fallback_repr(fallback)})."
        return {[message], [message]}
      end
      message = "Host '#{host_name}' is using the discovered Python interpreter at '#{interpreter}', but future installation of another Python interpreter could cause a different interpreter to be discovered."
      {[message], ["#{message} See https://docs.ansible.com/ansible-core/#{ANSIBLE_DOC_VERSION}/reference_appendices/interpreter_discovery.html for more information."]}
    end

    # The FOUND/ENDFOUND parsing half of discover_python_interpreter: only
    # absolute paths count (ansible's `if interp.startswith('/')`), the
    # first one wins, and output that does not match the bootstrap
    # wrapper at all falls back to /usr/bin/python3 the way real's
    # caught-ValueError path does.
    def parse_discovery_output(raw : String) : {String, Bool}
      if match = raw.match(/\AFOUND(.*)ENDFOUND/m)
        found = match[1].split('\n').map(&.strip).select(&.starts_with?("/"))
        return {found.first, true} unless found.empty?
        return {"/usr/bin/python3", false}
      end
      {"/usr/bin/python3", true}
    end

    # Python repr() of a fallback list, for ansible's "No python
    # interpreters found for host 'x' (tried [...])." warning text -
    # the list real warns with is the one discovery PROBED, the
    # configured one when ansible_interpreter_python_fallback
    # resolved, the baked default otherwise.
    def interpreter_fallback_repr(fallback : Array(String)? = nil) : String
      "[" + (fallback || Krikri::INTERPRETER_FALLBACK).map { |python| "'#{python}'" }.join(", ") + "]"
    end

    # Real resolves INTERPRETER_PYTHON_FALLBACK through config with the
    # task vars as its variable layer (interpreter_discovery.py), so the
    # `ansible_interpreter_python_fallback` var replaces the baked list
    # for both the probe and the warning's "tried [...]" enumeration.
    # The var is used raw - real's call passes no templar, so a
    # template-valued var is probed literally. Config's list type: a
    # JSON array is taken as-is, a string is comma-split with whitespace
    # stripped; any other shape leaves the baked list in place.
    def interpreter_fallback_from_vars(vars : Hash(String, JSON::Any)?) : Array(String)?
      raw = vars.try(&.["ansible_interpreter_python_fallback"]?) || return nil
      if list = raw.as_a?
        entries = list.map(&.as_s?)
        entries.all? ? entries.compact : nil
      elsif string = raw.as_s?
        string.split(',').map(&.strip)
      end
    end

    # Direct read(2) for /proc and /sys files - no fork for a plain
    # read. Contract: stripped content, or "" when the file is missing
    # or unreadable.
    def read_file_stripped(path : String) : String
      File.read(path).strip
    rescue
      ""
    end

    # Ansible's ServiceMgrFactCollector's filesystem-dependent
    # fallback chain lives here natively; its PID 1 comm handling (the
    # proc_1_map and the "init"/shell-suffix discard) is in
    # PluginHelpers::ServiceMgrFact, shared with this file's callers.

    # Directories searched beyond $PATH for service-manager binaries -
    # /sbin and /usr/sbin are routinely absent from a non-login shell's
    # PATH, and that is where systemctl/initctl live on some distros.
    FACT_BINARY_EXTRA_DIRS = ["/sbin", "/usr/sbin", "/bin", "/usr/bin"]

    # Ansible's own SMBIOS chassis-type table
    # behind ansible_form_factor.
    CHASSIS_TYPES = {
      1 => "Other", 2 => "Unknown", 3 => "Desktop", 4 => "Low Profile Desktop",
      5 => "Pizza Box", 6 => "Mini Tower", 7 => "Tower", 8 => "Portable",
      9 => "Laptop", 10 => "Notebook", 11 => "Hand Held", 12 => "Docking Station",
      13 => "All In One", 14 => "Sub Notebook", 15 => "Space-saving",
      16 => "Lunch Box", 17 => "Main Server Chassis", 18 => "Expansion Chassis",
      19 => "Sub Chassis", 20 => "Bus Expansion Chassis", 21 => "Peripheral Chassis",
      22 => "RAID Chassis", 23 => "Rack Mount Chassis", 24 => "Sealed-case PC",
      25 => "Multi-system", 26 => "CompactPCI", 27 => "AdvancedTCA", 28 => "Blade",
      29 => "Blade Enclosure", 30 => "Tablet", 31 => "Convertible",
      32 => "Detachable", 33 => "IoT Gateway", 34 => "Embedded PC",
      35 => "Mini PC", 36 => "Stick PC",
    }

    # Ansible's get_bin_path for the service_mgr collector's
    # systemctl/initctl lookups. Returns the first executable match, nil
    # when nothing is found.
    private def find_fact_binary(name : String) : String?
      paths = (ENV["PATH"]?.try(&.split(':')) || [] of String) + FACT_BINARY_EXTRA_DIRS
      paths.each do |dir|
        next if dir.empty?
        candidate = File.join(dir, name)
        return candidate if File::Info.executable?(candidate)
      end
      nil
    end

    # Ansible's LinuxHardware._find_mapper_device_name: a /dev/dm-N physical
    # volume is reported under the /dev/mapper name dmsetup resolves it to,
    # everything else keeps its own path.
    private def lvm_mapper_device_name(device : String) : String
      return device unless device.starts_with?("/dev/dm-")
      dmsetup = find_fact_binary("dmsetup")
      return device unless dmsetup
      resolved = capture(dmsetup, ["info", "-C", "--noheadings", "-o", "name", device]).strip
      resolved.empty? ? device : "/dev/mapper/#{resolved}"
    rescue
      # Any dmsetup failure keeps the raw device name.
      device
    end

    # The element union of the fact hash, aliased so the timed-family
    # scratch hash (a FactJob's private scratch) can be the same shape
    # without repeating the nine-member union inline.
    alias FactValue = String | Int64 | Bool | Hash(String, String) | Array(String) | Array(Hash(String, String)) | Hash(String, JSON::Any) | Hash(String, Int64 | String) | Array(Hash(String, Int64 | String))
    alias FactSet = Hash(String, FactValue)

    # What real's ssh session reports about itself, which this transport has
    # to present because a role reads it out of `ansible_env` (issue #2302).
    #
    # real runs the setup module as a command of the target's shell over
    # `ssh -tt`, so the environment the module inherits carries that shell
    # chain's `_` (see .module_underscore) and the pty sshd allocated as
    # SSH_TTY - present only when ssh asked for a tty, i.e. pipelining off.
    # This transport's own `_` names the plugin binary it exec'd and its
    # session has no pty at all, so both entries have to be reported from
    # what real's session would have carried. TERM needs no entry here: the
    # launch prefix already supplies the pty request's value (see
    # PluginManager.remote_term_forwarding).
    struct SshSession
      # The value real's module process carries in `_`, nil when no
      # interpreter could be resolved on the target.
      getter underscore : String?
      # The device this process holds as its terminal, nil when real's
      # session would have none (pipelining) or none could be manufactured.
      getter pty_name : String?

      def initialize(@underscore : String?, @pty_name : String?)
      end
    end

    # The two params that tell a facts module it ran in real's ssh session
    # (see SshSession): *pipelining* is the transport's own resolution, so a
    # pipelined dispatch claims no pty and leaves SSH_TTY alone. Both the
    # implicit gather and an explicit setup:/gather_facts: task mark their
    # payload with these.
    def add_ssh_session_markers(params : Hash(String, String), pipelining : Bool) : Nil
      params["_krikri_ssh_session"] = "1"
      params["_krikri_ssh_pty"] = pipelining ? "0" : "1"
    end

    # Ansible's LinuxNetwork.INTERFACE_TYPE map (network/linux.py): sysfs
    # /sys/class/net/<iface>/type numbers to the fact string, unknown
    # numbers reporting "unknown" - default_ipv4.type is sourced from the
    # same file the same way (issue #133).
    ANSIBLE_INTERFACE_TYPES = {
      "1"     => "ether",
      "32"    => "infiniband",
      "512"   => "ppp",
      "772"   => "loopback",
      "65534" => "tunnel",
    } of String => String

    # Raised for a positive gather_subset token Ansible rejects -
    # get_collector_names raises TypeError("Bad subset '%s' given to
    # Ansible. ...") and setup's fail_json surfaces it as a module
    # failure (`gather_subset=bogus` and even `gather_subset=` (empty
    # string) both fail; a NEGATED unknown token like `!bogus` is
    # silently ignored there).
    class BadSubsetError < Exception
    end

    # Every subset name ansible-core 2.21.6 accepts - the exact set its
    # own Bad-subset failure message enumerates. krikri implements only the network/
    # hardware/mounts families plus the min bundle; names that
    # Ansible resolves to collectors krikri has no implementation for
    # (virtual, dns, selinux, ...) are ACCEPTED but gather nothing extra,
    # because failing them would break every role that uses a valid
    # subset name this engine simply has no facts for.
    VALID_SUBSETS = %w[
      all_ipv4_addresses all_ipv6_addresses apparmor architecture caps
      chroot cmdline date_time default_ipv4 default_ipv6 devices
      distribution distribution_major_version distribution_release
      distribution_version dns effective_group_ids effective_user_id env
      facter fibre_channel_wwn fips hardware interfaces is_chroot iscsi
      kernel kernel_version loadavg local lsb machine machine_id mounts
      network nvme ohai os_family pkg_mgr platform processor
      processor_cores processor_count python python_version real_user_id
      selinux service_mgr ssh_host_key_dsa_public ssh_host_key_ecdsa_public
      ssh_host_key_ed25519_public ssh_host_key_rsa_public ssh_host_pub_keys
      ssh_pub_keys system system_capabilities system_capabilities_enforced
      systemd user user_dir user_gecos user_gid user_id user_shell user_uid
      virtual virtualization_role virtualization_tech_guest
      virtualization_tech_host virtualization_type
    ]

    # Which subset tokens map to which krikri gatherer family -
    # Ansible's aliases_map (each collector's _fact_ids): asking for a
    # single fact id like `all_ipv4_addresses` turns on that collector's
    # whole family, exactly as Ansible's fact_id -> collector map
    # does. The min-bundle subset names (distribution, python, user, ...)
    # are absent: they resolve to the min bundle itself, which
    # Ansible always gathers first anyway.
    FAMILY_SUBSETS = {
      "network"  => %w[network all_ipv4_addresses all_ipv6_addresses default_ipv4 default_ipv6 interfaces],
      "hardware" => %w[hardware devices dmi processor processor_cores processor_count nvme],
      "mounts"   => %w[mounts],
      # SshPubKeyFactCollector's own _fact_ids - znerol.ssh_kba round
      # 5466303's `hostvars[..]["ansible_ssh_host_key_*"]` reads resolved
      # undefined before this family existed at all.
      "ssh_pub_keys" => %w[ssh_pub_keys ssh_host_pub_keys ssh_host_key_dsa_public ssh_host_key_rsa_public ssh_host_key_ecdsa_public ssh_host_key_ed25519_public],
      # SystemdFactCollector's own name (its _fact_ids is empty). Real
      # gathers ansible_systemd for `all` and for an explicit
      # `gather_subset: systemd`, but NOT for the min bundle - it is absent
      # from setup.py's minimal_gather_subset, so a `gather_subset:
      # [network]` gather has no ansible_systemd in it while a min-only one
      # has none either (live-verified vs 2.21.6, issue #2379).
      "systemd" => %w[systemd],
      # Ansible gathers virtualization/dmi-adjacent singleton
      # collectors OUTSIDE the min bundle - `!all` (min only) on a real
      # host never reports ansible_virtualization_type/ansible_is_chroot/
      # ansible_loadavg/ansible_fibre_channel_wwn (live-verified against
      # the podman-diff setup case: real W2/W3 lack them, W5 all has
      # them), so each needs its own family here rather than living in
      # the min gatherers.
      "virtual"           => %w[virtual virtualization_role virtualization_type virtualization_tech_guest virtualization_tech_host],
      "is_chroot"         => %w[is_chroot],
      "loadavg"           => %w[loadavg],
      "fibre_channel_wwn" => %w[fibre_channel_wwn],
      "iscsi"             => %w[iscsi],
      "hostnqn"           => %w[hostnqn],
    }

    # SshPubKeyFactCollector's keydir search order.
    SSH_PUB_KEY_DIRS = %w[/etc/ssh /etc/openssh /etc]

    # The families "min" covers in this engine. Ansible's
    # minimal_gather_subset also includes 'local' (the ansible_local
    # fact_path collector), which this tracks as its own family entry so
    # `!local` can drop just the custom-facts scan without touching the
    # rest of min, and 'ssh_pub_keys', whose collector a narrower subset
    # never drops either - tcharl.ansible_nameserver's `gather_subset:
    # [network]` setup dumped real's ssh_host_key_* facts and this
    # engine's absent ones (issue #2379). Its FAMILY_SUBSETS aliases stay
    # wired to the same name, so an explicit `!ssh_pub_keys` still drops
    # it. "min" itself is the bookkeeping name for the always-on
    # gatherers in gather_facts.
    MIN_FAMILIES = %w[min local ssh_pub_keys]

    ALL_FAMILIES           = MIN_FAMILIES + FAMILY_SUBSETS.keys
    DEFAULT_GATHER_TIMEOUT = 10
    DEFAULT_FACT_PATH      = "/etc/ansible/facts.d"

    # setup's own argument-spec options (ansible.builtin.setup's four
    # documented params), in the order Ansible's UnsupportedError message
    # sorts them into "Supported parameters include:".
    SETUP_OPTIONS = %w[fact_path filter gather_subset gather_timeout]

    # Task args the gather_facts ACTION plugin consumes itself and never
    # forwards to the fact module it runs (gather_facts.py pops `parallel`
    # off the task args before building the module args). A direct setup:
    # task's own `parallel:` is NOT consumed - it reaches setup's argument
    # spec and fails there like any other unknown key.
    GATHER_FACTS_CONSUMED_PARAMS = %w[parallel]

    # The same, for this engine's implicit Gathering Facts call: the
    # executor hands the facts plugin the host's already-resolved
    # ansible_python_interpreter, which real folds into the module's
    # shebang rather than its argument spec.
    FACTS_CONSUMED_PARAMS = %w[ansible_python_interpreter]

    # Ansible's interpreter_discovery builds the help_text doclink from
    # the RUNNING ansible-core's major.minor (get_versioned_doclink), so
    # a 2.21.6 controller points at /ansible-core/2.21/. Derived from
    # the release krikri targets so it cannot drift again.
    ANSIBLE_DOC_VERSION = Krikri::ANSIBLE_TARGET_VERSION.split('.')[0, 2].join('.')

    # Ansible's get_collector_names,
    # narrowed to the families this engine implements: 'min' is prepended
    # unconditionally, "min"/"all" (and their negations) are special, a
    # positive unknown token FAILS (BadSubsetError, mirroring
    # Ansible's TypeError), a negated unknown token is ignored, and an
    # empty resolution widens to everything. Later tokens win. Returns
    # the set of families to gather.
    def resolve_enabled_families(tokens : Array(String)) : Set(String)
      # Real get_collector_names: `gather_subset = gather_subset or
      # ['all']` - an EMPTY list means all (Python falsy), matching the
      # argument-spec default.
      tokens = ["all"] if tokens.empty?
      all_families = Set.new(ALL_FAMILIES)
      min_only = Set.new(MIN_FAMILIES)

      additional = Set(String).new
      exclude = Set(String).new
      explicit = Set(String).new

      (["min"] + tokens).each do |token|
        case token
        when "min"
          additional += min_only
        when "all"
          additional += all_families
        when "!min"
          exclude += min_only
        when "!all"
          exclude += (all_families - min_only)
        else
          if token.starts_with?('!')
            name = token[1..]
            # Asking to exclude an unknown subset is ignored (real
            # behavior); known ones exclude their whole alias family.
            FAMILY_SUBSETS.each do |family, names|
              exclude << family if names.includes?(name)
            end
            exclude << "local" if name == "local"
          else
            unless VALID_SUBSETS.includes?(token)
              raise BadSubsetError.new("Bad subset '#{token}' given to Ansible. gather_subset options allowed: all, #{VALID_SUBSETS.join(", ")}")
            end
            FAMILY_SUBSETS.each do |family, names|
              if names.includes?(token)
                additional << family
                explicit << family
              end
            end
          end
        end
      end

      additional -= (exclude - explicit)
      additional
    end

    # Gather all system facts
    # `gather_subset:` - which families of facts to collect. Tokens are
    # Ansible's: all, min, hardware, network, mounts, the per-fact
    # aliases under FAMILY_SUBSETS, plus a leading "!" to subtract.
    # Later tokens win, unknown positive tokens fail (BadSubsetError),
    # and "min" is the floor exactly as in Ansible - which means
    # `!all` still yields the min set, while `!all,!min` (or a bare
    # `!min`) yields nothing but the gather_subset/module_setup meta
    # keys.
    #
    # Subsetting exists to skip the EXPENSIVE families: `!hardware` avoids
    # reading every block device, `!mounts` avoids statting every mount.
    def gather_facts(subset : Array(String) = [] of String, gather_timeout : Int64? = nil, fact_path : String? = DEFAULT_FACT_PATH, python_interpreter : String? = nil, ssh_session : SshSession? = nil, local_warnings : Array(String)? = nil) : FactSet
      families = resolve_enabled_families(subset)

      facts = FactSet.new

      # Every family below is an independent writer (none reads another's
      # keys), and most of the wall time is serial fork+exec of probe
      # binaries (lvs, vgs, python3, ip, ...). Each family therefore runs
      # in its own fiber into a private scratch hash while the others'
      # child processes are in flight, and the scratches merge into
      # *facts* afterwards in the original family order, so key order,
      # error precedence and the "(while gathering X)" wording are all
      # exactly what the sequential walk produced.
      jobs = [] of FactJob

      # The minimal set, always gathered unless "min" itself was excluded
      # (!min / !all,!min) - hostname, OS/distribution, the interpreter,
      # the user, the clock and the environment. This is what
      # Ansible's "min" subset covers.
      if families.includes?("min")
        jobs << FactJob.new("hostname", ->(f : FactSet) { gather_hostname(f) })
        jobs << FactJob.new("os_facts", ->(f : FactSet) { gather_os_facts(f) })
        jobs << FactJob.new("python_facts", ->(f : FactSet) { gather_python_facts(f, python_interpreter) })
        jobs << FactJob.new("user_facts", ->(f : FactSet) { gather_user_facts(f) })
        jobs << FactJob.new("date_time_facts", ->(f : FactSet) { gather_date_time_facts(f) })
        jobs << FactJob.new("environment_facts", ->(f : FactSet) { gather_environment_facts(f, ssh_session) })
        jobs << FactJob.new("cmdline_facts", ->(f : FactSet) { gather_cmdline_facts(f) })
        jobs << FactJob.new("dns_facts", ->(f : FactSet) { gather_dns_facts(f) })
        jobs << FactJob.new("system_capabilities_facts", ->(f : FactSet) { gather_system_capabilities_facts(f) })
      end

      # ansible_local - custom *.fact files under fact_path. Part of
      # Ansible's minimal subset ('local'); dropped only by !local or
      # !min.
      if families.includes?("local")
        # The collector's module.warn text rides the result's `warnings`
        # list in file order; nil means real's per-option configparser.Error
        # handler crashed the collector (TypeError on the next option's
        # assignment) and ansible_local is omitted entirely.
        warnings = local_warnings || ([] of String)
        jobs << FactJob.new(nil, ->(f : FactSet) {
          local = gather_local_facts(fact_path, warnings)
          f["ansible_local"] = local unless local.nil?
          nil
        })
      end

      # network is NOT timeout-guarded in Ansible either - its
      # collector takes no gather_timeout (only hardware/mounts do, via
      # the Ansible module's GATHER_TIMEOUT reads and
      # timeout decorator), so neither does this.
      jobs << FactJob.new("network", ->(f : FactSet) { gather_network_facts(f) }) if families.includes?("network")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_hardware_facts(f) }, timed_family: "hardware") if families.includes?("hardware")
      # mounts rides along with hardware: Ansible's LinuxHardware
      # collector gathers mount facts itself, so `gather_subset:
      # hardware,!mount` on a real host STILL reports ansible_mounts
      # (podman-diff setup case W3) - only dropping hardware (or min-only
      # gathers) drops the mounts.
      if PLATFORM_SYSTEM != "Darwin" && (families.includes?("mounts") || families.includes?("hardware"))
        jobs << FactJob.new(nil, ->(f : FactSet) { gather_mount_facts(f) }, timed_family: "mounts")
      end
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_virtualization_facts(f) }) if families.includes?("virtual")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_is_chroot_fact(f) }) if families.includes?("is_chroot")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_loadavg_facts(f) }) if families.includes?("loadavg")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_fibre_channel_wwn_facts(f) }) if families.includes?("fibre_channel_wwn")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_iscsi_fact(f) }) if families.includes?("iscsi")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_hostnqn_fact(f) }) if families.includes?("hostnqn")
      jobs << FactJob.new("ssh_pub_keys", ->(f : FactSet) { gather_ssh_pub_keys_facts(f) }) if families.includes?("ssh_pub_keys")
      jobs << FactJob.new(nil, ->(f : FactSet) { gather_systemd_facts(f) }) if families.includes?("systemd")

      jobs.each(&.start)
      jobs.each { |job| collect_fact_job(facts, job, gather_timeout) }

      facts
    end

    # One family's gather: runs *block* in a fiber into a private scratch
    # set, reporting completion (nil) or the exception through *done*.
    private class FactJob
      getter scratch = FactSet.new
      getter done = Channel(Exception?).new(1)
      getter section : String?
      getter timed_family : String?
      getter started_at = Time.instant

      def initialize(@section : String?, @block : Proc(FactSet, Nil), @timed_family : String? = nil)
      end

      def start : Nil
        @started_at = Time.instant
        spawn do
          begin
            @block.call(@scratch)
            @done.send(nil)
          rescue ex
            @done.send(ex)
          end
        end
      end

      def elapsed : Time::Span
        Time.instant - @started_at
      end
    end

    # Waits for *job* (bounded by gather_timeout for the families Ansible
    # guards, measured from when the family STARTED, as before) and merges
    # its scratch into *facts*.
    private def collect_fact_job(facts : FactSet, job : FactJob, gather_timeout : Int64?) : Nil
      error : Exception? = nil
      if family = job.timed_family
        budget = (gather_timeout || DEFAULT_GATHER_TIMEOUT).seconds
        remaining = budget - job.elapsed
        remaining = Time::Span.zero if remaining < Time::Span.zero
        timed_out = false
        select
        when result = job.done.receive
          error = result
        when timeout(remaining)
          timed_out = true
        end
        if timed_out
          STDERR.puts " [WARNING]: No #{family} facts were gathered due to timeout."
          return
        end
      else
        error = job.done.receive
      end

      if ex = error
        if section = job.section
          raise Exception.new("#{ex.message} (while gathering #{section})", ex)
        end
        raise ex
      end
      facts.merge!(job.scratch)
    end

    # Gather hostname facts
    def gather_hostname(facts)
      hostname = System.hostname
      nodename_parts = hostname.split('.', 2)
      facts["ansible_hostname"] = nodename_parts.first? || hostname
      facts["ansible_nodename"] = hostname

      # Ansible computes `ansible_fqdn` via Python's
      # `socket.getfqdn()`, which is NOT `hostname -f`: it forward-resolves
      # the hostname to an address, then REVERSE-resolves that address, and
      # returns the first of the reverse lookup's canonical name + aliases
      # that contains a dot, else that lookup's own canonical name
      # (CPython's `name = hostname` fallback on the all-dotless branch -
      # NOT the machine's current hostname, since a /etc/hosts line's
      # canonical name can differ from the machine name itself). The two
      # genuinely diverge when a role sets a short hostname AND colocates
      # it on the /etc/hosts loopback line (oasis_roles.hostname's own
      # pattern, found live): reverse-resolving
      # 127.0.0.1 there yields "localhost localhost.localdomain", and the
      # dotless "localhost" is skipped in favor of "localhost.localdomain",
      # so ansible-playbook reports ansible_fqdn as
      # "localhost.localdomain" - and keeps re-reporting changed on the
      # role's hostname:/blockinfile: tasks every run. `getent` reads
      # the same NSS sources Python's socket module does, without assuming
      # python3 exists on the managed node.
      #
      # The fallback when the resolver chain yields nothing usable is the
      # PLAIN hostname, never `hostname -f`: CPython's getfqdn() has no
      # forward-lookup step at all - on any gethostbyaddr error it returns
      # the queried name itself (live-verified: getfqdn() of an
      # unresolvable name echoes it back). `hostname -f` diverges exactly
      # on a host whose DNS forward-resolves the short name but has no PTR
      # for it: it reports the DNS canonical ("testhost.example.net")
      # where ansible reports "testhost", which flipped Oefenweb.hostname's
      # `when: ansible_facts['fqdn'] != hostname_hostname` (inventory alias,
      # dotless) to true here while ansible skipped the task - and the
      # role's `{{ hostname_hostname.split('.', 1)[1] }}` then died in arg
      # finalization (issue #382, round round29884321). The hostname plugin
      # returns its own facts through the same lookup + plain-name fallback
      # so the two always agree.
      fqdn = PluginHelpers::Getfqdn.lookup(hostname)
      fqdn = hostname if fqdn.empty?
      facts["ansible_fqdn"] = fqdn unless fqdn.empty?

      # Ansible's own domain computation - Python's
      # `'.'.join(fqdn.split('.')[1:])` - ALWAYS sets a value, defaulting
      # to the empty string when the fqdn has no dot at all (exactly the
      # dotless-fallback case just above); it never leaves ansible_domain
      # completely undefined. The prior `if fqdn.includes?(".")` guard
      # here skipped setting it AT ALL in that case, so a role directly
      # referencing `{{ ansible_domain }}` (imntreal.smallstep_ca's own
      # `Initialize CA` task, one line past the ansible_fqdn fix above)
      # still failed "'ansible_domain' is undefined" instead of getting
      # Ansible's own empty-string default.
      domain = fqdn.split('.', 2)[1]? || ""
      facts["ansible_domain"] = domain
    end

    # socket.getfqdn()'s final-step parse lives in
    # PluginHelpers::Getfqdn now, shared with the hostname plugin, which
    # must produce the same ansible_fqdn at its own returned-facts layer
    # (issue #585: the two disagreed and the role's warm run diverged).
    def fqdn_from_getent_hosts(output : String) : String
      PluginHelpers::Getfqdn.from_getent_hosts(output)
    end

    # Ansible's LSBFactCollector asks the `lsb_release -a` BINARY first and
    # only falls back to parsing /etc/lsb-release when the binary is absent
    # or exits non-zero (module_utils/facts/system/lsb.py). krikri parsed the
    # file alone, so every host that ships lsb_release without the file -
    # Debian and LMDE with the lsb-release package - reported ansible_lsb as
    # an empty dict where ansible-playbook reports id/description/release/
    # codename (issue #2551; roles gate on `ansible_lsb.codename`).
    # The `-a` output is `Key: value` lines; LSB Version sets `release` too
    # and is overwritten by the later Release: line, exactly like Ansible's
    # elif chain, and every value has Ansible's quote/backslash set stripped.
    def parse_lsb_release_binary(output : String) : Hash(String, String)
      lsb_facts = {} of String => String
      output.each_line do |line|
        next unless line.includes?(':')
        value = line.split(':', 2)[1].strip
        if line.includes?("LSB Version:")
          lsb_facts["release"] = value
        elsif line.includes?("Distributor ID:")
          lsb_facts["id"] = value
        elsif line.includes?("Description:")
          lsb_facts["description"] = value
        elsif line.includes?("Release:")
          lsb_facts["release"] = value
        elsif line.includes?("Codename:")
          lsb_facts["codename"] = value
        end
      end
      # LSBFactCollector::STRIP_QUOTES = r'\'\"\\'
      strip_set = "'\"\\"
      lsb_facts.each { |key, value| lsb_facts[key] = value.strip(strip_set) }
      lsb_facts
    end

    # The binary's facts when it is installed and succeeds, else the
    # /etc/lsb-release parse - Ansible's own order, including the
    # major_release every source then derives.
    private def lsb_release_facts : Hash(String, String)
      lsb_facts = {} of String => String
      if path = find_fact_binary("lsb_release")
        output = IO::Memory.new
        status = Process.run(path, ["-a"], output: output, error: Process::Redirect::Close)
        lsb_facts = parse_lsb_release_binary(output.to_s) if status.success?
      end
      lsb_facts = parse_lsb_release(File.read("/etc/lsb-release")) if lsb_facts.empty? && File.exists?("/etc/lsb-release")
      if release = lsb_facts["release"]?
        lsb_facts["major_release"] = release.partition('.').first
      end
      lsb_facts
    end

    # Parse an /etc/lsb-release payload into the ansible_lsb dict as a pure
    # function so it's testable without the real file (extracted from
    # #gather_os_facts, same shape as #parse_container_env).
    def parse_lsb_release(content : String) : Hash(String, String)
      lsb_info = {} of String => String
      content.each_line do |line|
        key, sep, value = line.partition('=')
        next if sep.empty?
        lsb_info[key.strip] = value.strip.strip('"')
      end
      lsb_facts = {} of String => String
      lsb_facts["id"] = lsb_info["DISTRIB_ID"] if lsb_info["DISTRIB_ID"]?
      lsb_facts["description"] = lsb_info["DISTRIB_DESCRIPTION"] if lsb_info["DISTRIB_DESCRIPTION"]?
      lsb_facts["release"] = lsb_info["DISTRIB_RELEASE"] if lsb_info["DISTRIB_RELEASE"]?
      lsb_facts["codename"] = lsb_info["DISTRIB_CODENAME"] if lsb_info["DISTRIB_CODENAME"]?
      if release = lsb_facts["release"]?
        # Ansible's LSBFactCollector derives major_release from release
        # whenever the lsb dict has a release at all (lsb.py:
        # `lsb_facts['major_release'] = lsb_facts['release'].split('.')[0]`),
        # so a dotless release string passes through verbatim - live check
        # `ansible localhost -m setup -a filter=ansible_lsb` on LMDE 7
        # reports release "7" alongside major_release "7". Without the key a
        # role's `when: ansible_lsb.major_release|int >= 16` raised
        # "'ansible_lsb.major_release' is undefined" where Ansible's
        # when: passed cleanly (round900297 avnes.plank).
        lsb_facts["major_release"] = release.partition('.').first
      end
      lsb_facts
    end

    # The system name Ansible's PlatformFactCollector reports as
    # `ansible_system`. The release pipeline builds the plugins natively on
    # each target, so the compile-time target is the running system.
    PLATFORM_SYSTEM = {% if flag?(:darwin) %} "Darwin" {% else %} "Linux" {% end %}

    # Ansible's DistributionFactCollector starts from platform.system() and
    # hands off to the matching per-platform collector. Darwin's renames the
    # distribution to MacOSX and reads `sw_vers -productVersion` for its
    # version; it does NOT override the baseline distribution_release, which
    # stays platform.release() (the Darwin kernel release).
    def darwin_distribution_facts(product_version : String, kernel_release : String) : Hash(String, String)
      darwin_facts = {
        "ansible_distribution"         => "MacOSX",
        "ansible_os_family"            => "Darwin",
        "ansible_distribution_release" => kernel_release,
      }
      version = product_version.strip
      unless version.empty?
        darwin_facts["ansible_distribution_version"] = version
        darwin_facts["ansible_distribution_major_version"] = version.split('.').first
      end
      darwin_facts
    end

    private def uname_values : {String, String, String, String}
      utsname = uninitialized LibC::Utsname
      return {"", "", "", ""} unless LibC.uname(pointerof(utsname)) == 0
      {
        String.new(utsname.sysname.to_unsafe).strip,
        String.new(utsname.release.to_unsafe).strip,
        String.new(utsname.version.to_unsafe).strip,
        String.new(utsname.machine.to_unsafe).strip,
      }
    end

    # Gather OS facts
    # The canary directories Ansible's service_mgr and systemd
    # collectors treat as "systemd is running here" (sd_booted's
    # /run/systemd/system plus the two chrooted variants).
    SYSTEMD_CANARY_DIRS = ["/run/systemd/system/", "/dev/.run/systemd/", "/dev/.systemd/"]

    def gather_os_facts(facts)
      _, kernel_release, kernel_version, machine = uname_values

      if PLATFORM_SYSTEM == "Darwin"
        darwin_distribution_facts(capture("/usr/bin/sw_vers", ["-productVersion"]), kernel_release).each do |key, value|
          facts[key] = value
        end
      end

      # Ansible never runs its Linux distribution-file walk on Darwin, even
      # when a stray /etc/os-release exists (Homebrew Linux containers and
      # chroots can carry one): the platform's own collector wins.
      os_info = PLATFORM_SYSTEM == "Darwin" ? nil : parse_os_release

      if os_info
        if id = os_info["ID"]?
          distribution = case id
                         when "ubuntu"    then "Ubuntu"
                         when "debian"    then "Debian"
                         when /centos/    then "CentOS"
                         when /rhel/      then "RedHat"
                         when "fedora"    then "Fedora"
                         when "rocky"     then "Rocky"
                         when "almalinux" then "AlmaLinux"
                         else                  id.capitalize
                         end
          facts["ansible_distribution"] = distribution

          # OS family. A DERIVATIVE distro (Linux Mint, Pop!_OS, Amazon
          # Linux, ...) is not in the list above, and falling through to
          # "Linux" is wrong: Ansible reports the family of the distro
          # it derives from, which /etc/os-release states in ID_LIKE.
          # Verified on LMDE 7 (ID=linuxmint, ID_LIKE=debian): Ansible
          # says Debian, this said "Linux" - so every
          # `when: ansible_os_family == "Debian"` gate in every role
          # silently skipped, and an OS-keyed `vars-{{ ansible_os_family
          # }}.yml` looked for a file that does not exist. The benchmark
          # hosts have always been plain Ubuntu/Rocky, which is why no round
          # ever caught this.
          os_family = Krikri::PluginHelpers::DistributionFacts.family_for(distribution)
          if os_family.nil?
            os_info["ID_LIKE"]?.try do |id_like|
              id_like.split(/\s+/).each do |like|
                os_family ||= Krikri::PluginHelpers::DistributionFacts.family_for(like.capitalize)
              end
            end
          end
          facts["ansible_os_family"] = os_family || distribution
        end

        if version = os_info["VERSION_ID"]?
          facts["ansible_distribution_version"] = version
          version_parts = version.split(".")
          facts["ansible_distribution_major_version"] = version_parts.first
          # No ansible_distribution_minor_version here: real only ever sets
          # it from the Debian /etc/debian_version grep or Amazon's
          # os-release split (module_utils/facts/system/distribution.py), so
          # on Rocky - and on every other distro without one of those parse
          # branches - the key is simply absent. Splitting VERSION_ID
          # instead printed an extra line in buluma.debug's
          # `debug: var: vars` transcript (issue #2290).
        end

        # Ansible's DistributionFactCollector always sets this fact,
        # falling back to "" when the OS has no release codename at all
        # (RHEL-family /etc/os-release ships no VERSION_CODENAME, unlike
        # Ubuntu/Debian) - never leaves it genuinely undefined, so a
        # templated reference renders an empty path segment rather
        # than raising "'ansible_distribution_release' is undefined".
        #
        # Without VERSION_CODENAME, Ansible still reports the "(Blue Onyx)"
        # tail of VERSION= (Rocky 9 -> "Blue Onyx"); an explicitly empty
        # VERSION_CODENAME stays empty.
        facts["ansible_distribution_release"] = os_info["VERSION_CODENAME"]? ||
                                                os_info["UBUNTU_CODENAME"]? ||
                                                ((v = os_info["VERSION"]?) && Krikri::PluginHelpers::DistributionFacts.codename_from_version(v)) ||
                                                ""

        # Ansible computes the generic distro/version/release facts
        # first and then lets the matching distribution-FILE parser override
        # them - the order matters, since several of those branches set a
        # release/version of their own that must win over the os-release
        # values just written above. Only the Debian-family parser is ported
        # (see PluginHelpers::DistributionFacts): it is where every
        # derivative display name lives, and the RedHat/SUSE names this
        # engine already emits from ID were verified to match Ansible
        # as-is.
        if raw = os_release_content
          if overrides = Krikri::PluginHelpers::DistributionFacts.refine_debian(raw)
            overrides.each { |key, value| facts[key] = value }
            if refined = overrides["ansible_distribution"]?
              facts["ansible_os_family"] = Krikri::PluginHelpers::DistributionFacts.family_for(refined) || facts["ansible_os_family"]
            end
          end
        end

        # Ansible's distribution-FILE facts (see
        # DistributionFacts.distribution_file_facts for the ported walk). Found
        # missing via cloudalchemy.process_exporter (round 195): its
        # with_first_found vars list keys off
        # `{{ ansible_distribution_file_variety | lower }}.yml` → redhat.yml on
        # Rocky; with the keys never set here the template raised
        # "'ansible_distribution_file_variety' is undefined" and the task
        # failed where Ansible rc=0'd. The parse's own distribution
        # override is the real-Ansible quirk where ansible_distribution on
        # Rocky comes from /etc/redhat-release's first token ("Rocky"), not
        # the os-release ID - os_family re-derivation follows it, falling back
        # to ID_LIKE for names family_for doesn't know (e.g. "Rocky Linux"
        # from an NA-entry parse) exactly like Ansible's own order.
        if file_facts = Krikri::PluginHelpers::DistributionFacts.distribution_file_facts(os_info["ID"]? || "")
          # The collector's internal bare spellings are namespaced before they
          # reach ansible_facts - see DistributionFacts.namespaced_file_facts
          # (issue #2020).
          namespaced = Krikri::PluginHelpers::DistributionFacts.namespaced_file_facts(file_facts)
          namespaced.each { |key, value| facts[key] = value }
          if (refined = namespaced["ansible_distribution"]?.try(&.as?(String)))
            facts["ansible_distribution"] = refined
            new_family = Krikri::PluginHelpers::DistributionFacts.family_for(refined)
            if new_family.nil?
              os_info["ID_LIKE"]?.try do |id_like|
                id_like.split(/\s+/).each do |like|
                  new_family ||= Krikri::PluginHelpers::DistributionFacts.family_for(like.capitalize)
                end
              end
            end
            facts["ansible_os_family"] = new_family if new_family
          end
        end
      end

      # ansible_lsb - Ansible's LSBFactCollector (via `lsb_release`, or a
      # parse of /etc/lsb-release when the command is absent). Only Ubuntu
      # ships /etc/lsb-release by default among the distros this project
      # targets - entirely unimplemented before, so `ansible_facts['lsb']`
      # was always undefined and any dotted access on it (`.codename`, etc.)
      # rendered as an empty string rather than raising. Found benchmarking
      # buluma.fish's own Ubuntu apt-repo task (`{{ ansible_facts['lsb'].
      # codename | lower }}` in the PPA's `deb` line): the empty codename
      # left a malformed sources.list entry ("Malformed entry ... (Component)"),
      # crashing `apt-get update` outright on a role Ansible installs
      # cleanly.
      # Ansible's LSBFactCollector unconditionally sets
      # `facts_dict['lsb'] = lsb_facts` at the end of `collect()`
      # (facts/system/lsb.py) even when lsb_facts stayed `{}` (no
      # `lsb_release` binary AND no /etc/lsb-release) - `ansible_facts
      # ['lsb']` is always a defined (possibly empty) dict, never an
      # absent key, so `ansible_facts['lsb'] is defined` is always
      # True - the second clause of a `when:` like `... and
      # ansible_facts['lsb']['id'] == "Raspbian"` then fails on Debian
      # ('dict' object has no attribute 'id') exactly as real does.
      facts["ansible_lsb"] = lsb_release_facts

      facts["ansible_pkg_mgr"] = detect_pkg_mgr(facts["ansible_os_family"]?.as?(String))

      facts["ansible_system"] = PLATFORM_SYSTEM

      # ansible_machine_id - Ansible reads /etc/machine-id (falling back to
      # /var/lib/dbus/machine-id) and strips the trailing newline. Roles gate
      # re-gather guards on its presence (linux-system-roles/journald's `when:
      # __journald_required_facts | difference(ansible_facts.keys() | list) |
      # length > 0`, where machine_id is one of the required facts) - omitting
      # it entirely made that guard never see all required facts as already
      # gathered, so the guarded setup: task ran on every play instead of being
      # skipped.
      machine_id = ["/etc/machine-id", "/var/lib/dbus/machine-id"].compact_map do |path|
        File.exists?(path) ? File.read(path).strip : nil
      end.find { |contents| !contents.empty? }
      facts["ansible_machine_id"] = machine_id if machine_id

      # service_mgr - which init system manages services. Mirrors
      # Ansible's ServiceMgrFactCollector chain, in its own order:
      # PID 1's comm first ("init" and anything ending in "sh" - a
      # container's shell - is untrusted and falls through to the
      # Linux fallbacks, per Ansible's own comment), then its
      # proc_1_map for custom inits, then systemctl presence + the
      # sd_booted canaries, upstart's initctl+/etc/init, /sbin/openrc,
      # the OFFLINE systemd check (systemctl present + /sbin/init
      # symlinked to systemd - what makes a container with the systemd
      # package installed but not running report "systemd", which the
      # service action plugin then dispatches to the systemd module),
      # /etc/init.d for sysvinit, /etc/dinit.d for dinit, and finally
      # the generic "service" fallback.
      #
      # Ansible's collector checks the distribution BEFORE any init probe,
      # and every macOS release since 10.4 reports launchd. Without this,
      # Darwin (no /proc, no systemctl, no /etc/init.d) fell through to the
      # generic "service" answer.
      service_mgr = PLATFORM_SYSTEM == "Darwin" ? "launchd" : ""
      if service_mgr.empty?
        proc_1 = begin
          File.read("/proc/1/comm").strip
        rescue
          ""
        end
        service_mgr = PluginHelpers::ServiceMgrFact.from_proc1(proc_1) || ""
      end
      if service_mgr.empty?
        systemctl = find_fact_binary("systemctl")
        if systemctl
          SYSTEMD_CANARY_DIRS.each do |canary|
            if File.exists?(canary)
              service_mgr = "systemd"
              break
            end
          end
        end
        if service_mgr.empty? && find_fact_binary("initctl") && Dir.exists?("/etc/init")
          service_mgr = "upstart"
        elsif service_mgr.empty? && File.exists?("/sbin/openrc")
          service_mgr = "openrc"
        elsif service_mgr.empty? && systemctl && File.symlink?("/sbin/init") &&
              File.basename(File.readlink("/sbin/init")) == "systemd"
          service_mgr = "systemd"
        elsif service_mgr.empty? && Dir.exists?("/etc/init.d")
          service_mgr = "sysvinit"
        elsif service_mgr.empty? && Dir.exists?("/etc/dinit.d")
          service_mgr = "dinit"
        end
        service_mgr = "service" if service_mgr.empty?
      end
      facts["ansible_service_mgr"] = service_mgr

      # apparmor.status - Ansible's own ApparmorFactCollector just
      # checks for /sys/kernel/security/apparmor's existence (not whether any
      # profile is actually enforcing) - "enabled" if present, "disabled"
      # otherwise, matched exactly (the Ansible module
      # apparmor.py). Entirely missing before: found via robertdebock.vault's
      # own `when: ansible_apparmor.status == "enabled"` guard on its
      # `aa-enforce` hardening task, which Ansible ran (real host has
      # AppArmor active) and this engine always silently skipped instead,
      # since the undefined fact made the `when:` false regardless of the
      # host's real AppArmor state.
      apparmor_facts = {} of String => String
      apparmor_facts["status"] = Dir.exists?("/sys/kernel/security/apparmor") ? "enabled" : "disabled"
      facts["ansible_apparmor"] = apparmor_facts

      # ansible_fips - Ansible ALWAYS populates this, as a genuine
      # boolean: true only when /proc/sys/crypto/fips_enabled reads
      # exactly "1", false otherwise (file missing, unreadable, any
      # other content). A JSON bool, not the "False"-string shape
      # some other facts use here: a string "False" is truthy under
      # Jinja2 semantics and ternary would then pick the FIPS branch
      # on every host.
      facts["ansible_fips"] = read_file_stripped("/proc/sys/crypto/fips_enabled") == "1"

      # ansible_selinux.status - Ansible's SelinuxFactCollector
      # decides this by loading
      # libselinux.so.1 via ctypes and calling is_selinux_enabled():
      # library absent -> 'Missing selinux Python library'; library
      # present but not active in the kernel -> 'disabled'; present and
      # active -> 'enabled' (+ mode/config_mode/type/policyvers). The
      # gate is the libselinux shared library, NOT the `getenforce`
      # binary: Ubuntu's libselinux1 is a base dependency even on
      # hosts that never use SELinux, so library-absent -> 'Missing
      # selinux Python library' only where Ansible agrees. Kernel-side
      # enablement is probed via the selinuxfs mount (what
      # is_selinux_enabled() itself effectively checks); getenforce for
      # the runtime mode and the /etc/selinux/config parsing are
      # shelled out via #capture.
      selinux_facts = {} of String => String | Int64
      lib_present = selinux_lib_present?
      fs_path = selinux_fs_path
      if lib_present && Dir.exists?(fs_path)
        runtime_mode = capture("getenforce").downcase
        if runtime_mode == "disabled"
          selinux_facts["status"] = "disabled"
        else
          selinux_facts["status"] = "enabled"
          selinux_facts["mode"] = runtime_mode
          selinux_facts["policyvers"] = selinux_policyvers(fs_path)
          config_mode = "unknown"
          config_type = "unknown"
          config_path = selinux_config_path
          if File.exists?(config_path)
            File.read(config_path).each_line do |line|
              stripped = line.strip
              next if stripped.empty? || stripped.starts_with?("#")
              if stripped.starts_with?("SELINUX=")
                config_mode = stripped.split("=", 2)[1].strip
              elsif stripped.starts_with?("SELINUXTYPE=")
                config_type = stripped.split("=", 2)[1].strip
              end
            end
          end
          selinux_facts["config_mode"] = config_mode
          selinux_facts["type"] = config_type
        end
      elsif lib_present
        selinux_facts["status"] = "disabled"
      else
        selinux_facts["status"] = "Missing selinux Python library"
      end
      facts["ansible_selinux"] = selinux_facts
      # A real bool in ansible (the selinux module's import test), so a
      # `debug`-style dump prints `true`, not "True" (issue #2290).
      facts["ansible_selinux_python_present"] = lib_present

      facts["ansible_kernel"] = kernel_release unless kernel_release.empty?
      # platform.version() - uname -v's build string ("#1 SMP PREEMPT_DYNAMIC
      # Debian ..."), NOT the release. Reporting the release here made
      # `ansible_kernel_version` a duplicate of ansible_kernel where real's is
      # the builder's string (buluma.debug, issue #2290).
      facts["ansible_kernel_version"] = kernel_version unless kernel_version.empty?

      arch = machine
      facts["ansible_machine"] = arch unless arch.empty?

      # ansible_userspace_bits ("64" / "32") - Ansible derives this from
      # getconf LONG_BIT (found via gantsign.ansible-role-golang's
      # vars/architecture/{{ ansible_facts.architecture }}-{{ userspace_bits }}.yml
      # include chain, which Ansible resolves and krikri-playbook didn't).
      long_bits = capture("getconf", ["LONG_BIT"])
      long_bits = "64" if long_bits.empty? && arch =~ /64/
      long_bits = "32" if long_bits.empty? && !arch.empty?
      facts["ansible_userspace_bits"] = long_bits unless long_bits.empty?

      # PlatformFactCollector never asks dpkg/rpm for the distro's arch name
      # ("amd64"): it reports uname's machine for `architecture` and, only on
      # x86_64 and Solaris-i86 kernels, x86_64 or i386 for
      # `userspace_architecture` from the interpreter's own word size. Every
      # other machine leaves `userspace_architecture` UNDEFINED, so it is not
      # synthesized from a package-manager probe. dtoch56.test printed dpkg's
      # "amd64" where Ansible printed "x86_64" (issue #1196).
      facts["ansible_architecture"] = arch unless arch.empty?
      if arch == "x86_64"
        facts["ansible_userspace_architecture"] = "x86_64" if long_bits == "64"
        facts["ansible_userspace_architecture"] = "i386" if long_bits == "32"
      elsif arch.matches?(/^i[3456]86$/) || arch == "i86pc"
        facts["ansible_architecture"] = "i386"
        facts["ansible_userspace_architecture"] = "x86_64" if long_bits == "64"
        facts["ansible_userspace_architecture"] = "i386" if long_bits == "32"
      end
    end

    # Same spec seams as plugins/selinux.cr: a sandbox without selinuxfs or
    # /etc/selinux/config can otherwise never reach the enabled branch.
    private def selinux_fs_path : String
      ENV["KRIKRI_SELINUX_FS_PATH"]? || "/sys/fs/selinux"
    end

    private def selinux_config_path : String
      ENV["KRIKRI_SELINUX_CONFIG_PATH"]? || "/etc/selinux/config"
    end

    # Ansible's SelinuxFactCollector stores libselinux's
    # security_policyvers() return value, the integer the kernel exposes in
    # selinuxfs's policyvers file; its "unknown" fallback is only for the
    # OSError/AttributeError path, so an enabled host with a readable file
    # reports the number, not a placeholder string.
    private def selinux_policyvers(fs_path : String) : Int64 | String
      path = File.join(fs_path, "policyvers")
      return "unknown" unless File.exists?(path)
      File.read(path).strip.to_i64? || "unknown"
    rescue
      "unknown"
    end

    # Whether libselinux.so.1 - the shared library Ansible's
    # SelinuxFactCollector loads via ctypes - is present on this host.
    # ldconfig's cache is the same lookup the dynamic loader performs for
    # CDLL; the multiarch globs cover minimal targets where the ldconfig
    # binary itself is missing (capture returns "" for a missing command).
    private def selinux_lib_present? : Bool
      return true if capture("ldconfig", ["-p"]).includes?("libselinux.so.1")
      Dir.glob([
        "/usr/lib/*/libselinux.so.1",
        "/lib/*/libselinux.so.1",
        "/usr/lib64/libselinux.so.1",
        "/lib64/libselinux.so.1",
      ]).present?
    end

    # ansible_pkg_mgr / ansible_facts.pkg_mgr - which package manager
    # Ansible's own pkg_mgr.py fact module reports. The collector logic
    # lives once in PluginHelpers::PkgMgrFact, shared with the package:
    # action dispatch and the dnf/yum action's on-demand fact fetch so
    # the fact and every consumer of it can never disagree.
    def detect_pkg_mgr(os_family : String? = nil) : String
      PluginHelpers::PkgMgrFact.detect_host(os_family)
    end

    # Ansible's LinuxVirtual result: the type/role pair plus both tech sets,
    # built from the same signals in the same order as ansible-core 2.21.6's
    # module_utils/facts/virtual/linux.py (issue #2435).
    class VirtualizationFacts
      getter type = "NA"
      getter role = "NA"
      getter guest_tech = Set(String).new
      getter host_tech = Set(String).new
      getter? found = false

      # The first signal that names a type wins, exactly like real's
      # `if not found_virt` guards; every signal still adds its tech.
      def claim(kind : String, role_name : String) : Nil
        return if @found
        @type = kind
        @role = role_name
        @found = true
      end

      def assume_role(role_name : String) : Nil
        @role = role_name unless @found
      end

      # Real's openvz block rewrites the type even when another signal
      # already claimed it, while leaving the first role in place.
      def override_type(kind : String) : Nil
        @type = kind
      end

      # Sets the role only when nothing claimed it yet, then marks found
      # (real's blocks that always end with `found_virt = True`).
      def finish_claim(role_name : String) : Nil
        @role = role_name unless @found
        @found = true
      end
    end

    def detect_virtualization : String
      detect_virtualization_facts.type
    end

    def detect_virtualization_facts : VirtualizationFacts
      facts = VirtualizationFacts.new
      virtual_cgroup_signals(facts)
      virtual_environ_signals(facts)
      virtual_openvz(facts)
      systemd_container = virtual_systemd_container(facts)
      virtual_docker_markers(facts)
      facts.guest_tech << "container" if facts.guest_tech.intersects?(CONTAINER_TECH) || !systemd_container.nil?
      virtual_xen(facts)
      facts.assume_role("guest")
      virtual_dmi_signals(facts)
      facts.assume_role("NA")
      virtual_vserver(facts)
      virtual_cpuinfo_signals(facts)
      virtual_module_signals(facts)
      virtual_dmidecode_signals(facts)
      virtual_dev_kvm(facts)
      facts
    end

    # The container tags real's `guest_tech` intersection treats as "also a
    # container".
    CONTAINER_TECH = Set{"docker", "lxc", "podman", "openvz", "containerd"}

    private def virtual_cgroup_signals(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/1/cgroup")
      virtual_lines("/proc/1/cgroup") do |line|
        if line.matches?(%r{/docker(/|-[0-9a-f]+\.scope)})
          facts.guest_tech << "docker"
          facts.claim("docker", "guest")
        end
        if line.matches?(%r{/lxc/}) || line.includes?("/machine.slice/machine-lxc")
          facts.guest_tech << "lxc"
          facts.claim("lxc", "guest")
        end
        if line.includes?("/system.slice/containerd.service")
          facts.guest_tech << "containerd"
          facts.claim("containerd", "guest")
        end
      end
    end

    private def virtual_environ_signals(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/1/environ")
      content = begin
        File.read("/proc/1/environ")
      rescue
        return
      end
      content.split('\0').each do |line|
        if line.includes?("container=lxc")
          facts.guest_tech << "lxc"
          facts.claim("lxc", "guest")
        end
        if line.includes?("container=podman")
          facts.guest_tech << "podman"
          facts.claim("podman", "guest")
        end
        if line.matches?(/\Acontainer=./)
          facts.guest_tech << "container"
          facts.claim("container", "guest")
        end
      end
    end

    private def virtual_openvz(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/vz") && !File.exists?("/proc/lve")
      facts.override_type("openvz")
      if File.exists?("/proc/bc")
        facts.host_tech << "openvz"
        facts.finish_claim("host")
      else
        facts.guest_tech << "openvz"
        facts.finish_claim("guest")
      end
    end

    private def virtual_systemd_container(facts : VirtualizationFacts) : String?
      container = read_trimmed("/run/systemd/container")
      return nil unless container
      facts.guest_tech << container
      facts.claim(container, "guest")
      container
    end

    private def virtual_docker_markers(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/.dockerenv") || File.exists?("/.dockerinit")
      facts.guest_tech << "docker"
      facts.claim("docker", "guest")
    end

    private def virtual_xen(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/xen")
      is_xen_host = File.exists?("/proc/xen/capabilities") &&
                    (virtual_file_content("/proc/xen/capabilities").includes?("control_d"))
      if is_xen_host
        facts.host_tech << "xen"
        facts.claim("xen", "host")
      else
        facts.claim("xen", "guest")
      end
    end

    # Real's DMI table: the chassis/product strings a hypervisor exposes.
    private def virtual_dmi_signals(facts : VirtualizationFacts) : Nil
      product_name = read_file_stripped("/sys/devices/virtual/dmi/id/product_name")
      sys_vendor = read_file_stripped("/sys/devices/virtual/dmi/id/sys_vendor")
      product_family = read_file_stripped("/sys/devices/virtual/dmi/id/product_family")
      bios_vendor = read_file_stripped("/sys/devices/virtual/dmi/id/bios_vendor")
      virtual_dmi_product(facts, product_name, sys_vendor, product_family)
      virtual_dmi_bios(facts, bios_vendor)
      virtual_dmi_vendor(facts, sys_vendor)
    end

    private def virtual_dmi_product(facts : VirtualizationFacts, product_name : String,
                                    sys_vendor : String, product_family : String) : Nil
      if {"KVM", "KVM Server", "Bochs", "AHV", "CloudStack KVM Hypervisor"}.includes?(product_name)
        facts.guest_tech << "kvm"
        facts.claim("kvm", "guest")
      end
      if sys_vendor == "oVirt"
        facts.guest_tech << "oVirt"
        facts.claim("oVirt", "guest")
      end
      if sys_vendor == "Red Hat"
        if product_family == "RHV"
          facts.guest_tech << "RHV"
          facts.claim("RHV", "guest")
        elsif product_name == "RHEV Hypervisor"
          facts.guest_tech << "RHEV"
          facts.claim("RHEV", "guest")
        end
      end
      if product_name.starts_with?("VMware")
        facts.guest_tech << "VMware"
        facts.claim("VMware", "guest")
      end
      if {"OpenStack Compute", "OpenStack Nova"}.includes?(product_name)
        facts.guest_tech << "openstack"
        facts.claim("openstack", "guest")
      end
      if product_name == "BHYVE"
        facts.guest_tech << "bhyve"
        facts.claim("bhyve", "guest")
      end
    end

    private def virtual_dmi_bios(facts : VirtualizationFacts, bios_vendor : String) : Nil
      case bios_vendor
      when "Xen"
        facts.guest_tech << "xen"
        facts.claim("xen", "guest")
      when "innotek GmbH"
        facts.guest_tech << "virtualbox"
        facts.claim("virtualbox", "guest")
      when "Amazon EC2", "DigitalOcean", "Hetzner", "Linode"
        facts.guest_tech << "kvm"
        facts.claim("kvm", "guest")
      end
    end

    private def virtual_dmi_vendor(facts : VirtualizationFacts, sys_vendor : String) : Nil
      if {"QEMU", "Amazon EC2", "DigitalOcean", "Google", "Scaleway", "Nutanix"}.includes?(sys_vendor)
        facts.guest_tech << "kvm"
        facts.claim("kvm", "guest")
      end
      case sys_vendor
      when "KubeVirt"
        facts.guest_tech << "KubeVirt"
        facts.claim("KubeVirt", "guest")
      when "Microsoft Corporation"
        facts.guest_tech << "VirtualPC"
        facts.claim("VirtualPC", "guest")
      when "Parallels Software International Inc."
        facts.guest_tech << "parallels"
        facts.claim("parallels", "guest")
      when "OpenStack Foundation"
        facts.guest_tech << "openstack"
        facts.claim("openstack", "guest")
      end
    end

    # Real's VxID-0 line means a host, any other VxID a guest. Returns nil
    # on lines that are not vserver status entries.
    def parse_vserver_line(line : String) : String?
      return nil unless line.matches?(/\AVxID:\s+\d+/)
      line.matches?(/\AVxID:\s+0/) ? "host" : "guest"
    end

    private def virtual_vserver(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/self/status")
      virtual_lines("/proc/self/status") do |line|
        role = parse_vserver_line(line)
        next unless role
        if role == "host"
          facts.host_tech << "linux_vserver"
        else
          facts.guest_tech << "linux_vserver"
        end
        facts.claim("linux_vserver", role)
      end
    end

    # Real's lscpu scan keeps every Hypervisor value's tech and lets the
    # last one name the type when nothing claimed it earlier.
    def parse_lscpu_hypervisors(output : String) : Array(String)
      output.lines.compact_map do |line|
        key, sep, value = line.partition(':')
        next nil if sep.empty? || key.strip != "Hypervisor"
        value.strip
      end
    end

    private def virtual_cpuinfo_signals(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/cpuinfo")
      virtual_lines("/proc/cpuinfo") do |line|
        if line.matches?(/^model name.*QEMU Virtual CPU/)
          facts.guest_tech << "kvm"
          facts.claim("kvm", "guest")
        elsif line.matches?(/^vendor_id.*User Mode Linux/) || line.matches?(/^model name.*UML/)
          facts.guest_tech << "uml"
          facts.claim("uml", "guest")
        elsif line.matches?(/^machine.*CHRP IBM pSeries .emulated by qemu./)
          facts.guest_tech << "kvm"
          facts.claim("kvm", "guest")
        elsif line.matches?(/^vendor_id.*PowerVM Lx86/)
          facts.guest_tech << "powervm_lx86"
          facts.claim("powervm_lx86", "guest")
        elsif line.matches?(/^vendor_id.*IBM\/S390/)
          virtual_pr_sm(facts)
        end
      end
    end

    private def virtual_pr_sm(facts : VirtualizationFacts) : Nil
      facts.guest_tech << "PR/SM"
      facts.override_type("PR/SM") unless facts.found?
      if lscpu = find_fact_binary("lscpu")
        ok, output = capture_with_status(lscpu, [] of String)
        if ok
          parse_lscpu_hypervisors(output).each do |tech|
            facts.guest_tech << tech
            facts.override_type(tech) unless facts.found?
          end
        end
      else
        facts.guest_tech << "ibm_systemz"
        facts.override_type("ibm_systemz") unless facts.found?
      end
      facts.finish_claim(facts.type == "PR/SM" ? "LPAR" : "guest")
    end

    private def vdsm_running? : Bool
      Dir.glob("/proc/[0-9]*/comm").any? do |path|
        begin
          comm = File.read(path).strip
          comm == "vdsm" || comm == "vdsmd"
        rescue
          false
        end
      end
    end

    private def virtual_module_signals(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/proc/modules")
      modules = virtual_file_lines("/proc/modules").map { |line| line.split(" ", 2).first }
      if modules.includes?("kvm")
        facts.host_tech << "kvm"
        if Dir.exists?("/rhev/") && vdsm_running?
          facts.host_tech << "RHEV"
          facts.claim("RHEV", "host")
        else
          facts.claim("kvm", "host")
        end
      end
      if modules.includes?("vboxdrv")
        facts.host_tech << "virtualbox"
        facts.claim("virtualbox", "host")
      end
      if modules.includes?("virtio")
        facts.host_tech << "kvm"
        facts.claim("kvm", "guest")
      end
    end

    # Real strips # comment lines from dmidecode's output, joins the rest,
    # and only trusts a zero exit (issue #3411).
    def parse_dmidecode_product(output : String) : String
      output.lines.reject(&.starts_with?('#')).map(&.strip).join
    end

    private def virtual_dmidecode_signals(facts : VirtualizationFacts) : Nil
      dmi = find_fact_binary("dmidecode")
      return unless dmi
      ok, output = capture_with_status(dmi, ["-s", "system-product-name"])
      return unless ok
      product = parse_dmidecode_product(output)
      if product.starts_with?("VMware")
        facts.guest_tech << "VMware"
        facts.claim("VMware", "guest")
      end
      if output.includes?("BHYVE")
        facts.guest_tech << "bhyve"
        facts.claim("bhyve", "guest")
      end
    end

    private def virtual_dev_kvm(facts : VirtualizationFacts) : Nil
      return unless File.exists?("/dev/kvm")
      facts.host_tech << "kvm"
      facts.claim("kvm", "host")
    end

    private def virtual_file_content(path : String) : String
      File.read(path)
    rescue
      ""
    end

    private def virtual_file_lines(path : String) : Array(String)
      File.read_lines(path)
    rescue
      [] of String
    end

    private def virtual_lines(path : String, &) : Nil
      virtual_file_lines(path).each { |line| yield line }
    end

    # Parses PID 1's `/proc/1/environ` (NUL-separated entries) for a
    # `container=` marker: lxc and podman keep their own name, every other
    # non-empty value normalizes to the literal "container", and a plain
    # host returns nil (issue #2435).
    def parse_container_env(environ : String) : String?
      entries = environ.split('\0')
      return "lxc" if entries.any? { |e| e == "container=lxc" }
      return "podman" if entries.any? { |e| e == "container=podman" }

      entry = entries.find(&.starts_with?("container="))
      return nil unless entry
      value = entry.split('=', 2)[1]?
      value.nil? || value.empty? ? nil : "container"
    end

    # The RAW text of whichever os-release file #parse_os_release used -
    # Ansible's distribution-file parsers match substrings against the whole
    # file, not against parsed key/value pairs (`"Mint" in data`), so a
    # faithful port needs the original text.
    def os_release_content : String?
      ["/etc/os-release", "/usr/lib/os-release"].each do |path|
        next unless File.exists?(path)
        content = File.read(path)
        return content unless content.strip.empty?
      end
      nil
    end

    def parse_os_release : Hash(String, String)?
      info = {} of String => String

      ["/etc/os-release", "/usr/lib/os-release"].each do |path|
        next unless File.exists?(path)

        File.read_lines(path).each do |line|
          line = line.strip
          next if line.empty? || line.starts_with?("#")
          next unless line.includes?("=")

          key, value = line.split("=", 2)
          value = value.gsub(/^["']|["']$/, "")
          info[key] = value
        end

        return info unless info.empty?
      end

      nil
    end

    # The interface NAMES Ansible's LinuxNetwork collector reports, in the
    # order it reports them: network/linux.py builds `interfaces` by
    # iterating `glob.glob('/sys/class/net/*')`, and Python's glob keeps the
    # directory's raw readdir order instead of sorting. A role's loop over
    # `ansible_interfaces` prints its items in exactly that order (issue
    # #2097: the round's ansible ran wlo1 before lo, its host's own readdir
    # order, while a sorted krikri ran lo first). Kept as its own method so
    # a spec can pin the no-sort contract against a directory whose readdir
    # order is not alphabetical, which /sys/class/net happens not to be on
    # every host.
    def list_network_interfaces(dir : String) : Array(String)
      Dir.children(dir)
    end

    # One family's half of Ansible's get_locally_reachable_ips: the second
    # word of every `local ...` line in `ip -<family> route show table
    # local`, first occurrence wins.
    def locally_reachable_addresses(family : String) : Array(JSON::Any)
      addresses = [] of JSON::Any
      seen = Set(String).new
      capture("ip", [family, "route", "show", "table", "local"]).each_line do |line|
        words = line.split
        next unless words[0]? == "local"
        address = words[1]?
        next unless address
        next if seen.includes?(address)
        seen << address
        addresses << JSON::Any.new(address)
      end
      addresses
    end

    # Section-annotation wrapper: a crash inside one gatherer's parsing
    # (e.g. the round-5210000 ktechmidas.openvpn warm run's bare
    # "Index out of bounds" from somewhere in the network section after
    # the role's own tun interface/service state changed the host)
    # surfaces as "Facts gathering failed: <msg>" with no hint which
    # section died. Annotate the message with the section name so the
    # next occurrence pinpoints itself.
    def gather_network_facts(facts)
      {% if flag?(:darwin) %}
        gather_darwin_network_facts(facts)
        return
      {% end %}
      # Ansible's LinuxNetwork.populate bails out to an empty dict
      # BEFORE any gathering when `get_bin_path('ip')` is None - no
      # interfaces, no default_ipv4, no addresses, nothing (network/
      # linux.py: "if ip_path is None: return network_facts"). A
      # debian:bookworm-slim podman container ships no iproute2 and
      # live-verified there that real setup reports NO network facts at
      # all even though /sys/class/net still lists lo - which is
      # exactly what this gate must reproduce, or `when: 'lo' in
      # ansible_interfaces` diverges between the engines in that
      # container.
      return unless find_fact_binary("ip")

      # `ip -4 route get <DEFAULT_IPV4_PROBE>` prints one line shaped like
      # "8.8.8.8 via 192.168.1.1 dev eth0 src 192.168.1.50 uid 0" - $3 is the
      # gateway (only present when the route actually has a "via" hop), $7
      # the source address (this host's own IP on the default route), $5 the
      # outbound interface name. Ansible's `ansible_default_ipv4` fact
      # includes all three (plus more fields this doesn't bother gathering):
      # a missing `interface` left konstruktoid-hardening's sysctl.ipv6.conf.j2
      # template's `regex_replace` on an undefined value failing the whole
      # render, and a missing `gateway` silently skipped
      # buluma.checkmk_agent's `when: ansible_facts['default_ipv4'].gateway
      # is defined` gate. The destination is DEFAULT_IPV4_PROBE because
      # that is the exact command Ansible's own get_default_interfaces
      # runs (LinuxNetwork in module_utils/facts/network/linux.py) - the
      # kernel's route choice can depend on the DESTINATION (e.g. an ECMP
      # multi-nexthop default route hashes the destination to pick the
      # nexthop):
      # buluma.multi round 29883644 saw ansible print 216.98.9.1 where
      # krikri printed 45.58.46.1 from `route get 1`, identically in the
      # cold and warm phases.
      default_route = capture("ip", ["-4", "route", "get", DEFAULT_IPV4_PROBE]).split("\n").first?.to_s.strip
      route_fields = default_route.split(/\s+/)
      ipv4 = route_fields[6]?.to_s
      interface = route_fields[4]?.to_s
      gateway = route_fields[1]? == "via" ? route_fields[2]?.to_s : ""
      # One `ip -o addr show` (both families, one line per address)
      # replaces the per-interface `ip -o -4/-6 addr show dev X` execs and
      # the grep/awk/cut shell pipelines, each a /bin/sh plus 2-4 children.
      dev_v4_lines = Hash(String, Array(String)).new
      dev_v6_lines = Hash(String, Array(String)).new
      all_ipv4_addrs = [] of String
      all_ipv6_addrs = [] of String
      capture("ip", ["-o", "addr", "show"]).each_line do |line|
        fields = line.split(/\s+/)
        dev = fields[1]?
        family = fields[2]?
        addr_prefix = fields[3]?
        next unless dev && (family == "inet" || family == "inet6") && addr_prefix

        if family == "inet"
          (dev_v4_lines[dev] ||= [] of String) << line
          all_ipv4_addrs << addr_prefix.partition("/").first
        else
          (dev_v6_lines[dev] ||= [] of String) << line
          all_ipv6_addrs << addr_prefix.partition("/").first
        end
      end
      if !ipv4.empty?
        default_ipv4 = {"address" => ipv4} of String => Int64 | String
        default_ipv4["interface"] = interface unless interface.empty?
        default_ipv4["gateway"] = gateway unless gateway.empty?
        # Ansible's parse_ip_output sets default_ipv4['alias'] to the last
        # word of the matching inet line, which on Linux is always the
        # interface name itself (issue #133: a role reading
        # ansible_default_ipv4.alias failed with "object of type 'dict'
        # has no attribute 'alias'").
        default_ipv4["alias"] = interface unless interface.empty?

        # `network` and `netmask` - Ansible's default_ipv4 always
        # carries the subnet address ("192.168.1.0") and dotted netmask
        # ("255.255.255.0") of the default route's interface; both come
        # from the same per-interface inet line (`address/prefix`)
        # Ansible's netifaces pass reads. Found benchmarking
        # crazikpl.blackbox_exporter's defaults:
        # `"{{ ansible_default_ipv4.network }}/{{ ansible_default_ipv4.netmask }}"`
        # failed the whole render with "object of type 'dict' has no
        # attribute 'network'".
        unless interface.empty?
          # Ansible's parse_ip_output selects the inet line whose ADDRESS
          # equals the default route's source address (not merely the
          # first line) - with secondary addresses on the same interface
          # the first line can belong to a different subnet, so match on
          # the address like Ansible does, falling back to the first line
          # to keep the pre-existing behavior when it's absent.
          inet_lines = (dev_v4_lines[interface]? || [] of String).map(&.strip)
          inet_line = inet_lines.find { |line| line.includes?("inet #{ipv4}/") } || inet_lines.first?
          if inet_line && (inet_match = inet_line.match(/inet\s+(\d+\.\d+\.\d+\.\d+)\/(\d+)/))
            prefix = inet_match[2].to_i
            octets = inet_match[1].split('.').map(&.to_u8)
            mask_octets = ipv4_mask_octets(prefix)
            default_ipv4["netmask"] = mask_octets.join('.')
            default_ipv4["network"] = octets.zip(mask_octets).map { |octet, mask| octet & mask }.join('.')
            # Ansible keeps prefix as the STRING from the inet line's
            # address/prefix split and always sets broadcast - an empty
            # string when the line carries no `brd` (lo-like interfaces),
            # never a missing key (issue #133).
            default_ipv4["prefix"] = inet_match[2]
            default_ipv4["broadcast"] = inet_line.match(/brd\s+(\d+\.\d+\.\d+\.\d+)/).try(&.[1]) || ""
          end

          # macaddress/mtu/type come from the same per-interface sysfs
          # files Ansible's get_interfaces_info reads (address, mtu,
          # type through its INTERFACE_TYPE map), not from `ip -o link`
          # - mtu is an INT in Ansible's output, macaddress is skipped
          # for empty/all-zero addresses, unmapped type numbers report
          # "unknown" (issue #133; live-verified: "mtu": 1500,
          # "type": "ether").
          if mtu = read_trimmed("/sys/class/net/#{interface}/mtu")
            default_ipv4["mtu"] = mtu.to_i64
          end
          mac = read_trimmed("/sys/class/net/#{interface}/address")
          if mac && !mac.empty? && mac != "00:00:00:00:00:00"
            default_ipv4["macaddress"] = mac
          end
          sysfs_type = read_trimmed("/sys/class/net/#{interface}/type") || ""
          default_ipv4["type"] = ANSIBLE_INTERFACE_TYPES.fetch(sysfs_type, "unknown")
        end

        facts["ansible_default_ipv4"] = default_ipv4
      end

      # Ansible's collector always emits ansible_default_ipv6 - as an
      # empty dict when the host has no IPv6 default route, never simply
      # absent. Entirely missing before - found benchmarking
      # linux-system-roles.vpn (issue #560): its set_vars.yml gates a
      # redundant setup include on `__vpn_required_facts |
      # difference(ansible_facts.keys()|list) | length > 0` with
      # default_ipv6 among the required facts, so the key's permanent
      # absence made that difference non-empty on every run and re-ran a
      # setup task Ansible skips. A host WITH an IPv6 default route gets
      # the route's own fields, exactly like Ansible's get_default_
      # interfaces - GROG.fqdn (issue #2142) gates its /etc/hosts IPv6
      # line on `ansible_default_ipv6.address is defined` and skipped the
      # task on an IPv6-routed host that Ansible wrote there.
      v6_route = capture("ip", ["-6", "route", "get", DEFAULT_IPV6_PROBE])
      if default_ipv6 = parse_default_ipv6(v6_route, dev_v6_lines)
        facts["ansible_default_ipv6"] = default_ipv6
      else
        facts["ansible_default_ipv6"] = {} of String => JSON::Any
      end

      # Ansible's network/linux.py only appends addresses that do not start
      # with '127.' (loopback lives in ansible_lo, never here); a role looping
      # over this fact sees one iteration fewer than a krikri that kept
      # 127.0.0.1 (jtprogru.hosts, issue #535).
      unless all_ipv4_addrs.empty?
        facts["ansible_all_ipv4_addresses"] = all_ipv4_addrs.reject(&.starts_with?("127."))
      end

      # ansible_all_ipv6_addresses - Ansible's LinuxNetwork collector
      # ALWAYS emits this fact (an empty list on a host with no IPv6
      # addresses, never simply absent) and appends every inet6 address it
      # parses EXCEPT ::1 (network/linux.py's own `if not address == '::1'`
      # - the loopback interface's one address must not make a no-IPv6 host
      # look like it has one). Entirely missing before - found benchmarking
      # linux-system-roles.kdump (round 952548): its set_vars.yml gates a
      # redundant setup include on `__kdump_required_facts |
      # difference(ansible_facts.keys()|list) | length > 0` with
      # all_ipv6_addresses among the required facts, so the key's permanent
      # absence made that difference non-empty on every run and re-ran a
      # setup task Ansible skips.
      addresses6 = all_ipv6_addrs
      addresses6.reject! { |address| address == "::1" }
      facts["ansible_all_ipv6_addresses"] = addresses6

      # ansible_locally_reachable_ips - Ansible's
      # get_locally_reachable_ips(): the `local <addr>` routes out of
      # `ip -4/-6 route show table local`, de-duplicated and in the order
      # they print. Missing entirely before, so the whole dict was one more
      # absent block in buluma.debug's `debug: var: vars` (issue #2290).
      facts["ansible_locally_reachable_ips"] = {
        "ipv4" => JSON::Any.new(locally_reachable_addresses("-4")),
        "ipv6" => JSON::Any.new(locally_reachable_addresses("-6")),
      } of String => JSON::Any

      # ansible_interfaces - a flat list of every network interface NAME
      # (not addresses) Ansible's own LinuxNetwork fact module
      # always sets. Entirely missing before this, found benchmarking
      # brianshumate.consul: its own "Check specified ethernet
      # interface" task does `when: consul_iface in ansible_interfaces`
      # - with the fact undefined, the when: raised "Error while
      # evaluating conditional: 'ansible_interfaces' is undefined" and
      # crashed the whole run outright instead of just evaluating the
      # membership test. `/sys/class/net` lists exactly the interface
      # names Ansible's own collector reports, in the order it reports
      # them (see list_network_interfaces).
      if Dir.exists?("/sys/class/net")
        interfaces = list_network_interfaces("/sys/class/net")
        facts["ansible_interfaces"] = interfaces

        # Per-interface facts - Ansible's own LinuxNetwork collector
        # reports every interface BOTH as `ansible_interfaces` entries and
        # as a top-level `ansible_<iface>` dict (ansible_eth0, ansible_ens3,
        # ...) carrying device/type/mtu/macaddress/ipv4/ipv6. Ansible
        # then flattens those into the variable namespace
        # (inject_facts_as_vars), which is what makes the dynamic
        # per-interface idiom work: ricsanfre.dnsmasq's own
        # `vars['ansible_' + dnsmasq_interface].ipv4.address` resolves
        # through the `vars` magic dict - which krikri's build_vars_context
        # populates from the same flat fact keys - so all that was missing
        # was the facts themselves: the `vars[...]` lookup failed with
        # "object of type 'dict' has no attribute 'ansible_eth0'" because
        # no such key was ever gathered, round 214.
        interfaces.each do |iface|
          interface_facts = gather_interface_facts(iface, dev_v4_lines[iface]?, dev_v6_lines[iface]?)
          facts["ansible_#{iface}"] = interface_facts
        end
      end
    end

    # One interface's `ansible_<iface>` dict in Ansible's LinuxNetwork
    # collector's shape - device/type/mtu/macaddress/ipv4(+secondaries)/
    # ipv6 and the sysfs/ethtool attributes - built from sysfs plus
    # `ip -o addr show`.
    private def gather_interface_facts(iface : String, v4_lines : Array(String)? = nil, v6_lines : Array(String)? = nil) : Hash(String, JSON::Any)
      iface_facts = {} of String => JSON::Any
      iface_facts["device"] = JSON::Any.new(iface)
      iface_facts["type"] = JSON::Any.new(iface == "lo" ? "loopback" : "ether")

      if mtu = read_trimmed("/sys/class/net/#{iface}/mtu")
        iface_facts["mtu"] = JSON::Any.new(mtu.to_i64)
      end

      mac = read_trimmed("/sys/class/net/#{iface}/address")
      if mac && !mac.empty? && mac != "00:00:00:00:00:00"
        iface_facts["macaddress"] = JSON::Any.new(mac)
      end

      ipv4 = nil
      secondaries = [] of JSON::Any
      # Round 5300009 (ktechmidas.openvpn recurrence, round 5210000): the
      # warm run's post-ufw/forwarding host network state crashed the
      # whole facts gatherer here with a bare "Index out of bounds" -
      # the old loop indexed the address's octets unguarded, so one
      # "inet" line of an unexpected shape took down all of gathering.
      # Real Ansible skips such lines; that is what this extracted
      # parser now guarantees.
      parse_ipv4_addr_output(v4_lines ? v4_lines.join("\n") : capture("ip", ["-o", "-4", "addr", "show", "dev", iface])).each do |entry|
        if ipv4.nil?
          ipv4 = entry
        else
          secondaries << JSON::Any.new(entry)
        end
      end

      if ipv4_hash = ipv4
        # No gateway here: real's per-interface ipv4 dict never carries one
        # (only ansible_default_ipv4 does), so adding it printed an extra
        # line in buluma.debug's transcript (issue #2290).
        iface_facts["ipv4"] = JSON::Any.new(ipv4_hash)
        iface_facts["ipv4_secondaries"] = JSON::Any.new(secondaries) unless secondaries.empty?
      end

      entries6 = parse_ipv6_addr_output(v6_lines ? v6_lines.join("\n") : capture("ip", ["-o", "-6", "addr", "show", "dev", iface]))
      iface_facts["ipv6"] = JSON::Any.new(entries6) unless entries6.empty?

      # The sysfs/ethtool half of Ansible's get_interfaces_info +
      # get_ethtool_data: active (operstate), promisc (the IFF_PROMISC bit of
      # the sysfs flags word), speed, and ethtool's feature/timestamping
      # lists. All deterministic per host, and all absent from a
      # `debug: var: vars` transcript otherwise (issue #2290).
      if operstate = read_trimmed("/sys/class/net/#{iface}/operstate")
        iface_facts["active"] = JSON::Any.new(operstate != "down")
      end
      if (raw_flags = read_trimmed("/sys/class/net/#{iface}/flags")) &&
         (flags = raw_flags.lchop("0x").to_i64?(16))
        iface_facts["promisc"] = JSON::Any.new((flags & IFF_PROMISC) > 0)
      end
      if speed = read_trimmed("/sys/class/net/#{iface}/speed").try(&.to_i64?)
        iface_facts["speed"] = JSON::Any.new(speed)
      end
      # pciid / module - the sysfs device links real reports for a physical
      # NIC (the PCI address, and the loaded driver module's name).
      device_link = "/sys/class/net/#{iface}/device"
      if File.symlink?(device_link)
        iface_facts["pciid"] = JSON::Any.new(File.basename(File.readlink(device_link)))
      end
      module_link = "#{device_link}/driver/module"
      if File.symlink?(module_link)
        iface_facts["module"] = JSON::Any.new(File.basename(File.realpath(module_link)))
      end
      ethtool_interface_facts(iface).each { |key, value| iface_facts[key] = value }

      iface_facts
    end

    # Ansible's get_ethtool_data: `ethtool -k`'s feature table (with '-' in
    # each name turned into '_') and `ethtool -T`'s timestamping lists.
    private def ethtool_interface_facts(iface : String) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      ethtool = find_fact_binary("ethtool")
      return result unless ethtool

      features = {} of String => JSON::Any
      capture(ethtool, ["-k", iface]).each_line do |line|
        next if line.strip.empty? || line.strip.ends_with?(":")
        key, value = line.split(": ", 2)
        next unless value
        features[key.strip.gsub('-', '_')] = JSON::Any.new(value.strip)
      end
      result["features"] = JSON::Any.new(features) unless features.empty?

      timestamp_output = capture(ethtool, ["-T", iface])
      unless timestamp_output.empty?
        result["timestamping"] = JSON::Any.new(timestamp_output.scan(/SOF_TIMESTAMPING_(\w+)/).map { |match| JSON::Any.new(match[1].downcase) })
        result["hw_timestamp_filters"] = JSON::Any.new(timestamp_output.scan(/HWTSTAMP_FILTER_(\w+)/).map { |match| JSON::Any.new(match[1].downcase) })
        if phc = timestamp_output.match(/PTP Hardware Clock: (\d+)/)
          result["phc_index"] = JSON::Any.new(phc[1].to_i64)
        end
      end
      result
    rescue
      {} of String => JSON::Any
    end

    # Reads a sysfs attribute, nil when it cannot be read at all. A bare
    # rescue covers attributes whose READ fails rather than their existence
    # (loopback's speed answers EINVAL), which real's get_file_content treats
    # as None - and ansible then omits the key (issue #2290).
    private def read_trimmed(path : String) : String?
      File.read(path).strip
    rescue
      nil
    end

    def parse_ipv6_addr_output(output : String) : Array(JSON::Any)
      entries = [] of JSON::Any
      output.each_line do |line|
        fields = line.split(/\s+/)
        addr_prefix = fields[3]?
        next unless fields[2]? == "inet6" && addr_prefix

        # Same one-element-split "Index out of bounds" the ipv4 loop
        # crashed with (rounds 5300009/5210000, ktechmidas.openvpn):
        # a prefix-less "inet6" line must skip, not kill the gatherer.
        next unless (slash = addr_prefix.index("/"))
        address = addr_prefix[0...slash]
        prefix_str = addr_prefix[slash + 1..]
        entry = {"address" => JSON::Any.new(address), "prefix" => JSON::Any.new(prefix_str)}
        if scope = fields[5]?
          entry["scope"] = JSON::Any.new(scope)
        end
        entries << JSON::Any.new(entry)
      end
      entries
    end

    # Ansible's get_default_interfaces probes both families with `route get`;
    # its IPv6 destination is ipv6.google.com, and whether that probe prints
    # a route is what decides whether ansible_default_ipv6 has any content at
    # all. A host with no IPv6 default route answers `RTNETLINK answers:
    # Network is unreachable` on stderr with no stdout, which LinuxNetwork
    # drops before parsing (its `if not out: continue`).
    DEFAULT_IPV6_PROBE = "2404:6800:400a:800::1012"

    # net_device_flags.h's IFF_PROMISC bit, which /sys/class/net/<iface>/
    # flags exposes hex-encoded; ansible_<iface>.promisc tests it.
    IFF_PROMISC = 0x0100_i64

    # The IPv4 half of the same pair - the destination `ip -4 route get`
    # resolves for ansible_default_ipv4. Any public address routes the
    # default; this one mirrors the IPv6 probe's choice of a stable
    # anycast-looking destination.
    DEFAULT_IPV4_PROBE = "8.8.8.8"

    # ansible_default_ipv6 built from that probe's output plus the host's
    # inet6 lines: the route fills gateway/interface/address as the words
    # appear (get_default_interfaces sets each while scanning), the matching
    # inet6 line adds prefix/scope, and the address-owning device's sysfs
    # files add macaddress/mtu/type (parse_ip_output). nil when the probe
    # printed no usable route - the empty-dict host.
    def parse_default_ipv6(route_output : String, dev_v6_lines : Hash(String, Array(String)), sysfs_dir : String = "/sys/class/net") : Hash(String, Int64 | String)?
      words = route_output.each_line.first?.to_s.split(/\s+/)
      # LinuxNetwork trusts only output starting with the probed destination,
      # so a stray error line must not become a fact.
      return nil unless words.first? == DEFAULT_IPV6_PROBE

      default_ipv6 = {} of String => Int64 | String
      index = 0
      while index < words.size - 1
        case words[index]
        when "dev" then default_ipv6["interface"] = words[index + 1]
        when "src" then default_ipv6["address"] = words[index + 1]
        when "via"
          # A "via" repeating the destination is a direct route, not a hop.
          default_ipv6["gateway"] = words[index + 1] unless words[index + 1] == DEFAULT_IPV6_PROBE
        end
        index += 1
      end

      address = default_ipv6["address"]?
      return default_ipv6 unless address.is_a?(String)

      # The fill is keyed on the ADDRESS alone, so the device it belongs to
      # supplies macaddress/mtu/type - not necessarily the route's `dev`.
      dev_v6_lines.each do |dev, lines|
        line = lines.find { |candidate| candidate.matches?(/inet6\s+#{Regex.escape(address)}\//) }
        next unless line

        if prefix = line.match(/inet6\s+\S+\/(\d+)/)
          default_ipv6["prefix"] = prefix[1]
        end
        if scope = line.match(/scope\s+(\S+)/)
          default_ipv6["scope"] = scope[1]
        end
        if macaddress = read_trimmed(File.join(sysfs_dir, dev, "address"))
          default_ipv6["macaddress"] = macaddress
        end
        if mtu = read_trimmed(File.join(sysfs_dir, dev, "mtu")).try(&.to_i64?)
          default_ipv6["mtu"] = mtu
        end
        sysfs_type = read_trimmed(File.join(sysfs_dir, dev, "type")) || ""
        default_ipv6["type"] = ANSIBLE_INTERFACE_TYPES.fetch(sysfs_type, "unknown")
        break
      end

      default_ipv6
    end

    private def ipv4_mask_octets(prefix : Int32) : Array(UInt8)
      (0..3).map do |i|
        remaining = prefix - i * 8
        remaining >= 8 ? 255u8 : remaining > 0 ? ((0xFF_u32 << (8 - remaining)) & 0xFF).to_u8! : 0u8
      end
    end

    # Parses raw `ip -o -4 addr show` text into the ansible_<iface> per-
    # address entry hashes (address/netmask/network, broadcast on "brd"
    # lines). Lives here as a pure text-in/text-out method so the line
    # shapes that killed the gatherer on the round-5300009 ktechmidas.openvpn
    # warm run are unit-pinnable without a live `ip` binary: back before
    # the annotation pinpointed "while gathering network", its only
    # observable symptom was the bare "Index out of bounds" above -
    # parse time was the first place a changed-upon-warm-network-state
    # host could feed unexpected text to crystal's strict indexing.
    # Every line is parsed OR skipped, never crashed: a line whose
    # address is not exactly 4 numeric octets (a no-address or
    # partially-configured tun/bridge/wg left behind by the role's own
    # changes), or that carries no /prefix at all, is dropped the way
    # Ansible's own per-line `continue` drops it.
    def parse_ipv4_addr_output(output : String) : Array(Hash(String, JSON::Any))
      entries = [] of Hash(String, JSON::Any)
      output.each_line do |line|
        fields = line.split(/\s+/)
        addr_prefix = fields[3]?
        next unless fields[2]? == "inet" && addr_prefix

        # THE round-5300009/5210000 crash: crystal's multiple assignment
        # `a, b = arr` indexes arr[1] unconditionally, so a "inet" line
        # whose address carries no /prefix (one-element split) died with
        # a bare "Index out of bounds" - and a single such line killed
        # the WHOLE facts gatherer. Skip the line instead, the way
        # Ansible's per-line continue does (e.g. point-to-point inet
        # lines from an openvpn/tun state the role itself created on a
        # warm run).
        next unless (slash = addr_prefix.index("/"))
        address = addr_prefix[0...slash]
        prefix_len = addr_prefix[slash + 1..].to_i?
        next unless prefix_len

        netmask_octets = ipv4_mask_octets(prefix_len)
        octets = ipv4_quad_octets?(address)
        next unless octets

        entry = {
          "address" => JSON::Any.new(address),
          # Ansible's parse_ip_output always emits broadcast (the empty
          # string when the line has no `brd`) and prefix (the literal text
          # after the slash), so a dump of ansible_lo carries both
          # (buluma.debug, issue #2290).
          "broadcast" => JSON::Any.new(fields[4]? == "brd" ? (fields[5]? || "") : ""),
          "netmask"   => JSON::Any.new(netmask_octets.join(".")),
          "network"   => JSON::Any.new(u32_to_ipv4(ipv4_octets_to_u32(octets) & ipv4_octets_to_u32(netmask_octets))),
          "prefix"    => JSON::Any.new(prefix_len.to_s),
        }
        entries << entry
      end
      entries
    end

    private def ipv4_octets_to_u32(octets : Array(UInt8)) : UInt32
      (octets[0].to_u32 << 24) | (octets[1].to_u32 << 16) | (octets[2].to_u32 << 8) | octets[3].to_u32
    end

    # The guarded octet split the bare "Index out of bounds" crash
    # (rounds 5300009/5210000, ktechmidas.openvpn) ultimately lived
    # behind: any address text that is not exactly four numeric octets
    # yields nil, so the caller can skip the line the way Ansible skips
    # an unparsable entry instead of letting the gatherer die.
    private def ipv4_quad_octets?(ip : String) : Array(UInt8)?
      parts = ip.split(".")
      return nil unless parts.size == 4

      octets = [] of UInt8
      parts.each do |part|
        octet = part.to_u8?
        return nil unless octet
        octets << octet
      end
      octets
    end

    private def u32_to_ipv4(value : UInt32) : String
      [(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF].join(".")
    end

    # ansible_processor - ansible-core's Linux get_cpu_facts appends the
    # value of EVERY /proc/cpuinfo line whose key is exactly one of
    # 'processor', 'vendor_id', 'model name', 'Processor', 'cpu' or
    # 'Vendor' to ONE flat list, in file order: per x86 logical CPU that
    # is [index, vendor, model] - roles-ansible.amdgpu_firmware's
    # `when: ansible_processor[1] == 'AuthenticAMD'` reads the vendor
    # slot, and the old "first 'model name' string alone" shape made
    # every such list index die with "undefined". ARM and other layouts
    # contribute whatever of those keys exist. Lines without a colon
    # still contribute "" when their whole text is a key, matching
    # ansible's split()/IndexError handling.
    def parse_processor_list(cpuinfo : String) : Array(String)
      processors = [] of String
      cpuinfo.each_line do |line|
        key, _, val = line.partition(":")
        next unless {"processor", "vendor_id", "model name", "Processor", "cpu", "Vendor"}.includes?(key.strip)
        processors << val.strip
      end
      processors
    end

    def gather_hardware_facts(facts)
      {% if flag?(:darwin) %}
        gather_darwin_hardware_facts(facts)
        return
      {% end %}
      # Memory facts - manual parsing of /proc/meminfo
      if File.exists?("/proc/meminfo")
        meminfo = File.read("/proc/meminfo")

        if match = meminfo.match(/MemTotal:\s+(\d+)/)
          facts["ansible_memtotal_mb"] = match[1].to_i64 // 1024
        end

        # ansible's ORIGINAL_MEMORY_FACTS is MemTotal/SwapTotal/MemFree/
        # SwapFree only, so ansible_memfree_mb is MemFree - the very line
        # memory_mb.real.free reads. MemAvailable is the tempting name (it
        # is what "free" means to a human) but ansible never reports it, and
        # it carried the page cache: buluma.debug's `debug: var: vars` showed
        # krikri's memfree_mb ~4x ansible's on the same host, while its own
        # memory_mb.real.free still matched (issue #2290).
        if match = meminfo.match(/MemFree:\s+(\d+)/)
          facts["ansible_memfree_mb"] = match[1].to_i64 // 1024
        end

        if match = meminfo.match(/SwapTotal:\s+(\d+)/)
          facts["ansible_swaptotal_mb"] = match[1].to_i64 // 1024
        end

        if match = meminfo.match(/SwapFree:\s+(\d+)/)
          facts["ansible_swapfree_mb"] = match[1].to_i64 // 1024
        end

        # The namespaced `ansible_memory_mb` fact (surfaces as
        # `ansible_facts.memory_mb`), mirroring ansible-core's Linux
        # hardware collector: real{total,used,free}, nocache{free,used},
        # swap{total,free,used,cached}, all MB (kB // 1024), computed
        # values omitted when their inputs are absent. Found via
        # geerlingguy.swap's own `when: ansible_facts.memory_mb['swap']
        # ['total'] > 0` - the legacy flat facts above existed but this
        # dict never did, so the condition died with "object of type
        # 'dict' has no attribute 'memory_mb'".
        memstats = {} of String => Int64
        meminfo.each_line do |line|
          key, _, val = line.partition(":")
          next if val.empty?
          if num = val.strip.split(" ")[0]?.try(&.to_i64?)
            memstats[key.downcase] = num // 1024
          end
        end

        mb_val = ->(k : String) { memstats[k]? ? JSON::Any.new(memstats[k]) : JSON::Any.new(nil) }

        real = {"total" => mb_val.call("memtotal"), "free" => mb_val.call("memfree")} of String => JSON::Any
        real["used"] = JSON::Any.new(memstats["memtotal"] - memstats["memfree"]) if memstats["memtotal"]? && memstats["memfree"]?

        nocache = {} of String => JSON::Any
        if (cached = memstats["cached"]?) && (free = memstats["memfree"]?) && (buffers = memstats["buffers"]?)
          nocache_free = cached + free + buffers
          nocache["free"] = JSON::Any.new(nocache_free)
          nocache["used"] = JSON::Any.new(memstats["memtotal"] - nocache_free) if memstats["memtotal"]?
        end

        swap = {"total" => mb_val.call("swaptotal"), "free" => mb_val.call("swapfree")} of String => JSON::Any
        swap["used"] = JSON::Any.new(memstats["swaptotal"] - memstats["swapfree"]) if memstats["swaptotal"]? && memstats["swapfree"]?
        swap["cached"] = mb_val.call("swapcached")

        facts["ansible_memory_mb"] = {
          "real"    => JSON::Any.new(real),
          "nocache" => JSON::Any.new(nocache),
          "swap"    => JSON::Any.new(swap),
        } of String => JSON::Any
      end

      # CPU facts
      # Use Crystal's native System.cpu_count for vcpus
      vcpus = System.cpu_count.to_i64
      facts["ansible_processor_vcpus"] = vcpus if vcpus > 0

      # For physical processors and cores per processor, still need /proc/cpuinfo
      if File.exists?("/proc/cpuinfo")
        cpuinfo = File.read("/proc/cpuinfo")

        physical_ids = cpuinfo.scan(/physical id\s+:\s+(\d+)/).map(&.[1]).uniq
        count = physical_ids.size.to_i64
        count = 1_i64 if count == 0
        facts["ansible_processor_count"] = count

        if match = cpuinfo.match(/cpu cores\s+:\s+(\d+)/)
          facts["ansible_processor_cores"] = match[1].to_i64
        end

        # ansible_processor_threads_per_core - ansible-core's Linux
        # hardware collector ALWAYS sets this (siblings / cpu cores, its
        # get_cpu_facts logic), so roles like marvel-nccr.slurm render it
        # straight into their configs (templates/slurm.conf); with the
        # fact never set, that template died with "is undefined" and
        # Ansible completes. Only set when both values parse and
        # cpu cores is non-zero - same independently-conditional style
        # as ansible_processor_cores above.
        siblings_match = cpuinfo.match(/siblings\s+:\s+(\d+)/)
        if (cores_match = cpuinfo.match(/cpu cores\s+:\s+(\d+)/)) && siblings_match && cores_match[1].to_i64 > 0
          facts["ansible_processor_threads_per_core"] = siblings_match[1].to_i64 // cores_match[1].to_i64
        end

        # ansible_processor - ansible-core's Linux get_cpu_facts builds
        # ONE flat list across all logical CPUs (see parse_processor_list);
        # the count/cores/threads above keep their own parsing.
        facts["ansible_processor"] = parse_processor_list(cpuinfo)

        # ansible_flags - get_cpu_facts overwrites it on every `flags:` line
        # of /proc/cpuinfo, so the LAST logical CPU's flag list wins. Absent
        # entirely before, so a `debug: var: vars` transcript lost the whole
        # list (buluma.debug, issue #2290). Only x86 has the line; every
        # other arch leaves the fact unset, exactly like real.
        flags_lines = cpuinfo.scan(/^flags\s*:([^\n]*)/m)
        unless flags_lines.empty?
          facts["ansible_flags"] = flags_lines.last[1].split(/\s+/).reject(&.empty?)
        end
      end

      # ansible_processor_nproc - Ansible's processor collector
      # reports the total logical CPU count (its os.cpu_count()) alongside
      # the per-socket facts: a `filter: ansible_processor*` on a real
      # host returns it (podman-diff setup case W6 - real 6 keys, this
      # engine 5). Missing entirely before.
      facts["ansible_processor_nproc"] = System.cpu_count.to_i64

      # ansible_uptime_seconds - Ansible's uptime collector floors
      # /proc/uptime's first field to an int; hardware family (real W3
      # carries it, min does not - podman-diff setup case). Missing
      # entirely before.
      uptime = begin
        File.read("/proc/uptime").split.first?.try(&.to_f?)
      rescue
        nil
      end
      facts["ansible_uptime_seconds"] = uptime.to_i64 if uptime

      # DMI facts - Ansible's DmiFactCollector (hardware family: the
      # full set under `all`, none under min). Every id file falls
      # back to "NA" when missing/unreadable, exactly like Ansible's
      # collector.
      {
        "sys_vendor"        => "system_vendor",
        "product_name"      => "product_name",
        "product_version"   => "product_version",
        "product_serial"    => "product_serial",
        "product_uuid"      => "product_uuid",
        "board_vendor"      => "board_vendor",
        "board_name"        => "board_name",
        "board_version"     => "board_version",
        "board_serial"      => "board_serial",
        "board_asset_tag"   => "board_asset_tag",
        "chassis_vendor"    => "chassis_vendor",
        "chassis_version"   => "chassis_version",
        "chassis_serial"    => "chassis_serial",
        "chassis_asset_tag" => "chassis_asset_tag",
        "bios_vendor"       => "bios_vendor",
        "bios_version"      => "bios_version",
        "bios_date"         => "bios_date",
      }.each do |file, fact|
        value = begin
          File.read("/sys/class/dmi/id/#{file}").strip
        rescue
          ""
        end
        facts["ansible_#{fact}"] = value.empty? ? "NA" : value
      end

      # ansible_form_factor - Ansible maps /sys/class/dmi/id/
      # chassis_type's number through its SMBIOS chassis table; "NA" when
      # unreadable/unmapped, matching Ansible's fallback. Missing entirely
      # before - podman-diff setup case (real W3).
      chassis_type = begin
        File.read("/sys/class/dmi/id/chassis_type").strip
      rescue
        ""
      end
      form_factor = chassis_type.to_i?.try { |type_id| CHASSIS_TYPES[type_id]? } || "NA"
      facts["ansible_form_factor"] = form_factor

      # ansible_lvm - Ansible's LinuxHardware.get_lvm_facts: the plain
      # string "N/A" unless the vgs binary is on PATH AND the module runs as
      # root, and only then the lvs/vgs/pvs dicts. Reporting empty dicts
      # where real reports "N/A" is an extra block in buluma.debug's
      # `debug: var: vars` transcript (issue #2290).
      vgs_bin = find_fact_binary("vgs")
      if vgs_bin.nil? || LibC.geteuid != 0
        facts["ansible_lvm"] = "N/A"
      else
        lvm_options = ["--noheadings", "--nosuffix", "--units", "g", "--separator", ","]
        # lvs/vgs/pvs are independent and each costs a full process start
        # (tens of ms on a small VM), so all three run at once.
        vgs_out = Channel(String).new(1)
        lvs_out = Channel(String).new(1)
        pvs_out = Channel(String).new(1)
        lvs_bin = find_fact_binary("lvs")
        pvs_bin = find_fact_binary("pvs")
        spawn { vgs_out.send(capture(vgs_bin, lvm_options)) }
        spawn { lvs_out.send(lvs_bin ? capture(lvs_bin, lvm_options) : "") }
        spawn { pvs_out.send(pvs_bin ? capture(pvs_bin, lvm_options) : "") }
        vgs_text = vgs_out.receive
        vgs = {} of String => JSON::Any
        lvs = {} of String => JSON::Any
        pvs = {} of String => JSON::Any
        # Default column order, exactly what real parses: vgs is
        # "VG #PV #LV #SN Attr VSize VFree", lvs is
        # "LV VG Attr LSize ..." and pvs is "PV VG #Fmt #Attr PSize PFree".
        vgs_text.each_line do |line|
          fields = line.strip.split(",").map(&.strip)
          next if fields.size < 7
          vgs[fields[0]] = JSON::Any.new({
            "size_g"  => JSON::Any.new(fields[-2]),
            "free_g"  => JSON::Any.new(fields[-1]),
            "num_lvs" => JSON::Any.new(fields[2]),
            "num_pvs" => JSON::Any.new(fields[1]),
            "lvs"     => JSON::Any.new({} of String => JSON::Any),
          } of String => JSON::Any)
        end
        lvs_out.receive.each_line do |line|
          fields = line.strip.split(",").map(&.strip)
          next if fields.size < 4
          lvs[fields[0]] = JSON::Any.new({"size_g" => JSON::Any.new(fields[3]), "vg" => JSON::Any.new(fields[1])} of String => JSON::Any)
          if vg = vgs[fields[1]]?
            vg.as_h["lvs"].as_h[fields[0]] = JSON::Any.new({"size_g" => JSON::Any.new(fields[3])} of String => JSON::Any)
          end
        end
        pvs_out.receive.each_line do |line|
          fields = line.strip.split(",").map(&.strip)
          next if fields.size < 6
          pvs[lvm_mapper_device_name(fields[0])] = JSON::Any.new({
            "size_g" => JSON::Any.new(fields[4]),
            "free_g" => JSON::Any.new(fields[5]),
            "vg"     => JSON::Any.new(fields[1]),
          } of String => JSON::Any)
        end
        facts["ansible_lvm"] = {
          "lvs" => JSON::Any.new(lvs),
          "vgs" => JSON::Any.new(vgs),
          "pvs" => JSON::Any.new(pvs),
        } of String => JSON::Any
      end

      # ansible_device_links - Ansible's get_all_device_links(): every
      # link dir maps a DEVICE to the sorted list of link names resolving
      # to it, plus "masters" (a slave device -> the block devices that
      # list it under their own `slaves/`). Ansible has no "disks" key,
      # and its maps are device -> links rather than link -> device: the
      # old shape made ansible_device_links.ids['nvme0n1'] return the
      # device name where real returns its id list (buluma.debug's
      # `debug: var: vars`, issue #2287). Missing entirely before -
      # podman-diff setup case (real W3/W5). Hosts with no /dev/disk at
      # all still get the (empty) structure, like real.
      links = gather_device_links
      facts["ansible_device_links"] = links

      gather_device_facts(facts, links)
    end

    # Ansible's get_all_device_links(): /dev/disk/by-{id,uuid,label} each
    # map a device to the SORTED link names that resolve to it, and
    # "masters" maps a slave device to the block devices owning it
    # (get_all_device_owners reads /sys/block/<owner>/slaves/).
    def gather_device_links(
      dev_disk_dir : String = "/dev/disk",
      sysfs_block_dir : String = "/sys/block",
    ) : Hash(String, JSON::Any)
      {
        "ids"     => JSON::Any.new(device_link_map(File.join(dev_disk_dir, "by-id"))),
        "uuids"   => JSON::Any.new(device_link_map(File.join(dev_disk_dir, "by-uuid"))),
        "labels"  => JSON::Any.new(device_link_map(File.join(dev_disk_dir, "by-label"))),
        "masters" => JSON::Any.new(device_masters(sysfs_block_dir)),
      } of String => JSON::Any
    end

    # get_device_links(): a missing link dir is an empty map, not an
    # omission.
    private def device_link_map(dir : String) : Hash(String, JSON::Any)
      collected = {} of String => Array(String)
      if Dir.exists?(dir)
        Dir.each_child(dir) do |entry|
          target = resolve_link(File.join(dir, entry))
          next unless target
          name = File.basename(target)
          names = collected[name]? || [] of String
          names << entry
          collected[name] = names
        end
      end
      sorted_link_map(collected)
    end

    # get_all_device_owners(): keyed by the slave, valued by its owners.
    private def device_masters(sysfs_block_dir : String) : Hash(String, JSON::Any)
      collected = {} of String => Array(String)
      if Dir.exists?(sysfs_block_dir)
        Dir.each_child(sysfs_block_dir) do |device|
          slaves = File.join(sysfs_block_dir, device, "slaves")
          next unless Dir.exists?(slaves)
          Dir.each_child(slaves) do |slave|
            owners = collected[slave]? || [] of String
            owners << device
            collected[slave] = owners
          end
        end
      end
      sorted_link_map(collected)
    end

    private def sorted_link_map(collected : Hash(String, Array(String))) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      collected.each do |device, names|
        result[device] = JSON::Any.new(names.sort.map { |link| JSON::Any.new(link) })
      end
      result
    end

    private def resolve_link(path : String) : String?
      File.realpath(path)
    rescue
      nil
    end

    # Block-device facts - the `ansible_devices` dict (keyed by device name)
    # ansible-core's Linux hardware collector ALWAYS populates by
    # scanning /sys/block/*. Found via Tecnativa.hetzner_rescue_installimage's
    # templates/autosetup.j2 (`{% for device in ansible_devices if
    # device.startswith("sd") ... %}`): with the fact never set, the loop died
    # with "can't iterate over undefined" and killed the role's "configure
    # installation" task, which Ansible completes (iterating a missing
    # fact is never the case there - its setup module defines the key even as
    # an empty dict). Deliberately NOT conditioned on non-empty, unlike
    # ansible_mounts above: templates need the key to exist and be iterable
    # even when the scan finds nothing (minimal containers) - making it
    # omit-when-empty would reintroduce exactly this bug.
    def gather_device_facts(
      facts,
      links : Hash(String, JSON::Any)? = nil,
      sysfs_block_dir : String = "/sys/block",
      dev_disk_dir : String = "/dev/disk",
      probe_tools : Bool = true,
      pcidata : String? = nil,
      sg_inq : String? = nil,
    )
      link_map = links || gather_device_links(dev_disk_dir, sysfs_block_dir)
      devices = {} of String => JSON::Any
      pcidata = lspci_database if probe_tools
      sg_inq = find_fact_binary("sg_inq") if probe_tools

      begin
        Dir.each_child(sysfs_block_dir) do |name|
          # Ansible's DEVICE_EXCLUDE_PATTERNS skips loopback and ram
          # devices entirely.
          next if name.starts_with?("loop") || name.starts_with?("ram")

          devices[name] = JSON::Any.new(
            device_fact(name, link_map, sysfs_block_dir, dev_disk_dir, pcidata, sg_inq))
        end
      rescue
        # No /sys/block at all (non-Linux, exotic container) - devices
        # stays {} and still gets set below.
      end

      # See the comment above: even {} must be set, never omitted.
      facts["ansible_devices"] = devices
    end

    # One entry of get_device_facts(), key for key: every sysfs attribute
    # it reads is carried even when absent (as null), and the attribute
    # TYPES are its own - sysfs numbers stay strings except where ansible
    # falls back to a literal default, which is why "sectorsize" is
    # "512" on a disk but 512 on its partitions.
    private def device_fact(
      name : String,
      links : Hash(String, JSON::Any),
      sysfs_block_dir : String,
      dev_disk_dir : String,
      pcidata : String?,
      sg_inq : String?,
    ) : Hash(String, JSON::Any)
      entry = File.join(sysfs_block_dir, name)
      sysdir = resolve_link(entry) || entry
      queue = File.join(sysdir, "queue")

      dev = {} of String => JSON::Any
      dev["virtual"] = JSON::Any.new(virtual_device?(entry, sysdir) ? 1_i64 : 0_i64)
      dev["links"] = JSON::Any.new(device_link_lists(name, links))
      {"vendor", "model", "sas_address", "sas_device_handle"}.each do |key|
        dev[key] = fact_file_value(File.join(sysdir, "device", key))
      end
      if serial = device_serial(name, sysdir, sg_inq)
        dev["serial"] = JSON::Any.new(serial)
      end
      dev["removable"] = fact_file_value(File.join(sysdir, "removable"))
      dev["support_discard"] = support_discard_value(queue)
      if wwn = device_wwn(name, dev_disk_dir)
        dev["wwn"] = JSON::Any.new(wwn)
      end
      dev["partitions"] = JSON::Any.new(device_partitions(name, sysdir, dev_disk_dir, links))
      dev["rotational"] = fact_file_value(File.join(queue, "rotational"))
      dev["scheduler_mode"] = JSON::Any.new(scheduler_mode(queue))

      sectorsize = block_sectorsize(queue)
      sectors = block_sectors(File.join(sysdir, "size"), sectorsize)
      dev["sectorsize"] = sectorsize
      dev["sectors"] = JSON::Any.new(sectors)
      dev["size"] = JSON::Any.new(bytes_to_human(sectors * fact_int(sectorsize)))
      dev["host"] = JSON::Any.new(device_host(sysdir, pcidata))
      dev["holders"] = JSON::Any.new(device_holders(sysdir))
      dev
    end

    # get_file_content(): the trimmed content, or the default when the
    # file is missing or empty. Ansible's device facts read every sysfs
    # attribute this way, so the value is a STRING even when numeric.
    private def fact_file_value(path : String, default : JSON::Any = JSON::Any.new(nil)) : JSON::Any
      value = read_trimmed(path)
      return default if value.nil? || value.empty?
      JSON::Any.new(value)
    end

    private def fact_int(value : JSON::Any) : Int64
      case raw = value.raw
      when Int64  then raw
      when String then raw.to_i64? || 0_i64
      else             0_i64
      end
    end

    # get_device_facts(): a symlinked /sys/block entry IS the virtual one
    # (1); a real directory there only means a physical device when it
    # carries a `device` child.
    private def virtual_device?(entry : String, sysdir : String) : Bool
      return true if File.symlink?(entry)
      Dir.children(sysdir).any? { |child| child.includes?("device") }
    rescue
      true
    end

    # The per-device `links` subdict is filled from the same maps
    # ansible_device_links carries, with [] for a link type the device has
    # no entry under. The order is the one real emits, which is
    # get_all_device_links()'s own dict order (ids, uuids, labels,
    # masters, linux.py iterates it with iteritems), not alphabetical -
    # the order is visible in any transcript that prints the device dict,
    # e.g. rhel9_stig's `loop: "{{ ansible_facts['devices'] | dict2items }}"`
    # item line (round29939660).
    private def device_link_lists(device : String, links : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      {"ids", "uuids", "labels", "masters"}.each do |kind|
        list = links[kind]?.try(&.as_h?).try { |map| map[device]? }
        result[kind] = list.nil? ? JSON::Any.new([] of JSON::Any) : list
      end
      result
    end

    # `lspci -D` output, the table get_device_facts() names a device's
    # controller from; nil when lspci is not installed, which leaves every
    # `host` empty exactly like real does there.
    private def lspci_database : String?
      binary = find_fact_binary("lspci")
      binary ? capture(binary, ["-D"]) : nil
    end

    # ansible's device `host`: the lspci line for the PCI address in the
    # device's sysfs path, "" when either side is missing. The address is
    # the LAST one in the path (a greedy `.+` in real's regex): a disk
    # behind a PCIe bridge belongs to the bridge's endpoint, not the
    # bridge.
    private def device_host(sysdir : String, pcidata : String?) : String
      return "" unless pcidata
      matched = sysdir.match(/\A.+\/([a-f0-9]{4}:[a-f0-9]{2}:[0|1][a-f0-9]\.[0-7])\//)
      return "" unless matched
      pciid = matched[1]
      pcidata.each_line do |line|
        found = line.match(/\A#{Regex.escape(pciid)}\s(.*)\z/)
        return found[1] if found
      end
      ""
    end

    # sg_inq wins when installed (and its miss is final - ansible does not
    # fall back to sysfs then); otherwise /sys/block/<dev>/device/serial.
    # An empty serial never becomes a key.
    private def device_serial(name : String, sysdir : String, sg_inq : String?) : String?
      if sg_inq
        output = capture(sg_inq, ["/dev/#{name}"])
        return output.match(/(?:Unit serial|Serial) number:\s+(\w+)/).try(&.[1]?)
      end
      serial = read_trimmed(File.join(sysdir, "device", "serial"))
      serial unless serial.nil? || serial.empty?
    end

    # discard_max_hw_bytes == "0" means the device cannot discard at all,
    # so the fact reads "0" rather than the granularity.
    private def support_discard_value(queue : String) : JSON::Any
      return JSON::Any.new("0") if read_trimmed(File.join(queue, "discard_max_hw_bytes")) == "0"
      fact_file_value(File.join(queue, "discard_granularity"))
    end

    # Only wwn-* id links name a WWN, and only their basename comparison
    # counts (get_device_facts' devs_wwn map).
    private def device_wwn(name : String, dev_disk_dir : String) : String?
      dir = File.join(dev_disk_dir, "by-id")
      return nil unless Dir.exists?(dir)
      Dir.each_child(dir) do |entry|
        next unless entry.starts_with?("wwn-")
        target = resolve_link(File.join(dir, entry))
        next unless target && File.basename(target) == name
        return entry[4..]
      end
      nil
    rescue
      nil
    end

    # The bracketed entry of /sys/block/<dev>/queue/scheduler is the active
    # one ("[none] mq-deadline" -> "none"); "" when unreadable.
    private def scheduler_mode(queue : String) : String
      scheduler = read_trimmed(File.join(queue, "scheduler"))
      return "" unless scheduler
      scheduler.match(/.*?\[(.*)\]/).try(&.[1]?) || ""
    end

    # logical_block_size, else the 512-byte hardware sector size: the
    # disk-level file is a string, the partition-level fallback an int.
    private def block_sectorsize(queue : String) : JSON::Any
      logical = fact_file_value(File.join(queue, "logical_block_size"))
      return logical unless logical.raw.nil?
      fact_file_value(File.join(queue, "hw_sector_size"), JSON::Any.new(512_i64))
    end

    # sysfs /size counts 512-byte blocks; ansible rescales by the device's
    # real sectorsize (identical to the raw count for 512-byte sectors).
    private def block_sectors(size_path : String, sectorsize : JSON::Any) : Int64
      raw = fact_int(fact_file_value(size_path, JSON::Any.new(0_i64)))
      divisor = fact_int(sectorsize)
      divisor = 512_i64 if divisor <= 0
      raw * 512_i64 // divisor
    end

    # get_holders(): only dm-* slaves count, named by their
    # /sys/block/<dev>/holders/<dm-N>/dm/name when readable.
    private def device_holders(sysdir : String) : Array(JSON::Any)
      holders = [] of JSON::Any
      dir = File.join(sysdir, "holders")
      return holders unless Dir.exists?(dir)
      Dir.each_child(dir) do |folder|
        next unless folder.starts_with?("dm-")
        name = read_trimmed(File.join(dir, folder, "dm", "name"))
        holders << JSON::Any.new(name.nil? || name.empty? ? folder : name)
      end
      holders
    end

    # get_device_facts()' partition loop: children of the device's sysfs
    # dir named <disk>[p]<N>, each carrying the same links/holders shape as
    # its parent plus start/sectorsize/sectors/size/uuid.
    private def device_partitions(
      diskname : String,
      sysdir : String,
      dev_disk_dir : String,
      links : Hash(String, JSON::Any),
    ) : Hash(String, JSON::Any)
      partitions = {} of String => JSON::Any
      begin
        Dir.each_child(sysdir) do |folder|
          matched = folder.match(/(#{Regex.escape(diskname)}[p]?\d+)/)
          next unless matched
          partname = matched[1]
          partitions[partname] = JSON::Any.new(
            device_partition(partname, File.join(sysdir, partname), dev_disk_dir, links))
        end
      rescue
      end
      partitions
    end

    private def device_partition(
      partname : String,
      part_sysdir : String,
      dev_disk_dir : String,
      links : Hash(String, JSON::Any),
    ) : Hash(String, JSON::Any)
      part = {} of String => JSON::Any
      part["links"] = JSON::Any.new(device_link_lists(partname, links))
      part["start"] = fact_file_value(File.join(part_sysdir, "start"), JSON::Any.new(0_i64))
      sectorsize = block_sectorsize(File.join(part_sysdir, "queue"))
      sectors = block_sectors(File.join(part_sysdir, "size"), sectorsize)
      part["sectorsize"] = sectorsize
      part["sectors"] = JSON::Any.new(sectors)
      part["size"] = JSON::Any.new(bytes_to_human(sectors * fact_int(sectorsize)))
      part["uuid"] = partition_uuid(partname, dev_disk_dir)
      part["holders"] = JSON::Any.new(device_holders(part_sysdir))
      part
    end

    # get_partition_uuid(): the by-uuid link resolving to the partition's
    # device node, null when it has none.
    private def partition_uuid(partname : String, dev_disk_dir : String) : JSON::Any
      dir = File.join(dev_disk_dir, "by-uuid")
      return JSON::Any.new(nil) unless Dir.exists?(dir)
      node = File.join(File.dirname(dev_disk_dir), partname)
      Dir.each_child(dir) do |uuid|
        return JSON::Any.new(uuid) if resolve_link(File.join(dir, uuid)) == node
      end
      JSON::Any.new(nil)
    rescue
      JSON::Any.new(nil)
    end

    # Ansible renders device/partition sizes as human strings
    # ("111.79 GB") through bytes_to_human() - 1024-based units, two
    # decimals, starting from bytes.
    private def bytes_to_human(bytes : Int64) : String
      units = ["B", "KB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
      size = bytes.to_f
      unit = 0
      while size >= 1024 && unit < units.size - 1
        size /= 1024
        unit += 1
      end
      sprintf("%.2f %s", size, units[unit])
    end

    # Mount facts - a list of dicts, one per mounted filesystem, matching
    # Ansible's ansible_mounts shape. Ansible's own collector
    # (hardware/linux.py get_mount_facts) reads /etc/mtab (falling back to
    # /proc/mounts) and keeps every column of a line - device, mountpoint,
    # fstype and `options`, plus the `dump`/`passno` numbers - then merges
    # os.statvfs() stats and the device's UUID. Entries built from
    # /proc/self/mountinfo instead carried a truncated `opts` key (per-mount
    # flags only, superblock options missing, no dump/passno/uuid), so every
    # role looping over ansible_mounts printed a different dict
    # (RedHatOfficial.rhel9_cis_server_l1, issue #2280).
    def gather_mount_facts(facts)
      mounts = [] of Hash(String, Int64 | String)
      uuids = gather_mount_uuids
      bind_mounts = bind_mount_targets

      mtab = File.exists?("/etc/mtab") ? "/etc/mtab" : "/proc/mounts"
      begin
        File.read_lines(mtab).each do |line|
          # mtab / proc-mounts format:
          # device mountpoint fstype options dump passno
          fields = line.split(" ").map { |field| unescape_mount_field(field) }
          next if fields.size < 4

          device, mountpoint, fstype, options = fields[0], fields[1], fields[2], fields[3]

          # Ansible's own device-path filter (hardware/linux.py
          # get_mount_facts): a mount only counts when its device looks
          # like a local device path ("/", "\\" prefix) or an NFS
          # export (":/" in device), and never when fstype is "none".
          # In a container every mount device is overlay/proc/tmpfs/
          # udev etc, so live-verified real setup reports an EMPTY
          # ansible_mounts there despite /proc/mounts listing 150+
          # entries - without this filter krikri reported all of them.
          next unless real_mount_device_kept?(device, fstype)

          # A bind mount's options gain a ",bind" tail: findmnt marks the
          # source of a bind mount with a [...] suffix, which /proc/mounts
          # cannot show (buluma.debug's transcript printed the options
          # without it, issue #2290).
          if bind_mounts.includes?(mountpoint) && !options.matches?(/.*bind.*"/)
            options = "#{options},bind"
          end

          entry = {
            "mount"   => mountpoint,
            "device"  => device,
            "fstype"  => fstype,
            "options" => options,
            "dump"    => fields[4]?.try(&.to_i64?) || 0_i64,
            "passno"  => fields[5]?.try(&.to_i64?) || 0_i64,
          } of String => Int64 | String
          entry.merge!(gather_mount_space_stats(mountpoint))
          entry["uuid"] = uuids[device]? || udevadm_mount_uuid(device)
          mounts << entry
        end
      rescue
        # Nothing - leave mounts empty rather than fail the whole gather.
      end

      # Ansible ALWAYS carries the ansible_mounts key once the
      # hardware/mounts family ran - even when the keep-filter leaves the
      # list empty (in a container Ansible's own device-path filter drops
      # every entry but the key stays, as an empty list; podman-diff
      # setup_edge_cases W3/W5 diff on the missing KEY, facts_len off by
      # one, not on the entries). Omitting it instead made any
      # `ansible_mounts | default([])` template agree while a strict
      # `ansible_facts['ansible_mounts']` read failed here where real
      # succeeds.
      facts["ansible_mounts"] = mounts
    end

    # Ansible's own keep-or-skip rule for a mount's device field
    # (hardware/linux.py get_mount_facts, live-verified): local device
    # paths ("/dev/...", "/...") and NFS-style exports ("host:/path")
    # are kept; pseudo-filesystem devices (overlay, proc, tmpfs, udev,
    # cgroup, ...) are dropped, as is any fstype of exactly "none".
    # Deliberately NOT private: the podman-diff setup_edge_cases_v2 FS3
    # divergence (Ansible reports an empty ansible_mounts inside a
    # container, krikri reported every /proc/mountinfo entry) is pinned
    # per-rule in facts_mount_network_scoping_spec.cr against this.
    def real_mount_device_kept?(device : String, fstype : String) : Bool
      return false if fstype == "none"
      device.starts_with?('/') || device.starts_with?('\\') || device.includes?(":/")
    end

    # Ansible's _find_bind_mounts: findmnt prints a bind mount's SOURCE with
    # the original path in brackets, so every line whose source matches
    # `.*\]` names a bind mount (by its TARGET).
    private def bind_mount_targets : Array(String)
      findmnt = find_fact_binary("findmnt")
      return [] of String unless findmnt
      targets = [] of String
      capture(findmnt, ["--list", "--noheadings", "--notruncate"]).each_line do |line|
        fields = line.split
        next if fields.size < 2
        targets << fields[0] if fields[1].matches?(/.*\]/)
      end
      targets
    rescue
      [] of String
    end

    # Ansible's `_lsblk_uuid`: one `lsblk --list --noheadings --paths
    # --output NAME,UUID --exclude 2` run, first entry per device wins
    # (hardware/linux.py _run_lsblk/_lsblk_uuid).
    private def gather_mount_uuids : Hash(String, String)
      uuids = {} of String => String
      lsblk = Process.find_executable("lsblk")
      return uuids unless lsblk
      output = IO::Memory.new
      status = Process.run(lsblk,
        ["--list", "--noheadings", "--paths", "--output", "NAME,UUID", "--exclude", "2"],
        output: output, error: Process::Redirect::Close) rescue nil
      return uuids unless status.try(&.success?)
      output.to_s.each_line do |lsblk_line|
        stripped = lsblk_line.strip
        next if stripped.empty?
        fields = stripped.split(/\s+/)
        next if fields.size < 2
        device = fields[0..-2].join(" ")
        next if uuids.has_key?(device)
        uuids[device] = fields[-1]
      end
      uuids
    end

    # Ansible's `_udevadm_uuid`, the fallback for a device lsblk does not
    # list (a directory behind an ecryptfs mount, for one). Its own "no
    # idea" answer is the literal string "N/A", and so is ours.
    private def udevadm_mount_uuid(device : String) : String
      udevadm = Process.find_executable("udevadm")
      return "N/A" unless udevadm
      output = IO::Memory.new
      status = Process.run(udevadm, ["info", "--query", "property", "--name", device],
        output: output, error: Process::Redirect::Close) rescue nil
      return "N/A" unless status.try(&.success?)
      if match = output.to_s.match(/ID_FS_UUID=(.*)\n/)
        match[1]
      else
        "N/A"
      end
    end

    # mtab escapes characters that would break its one-line-per-mount
    # format (a space in a mountpoint becomes `\040`); ansible decodes
    # every field with OCTAL_ESCAPE_RE (`\\[0-9]{3}`) before using it.
    private def unescape_mount_field(field : String) : String
      field.gsub(/\\[0-9]{3}/) do |match|
        begin
          match[1..].to_i(8).chr.to_s
        rescue
          match
        end
      end
    end

    # Ansible's own `ansible_facts['mounts']` entries always include
    # space/inode statistics (`size_total`/`size_available`/`block_size`/
    # `block_total`/`block_available`/`block_used`/`inode_total`/
    # `inode_available`/`inode_used`, from `os.statvfs()` on each mountpoint)
    # alongside mount/device/fstype/options - this plugin only ever populated
    # the latter, so any role reading the former (robertdebock.diskspace's
    # whole purpose: `item.size_available | int >= kilobytes_available | int`)
    # saw an undefined field and either crashed or - worse - silently never
    # actually checked anything, since the role's own `when: mount.name ==
    # item.mount` guard still matched the real mountpoint correctly; the
    # comparison inside the assert is what broke. Reads statvfs(2) directly
    # through LibC (declared at the top of this file next to uname) instead
    # of forking a `stat -f` subprocess per mount - identical numbers, just
    # fetched via a syscall instead of a subprocess. Same fields Ansible's
    # own `get_mount_size` (facts/utils.py) reads, in the same terms:
    #   size_total      f_frsize * f_blocks
    #   size_available  f_frsize * f_bavail
    #   block_size      f_bsize (NOT f_frsize; they differ on some
    #                   filesystems, e.g. network ones)
    #   block_total     f_blocks
    #   block_available f_bavail
    #   block_used      block_total - block_available (ansible subtracts the
    #                   non-root-available count, not f_bfree, which is why
    #                   an ext4 root with reserved blocks reports a smaller
    #                   free figure than `df` does)
    #   inode_total     f_files
    #   inode_available f_favail
    #   inode_used      inode_total - inode_available
    def gather_mount_space_stats(mountpoint : String) : Hash(String, Int64 | String)
      buf = LibC::Statvfs.new
      return {} of String => Int64 | String unless LibC.statvfs(mountpoint, pointerof(buf)) == 0

      block_unit = buf.f_frsize.to_i64
      block_size = buf.f_bsize.to_i64
      block_total = buf.f_blocks.to_i64
      block_available = buf.f_bavail.to_i64
      inode_total = buf.f_files.to_i64
      inode_available = buf.f_favail.to_i64

      # Ansible's own ansible_mounts entries carry the space/inode
      # stats as INTEGERS, not strings - roles do real arithmetic on them
      # (`{{ (mnt.size_total / 1024 / 1024 / 1024) | round(1) }}`,
      # mullholland.motd's motd.j2, round 300197), which failed with
      # the engine's "Both operators need to be numeric" while the values
      # were strings. The dict's own String fields (mount/device/fstype/
      # options/uuid) stay strings.
      {
        "size_total"      => block_unit * block_total,
        "size_available"  => block_unit * block_available,
        "block_size"      => block_size,
        "block_total"     => block_total,
        "block_available" => block_available,
        "block_used"      => block_total - block_available,
        "inode_total"     => inode_total,
        "inode_available" => inode_available,
        "inode_used"      => inode_total - inode_available,
      } of String => Int64 | String
    end

    def gather_python_facts(facts, interpreter_override : String? = nil)
      # Ansible's PythonFactCollector exposes ansible_facts['python'] as
      # a single nested dict (version/version_info/executable/
      # has_sslcontext/type), gathered by asking the interpreter to
      # introspect itself (like Ansible's own collector, which runs
      # inside Python) rather than re-deriving each field by shelling
      # out separately. Real's setup module runs UNDER the interpreter
      # its discovery (or the host's ansible_python_interpreter)
      # resolved, so sys.executable is that path, not whatever a bare
      # `python3` resolves to; gather() threads it down here, and the
      # find_executable fallback remains for direct callers.
      python_bin = interpreter_override || Process.find_executable("python3") || Process.find_executable("python")
      return unless python_bin

      script = <<-PY
        import json, sys
        vi = sys.version_info
        print(json.dumps({
            "major": vi[0], "minor": vi[1], "micro": vi[2],
            "releaselevel": vi[3], "serial": vi[4],
            "version_info": list(vi),
            "executable": sys.executable,
            "has_sslcontext": True,
            "type": getattr(sys, "subversion", [getattr(sys, "implementation", type("", (), {"name": None})).name])[0],
        }))
        PY

      raw = capture_merged(python_bin, ["-S", "-c", script])
      parsed = (JSON.parse(raw).as_h? rescue nil)
      return unless parsed

      facts["ansible_python"] = {
        "version" => JSON::Any.new({
          "major"        => JSON::Any.new(parsed["major"].as_i64),
          "minor"        => JSON::Any.new(parsed["minor"].as_i64),
          "micro"        => JSON::Any.new(parsed["micro"].as_i64),
          "releaselevel" => parsed["releaselevel"],
          "serial"       => JSON::Any.new(parsed["serial"].as_i64),
        } of String => JSON::Any),
        "version_info"   => parsed["version_info"],
        "executable"     => parsed["executable"],
        "has_sslcontext" => parsed["has_sslcontext"],
        "type"           => parsed["type"],
      } of String => JSON::Any

      # Ansible also exposes a separate flat `ansible_python_version`
      # ("major.minor.micro", e.g. "3.10.12") alongside the nested `ansible_python`
      # dict above - both co-exist in real `setup` output. Found benchmarking
      # robertdebock/prometheus.prometheus.alertmanager round 134:
      # prometheus.prometheus's own `_common_dependencies` var does
      # `ansible_facts['python_version'] is version('3', '<')` to pick
      # python-apt vs python3-apt - with this fact missing entirely, the
      # version test compared against the engine's `Undefined` sentinel and
      # silently evaluated true, always picking the wrong (nonexistent on
      # modern Ubuntu) `python-apt` package name.
      facts["ansible_python_version"] = "#{parsed["major"]}.#{parsed["minor"]}.#{parsed["micro"]}"

      # No ansible_python_interpreter fact here, for a local connection
      # either: 0.9.652 set it because a genuine ansible_connection: local
      # target was believed to carry it, and ansible-core 2.21.6 does not.
      # `clean_facts` strips every `ansible_.*_interpreter` key (it is a
      # MAGIC_VARIABLE_MAPPING name) BEFORE the facts are namespaced, so
      # real's `ansible_facts` never holds a `python_interpreter` key and
      # the flat var only exists where a variable layer defines it. The
      # one place real seeds that layer itself is the implicit localhost
      # (`_create_implicit_localhost`), which inventory_parser mirrors -
      # live-verified vs 2.21.6: with `connection: local` (keyword or
      # inventory) and no pinned interpreter, `ansible_python_interpreter
      # is defined` answers False while `discovered_interpreter_python`
      # and `ansible_facts.python.executable` both carry the discovered
      # path (buluma.debug's `debug: var: vars`, issue #2291).
    end

    def gather_user_facts(facts)
      # Ansible's setup derives these from getpwuid(getuid()), NOT from
      # the environment - and the difference is observable: the facts plugin
      # runs remotely inside a non-login SSH shell where USER/HOME/SHELL are
      # frequently unset, so the ENV lookups silently skipped ansible_user_id/
      # _dir/_shell entirely on remote hosts (buluma.ara_api's own
      # `ara_api_root_dir: "{{ ansible_facts['user_dir'] }}/.ara"` default then
      # hard-failed with 'ara_api_root_dir' is undefined remotely while the
      # identical playbook ran clean locally, round 190). ENV only fills a
      # fact the passwd entry somehow lacks.
      if pw = passwd_entry(LibC.getuid)
        apply_passwd_facts(facts, pw)
      end

      if user = ENV["USER"]?
        facts["ansible_user_id"] ||= user
      end

      facts["ansible_user_uid"] = LibC.getuid.to_i64
      facts["ansible_user_gid"] = LibC.getgid.to_i64

      # Ansible's UserFactCollector reports the real AND effective ids
      # alongside these (ansible_real_user_id/ansible_real_group_id from
      # getuid(2)/getgid(2), ansible_effective_user_id/ansible_effective_
      # group_id from geteuid(2)/getegid(2)) - all four live in real min
      # output (podman-diff setup case, real W2), and the effective ids are
      # the standard root check (`when: ansible_effective_user_id == 0`);
      # with them never set that gate died with "'ansible_effective_user_id'
      # is undefined" while Ansible just skipped the task.
      facts["ansible_real_user_id"] = LibC.getuid.to_i64
      facts["ansible_effective_user_id"] = LibC.geteuid.to_i64
      facts["ansible_real_group_id"] = LibC.getgid.to_i64
      facts["ansible_effective_group_id"] = LibC.getegid.to_i64

      if home = ENV["HOME"]?
        facts["ansible_user_dir"] ||= home
      end

      if shell = ENV["SHELL"]?
        facts["ansible_user_shell"] ||= shell
      end
    end

    # Copies one passwd entry into the user facts. Kept separate from the
    # lookup so a spec can hand it an entry whose pointers are NULL - which
    # is exactly the shape that crashed every `ansible_connection=local`
    # fact gather on macOS (issue #1544).
    def apply_passwd_facts(facts : FactSet, pw : LibC::Passwd) : Nil
      # Every pointer here can be NULL on some platform (CPython's own pwd
      # module reads bionic's NULL pw_gecos as ''), and Ansible copies each
      # pw_* field verbatim - it does not split pw_gecos on commas - so a
      # missing field has to fall through to the ENV lookups instead of
      # raising "Cannot create a string with a null pointer".
      if name = c_string_or_nil(pw.pw_name)
        facts["ansible_user_id"] ||= name
      end
      if dir = c_string_or_nil(pw.pw_dir)
        facts["ansible_user_dir"] ||= dir
      end
      if shell = c_string_or_nil(pw.pw_shell)
        facts["ansible_user_shell"] ||= shell
      end
      if gecos = c_string_or_nil(pw.pw_gecos)
        facts["ansible_user_gecos"] ||= gecos
      end
    end

    # The passwd entry for *uid*, or nil when there is none.
    #
    # The struct layout comes from the stdlib's own per-platform `c/pwd`
    # rather than being hand-written: the glibc layout used here until
    # issue #1544 puts pw_gecos/pw_dir/pw_shell straight after pw_gid, while
    # macOS (and the BSDs) insert pw_change/pw_class/pw_expire between them.
    # Reading a macOS entry through the glibc view landed pw_dir on pw_class,
    # which getpwuid leaves NULL for ordinary accounts, so every local gather
    # died with "Cannot create a string with a null pointer (while gathering
    # user_facts)". getpwuid_r (not getpwuid) also keeps the entry in
    # caller-owned storage, so the concurrently running fact families cannot
    # see shared static passwd storage change underneath them.
    def passwd_entry(uid : LibC::UidT) : LibC::Passwd?
      buffer_size = 16 * 1024
      loop do
        buffer = Bytes.new(buffer_size)
        entry = uninitialized LibC::Passwd
        result = Pointer(LibC::Passwd).null
        error = LibC.getpwuid_r(uid, pointerof(entry),
          buffer.to_unsafe, buffer.size, pointerof(result))
        return entry if result
        # ERANGE means the entry (or its strings) did not fit; everything
        # else - notably ENOENT for a uid with no passwd entry - is final.
        return nil unless error == Errno::ERANGE.value
        buffer_size *= 4
        return nil if buffer_size > 1024 * 1024
      end
    end

    private def c_string_or_nil(ptr : UInt8*) : String?
      ptr.null? ? nil : String.new(ptr)
    end

    # Ansible's EnvFactCollector copies os.environ wholesale, so ansible_env
    # carries every variable the module process inherited (SSH_CLIENT,
    # LS_COLORS, PWD, `_`, shell functions exported as BASH_FUNC_*=, ...),
    # not a fixed shortlist. juju4.lxdconfigure prints the whole dict and
    # compares it byte for byte against ansible, so a shortlist diverges as
    # soon as the session exports anything outside it.
    def gather_environment_facts(facts, ssh_session : SshSession? = nil)
      env = {} of String => String

      ENV.each do |key, value|
        env[key] = value
      end

      apply_ssh_session_environment(env, ssh_session) if ssh_session
      facts["ansible_env"] = env unless env.empty?
    end

    # The entries a remote gather has to report the way real's ssh session
    # presents them, because this transport's own values name THIS engine's
    # internals instead: `_` is the plugin binary the transport exec'd where
    # real's shell chain leaves its own value, and SSH_TTY is missing
    # entirely because this channel carries no pty (issue #2302 -
    # buluma.debug's whole-scope dump printed both).
    def apply_ssh_session_environment(env : Hash(String, String), session : SshSession) : Nil
      if underscore = session.underscore
        env["_"] = underscore
      end
      if pty = session.pty_name
        env["SSH_TTY"] = pty
      end
    end

    # /proc/cmdline facts - Ansible's CmdLineFactCollector
    # part of real min output
    # (podman-diff setup case, real W2): ansible_cmdline collapses
    # duplicate keys (later token wins), ansible_proc_cmdline turns them
    # into lists, and a flag without "=" is True. Empty/missing
    # /proc/cmdline sets NEITHER key (Ansible's collector returns {} and
    # skips both facts).
    def gather_cmdline_facts(facts)
      data = begin
        File.read("/proc/cmdline").strip
      rescue
        ""
      end
      return if data.empty?

      facts["ansible_cmdline"] = parse_cmdline(data, false)
      facts["ansible_proc_cmdline"] = parse_cmdline(data, true)
    end

    def parse_cmdline(data : String, multi : Bool) : Hash(String, JSON::Any)
      parsed = {} of String => JSON::Any
      data.split.each do |piece|
        key, _, value = piece.partition("=")
        if value.empty? && !piece.ends_with?("=")
          parsed[key] = JSON::Any.new(true)
        elsif multi && (existing = parsed[key]?)
          list = existing.as_a? || [existing]
          list << JSON::Any.new(value)
          parsed[key] = JSON::Any.new(list)
        else
          parsed[key] = JSON::Any.new(value)
        end
      end
      parsed
    end

    # ansible_dns - Ansible's DnsFactCollector
    # over /etc/resolv.conf: nameserver
    # lines append to "nameservers", domain/search/sortlist as
    # scalar/list, options as key:value or bare-True flags. The KEY is
    # always set - an empty/comment-only resolv.conf yields {}, never an
    # absent ansible_dns (real min output carries it on every host,
    # podman-diff setup case).
    def gather_dns_facts(facts)
      content = begin
        File.read("/etc/resolv.conf")
      rescue
        ""
      end
      facts["ansible_dns"] = parse_dns_content(content)
    end

    def parse_dns_content(content : String) : Hash(String, JSON::Any)
      dns = {} of String => JSON::Any
      content.each_line do |line|
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?('#') || stripped.starts_with?(';')
        tokens = stripped.split
        next if tokens.empty?
        case tokens[0]
        when "nameserver"
          nameservers = dns["nameservers"]?.try(&.as_a?) || [] of JSON::Any
          tokens[1..].each { |nameserver| nameservers << JSON::Any.new(nameserver) }
          dns["nameservers"] = JSON::Any.new(nameservers)
        when "domain"
          dns["domain"] = JSON::Any.new(tokens[1]) if tokens.size > 1
        when "search"
          dns["search"] = JSON::Any.new(tokens[1..].map { |token| JSON::Any.new(token) })
        when "sortlist"
          dns["sortlist"] = JSON::Any.new(tokens[1..].map { |token| JSON::Any.new(token) })
        when "options"
          options = {} of String => JSON::Any
          tokens[1..].each do |option|
            key, sep, value = option.partition(":")
            options[key] = sep.empty? ? JSON::Any.new(true) : JSON::Any.new(value)
          end
          dns["options"] = JSON::Any.new(options)
        end
      end
      dns
    end

    # ansible_system_capabilities / _enforced - Ansible's
    # SystemCapabilitiesFactCollector via `capsh --print`: a zero exit
    # makes the "Current:" line decide both ("=ep" -> "False" + [],
    # anything else -> "True" + its capability list, no Current line ->
    # "NA" + []); a missing binary or failed run leaves both at "N/A".
    # (issue #3411)
    def gather_system_capabilities_facts(facts)
      enforced = "N/A"
      capabilities : String | Array(String) = "N/A"
      if capsh = find_fact_binary("capsh")
        ok, output = capture_with_status(capsh, ["--print"])
        if ok
          enforced, capabilities = parse_capsh_capabilities(output)
        end
      end
      facts["ansible_system_capabilities_enforced"] = enforced
      facts["ansible_system_capabilities"] = capabilities
    end

    def parse_capsh_capabilities(output : String) : {String, Array(String)}
      enforced = "NA"
      capabilities = [] of String
      output.each_line do |line|
        next unless line.starts_with?("Current:")
        current = line.split(":", 2)[1]?.try(&.strip) || ""
        if current == "=ep"
          enforced = "False"
        else
          enforced = "True"
          raw = current.index('=').try { |equals| current[(equals + 1)..] } || current
          capabilities = raw.split(',').map(&.strip).reject(&.empty?)
        end
      end
      {enforced, capabilities}
    end

    # virtualization facts - Ansible's VirtualFactCollector runs under the
    # 'virtual' subset, which `!all` (min only) never selects (issue #2290).
    # virtualization facts - moved out of the min gatherers into their
    # own family: Ansible's VirtualFactCollector runs under the
    # 'virtual' subset, which `!all` (min only) never selects (real W2
    # min output has NO virtualization facts, W5 all does - podman-diff
    # setup case), so reporting them under min made this engine's `!all`
    # result diverge by two keys. The tech_guest/tech_host lists
    # Ansible also reports (as sets, serialized as lists) were missing
    # entirely.
    #
    # virtualization_role ("guest"/"host"/"NA") rides the same signal
    # walk: host-side checks (a loaded kvm module, /dev/kvm, /proc/xen
    # with control_d) claim "host" exactly like real's linux.py, so
    # a bare-metal host with kvm loaded reports kvm/host rather than
    # the guest-everywhere mapping the old probe answered
    # (round823, Ansible-Security-Compliance/rhel7-role-hipaa).
    def gather_virtualization_facts(facts)
      {% if flag?(:darwin) %}
        PluginHelpers::DarwinFacts.virtualization_facts.each do |key, value|
          facts["ansible_#{key}"] = darwin_fact_value(value)
        end
        return
      {% end %}
      virtual = detect_virtualization_facts
      facts["ansible_virtualization_type"] = virtual.type
      facts["ansible_virtualization_role"] = virtual.role
      facts["ansible_virtualization_tech_guest"] = virtual.guest_tech.to_a.sort
      facts["ansible_virtualization_tech_host"] = virtual.host_tech.to_a.sort
    end

    # ansible_is_chroot - Ansible's IsChrootFactCollector compares
    # /proc/1/root's resolved inode/device against /: same (the usual
    # case, PID 1 lives in this root) is False, different is True.
    # Missing entirely before - podman-diff setup case (real W5, all).
    def gather_is_chroot_fact(facts)
      is_chroot = false
      if File.exists?("/") && File.exists?("/proc/1/root")
        is_chroot = File.realpath("/proc/1/root") != File.realpath("/")
      end
      facts["ansible_is_chroot"] = is_chroot
    end

    # ansible_loadavg - Ansible's LoadAvgFactCollector, i.e. os.getloadavg:
    # the keys are 1m/5m/15m and the values are floats, which is exactly
    # what a `debug: var: vars` transcript pins (issue #2290).
    def gather_loadavg_facts(facts)
      loadavg = uninitialized StaticArray(Float64, 3)
      return unless LibC.getloadavg(loadavg.to_unsafe, 3) == 3
      facts["ansible_loadavg"] = {
        "1m"  => JSON::Any.new(loadavg[0]),
        "5m"  => JSON::Any.new(loadavg[1]),
        "15m" => JSON::Any.new(loadavg[2]),
      } of String => JSON::Any
    end

    # ansible_ssh_host_key_{algo}_public(+_keytype) - Ansible's
    # SshPubKeyFactCollector (ssh_pub_keys). Never implemented before -
    # znerol.ssh_kba round 5466303: the role's server-host-key chain reads
    # hostvars[..]["ansible_ssh_host_key_*"] behind `| default(False)`
    # guards, which all went false, collapsing
    # ssh_kba_server_host_names_and_keys to [] and skipping its
    # `| length > 0` include gate where ansible-playbook runs all six
    # loop items. (Round 5460170's depth-cap fix was real but masked this:
    # the loop ran empty for a different reason on every real host.)
    #
    # Mirrors the collector's exact walk: dirs in order
    # (/etc/ssh, /etc/openssh, /etc), algos (dsa, rsa, ecdsa, ed25519),
    # and - subtle - the early return fires PER FACT NAME, so an algo the
    # first dir lacked keeps falling through to the later dirs while the
    # algos it DID find stop the search immediately. A file that exists
    # but yields fewer than two whitespace-separated tokens is skipped
    # (real would raise mid-collection; no real .pub file does this).
    def gather_ssh_pub_keys_facts(facts, keydirs : Array(String) = SSH_PUB_KEY_DIRS)
      algos = %w[dsa rsa ecdsa ed25519]
      collected = Hash(String, String).new
      done = false
      keydirs.each do |keydir|
        break if done
        algos.each do |algo|
          factname = "ssh_host_key_#{algo}_public"
          if collected.has_key?(factname)
            done = true
            break
          end
          keydata = begin
            File.read("#{keydir}/ssh_host_#{algo}_key.pub").strip
          rescue
            nil
          end
          next if keydata.nil? || keydata.empty?
          parts = keydata.split
          next if parts.size < 2
          collected[factname] = parts[1]
          collected["#{factname}_keytype"] = parts[0]
        end
      end
      collected.each { |name, value| facts["ansible_#{name}"] = value }
    end

    # ansible_systemd.version / .features - Ansible's SystemdFactCollector
    # parses these from `systemctl --version`'s two lines (version number on
    # line 1, feature flags on line 2+). Roles gate systemd-feature-specific
    # config on the version (dev-sec's ssh_hardening and konstruktoid's
    # resolved.conf.j2 both do `ansible_facts.systemd.version | int >= N`).
    #
    # Gated on is_systemd_managed's own canaries (systemctl installed plus
    # an sd_booted canary directory), never on ansible_service_mgr, and it
    # is NOT part of the min bundle: real's minimal_gather_subset omits this
    # collector entirely, so `gather_subset: [network]` has no
    # ansible_systemd while `all` and an explicit `gather_subset: systemd`
    # both do (live-verified vs 2.21.6, issue #2379).
    def gather_systemd_facts(facts)
      return unless find_fact_binary("systemctl")
      return unless SYSTEMD_CANARY_DIRS.any? { |canary| File.exists?(canary) }

      version_output = capture("systemctl", ["--version"])
      return if version_output.empty?
      lines = version_output.lines
      first_line = lines[0]?
      return unless first_line
      version = first_line.split(" ")[1]?
      return unless version
      # version is int(systemctl --version's first field) in ansible
      # (facts/system/systemd.py), so a dump prints 252, not "252".
      systemd_facts = {} of String => String | Int64
      systemd_facts["version"] = version.to_i64? || version
      systemd_facts["features"] = lines[1..].join(" ").strip
      facts["ansible_systemd"] = systemd_facts
    end

    # ansible_fibre_channel_wwn - Ansible scans
    # /sys/class/fc_host/*/node_name + port_name ("0x..." strings); no FC
    # adapters (containers, most VMs) yields []. The KEY is still set
    # under the subset that selects it (real W5 carries it with [] on
    # hosts without FC hardware) - podman-diff setup case.
    def gather_fibre_channel_wwn_facts(facts)
      wwns = [] of String
      if Dir.exists?("/sys/class/fc_host")
        Dir.each_child("/sys/class/fc_host") do |host|
          %w[node_name port_name].each do |kind|
            value = begin
              File.read(File.join("/sys/class/fc_host", host, kind)).strip
            rescue
              ""
            end
            wwns << value unless value.empty?
          end
        end
      end
      facts["ansible_fibre_channel_wwn"] = wwns
    end

    # ansible_iscsi_iqn - Ansible reads the InitiatorName= line out
    # of /etc/iscsi/initiatorname.iscsi, defaulting to "" when the file
    # (or the entry) is absent. Missing entirely before - podman-diff
    # setup case (real W5).
    def gather_iscsi_fact(facts)
      iqn = ""
      if File.exists?("/etc/iscsi/initiatorname.iscsi")
        File.each_line("/etc/iscsi/initiatorname.iscsi") do |line|
          stripped = line.strip
          next if stripped.empty? || stripped.starts_with?('#')
          key, _, value = stripped.partition("=")
          iqn = value.strip if key.strip == "InitiatorName"
        end
      end
      facts["ansible_iscsi_iqn"] = iqn
    end

    # ansible_hostnqn - Ansible reads /etc/nvme/hostnqn ("" when
    # missing). Missing entirely before - podman-diff setup case (real
    # W5).
    def gather_hostnqn_fact(facts)
      hostnqn = begin
        File.read("/etc/nvme/hostnqn").strip
      rescue
        ""
      end
      facts["ansible_hostnqn"] = hostnqn
    end

    def gather_date_time_facts(facts)
      now = Time.utc
      local = now.to_local

      date_time = {} of String => String

      date_time["epoch"] = now.to_unix.to_s
      date_time["epoch_int"] = now.to_unix.to_s
      date_time["iso8601"] = now.to_s("%Y-%m-%dT%H:%M:%SZ")
      date_time["iso8601_micro"] = now.to_s("%Y-%m-%dT%H:%M:%S.%6NZ")
      date_time["iso8601_basic"] = local.to_s("%Y%m%dT%H%M%S%6N")
      date_time["iso8601_basic_short"] = local.to_s("%Y%m%dT%H%M%S")
      date_time["tz_offset"] = local.to_s("%z")
      # strftime %W: Monday-first week of year, days before the first Monday are week 00.
      week = (local.day_of_year - 1 + 7 - ((local.day_of_week.value + 6) % 7)) // 7
      date_time["weeknumber"] = week.to_s.rjust(2, '0')
      date_time["date"] = local.to_s("%Y-%m-%d")
      date_time["time"] = local.to_s("%H:%M:%S")
      date_time["year"] = local.year.to_s
      date_time["month"] = local.month.to_s.rjust(2, '0')
      date_time["day"] = local.day.to_s.rjust(2, '0')
      date_time["hour"] = local.hour.to_s.rjust(2, '0')
      date_time["minute"] = local.minute.to_s.rjust(2, '0')
      date_time["second"] = local.second.to_s.rjust(2, '0')
      date_time["weekday"] = local.to_s("%A")
      date_time["weekday_number"] = local.day_of_week.value.to_s

      tz = local.zone.name
      date_time["tz"] = tz unless tz.empty?

      # python time.tzname[1]: the DST abbreviation, which equals the standard
      # one for zones without DST (so "UTC" on UTC hosts).
      dst_name = tz
      {1, 7}.each do |month|
        zone = Time.local(local.year, month, 1).zone
        if zone.dst?
          dst_name = zone.name
          break
        end
      end
      date_time["tz_dst"] = dst_name

      facts["ansible_date_time"] = date_time
    end

    # fact_path - Ansible's local facts mechanism (LocalFactCollector).
    # Every *.fact file in *fact_path* (real default /etc/ansible/facts.d)
    # becomes a key under ansible_local, in glob-sorted order. Executable
    # files are RUN and their stdout parsed; the rest are read in place.
    # Content must parse as JSON, else as ini (section-REQUIRED - a bare
    # `key=value` with no [section] header is configparser's
    # MissingSectionHeaderError and yields the same "error loading facts
    # as JSON or ini - please check content:" error string Ansible stores
    # as the fact's value); unparseable content is stored as that error
    # string, never fatal. Every module.warn text appends to *warnings*
    # in file order; nil return means real's per-option configparser.Error
    # handler crashed the collector and ansible_local is omitted entirely
    # (issue #3412).
    def gather_local_facts(fact_path : String?, warnings : Array(String) = [] of String) : Hash(String, JSON::Any)?
      local = {} of String => JSON::Any
      return local if fact_path.nil? || fact_path.empty? || !Dir.exists?(fact_path)

      Dir.glob("#{fact_path}/*.fact").sort.each do |fact_file|
        fact_base = File.basename(fact_file).chomp(".fact")

        begin
          executable = File.info(fact_file).permissions.owner_execute?
        rescue e
          message = "Could not stat fact (#{fact_file}): #{python_os_error_message(e, fact_file)}"
          warnings << message
          local[fact_base] = JSON::Any.new(message)
          next
        end

        if executable
          err = IO::Memory.new
          out_io = IO::Memory.new
          begin
            status = Process.run(fact_file, shell: false, output: out_io, error: err)
            if status.exit_code != 0
              message = "Failure executing fact script (#{fact_file}), rc: #{status.exit_code}, err: #{err}"
              warnings << message
              local[fact_base] = JSON::Any.new(message)
              next
            end
            content = out_io.to_s
          rescue e
            message = "Could not execute fact script (#{fact_file}): #{python_os_error_message(e, fact_file)}"
            warnings << message
            local[fact_base] = JSON::Any.new(message)
            next
          end
        else
          # Real reads non-executable files through get_file_content, which
          # opens them in strict UTF-8 text mode and swallows the read
          # error - so a fact file that is not valid UTF-8 reads back as
          # empty content (and its fact becomes {}), never an error
          # string. (The "output ... was not utf-8" branch in local.py is
          # unreachable on Python 3: to_text's surrogate_or_strict resolves
          # to surrogateescape and never raises.)
          content = File.read(fact_file) rescue ""
          content = "" unless content.valid_encoding?
          content = content.strip
        end

        fact = parse_local_fact(content, fact_file, warnings)
        return nil if fact.nil?
        local[fact_base] = fact
      end

      # Real's module serializes its result with sort_keys=True, so every
      # dict level inside ansible_local comes back sorted regardless of
      # the file's own key order.
      sort_json_dict_keys(JSON.parse(local.to_json)).as_h
    end

    # Python str(e) framing for the OSError messages ("Could not stat/execute
    # fact (...)"): "[Errno 2] No such file or directory: '/path'".
    private def python_os_error_message(e : Exception, path : String) : String
      if e.is_a?(IO::Error) && (errno = e.os_error)
        "[Errno #{errno.value}] #{errno.message}: '#{path}'"
      else
        e.message || e.class.to_s
      end
    end

    # Python repr() of a string, for the two interpolation error messages
    # configparser formats with %r. Single-quoted unless the string holds a
    # single quote (and no double quote); backslash, newline, carriage
    # return, tab and other control characters escaped.
    private def python_repr(value : String) : String
      quote = value.includes?('\'') && !value.includes?('"') ? '"' : '\''
      escaped = String.build do |str|
        value.each_char do |char|
          case char
          when '\\'  then str << "\\\\"
          when '\n'  then str << "\\n"
          when '\r'  then str << "\\r"
          when '\t'  then str << "\\t"
          when quote then str << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              str << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              str << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    private MAX_INTERPOLATION_DEPTH = 10

    private class LocalFactInterpolationError < Exception
    end

    # configparser's BasicInterpolation.before_get, verbatim: %% unescapes
    # to %, %(key)s substitutes *options*[key] (recursively, up to
    # MAX_INTERPOLATION_DEPTH), and everything else is one of the three
    # InterpolationSyntaxError shapes with configparser's exact wording.
    private def interpolate_basic_value(option : String, section : String, rawval : String,
                                        options : Hash(String, String), depth : Int32) : String
      if depth > MAX_INTERPOLATION_DEPTH
        raise LocalFactInterpolationError.new(
          "Recursion limit exceeded in value substitution: option '#{option}' in section '#{section}' " \
          "contains an interpolation key which cannot be substituted in #{MAX_INTERPOLATION_DEPTH} steps. " \
          "Raw value: '#{rawval}'")
      end

      accum = IO::Memory.new
      rest = rawval
      until rest.empty?
        pos = rest.index('%')
        unless pos
          accum << rest
          break
        end
        accum << rest[0...pos] if pos > 0
        rest = rest[pos..]
        case rest[1]?
        when '%'
          accum << '%'
          rest = rest[2..]
        when '('
          match = /\A%\(([^)]+)\)s/.match(rest)
          unless match
            raise LocalFactInterpolationError.new("bad interpolation variable reference #{python_repr(rest)}")
          end
          var = match[1].downcase
          referenced = options[var]? ||
                       raise LocalFactInterpolationError.new(
                         "Bad value substitution: option '#{option}' in section '#{section}' contains an " \
                         "interpolation key '#{var}' which is not a valid option name. Raw value: '#{rawval}'")
          rest = rest[match[0].size..]
          if referenced.includes?('%')
            accum << interpolate_basic_value(option, section, rawval, options, depth + 1)
          else
            accum << referenced
          end
        else
          raise LocalFactInterpolationError.new(
            "'%' must be followed by '%' or '(', found: #{python_repr(rest)}")
        end
      end
      accum.to_s
    end

    # One fact file's content: JSON first, then ini (sections become
    # nested dicts, values stay strings), else the exact error string
    # Ansible stores. INI parsing mirrors configparser closely
    # enough for fact files: [section] headers are REQUIRED, `key=value`
    # (or `key: value`) pairs inside, `#`/`;` comments and blank lines
    # skipped, whitespace around keys/values stripped, keys lowercased
    # like configparser's optionxform. Values get BasicInterpolation
    # applied on read, exactly like cp.get. A per-option interpolation
    # failure yields the "error loading facts as ini" string only when it
    # is the last option read (real's handler replaces the fact dict with
    # that string); any option after it succeeds the read and crashes the
    # collector with a TypeError - nil here, which drops ansible_local
    # entirely (issue #3412).
    private def parse_local_fact(content : String, fn : String, warnings : Array(String)) : JSON::Any?
      begin
        return JSON.parse(content)
      rescue
      end

      sections = Hash(String, Hash(String, String)).new
      current : String? = nil
      saw_header = false
      saw_content_line = false

      content.each_line do |line|
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?("#") || stripped.starts_with?(";")

        if stripped.starts_with?("[") && stripped.ends_with?("]") && stripped.size >= 3
          current = stripped[1..-2]
          saw_header = true
          sections[current] ||= Hash(String, String).new
          next
        end

        saw_content_line = true
        header = current
        sep = stripped.index('=') || stripped.index(':')
        if header.nil? || sep.nil?
          # A key line outside any [section] is what configparser
          # rejects the whole file over.
          message = "error loading facts as JSON or ini - please check content: #{fn}"
          warnings << message
          return JSON::Any.new(message)
        end
        key = stripped[0...sep].strip.downcase
        value = stripped[(sep + 1)..].strip
        sections[header][key] = value
      end

      unless saw_header
        # configparser succeeds over content with no section header and no
        # key lines (empty, whitespace, comments only): the fact is an
        # empty dict, not an error.
        unless saw_content_line
          return JSON.parse("{}")
        end
        message = "error loading facts as JSON or ini - please check content: #{fn}"
        warnings << message
        return JSON::Any.new(message)
      end

      # cp.options iterates in FILE order (Python 3.13 dropped the sort),
      # and real's error handler only keeps the error string when the
      # failing option is the last one it reads - an option that reads
      # fine after a failed one crashes the collector.
      errored : String? = nil
      sections.each do |section, pairs|
        pairs.each_key do |key|
          begin
            interpolate_basic_value(key, section, pairs[key], pairs, 1)
          rescue ex : LocalFactInterpolationError
            # Real's handler module.warns here, before the next option's
            # assignment crashes the collector - so the warning rides the
            # result even when ansible_local is dropped.
            errored = ex.message
            warnings << "error loading facts as ini - please check content: #{fn} (#{ex.message})"
          else
            return nil if errored
          end
        end
      end
      if errored
        return JSON::Any.new("error loading facts as ini - please check content: #{fn} (#{errored})")
      end

      parsed = Hash(String, JSON::Any).new
      sections.each do |section, pairs|
        entry = Hash(String, JSON::Any).new
        pairs.keys.sort.each do |key|
          entry[key] = JSON::Any.new(interpolate_basic_value(key, section, pairs[key], pairs, 1))
        end
        parsed[section] = JSON.parse(entry.to_json)
      end
      JSON.parse(parsed.to_json)
    end

    # Recursively rebuilds JSON dicts with sorted keys (arrays keep their
    # order, like Python's json.dumps(sort_keys=True)).
    private def sort_json_dict_keys(value : JSON::Any) : JSON::Any
      case value.raw
      when Hash
        sorted = Hash(String, JSON::Any).new
        value.as_h.keys.sort.each do |key|
          sorted[key] = sort_json_dict_keys(value.as_h[key])
        end
        JSON::Any.new(sorted)
      when Array
        JSON::Any.new(value.as_a.map { |item| sort_json_dict_keys(item) })
      else
        value
      end
    end

    # filter - Ansible's fnmatch (shell-style glob) filter over the
    # TOP-LEVEL fact keys only, applied after gathering. Empty patterns
    # mean no filter (live-verified: filter="" returns everything).
    def apply_fact_filter(facts : FactSet, patterns : Array(String)) : FactSet
      return facts if patterns.empty?
      regexes = patterns.map { |pattern| fnmatch_to_regex(pattern) }

      filtered = FactSet.new
      facts.each do |key, value|
        filtered[key] = value if regexes.any?(&.matches?(key))
      end
      filtered
    end

    # The Python str() of a natively-typed scalar, or nil for a string (the
    # caller already read it) and for a container - Ansible's list checker
    # only converts scalars, everything else fails #list_conversion_error.
    private def non_string_scalar_text(raw : JSON::Any) : String?
      case raw.raw
      when Int64, Float64, Bool then AsyncJobs.python_str(raw)
      end
    end

    # Ansible's list checker rejects a value that is not a list or a string
    # with its own TypeError wording (live-verified vs 2.21.6: a dict
    # `gather_subset:` fails "argument 'gather_subset' is of type dict and
    # we were unable to convert to list: <class 'dict'> cannot be converted
    # to a list"); numbers and booleans stringify and pass, so only the
    # container shapes reach here.
    private def list_conversion_error(name : String, python_type : String) : String
      "argument '#{name}' is of type #{python_type} and we were unable to convert to list: " \
      "<class '#{python_type}'> cannot be converted to a list"
    end

    # Python fnmatch.translate's glob dialect: *, ?, [seq], [!seq] -
    # an unterminated [ is a literal. Case-sensitive (posix fnmatch).
    def fnmatch_to_regex(pattern : String) : Regex
      regex = IO::Memory.new
      regex << "\\A"
      i = 0
      while i < pattern.size
        c = pattern[i]
        case c
        when '*'
          regex << ".*"
          i += 1
        when '?'
          regex << "."
          i += 1
        when '['
          close = pattern.index(']', i + 1)
          if close && close > i + 1
            inner = pattern[(i + 1)...close]
            if inner.starts_with?('!')
              regex << "[^#{Regex.escape(inner[1..])}]"
            else
              regex << "[#{inner}]"
            end
            i = close + 1
          else
            regex << "\\["
            i += 1
          end
        else
          regex << Regex.escape(c.to_s)
          i += 1
        end
      end
      regex << "\\Z"
      Regex.new(regex.to_s)
    end

    # The former `# Entry point` block, with the two differences that
    # make it serve both callers: *config* arrives already parsed (the
    # daemon hands over a `JSON::Any`; the standalone driver parses
    # STDIN itself), and the JSON is RETURNED rather than printed, since
    # the daemon frames the response itself. `nil` means "no config at
    # all", which the standalone path can legitimately see and which
    # means Ansible's argument-spec defaults (gather_subset=all,
    # gather_timeout=10, no filter, fact_path=/etc/ansible/facts.d).
    def run(config : JSON::Any?) : String
      config = config.try { |cfg| Krikri.restore_nonfinite_json(cfg) }
      params = Krikri.restore_native_param_values(config.try(&.["params"]?))
      invoked_as = params.try(&.["_module_name"]?).try(&.as_s?) || ""
      # The gather_facts action drops every task arg whose value is None
      # before it builds the fact module's arguments (`mod_args = dict((k,
      # v) for k, v in mod_args.items() if v is not None)`), so a null
      # option never reaches setup's argument spec and the gather
      # succeeds; a direct setup: task passes the None straight through
      # and its spec rejects it (live-verified vs 2.21.6).
      if invoked_as.split('.').last == "gather_facts" && (hash = params.try(&.as_h?))
        params = JSON::Any.new(hash.reject { |_, value| python_none_param?(value) })
      end

      first_gather = params.try(&.["_first_gather"]?).try(&.as_s?) == "true"
      # discover_interpreter names the host from task_vars['inventory_hostname'],
      # not from the connection it just probed. Under `delegate_to:` those
      # differ: the inventory host stays the play's host while the connection
      # goes to the delegate, and real ansible's warning names the FORMER
      # (live-verified vs 2.21.6, issue #1501). The wire payload's `host`
      # entry is the delegate, so prefer the task vars and fall back to it.
      host_name = config.try(&.["vars"]?).try(&.["inventory_hostname"]?).try(&.as_s?) ||
                  config.try(&.["host"]?).try(&.["name"]?).try(&.as_s?) || ""

      # The gather_facts ACTION's FACTS_MODULES dispatch plan (built on the
      # controller by FactsModules.dispatch_entries): when it names more
      # than the fact gatherer itself, every entry runs its own module and
      # the results merge like real's _combine_task_result - krikri always
      # ran the native setup body alone (issue #3117).
      entries = gather_module_entries(params)
      if entries && multi_module_gather?(entries)
        return run_multi_module_gather(config, params, entries, invoked_as, host_name, first_gather)
      end

      # A single entry still names the failure wrapper's key: real books
      # `failed_modules[<the FACTS_MODULES entry as written>]`, so an
      # explicit `ansible_facts_modules: [setup]` reports "setup" where the
      # smart expansion reports "ansible.legacy.setup". Without a plan (a
      # direct setup: task, an ad-hoc run) the historical rules apply.
      entry_name = entries.try(&.first?).try(&.["name"]?).try(&.as_s?)
      wrapper_key = if action_gather_call?(params, invoked_as)
                      entry_name || "ansible.legacy.setup"
                    end
      run_setup_module(config, params, invoked_as, host_name, first_gather, entry_name, wrapper_key)
    end

    # The dispatch plan's entries off the wire, or nil when this call
    # carries none (a direct setup: task runs the setup MODULE, whose own
    # result shape never takes the gather_facts action's wrappers). The
    # plan rides the strings-only param wire as JSON text.
    private def gather_module_entries(params : JSON::Any?) : Array(JSON::Any)?
      raw = params.try(&.["_facts_modules"]?) || return nil
      return raw.as_a? if raw.as_a?
      text = raw.as_s? || return nil
      JSON.parse(text).as_a?
    rescue JSON::ParseException
      nil
    end

    # Whether the plan is the ACTION's multi-module dispatch: every entry
    # but a lone setup-family one runs its own module.
    private def multi_module_gather?(entries : Array(JSON::Any)) : Bool
      return true unless entries.size == 1
      entries[0]["kind"]?.try(&.as_s?) != "setup"
    end

    # Whether this run is the gather_facts ACTION's own call (the implicit
    # Gathering Facts task or an explicit gather_facts: task) rather than a
    # direct setup: module invocation - the caller real's wrapper shapes
    # ("The following modules failed to execute: ...") key off.
    private def action_gather_call?(params : JSON::Any?, invoked_as : String) : Bool
      return true if params.try(&.["_facts_action_call"]?).try(&.as_s?) == "true"
      invoked_as.split('.').last == "gather_facts"
    end

    # The fact gatherer's own body: one setup-family fact module, from the
    # interpreter check through the gather and its failure shapes.
    # *entry_name* is the FACTS_MODULES entry as written (nil for a direct
    # setup: task), the name real's messages print; *wrapper_key* names the
    # failed_modules key the gather_facts action's wrapper books - nil for
    # a direct setup: task AND for a module the multi-module dispatch
    # (run_multi_module_gather) wraps itself, which wants the RAW module
    # result here.
    def run_setup_module(config : JSON::Any?, params : JSON::Any?, invoked_as : String, host_name : String, first_gather : Bool, entry_name : String?, wrapper_key : String?, entry_jid : String? = nil) : String
      # Ansible's setup module runs under the host's configured
      # ansible_python_interpreter and fails Gathering Facts with rc 127
      # ("/bin/sh: 1: <path>: not found") when that interpreter is
      # missing - it never falls back to another python. Mirror that
      # instead of gathering under whatever interpreter this machine has.
      interpreter_setting = configured_python_interpreter(params)
      discovery_mode = interpreter_setting && Krikri.python_interpreter_discovery_mode?(interpreter_setting)
      configured_interpreter = discovery_mode ? nil : interpreter_setting
      if configured_interpreter && interpreter_missing?(configured_interpreter)
        return missing_interpreter_failure(configured_interpreter)
      end
      discovery_silent = Krikri.python_interpreter_silent?(interpreter_setting)

      # Interpreter resolution for the module itself: a configured
      # ansible_python_interpreter wins and discovery never runs (real
      # stamps no discovered_interpreter_python fact then), otherwise
      # discovery runs through the connection's /bin/sh exactly like
      # interpreter_discovery.discover_interpreter - on Ubuntu 22.04
      # that yields the VERSIONED /usr/bin/python3.10, not whatever a
      # bare python3 resolves to. Real then runs the module under the
      # resolved interpreter, so a discovered path missing on this
      # machine (the /usr/bin/python3 fallback on a pythonless target)
      # fails the gather rc 127 exactly like the configured case. The
      # discovery warnings are controller-side Display warnings, never
      # result keys - they ride back under the _ansible_discovery_warning
      # marker (gated on _first_gather, since a later gather finds the
      # discovery already cached in real and never warns again) for the
      # executor to emit on stderr.
      python_bin = configured_interpreter
      discovered_interpreter = nil
      discovery_warnings = [] of String
      # The same warnings in the shape a module RESULT carries them: real's
      # Display renders msg + help_text ("See ... for more information."),
      # while the copy that lands in a result's `warnings` list is the bare
      # message. The unsupported-parameter failure below is the one result
      # here that can carry that list (see its own comment).
      discovery_warning_msgs = [] of String
      if python_bin.nil?
        fallback = interpreter_fallback_from_vars(config.try(&.["vars"]?).try(&.as_h?))
        python_bin, found_any = discover_python_interpreter(fallback)
        discovered_interpreter = python_bin
        if !found_any
          messages, displays = discovery_warning_messages(host_name, python_bin, false, discovery_silent, fallback)
          discovery_warning_msgs.concat(messages)
          discovery_warnings.concat(displays)
        elsif first_gather
          messages, displays = discovery_warning_messages(host_name, python_bin, true, discovery_silent, fallback)
          discovery_warning_msgs.concat(messages)
          discovery_warnings.concat(displays)
        end
        if interpreter_missing?(python_bin)
          return missing_interpreter_failure(python_bin)
        end
      end

      # Ansible's gather_facts action runs each fact module under
      # async_wrapper whenever `parallel:` (or the ansible_facts_parallel
      # var, which wins) resolves truthy, and the job file async_wrapper
      # leaves in the target's async dir is never removed: the action
      # polls with async_status' STATUS mode, and only `mode: cleanup`
      # unlinks. A later async_status: on the reported ansible_job_id -
      # or any task that lists ~/.ansible_async - therefore sees it on
      # real ansible, so the gather has to leave the same artifact (issue
      # #1808: the kpg state oracle compared both hosts' files and found
      # only real's).
      async = params.try(&.["_ansible_gather_async"]?).try(&.as_s?) == "true"
      # The multi-module dispatch owns the job id per entry (one async
      # artifact per FACTS_MODULES name); a lone module generates its own.
      async_jid = entry_jid || (async ? AsyncJobs.generate_jid : nil)
      # Real stamps `discovered_interpreter_python` onto a result only when
      # the task was not delegated or carried `delegate_facts: true` (issue
      # #2680's rule, live-verified on a setup: task too: a delegated
      # setup's registered result AND the origin's fact store both stay
      # free of the stamp, while the discovery warning still rides the
      # result). The executor threads the verdict - the gatherer has no
      # task to inspect - and an absent key keeps the stamp on (the
      # implicit gather is never delegated).
      stamp_discovery = first_gather && params.try(&.["_stamp_discovery_fact"]?).try(&.as_s?) != "false"
      # The name real's Unsupported-parameters message prints is the
      # spelling the task WROTE - a bare `setup:` stays "setup" where the
      # resolved module name is "ansible.builtin.setup" (the executor
      # forwards both, issue #2159). The gather_facts ACTION's own dispatch
      # prints the FACTS_MODULES entry as written instead (its entry IS the
      # module's invocation name - "Unsupported parameters for
      # (package_facts) module: ...", live-verified vs 2.21.6).
      invoked_print_name = entry_name || params.try(&.["_ansible_action_name"]?).try(&.as_s?) || invoked_as

      # Every argument-spec failure the fact module can raise - an option
      # it cannot convert, an unknown gather_subset token - happens INSIDE
      # the module in real, i.e. after interpreter discovery, so the
      # failure carries the discovery stamp and warning like any other
      # first-gather result and is booked the way the gather_facts action
      # books a failed fact module. Converting the options in spec order
      # (gather_subset, gather_timeout, filter, fact_path) also decides
      # which of several bad options is reported, like the module does.
      begin
        # gather_subset: comma-separated in string form (type=list in
        # Ansible's argument spec, whose check_type_list splits on ','
        # WITHOUT stripping - live-verified: "network, virtual" with a
        # space FAILS the Ansible module with "Bad subset ' virtual'"), an
        # actual list when the playbook passed YAML list form, or the
        # JSON-rendered form of a native list: a `setup:
        # {gather_subset: "{{ list_var }}"}` task is a whole-single-span
        # param whose native list typing this engine's task-param wire
        # format loses (it re-serializes the list as JSON text in a
        # String field), so that JSON form has to be recovered here
        # before falling back to the ordinary comma-split Ansible's
        # own argspec does for a genuinely scalar string. Only valid JSON
        # counts (same precedent as apt.cr/package.cr's name parsing): a
        # Python-repr-looking string keeps the comma-split, matching
        # Ansible.
        requested_subset = ["all"]
        params.try(&.["gather_subset"]?).try do |raw|
          if raw.as_h?
            raise BadSubsetError.new(list_conversion_error("gather_subset", "dict"))
          end
          if list = raw.as_a?
            requested_subset = list.compact_map(&.as_s?)
          else
            # A natively-typed scalar (int/float/bool) converts to its Python
            # str() first, exactly like the list checker: `gather_subset: 1`
            # reaches get_collector_names as "1" and fails "Bad subset '1'"
            # (live-verified vs 2.21.6).
            if subset_string = raw.as_s? || non_string_scalar_text(raw)
              trimmed = subset_string.strip
              parsed_list = if trimmed.starts_with?('[') && trimmed.ends_with?(']')
                              Array(String).from_json(trimmed) rescue nil
                            end
              # check_type_list is Python's plain `value.split(",")`, which
              # KEEPS empty fields: `gather_subset: ""`, `","` and
              # `"network,"` all reach get_collector_names with an empty
              # token it rejects with `Bad subset ''` (issue #2897). A
              # literal empty LIST never reaches this split - the parser
              # writes it as the JSON text "[]" (the wire form that keeps it
              # distinct from an empty string), which the branch above
              # decodes to Ansible's falsy "all".
              requested_subset = parsed_list || subset_string.split(',', remove_empty: false)
            end
          end
        end

        filter_spec = parse_filter_spec(params)
        fact_path = params.try(&.["fact_path"]?).try(&.as_s?) || DEFAULT_FACT_PATH
        gather_timeout = parse_gather_timeout(params)

        # Every task arg the gather_facts action does not consume goes
        # straight into the argument spec of the fact module it runs
        # (ansible.legacy.setup), so a typo'd or unknown key fails INSIDE
        # that module and the action books it as "The following modules
        # failed to execute: ansible.legacy.setup." with the module's own
        # failure under failed_modules - not as a plain module failure
        # (issue #933). Discovery has already run at this point,
        # exactly as it does in real before the module's argument spec is
        # consulted, so the failure carries the discovery warning and the
        # discovered interpreter like any other first-gather result
        # (live-verified vs 2.21.6, serial and parallel).
        unsupported = unsupported_setup_params(params, invoked_as)
        unless unsupported.empty?
          return unsupported_params_failure(
            unsupported,
            invoked_print_name,
            async: async,
            # Real's failed-module payload reports the jid of the job file
            # async_wrapper wrote for this very gather, so the two have to
            # be the same string.
            jid: async_jid,
            # Only a gather that actually stamps the discovery result carries
            # it (see the first_gather gate on the success path below).
            discovered: stamp_discovery ? discovered_interpreter : nil,
            warnings: discovery_warning_msgs,
            discovery_warnings: discovery_warnings,
            wrapper_key: wrapper_key,
          )
        end

        local_warnings = [] of String
        facts = gather_facts(requested_subset, gather_timeout, fact_path, python_interpreter: python_bin,
          ssh_session: ssh_session(params, python_bin), local_warnings: local_warnings)
      rescue ex : BadSubsetError
        return module_failure_result(ex.message || "", async: async, jid: async_jid,
          discovered: stamp_discovery ? discovered_interpreter : nil,
          warnings: discovery_warning_msgs, discovery_warnings: discovery_warnings,
          wrapper_key: wrapper_key)
      end

      # Ansible's own meta facts - every setup result carries the
      # requested subset list and module_setup under ansible_facts
      # (live-verified), filtered like every other top-level key. Setup
      # reads the argument with `gather_subset or ['all']`, so an
      # explicitly EMPTY list (a literal `[]`, falsy in Python) both
      # gathers everything and echoes ["all"] rather than [] - the echo
      # is the resolved value, not the raw argument (live-verified vs
      # 2.21.6).
      facts["gather_subset"] = requested_subset.empty? ? ["all"] : requested_subset
      facts["module_setup"] = true

      # Ansible stamps the interpreter its discovery resolved into
      # the result AFTER the filter applies - the FIRST setup invocation
      # per host per run carries it regardless of filter (podman-diff
      # setup case W1: `filter: krikri_no_such_fact*` on a real host
      # still returns ansible_facts = {discovered_interpreter_python},
      # and a matching filter on that same first invocation keeps both
      # keys), later invocations never do (the discovery result is
      # already cached), and a bare ad-hoc `-m setup` doesn't either.
      # The once-per-host gate is executor state, so the executor passes
      # it in under _first_gather; without that param (ad-hoc module
      # run) nothing is stamped. Only a run that actually DISCOVERED
      # stamps: with a configured ansible_python_interpreter real's
      # _get_shebang never raises InterpreterDiscoveryRequiredError, so
      # no discovery fact exists at all.
      facts = apply_fact_filter(facts, filter_spec)

      # The job file real's async_wrapper leaves holds the fact module's
      # own result, which is just the ansible_facts dict - the
      # discovered_interpreter_python stamp below is controller-side
      # (real resolves the interpreter before the module runs), so the
      # write has to happen before it.
      write_async_job_file(async_jid, {"ansible_facts" => facts}.to_json) if async_jid

      if stamp_discovery && (discovered = discovered_interpreter)
        facts["discovered_interpreter_python"] = discovered unless discovered.empty?
      end

      # Ansible's registered setup/gather_facts result key order -
      # live-verified via `{{ r.keys() | list | to_json }}` on a
      # registered setup: task: ansible_facts, failed, changed. The
      # registered tail is failed BEFORE changed here, unlike the
      # executor-backfilled modules where failed lands after every
      # wire key - setup's wire carries both itself, in this order.
      result = JSON.parse({
        "ansible_facts" => facts,
        "failed"        => false,
        "changed"       => false,
      }.to_json).as_h
      # The result's `warnings` list: the discovery note first (discovery
      # ran before the module body), then the local-fact collector's
      # module.warn texts in file order.
      warning_msgs = discovery_warning_msgs + local_warnings
      result["warnings"] = JSON.parse(warning_msgs.to_json) unless warning_msgs.empty?
      result["_ansible_discovery_warning"] = JSON.parse(discovery_warnings.to_json) unless discovery_warnings.empty?
      result.to_json
    rescue ex
      gather_failure_result(ex)
    end

    # The gather_facts ACTION's multi-module dispatch (FACTS_MODULES):
    # every entry runs - the fact gatherer for a setup-family entry, the
    # entry's own plugin for anything else - and the results merge like
    # real's _combine_task_result (`ansible_facts` deep-merged, the later
    # module winning a conflict; `warnings`/`deprecations` appended), with
    # failed and skipped modules collected into the failed_modules/
    # skipped_modules wrappers "The following modules failed to execute:
    # ..."/"The following modules were skipped: ..." (plugins/action/
    # gather_facts.py's run(), live-verified vs 2.21.6; krikri always ran
    # the native setup body alone, issue #3117).
    def run_multi_module_gather(config : JSON::Any?, params : JSON::Any?, entries : Array(JSON::Any), invoked_as : String, host_name : String, first_gather : Bool) : String
      # Real runs each module under async_wrapper whenever `parallel`
      # resolves truthy (defaulting to True for more than one module), and
      # the async copy's result rides back through async_status carrying
      # its job id and the `finished` flag - so the parallel form's failed
      # payloads hold those keys where the serial form's do not.
      async = params.try(&.["_ansible_gather_async"]?).try(&.as_s?) == "true"
      merged_facts = {} of String => JSON::Any
      all_warnings = [] of String
      all_deprecations = [] of String
      discovery_warnings = [] of JSON::Any
      failed = {} of String => JSON::Any
      skipped = {} of String => JSON::Any

      # Each module's result payload is serialized when the whole action
      # result is - after every entry has run - so every payload's
      # warnings/deprecations read back the FINAL task-wide lists (probe-
      # verified vs 2.21.6: two failing modules' payloads each carry both
      # pop warnings). The payloads therefore assemble after the loop.
      settled = [] of {String, Hash(String, JSON::Any), String?, Symbol}
      entries.each do |entry|
        name = entry["name"]?.try(&.as_s?) || ""
        # The setup-argument pops' warnings are emitted right before the
        # module runs, so the merged list interleaves them with each
        # module's own result notes in dispatch order - the order real's
        # DeferredWarningContext captures them in.
        if entry_warnings = entry["warnings"]?.try(&.as_a?)
          entry_warnings.each do |warning|
            text = warning.as_s? || warning.to_s
            all_warnings << text unless all_warnings.includes?(text)
          end
        end
        jid = async ? AsyncJobs.generate_jid : nil
        result_json = if entry["kind"]?.try(&.as_s?) == "setup"
                        run_setup_module(config, params, invoked_as, host_name, first_gather, name, nil, jid)
                      else
                        dispatch_entry_module(name, entry, config, params, jid)
                      end
        result = JSON.parse(result_json)
        hash = result.as_h? || JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "Facts gathering failed: unparsable module result",
        }.to_json).as_h
        collect_result_notes(hash, all_warnings, all_deprecations)
        # A setup entry's interpreter-discovery note keeps riding the
        # marker (the controller's display line adds its doclink).
        hash["_ansible_discovery_warning"]?.try(&.as_a?).try { |notes| discovery_warnings.concat(notes) }
        if Krikri.result_failed_flag(result)
          settled << {name, hash, jid, :failed}
        elsif hash["skipped"]?.try(&.as_bool?) == true
          settled << {name, hash, jid, :skipped}
        else
          merge_module_facts(merged_facts, hash["ansible_facts"]?)
        end
      end

      settled.each do |name, hash, jid, verdict|
        payload = entry_result_payload(hash, jid, all_warnings, all_deprecations, failed: verdict == :failed)
        verdict == :failed ? (failed[name] = payload) : (skipped[name] = payload)
      end

      result = {} of String => JSON::Any
      result["changed"] = JSON::Any.new(false)
      result["failed"] = JSON::Any.new(!failed.empty?)
      result["skipped"] = JSON::Any.new(true) if !skipped.empty? && skipped.size == entries.size
      result["warnings"] = JSON::Any.new(all_warnings.map { |warning| JSON::Any.new(warning) }) unless all_warnings.empty?
      result["deprecations"] = JSON::Any.new(all_deprecations.map { |note| JSON::Any.new(note) }) unless all_deprecations.empty?
      result["ansible_facts"] = JSON::Any.new(merged_facts)
      unless skipped.empty?
        result["msg"] = JSON::Any.new("The following modules were skipped: #{skipped.keys.join(", ")}.")
      end
      unless failed.empty?
        result["msg"] = JSON::Any.new("The following modules failed to execute: #{failed.keys.join(", ")}.")
        result["failed_modules"] = JSON::Any.new(failed)
      end
      unless skipped.empty?
        result["skipped_modules"] = JSON::Any.new(skipped)
      end
      result["_ansible_discovery_warning"] = JSON::Any.new(discovery_warnings) unless discovery_warnings.empty?
      result.to_json
    rescue ex
      gather_failure_result(ex)
    end

    # One non-setup FACTS_MODULES entry: its own plugin, run in this
    # process (the fat plugin binary carries every module - see
    # InProcessModuleDispatch) with the task args the action's
    # _get_module_args left for it (the entry's plan) plus the internal
    # keys the plugin's messages and mode gates read. A binary with no
    # dispatch table wired in reports the module as failed rather than
    # crashing the gather.
    private def dispatch_entry_module(name : String, entry : JSON::Any, config : JSON::Any?, params : JSON::Any?, jid : String?) : String
      # A plan-level argument-spec rejection (FactsModules.dispatch_entries'
      # ArgspecValidator gate) fails this entry with the module's own
      # wording before anything runs - same as a direct task's pre-dispatch
      # rejection.
      if fail_message = entry["fail"]?.try(&.as_s?)
        result_json = {
          "changed" => false,
          "failed"  => true,
          "msg"     => fail_message,
        }.to_json
        write_async_job_file(jid, result_json) if jid
        return result_json
      end
      plugin = entry["plugin"]?.try(&.as_s?) || name
      module_params = {} of String => JSON::Any
      # Real's messages name the FACTS_MODULES entry as written (the
      # module's own name for this invocation).
      module_params["_ansible_action_name"] = JSON::Any.new(name)
      module_params["_module_name"] = JSON::Any.new(name)
      {"_ansible_check_mode", "_ansible_diff", "_verbosity", "_environment"}.each do |key|
        if value = params.try(&.[key]?)
          module_params[key] = value
        end
      end
      module_params["_ansible_check_mode"] = JSON::Any.new("false") unless module_params.has_key?("_ansible_check_mode")
      entry["params"]?.try(&.as_h?).try &.each do |key, value|
        module_params[key] = value
      end
      module_config = {} of String => JSON::Any
      config.try(&.["host"]?).try { |host| module_config["host"] = host }
      module_config["params"] = JSON::Any.new(module_params)
      config.try(&.["vars"]?).try { |vars| module_config["vars"] = vars }
      result_json = InProcessModuleDispatch.call(plugin, JSON::Any.new(module_config))
      unless result_json
        return {
          "changed" => false,
          "failed"  => true,
          "msg"     => "The module #{name} was not found in configured module paths",
        }.to_json
      end
      # Real's async_wrapper leaves the finished module's own result in
      # the job file the reported jid names (see #write_async_job_file) -
      # one artifact per async entry, same as the setup body's own.
      write_async_job_file(jid, result_json) if jid
      result_json
    end

    # The warnings/deprecations a module result itself carries join the
    # task-wide lists (real's DeferredWarningContext captures every
    # task-initiated warning once, and each result's `warnings` export
    # reads back that whole list).
    private def collect_result_notes(hash : Hash(String, JSON::Any), all_warnings : Array(String), all_deprecations : Array(String)) : Nil
      if warnings = hash["warnings"]?.try(&.as_a?)
        warnings.each do |warning|
          text = warning.as_s? || warning.to_s
          all_warnings << text unless all_warnings.includes?(text)
        end
      end
      if notes = hash["deprecations"]?.try(&.as_a?)
        notes.each do |note|
          text = note.as_s? || note.to_s
          all_deprecations << text unless all_deprecations.includes?(text)
        end
      end
    end

    # One failed/skipped module's payload in failed_modules/skipped_modules
    # - the module-kind result shape (the dataclass export order the
    # ResultShape::LEAD_KEYS table mirrors): the always-present
    # changed/failed/warnings/deprecations keys, the discovery stamp, the
    # async copy's job id and `finished` flag, then the module's own msg.
    # Every payload's warnings/deprecations read back the WHOLE task's
    # captured list, not just the module's own notes (live-verified vs
    # 2.21.6: two failing modules' payloads each carry both pop warnings).
    private def entry_result_payload(hash : Hash(String, JSON::Any), jid : String?, warnings : Array(String), deprecations : Array(String), failed : Bool) : JSON::Any
      payload = {} of String => JSON::Any
      payload["changed"] = hash["changed"]? || JSON::Any.new(false)
      payload["failed"] = JSON::Any.new(failed)
      payload["skipped"] = JSON::Any.new(true) unless failed
      payload["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) })
      payload["deprecations"] = JSON::Any.new(deprecations.map { |note| JSON::Any.new(note) })
      if facts = hash["ansible_facts"]?
        payload["ansible_facts"] = facts
      end
      payload["exception"] = JSON::Any.new("(traceback unavailable)") if failed
      payload["finished"] = JSON::Any.new(true) if jid
      payload["msg"] = hash["msg"]? || JSON::Any.new("")
      payload["ansible_job_id"] = JSON::Any.new(jid) if jid
      JSON::Any.new(payload)
    end

    # _combine_task_result's merge_hash(..., list_merge='append_rp') over
    # ansible_facts: nested dicts merge recursively (the later module wins
    # a scalar conflict), lists append with duplicates skipped.
    private def merge_module_facts(merged : Hash(String, JSON::Any), facts : JSON::Any?) : Nil
      facts.try(&.as_h?).try &.each do |key, value|
        merged[key] = if existing = merged[key]?
                        merge_fact_value(existing, value)
                      else
                        value
                      end
      end
    end

    private def merge_fact_value(existing : JSON::Any, incoming : JSON::Any) : JSON::Any
      current_hash = existing.as_h?
      addition_hash = incoming.as_h?
      if current_hash && addition_hash
        combined_hash = current_hash.dup
        addition_hash.each do |key, value|
          combined_hash[key] = if prior = combined_hash[key]?
                                 merge_fact_value(prior, value)
                               else
                                 value
                               end
        end
        return JSON::Any.new(combined_hash)
      end
      current_list = existing.as_a?
      addition_list = incoming.as_a?
      if current_list && addition_list
        combined_list = current_list.dup
        addition_list.each { |item| combined_list << item unless combined_list.any? { |entry| entry == item } }
        return JSON::Any.new(combined_list)
      end
      incoming
    end

    # The ssh session real's setup module ran in, from the executor's own
    # markers, or nil when this gather did not run over ssh (a local
    # target inherits the environment real's local connection leaves
    # alone). `_krikri_ssh_session` says the module exec went to a remote
    # target, `_krikri_ssh_pty` that real's transport asked ssh for a pty
    # (`ssh -tt`: pipelining off) - the only case where sshd exports
    # SSH_TTY. See SshSession for what each entry mirrors.
    private def ssh_session(params : JSON::Any?, interpreter : String?) : SshSession?
      return unless params.try(&.["_krikri_ssh_session"]?).try(&.as_s?) == "1"
      pty = params.try(&.["_krikri_ssh_pty"]?).try(&.as_s?) == "1"
      # The terminal this process holds is the only device name it can
      # honestly report: real's SSH_TTY names the pty sshd allocated for
      # its own session, and this channel carries none, so the equivalent
      # is the pty manufactured here when one could be.
      SshSession.new(interpreter.try { |path| module_underscore(path) }, pty ? ControllingTty.slave_name : nil)
    end

    # The `/bin/sh` real's sshd command names when the target's own
    # /bin/sh does not rewrite `_` (see .module_underscore).
    ANSIBLE_SH_UNDERSCORE = "/bin/sh"

    # The value real's module process carries in `_`. sshd runs the
    # target's own shell as `/bin/sh -c '<interpreter> <module>'`, so the
    # answer depends on that /bin/sh: bash - the RHEL family's, and the one
    # sudo and the inner sh keep handing down - rewrites `_` to the
    # interpreter it execs, while dash (Debian/Ubuntu) leaves the constant
    # `/bin/sh` the outer shell used. `become:` does not change either
    # answer (live-verified against 2.21.6: rocky's dump printed
    # /usr/bin/python3.12 where this plugin's `_` was its own path, and
    # ubuntu's printed /bin/sh).
    def module_underscore(interpreter : String, shell_rewrites_underscore : Bool = shell_rewrites_underscore?) : String
      shell_rewrites_underscore ? interpreter : ANSIBLE_SH_UNDERSCORE
    end

    # Whether this target's /bin/sh rewrites `_` for the commands it execs.
    # Probed rather than read off the binary name because that is the actual
    # question posed to several possible shells (bash yes; dash and busybox
    # ash no): a sentinel `_` reaches the child intact only when nothing
    # rewrote it.
    private def shell_rewrites_underscore? : Bool
      sentinel = "krikri-underscore-probe"
      capture("env", ["_=#{sentinel}", "/bin/sh", "-c", "printenv _"]) != sentinel
    end

    # The interpreter this gather must run under, or nil to let discovery
    # pick one - exactly real's choice. `ansible_python_interpreter` is the
    # implicit gather's own wire key; an EXPLICIT setup:/gather_facts: task
    # reaches this module as a real task arg, where that name is an
    # unsupported parameter, so the executor forwards the host's pin under
    # the internal key instead (issue #2379 - a pinned host otherwise got a
    # discovery warning real never prints).
    private def configured_python_interpreter(params : JSON::Any?) : String?
      ["_ansible_python_interpreter", "ansible_python_interpreter"].each do |key|
        value = params.try(&.[key]?).try(&.as_s?)
        return value if value && !value.empty?
      end
      nil
    end

    # gather_timeout - type=int in Ansible's argument spec. Real's
    # check_type_int accepts a Python int (and a bool, an int subclass) and
    # a string int() can parse; every other value fails the module with
    # `argument 'gather_timeout' is of type <py type> and we were unable to
    # convert to int: "<repr(value)>" cannot be converted to an int`
    # (live-verified vs 2.21.6: a float, a list, None and a non-numeric
    # string all report it; `true` gathers). Absent means Ansible's
    # 10-second default.
    private def parse_gather_timeout(params : JSON::Any?) : Int64?
      raw = params.try(&.["gather_timeout"]?) || return nil
      if python_none_param?(raw)
        raise BadSubsetError.new("argument 'gather_timeout' is of type NoneType and we were unable to convert to int: \"None\" cannot be converted to an int")
      end
      case value = raw.raw
      when Int64
        value
      when Bool
        value ? 1_i64 : 0_i64
      when Float64
        return value.to_i64 if value.finite? && value == value.trunc
        raise BadSubsetError.new("argument 'gather_timeout' is of type float and we were unable to convert to int: \"#{AsyncJobs.python_repr(raw)}\" cannot be converted to an int")
      when String
        if n = value.strip.to_i64?
          return n
        end
        raise BadSubsetError.new("argument 'gather_timeout' is of type str and we were unable to convert to int: \"'#{value}'\" cannot be converted to an int")
      else
        raise BadSubsetError.new("argument 'gather_timeout' is of type #{AsyncJobs.type_name(raw)} and we were unable to convert to int: \"#{AsyncJobs.python_repr(raw)}\" cannot be converted to an int")
      end
    end

    # filter - type=list in Ansible's argument spec: a plain string
    # is comma-split (no strip, same as gather_subset), a YAML list
    # arrives as a JSON array. Empty/blank patterns are dropped, making
    # an empty spec "no filter" exactly as live-verified.
    private def parse_filter_spec(params : JSON::Any?) : Array(String)
      raw = params.try(&.["filter"]?) || return [] of String
      if raw.as_h?
        raise BadSubsetError.new(list_conversion_error("filter", "dict"))
      end
      if list = raw.as_a?
        return list.compact_map(&.as_s?).reject(&.empty?)
      end
      if s = raw.as_s? || non_string_scalar_text(raw)
        return s.split(',').reject(&.empty?)
      end
      [] of String
    end
  end
end
