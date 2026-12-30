#!/usr/bin/env crystal

# expect module (ansible.builtin.expect) - runs an interactive command
# attached to a real pty and answers prompts matching `responses:`
# patterns as they appear, same category of problem Ansible's own
# module solves via pexpect. No pexpect equivalent exists for Crystal, so
# this talks to the kernel pty layer directly via `openpty(3)` (glibc,
# -lutil) rather than shelling out to a separate `expect(1)` binary -
# keeps this self-contained the same way every other plugin here is (no
# new external dependency on the target beyond what's already required).
#
# The child is a real session leader with the pty slave as its
# controlling terminal (manual `fork()` + `setsid()` +
# `ioctl(TIOCSCTTY)`, not `Process.new` - Crystal's own Process spawn has
# no hook to run code between fork and exec) - matches what a real
# interactive shell session looks like to a program that checks
# `tcgetpgrp()`/job-control signals, not just `isatty()`.
#
# Real expect.py semantics reproduced here (confirmed against
# ansible-playbook via the expect_edge_cases podman-diff case):
# - command is NOT run through a shell - pexpect shlex-splits it and
#   execs the binary directly, so `$HOME`, `>`, `|` etc. stay literal
#   arguments; a missing executable fails with pexpect's own "The
#   command was not found or was not executable: <first token>."
# - an empty (all-whitespace) command fails with rc=256 "no command
#   given" before chdir/creates are considered
# - creates/removes use plain os.path.exists (NO glob support, unlike
#   the command module) and the skip result carries NO msg - just
#   stdout "skipped, since <path> exists/does not exist", rc=0
# - timeout gives failed "command exceeded timeout" with rc=None and
#   the partial output so far (changed stays true)
# - a STRING response repeats on every prompt match; a LIST response is
#   consumed in order and then EXHAUSTS - fail_json "No remaining
#   responses for '<key>', output was '<text since last match>'"
#   (changed=false, unlike a timeout)
# - non-zero child exit gives "non-zero return code" with changed=true
# - chdir is pexpect's cwd for the spawned command (and, like Ansible's
#   os.chdir, also resolves relative creates/removes)

require "big"
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/python_lib_gate"

@[Link("util")]
lib LibPty
  fun openpty = openpty(amaster : LibC::Int*, aslave : LibC::Int*, name : LibC::Char*, termp : Void*, winp : Void*) : LibC::Int
end

lib LibC
  # poll(2)'s nfds_t: unsigned long on Linux, unsigned int on Darwin.
  {% if flag?(:darwin) %}
    alias ExpectNfdsT = UInt32
  {% else %}
    alias ExpectNfdsT = UInt64
  {% end %}

  struct Pollfd
    fd : Int32
    events : Int16
    revents : Int16
  end

  fun poll(fds : Pollfd*, nfds : ExpectNfdsT, timeout : Int32) : Int32
  fun setsid : PidT
  fun ioctl(fd : Int, request : ULong, ...) : Int
end

# TIOCSCTTY (Linux asm-generic/ioctls.h; Darwin's is xnu bsd/sys/ttycom.h's
# _IO('t', 97)) - makes the calling (session-
# leader) process's open fd its controlling terminal. `arg: 0` means
# "don't steal it from another session" (only relevant if some other
# process already has it, which can't happen for a freshly allocated
# pty).
TIOCSCTTY = {% if flag?(:darwin) %} 0x20007461_u64 {% else %} 0x540E_u64 {% end %}

module Krikri
  class ExpectPlugin < BasePlugin
    # ansible.builtin.expect's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.expect). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[echo]
    end

    # (pattern key for Ansible's "No remaining responses for '<key>'" msg,
    # compiled regex, answers, whether the task gave a LIST response)
    alias Response = {String, Regex, Array(String), Bool}

    # The module result's own insertion order (expect.py's result dict:
    # cmd, stdout, rc, start, end, delta, changed), which the controller
    # reorders into ansible-core 2.21's exported shape around it. A failed
    # exit keeps the same fields, so every non-skip result shares it.
    RESULT_KEY_ORDER = %w[cmd stdout rc start end delta changed stdout_lines]

    # The `responses:` map #execute hands to the pty loop, parsed by
    # #preflight.
    @responses : Array(Response) = [] of Response

    def execute : PluginResult
      validate_bool_params!
      command = @params["command"]? || @params["_raw_params"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: command") unless command

      if failure = module_setup_failure(@params["responses"]?)
        return failure
      end

      # Real expect.py's own check_type_int(timeout), right after its
      # pexpect import gate and BEFORE the empty-command check: `timeout` is
      # declared `type: raw`, so a non-numeric one gets no argspec error,
      # it fails here in the module body instead.
      converted = convert_timeout
      if (timeout_failure = converted[1])
        return timeout_failure
      end
      timeout = converted[0]

      # Real expect.py strips and rejects an empty command with rc=256
      # BEFORE chdir/creates/removes are considered.
      if command.strip.empty?
        return PluginResult.new(changed: false, failed: true, msg: "no command given", rc: 256)
      end

      chdir = chdir_param.try { |itm| expand_tilde(itm) }
      # check_type_bool accepts the full boolean() spelling set, not just
      # "true"/"yes"/"1": `echo: y` (a YAML string) still echoes in real
      # Ansible.
      echo = @params["echo"]?.try { |v| PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(v.downcase.strip) } || false

      # Real expect.py does `chdir = os.path.abspath(chdir); os.chdir(chdir)`
      # with no try/except, so an unusable chdir is an UNCAUGHT OSError:
      # the task fails with the errno text under the generic
      # "Task failed: Module failed: " brief, before the creates/removes
      # guards are even looked at. Reproduced here rather than left to
      # the child's own chdir(2), which would surface the same errno as
      # a pexpect "command was not found" instead.
      if chdir && (chdir_failure_result = chdir_failure(chdir))
        return chdir_failure_result
      end

      if failure = guard_skip(chdir)
        return failure
      end

      run_expect(command, @responses, timeout, chdir, echo)
    end

    # Real expect.py's creates:/removes: skips, evaluated AFTER it
    # os.chdir's the module process, so relative guards resolve against
    # chdir (and, unlike command.py's, are plain os.path.exists - NO
    # glob). The skip result when one of them applies, nil otherwise.
    private def guard_skip(chdir : String?) : PluginResult?
      guard_base = chdir.try { |dir| File.expand_path(dir) }

      if creates = @params["creates"]?
        if File.exists?(resolve_guard(creates, guard_base))
          return skip_result("skipped, since #{creates} exists")
        end
      end

      if removes = @params["removes"]?
        unless File.exists?(resolve_guard(removes, guard_base))
          return skip_result("skipped, since #{removes} does not exist")
        end
      end

      nil
    end

    # Everything real expect.py's main() settles before its first line of
    # module logic, in real's order: the AnsibleModule argument validation
    # (responses required, coerced to a dict), basic.py's check-mode gate
    # and expect.py's own pexpect import gate. nil when all of them pass.
    private def module_setup_failure(responses_json : String?) : PluginResult?
      unless responses_json
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: responses")
      end

      unless responses = parse_responses(responses_json)
        return PluginResult.new(changed: false, failed: true, msg: "responses must be a dictionary of pattern -> response")
      end
      @responses = responses

      # expect.py passes no supports_check_mode to its AnsibleModule, so
      # basic.py's __init__ gate (check_mode and not supports_check_mode)
      # exits with skipped=true before the module body ever runs - the
      # command must not execute under --check, and the registered result
      # is "skipped" (so `kpg_task_0 is not skipped` and friends see a
      # skipped task). basic.py fails argument-spec validation BEFORE this
      # gate ("Fail for validation errors, even in check mode") and the
      # pexpect gate below comes after it, so --check wins over a target
      # that cannot import pexpect - the same shape tempfile.cr's gate
      # uses.
      if true?(@params["_ansible_check_mode"]?)
        invoked = @params["_module_name"]? || "ansible.builtin.expect"
        return PluginResult.new(changed: false, failed: false, msg: "remote module (#{invoked}) does not support check mode", skipped: true)
      end

      # expect.py's `if not HAS_PEXPECT: module.fail_json(msg=
      # missing_required_lib("pexpect"), exception=PEXPECT_IMP_ERR)`, which
      # runs right after AnsibleModule() - so after its check-mode gate -
      # and before every line of the module's own logic. pexpect is a
      # module-level import there, so a target without it fails HERE: it
      # never reaches the timeout conversion, the empty-command check, the
      # creates/removes skip or the spawn. krikri drives the pty layer
      # itself and needs no pexpect, which left it reporting its own
      # downstream outcome ("realm: No such realm found" for
      # buluma.ad_auth's "Join domain" task on Rocky, issue #2366, or "The
      # command was not found or was not executable: ...") where real
      # reports the missing library. Same shared helper and wording as the
      # other module-level library gates (xml's lxml, seport's selinux),
      # whose separate `detail` is the [ERROR]-only ImportError tail real
      # gets from passing PEXPECT_IMP_ERR as `exception`.
      if gate = Krikri.missing_python_library("pexpect", "pexpect", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg], _ansible_error_detail: gate[:detail])
      end

      nil
    end

    # expect.py's check_type_int(timeout): ansible-core 2.21 routes the value
    # through decimal.Decimal, so an int (Python bool included - bool is an
    # int subclass) passes through untouched, an integral decimal converts,
    # and anything else raises the TypeError expect.py reports in
    # `type(timeout)`'s own wrapper. `timeout: null` skips the conversion
    # entirely (`if timeout is not None`) and means "no timeout" to pexpect,
    # so nil here disables the deadline rather than reusing the 30s default.
    private def convert_timeout : {Int32?, PluginResult?}
      return {nil, nil} if explicit_null_param?("timeout")

      raw_timeout = @params["timeout"]?
      return {30, nil} unless raw_timeout

      if native = non_string_param("timeout")
        case raw = native.raw
        when Bool
          return {timeout_value(raw ? 1_i64 : 0_i64), nil}
        when Int
          return {timeout_value(raw.to_i64), nil}
        when Float
          return {timeout_value(raw.to_i64), nil} if raw == raw.to_i64.to_f64
          return {0, timeout_error("<class 'float'>", python_repr(native))}
        when Array
          return {0, timeout_error("<class 'list'>", python_repr(native))}
        when Hash
          return {0, timeout_error("<class 'dict'>", python_repr(native))}
        end
      end

      unless int_convertible?(raw_timeout)
        return {0, timeout_error("<class 'str'>", "'#{raw_timeout}'")}
      end

      {timeout_value(BigDecimal.new(Krikri.python_decimal_text(raw_timeout)).to_big_i), nil}
    end

    # Python Decimal's own acceptance: integral spellings such as "2.0",
    # "1e3" and " 5 " convert (what ansible-core 2.21's check_type_int uses),
    # while "1.5" is the significant-decimal-part TypeError.
    private def int_convertible?(raw : String) : Bool
      bd = BigDecimal.new(Krikri.python_decimal_text(raw))
      bd == BigDecimal.new(bd.to_big_i)
    rescue
      false
    end

    # pexpect.run special-cases timeout == -1 by not passing a timeout to
    # spawn, so spawn's default 30s applies; every other negative value
    # reaches expect() and makes it time out at once.
    private def timeout_value(value : Int64) : Int32
      return 30 if value == -1
      value.clamp(Int32::MIN.to_i64, Int32::MAX.to_i64).to_i32
    end

    private def timeout_value(value : BigInt) : Int32
      return 30 if value == -1
      if value > Int32::MAX
        Int32::MAX
      elsif value < Int32::MIN
        Int32::MIN
      else
        value.to_i32
      end
    end

    private def timeout_error(type_name : String, detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'timeout' is of type #{type_name} and we were unable to convert to int: " \
             "\"#{detail}\" cannot be converted to an int")
    end

    # Python's repr() for the scalar/container shapes a timeout value or a
    # `responses:` member can carry; str() of a container is its repr.
    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil    then "None"
      when Bool   then raw ? "True" : "False"
      when Int    then raw.to_s
      when Float  then raw.to_s
      when String then python_repr_string(raw)
      when Array  then "[" + value.as_a.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash   then "{" + value.as_h.map { |key, item| "#{python_repr(JSON::Any.new(key))}: #{python_repr(item)}" }.join(", ") + "}"
      else             value.to_s
      end
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?('\'') && !raw.includes?('"') ? '"' : '\''
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # Python str() of a `responses:` value, which expect.py runs through
    # to_bytes() (to_text's simplerepr): strings as-is, everything else by
    # its Python spelling.
    private def python_str(value : JSON::Any) : String
      raw = value.raw
      raw.is_a?(String) ? raw : python_repr(value)
    end

    # os.chdir's errno text (real lets the OSError escape uncaught):
    # ENOENT for a path that is not there, ENOTDIR for one that is not a
    # directory, EACCES for one it may not enter.
    private def chdir_failure(chdir : String) : PluginResult?
      path = File.expand_path(chdir)
      errno_text = if File.directory?(path)
                     return nil
                   elsif File.exists?(path)
                     "[Errno 20] Not a directory: '#{path}'"
                   else
                     "[Errno 2] No such file or directory: '#{path}'"
                   end
      PluginResult.module_crash(errno_text)
    end

    private def parse_responses(json : String) : Array(Response)?
      parsed = JSON.parse(json) rescue nil
      hash = parsed.try(&.as_h?)
      return nil unless hash

      hash.map do |pattern, value|
        if arr = value.as_a?
          {pattern, Regex.new(pattern), arr.map { |item| python_str(item) }, true}
        else
          # A plain non-list response repeats on every match (real sends
          # the same bytes each time); a YAML int/bool/null is str()'d by
          # to_bytes() exactly like Python does.
          {pattern, Regex.new(pattern), [python_str(value)], false}
        end
      end
    end

    private def resolve_guard(path : String, guard_base : String?) : String
      expanded = expand_tilde(path)
      return File.expand_path(expanded, guard_base) if guard_base && !expanded.starts_with?('/')

      expanded
    end

    # Real expect.py's skip exits with cmd/stdout/changed/rc only - NO
    # msg (that wording belongs to the command module, not expect.py).
    # Ansible 2.19.11 registered order (live-verified, `{{ r | to_json }}`):
    # cmd, stdout, changed, rc - exit_json's own kwargs order.
    private def skip_result(stdout : String) : PluginResult
      PluginResult.new(changed: false, failed: false, stdout: stdout, rc: 0,
        cmd: @params["command"]? || @params["_raw_params"]? || "",
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        key_order: %w[cmd stdout changed rc stdout_lines])
    end

    private def run_expect(command : String, responses : Array(Response), timeout : Int32?, chdir : String?, echo : Bool) : PluginResult
      args = shlex_split(command)
      # pexpect.spawn resolves the executable through PATH and fails with
      # its own ExceptionPexpect wording before anything runs; execvp's
      # own 127-through-shell behavior is a shell expectation, not
      # pexpect's.
      unless which(args[0])
        return PluginResult.new(changed: false, failed: true, msg: "The command was not found or was not executable: #{args[0]}.")
      end

      amaster = uninitialized LibC::Int
      aslave = uninitialized LibC::Int
      ret = LibPty.openpty(pointerof(amaster), pointerof(aslave), Pointer(LibC::Char).null, Pointer(Void).null, Pointer(Void).null)
      return PluginResult.new(changed: false, failed: true, msg: "failed to allocate a pty (openpty errno #{Errno.value})") if ret != 0

      slave_io = IO::FileDescriptor.new(aslave)
      IO::FileDescriptor.set_blocking(aslave, true)
      setup_slave_echo(slave_io, echo)

      pid = LibC.fork
      case pid
      when 0
        child_exec(args, aslave, amaster, chdir)
      when -1
        return PluginResult.new(changed: false, failed: true, msg: "failed to fork (errno #{Errno.value})")
      end

      # Parent from here on. `pid` is the child's real pid (fork()
      # returns the child's pid to the parent, 0 to the child - the
      # `when 0` branch above always exits/execs and never falls through
      # to here).
      child_pid = pid
      # Close the parent's slave end through its IO wrapper, never with a
      # raw LibC.close: an IO::FileDescriptor's GC finalizer closes its fd
      # again, so a raw close first lets that finalizer later close an
      # unrelated fd that has since reused the number (seen as
      # "Error closing file (.../zoneinfo/...): Bad file descriptor").
      slave_io.close rescue nil

      master_io = IO::FileDescriptor.new(amaster)
      IO::FileDescriptor.set_blocking(amaster, true)
      # Real expect.py stamps start_date just before pexpect.run and
      # end_date right after it returns, then reports start/end (str()
      # of the datetimes) and delta (str() of the timedelta) in the
      # result dict - live-verified registered order cmd, stdout, rc,
      # start, end, delta, changed on the success exit.
      start_date = Time.local
      timed_out, exhausted, output = read_until_deadline(amaster, responses, timeout)

      # pexpect.close() SIGKILLs a still-running child (SIGTERM would leave
      # a child that traps it blocking waitpid forever).
      LibC.kill(child_pid, Signal::KILL.value) rescue nil
      raw_status = uninitialized LibC::Int
      LibC.waitpid(child_pid, pointerof(raw_status), 0)
      status = build_status(raw_status)
      master_io.close rescue nil
      end_date = Time.local

      # Real rstrip('\r\n')s the accumulated pty output.
      output = output.rstrip("\r\n")

      if exhaustion = exhausted
        key, before = exhaustion
        # response_closure interpolates child_result_list[-1] - a bytes
        # object, so Python prints its repr with the b prefix - not the
        # decoded text and not just the part before the matched prompt.
        return PluginResult.new(changed: false, failed: true,
          msg: "No remaining responses for '#{key}', output was '#{python_bytes_repr(before)}'")
      end

      rc = status.exit_code?
      # pexpect.run returns child.exitstatus, which is None for a killed
      # child as well as for a timeout; expect.py's `if rc is None` reports
      # the timeout wording for both.
      if timed_out || rc.nil?
        return timed_result(command: command, output: output, start_date: start_date, end_date: end_date,
          rc: nil, changed: true, failed: true, msg: "command exceeded timeout")
      end

      if rc == 0
        timed_result(command: command, output: output, start_date: start_date, end_date: end_date,
          rc: rc, changed: true, failed: false, msg: "")
      else
        timed_result(command: command, output: output, start_date: start_date, end_date: end_date,
          rc: rc, changed: true, failed: true, msg: "non-zero return code")
      end
    end

    # expect.py builds its result dict (cmd, stdout, rc, start, end, delta,
    # changed) BEFORE checking rc, so the timeout and non-zero returns carry
    # the same timing fields as a success; an rc of None is omitted from the
    # exported result (Ansible drops a None value), which is why the timeout
    # dict has no rc key at all. Live-verified vs 2.21.6, issue #2588.
    private def timed_result(command : String, output : String, start_date : Time, end_date : Time,
                             rc : Int32?, changed : Bool, failed : Bool, msg : String) : PluginResult
      result = PluginResult.new(changed: changed, failed: failed, msg: msg, cmd: command, stdout: output,
        start: py_datetime(start_date), end: py_datetime(end_date), delta: py_timedelta(end_date - start_date),
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(output), key_order: RESULT_KEY_ORDER)
      result.extra["rc"] = JSON::Any.new(rc.to_i64) if rc
      result
    end

    # str(datetime.datetime.now()) - local wall-clock with exactly six
    # fractional digits, no offset ("2026-10-02 23:26:13.609915").
    private def py_datetime(time : Time) : String
      time.to_s("%F %T.%6N")
    end

    # str(datetime.timedelta) - "H:MM:SS.ffffff" with UNPADDED hours.
    private def py_timedelta(span : Time::Span) : String
      seconds = span.total_seconds
      hours = (seconds / 3600).to_i
      remainder = seconds - hours * 3600
      minutes = (remainder / 60).to_i
      secs = remainder - minutes * 60
      "#{hours}:#{sprintf("%02d", minutes)}:#{sprintf("%02d", secs.to_i)}.#{sprintf("%06d", ((secs - secs.to_i) * 1_000_000).round.to_i)}"
    end

    # Ansible's own default (echo: no) means a sent response's text
    # is NOT echoed back into the captured output - turn off the pty's
    # canonical-mode local echo unless the task explicitly asked for it
    # (echo: true), matching pexpect's own `setecho()` behavior.
    private def setup_slave_echo(slave_io : IO::FileDescriptor, echo : Bool) : Nil
      echo ? slave_io.echo! : slave_io.noecho!
    end

    # Child after fork(): become a session leader and make the pty slave
    # this session's controlling terminal (a plain inherited fd to a tty,
    # with no setsid()/TIOCSCTTY, is never automatically one) - matches
    # what a real interactive shell session looks like to a program
    # checking tcgetpgrp()/expecting job-control signals to work, which
    # `Process.new`'s own spawn (used before this fix) has no hook to
    # arrange between fork and exec. Never returns (always execs or
    # _exits), so the parent's code below never runs in the child.
    #
    # Like pexpect (but unlike a shell), the command string is NOT
    # reinterpreted by /bin/sh - the shlex-split argv execs directly with
    # chdir as the child's cwd.
    private def child_exec(args : Array(String), aslave : LibC::Int, amaster : LibC::Int, chdir : String?) : Nil
      # No GC between fork and exec: the parent's IO::FileDescriptor
      # wrappers for the pty fds are inherited across fork(), and a
      # finalizer firing here would close fds the child still uses.
      GC.disable
      LibC.setsid
      LibC.ioctl(aslave, TIOCSCTTY, 0)
      LibC.dup2(aslave, 0)
      LibC.dup2(aslave, 1)
      LibC.dup2(aslave, 2)
      LibC.close(amaster)
      LibC.close(aslave) if aslave > 2
      LibC.chdir(chdir) if chdir

      argv = Pointer(LibC::Char*).malloc(args.size + 1)
      argv_strs = args.map { |a| a.to_unsafe }
      argv_strs.each_with_index { |ptr, i| argv[i] = ptr }
      argv[args.size] = Pointer(LibC::Char).null
      LibC.execvp(args[0], argv)
      LibC._exit(127) # only reached if execvp itself failed
    end

    # `Process::Status.new(Int)` is deprecated since 1.21 in favour of the
    # portable `Process::Status.[]` - but `[]` takes an exit CODE (or a
    # Signal), and what waitpid(2) hands back is the raw status word, so
    # the keyword ctor naming that word is the right replacement. It only
    # exists from 1.21 on, hence the version guard.
    private def build_status(raw_status : Int32) : Process::Status
      {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 %}
        Process::Status.new(system_exit_status: raw_status)
      {% else %}
        Process::Status.new(raw_status)
      {% end %}
    end

    # pexpect.spawn's own PATH resolution (pexpect.which semantics: no
    # directories, X_OK access, PATH order).
    private def which(name : String) : String?
      return nil if name.empty?
      return name if name.includes?('/') && File::Info.executable?(name) && !File.directory?(name)

      paths = ENV["PATH"]?.try(&.split(':')) || ["/usr/bin", "/bin"]
      paths.each do |dir|
        candidate = "#{dir}/#{name}"
        return candidate if File::Info.executable?(candidate) && !File.directory?(candidate)
      end
      nil
    end

    # shlex.split posix mode (what pexpect.spawn applies to the command
    # string): whitespace-separated tokens, single quotes literal,
    # double quotes honoring backslash escapes for \ " ` $ and newline,
    # backslash outside quotes escaping the next character.
    private def shlex_split(s : String) : Array(String)
      tokens = [] of String
      chars = s.chars
      current = IO::Memory.new
      in_token = false
      i = 0

      while i < chars.size
        c = chars[i]
        if c.whitespace?
          if in_token
            tokens << current.to_s
            current.clear
            in_token = false
          end
          i += 1
        elsif c == '\''
          in_token = true
          i = consume_single_quoted(chars, i, current)
        elsif c == '"'
          in_token = true
          i = consume_double_quoted(chars, i, current)
        elsif c == '\\'
          in_token = true
          i = consume_escape(chars, i, current)
        else
          in_token = true
          current << c
          i += 1
        end
      end

      tokens << current.to_s if in_token
      tokens
    end

    private def consume_single_quoted(chars : Array(Char), start : Int, current : IO::Memory) : Int
      i = start + 1
      while i < chars.size && chars[i] != '\''
        current << chars[i]
        i += 1
      end
      i + 1
    end

    private def consume_double_quoted(chars : Array(Char), start : Int, current : IO::Memory) : Int
      i = start + 1
      while i < chars.size && chars[i] != '"'
        if chars[i] == '\\' && i + 1 < chars.size && "\\\"`$".includes?(chars[i + 1])
          current << chars[i + 1]
          i += 2
        else
          current << chars[i]
          i += 1
        end
      end
      i + 1
    end

    private def consume_escape(chars : Array(Char), start : Int, current : IO::Memory) : Int
      if start + 1 < chars.size
        current << chars[start + 1]
        start + 2
      else
        start + 1
      end
    end

    # Returns (timed_out, exhausted-pattern-or-nil, output). Mirrors
    # pexpect.run's loop: after every read, the EARLIEST match among the
    # patterns in the not-yet-consumed tail is answered (ties keep the
    # earlier-declared pattern, as searcher_re keeps the smallest start),
    # and scanning resumes at the end of that match. pexpect truncates its
    # buffer after each match and calls expect() again, so a second prompt
    # that arrived in the SAME read is answered without waiting for more
    # input; the old per-read scan stranded it until the timeout fired
    # (issue #2588).
    private def read_until_deadline(amaster : LibC::Int, responses : Array(Response), timeout : Int32?) : {Bool, {String, String}?, String}
      buffer = IO::Memory.new
      next_answer = Array.new(responses.size, 0)
      chunk = Bytes.new(4096)
      scan_from = 0
      timed_out = false
      exhausted = nil.as({String, String}?)
      # pexpect.run calls expect() once per answered event, and each call
      # starts a FRESH timeout window from self.timeout - the deadline is
      # restarted after every response sent, not fixed for the whole run.
      # A nil timeout is `timeout: null`: pexpect waits without one.
      deadline = timeout.try { |value| Time.instant + value.seconds }

      loop do
        exhausted, scanned = answer_prompts(amaster, buffer.to_s, responses, next_answer, scan_from)
        break if exhausted

        if scanned != scan_from
          scan_from = scanned
          deadline = timeout.try { |value| Time.instant + value.seconds }
        end

        remaining_ms = -1
        if current_deadline = deadline
          remaining = (current_deadline - Time.instant).total_milliseconds.to_i
          if remaining <= 0
            timed_out = true
            break
          end
          remaining_ms = remaining
        end

        poll_ret = poll_master(amaster, remaining_ms)

        if poll_ret == 0
          # poll(-1) blocks forever and never returns 0, so a zero here is
          # always a real timeout.
          timed_out = true
          break
        elsif poll_ret < 0
          break
        end

        bytes_read = LibC.read(amaster, chunk.to_unsafe, chunk.size).to_i
        break if bytes_read <= 0

        buffer.write(chunk[0, bytes_read])
      end

      {timed_out, exhausted, buffer.to_s}
    end

    private def poll_master(amaster : LibC::Int, remaining_ms : Int32) : Int32
      pfd = LibC::Pollfd.new
      pfd.fd = amaster
      pfd.events = 1_i16 # POLLIN
      pfd.revents = 0_i16
      LibC.poll(pointerof(pfd), 1, remaining_ms)
    end

    # One pexpect expect() step, repeated until the consumed tail holds no
    # more matches: pick the earliest-starting match, send its response (a
    # string response repeats, a list response is consumed in order and
    # EXHAUSTS with Ansible's fail_json wording), and continue after it.
    # Returns the exhaustion (pattern key, text between the previous match
    # and this one, match included) or nil, plus the character offset
    # scanning must resume from.
    private def answer_prompts(
      amaster : LibC::Int, text : String,
      responses : Array(Response),
      next_answer : Array(Int32), scan_from : Int32,
    ) : Tuple({String, String}?, Int32)
      position = scan_from

      loop do
        best_index = -1
        best_match = nil.as(Regex::MatchData?)
        best_begin = 0

        responses.each_with_index do |(_, pattern, _, _), index|
          next unless md = pattern.match(text, position)
          match_begin = md.begin(0)
          next unless best_match.nil? || match_begin < best_begin
          best_index = index
          best_match = md
          best_begin = match_begin
        end

        md = best_match || return {nil, position}
        key, _, answers, is_list = responses[best_index]
        match_end = md.end(0)
        # A zero-width match (an empty pattern) would rescan the same spot
        # forever - pexpect would spin answering it too, so refuse it here.
        break if match_end <= position

        if is_list
          if next_answer[best_index] >= answers.size
            return { {key, text[position...match_end]}, match_end }
          end
          payload = answers[next_answer[best_index]].rstrip('\n') + "\n"
          next_answer[best_index] += 1
        else
          payload = answers[0].rstrip('\n') + "\n"
        end

        bytes = payload.to_slice
        LibC.write(amaster, bytes.to_unsafe, bytes.size)
        position = match_end
      end

      {nil, position}
    end

    # str() of a Python bytes object, which is what expect.py interpolates
    # into "No remaining responses ... output was '%s'" - child_result_list
    # holds bytes because pexpect runs with encoding=None, so the message
    # shows b'...' with Python's byte escaping, not the decoded text.
    private def python_bytes_repr(text : String) : String
      bytes = text.to_slice
      quote = bytes.includes?(0x27_u8) && !bytes.includes?(0x22_u8) ? '"' : '\''
      escaped = String.build do |io|
        bytes.each do |byte|
          case byte
          when 0x5c_u8         then io << "\\\\"
          when 0x0a_u8         then io << "\\n"
          when 0x0d_u8         then io << "\\r"
          when 0x09_u8         then io << "\\t"
          when quote.ord.to_u8 then io << '\\' << quote
          else
            if byte < 0x20 || byte >= 0x7f
              io << "\\x" << byte.to_s(16).rjust(2, '0')
            else
              io << byte.unsafe_chr
            end
          end
        end
      end
      "b#{quote}#{escaped}#{quote}"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ExpectPlugin.new(config)
plugin.run
