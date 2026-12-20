require "json"

module Krikri
  # Ansible's missing_required_lib(<library>) message, verbatim, for a target that cannot import <library>.
  #
  # The shape of the parity problem this covers: several Ansible modules
  # import a Python library at MODULE level, so a target without it
  # fails the task with this message before the module validates a
  # single one of its own arguments. krikri implements those modules
  # natively (its own pty layer for expect, its own XML parser for
  # xml) and therefore does NOT need the library - which is why it used
  # to carry on past the point where Ansible stops, reporting its own
  # downstream failure (or, worse, success) instead. The dependency
  # still decides the outcome, so it is reproduced here: same message,
  # same ordering, same point in the flow. Same precedent as the
  # python3-debian gate in deb822_repository, the gssapi gate in
  # nsupdate/url_preflight and the boto3 gate in the aws modules.
  #
  # Callers whose library has a reason line (gssapi, ...) pass it as
  # `reason`; it sits between the first sentence and the generic advice,
  # with `url`'s "See ... for more info." after it, the two appended in
  # basic.py's own order.
  def self.missing_required_lib_message(library : String, python : String, reason : String? = nil,
                                        url : String? = nil) : String
    "Failed to import the required Python library (#{library}) on #{System.hostname}'s Python #{python}. " \
    "#{reason ? reason + " " : ""}" \
    "#{url ? "See #{url} for more info. " : ""}" \
    "Please read the module documentation and install it in the appropriate location. " \
    "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
    "please consult the documentation on ansible_python_interpreter"
  end

  # Ansible's INTERPRETER_PYTHON_FALLBACK default (ansible-core 2.19.11's
  # config/base.yml), in its own order. Ansible's discovery runs
  # `command -v <name>` over this list on the target and hands the module
  # the FIRST hit, so the sys.executable basic.py reports is that
  # interpreter's - `python3.13` before `/usr/bin/python3`, which on a
  # Debian box resolves to /usr/bin/python3.13 rather than the
  # /usr/bin/python3 symlink a bare `python3` probe would find.
  INTERPRETER_FALLBACK = [
    "python3.13", "python3.12", "python3.11", "python3.10",
    "python3.9", "python3.8", "/usr/bin/python3", "python3",
  ]

  # The target's Python interpreter, the way Ansible's interpreter
  # discovery picks it: the first INTERPRETER_FALLBACK entry `command -v`
  # resolves on the target. nil when the target has none.
  #
  # This runs on the TARGET (each plugin binary is uploaded there), so
  # both the probe and the hostname it reports are the target's own -
  # the same two values Ansible's import failure reports.
  def self.discovered_target_python : String?
    INTERPRETER_FALLBACK.each do |name|
      if resolved = Process.find_executable(name)
        return resolved
      end
    end
    nil
  end

  # The interpreter a task's VARS select for its Python module run, or
  # nil when they leave it to discovery. Real ansible resolves it in
  # module_common's _get_shebang: ansible_python_interpreter when the
  # host pins one (an "auto*" value is the discovery directive, not a
  # path), otherwise the interpreter discovery recorded in
  # discovered_interpreter_python. Same order mysql_connection's driver
  # gate already uses.
  def self.interpreter_from_vars(vars : Hash(String, JSON::Any)?) : String?
    if raw = vars.try(&.["ansible_python_interpreter"]?).try(&.as_s?)
      stripped = raw.strip
      return stripped if !stripped.empty? && !stripped.starts_with?("auto")
    end
    if discovered = vars.try(&.["discovered_interpreter_python"]?).try(&.as_s?)
      stripped = discovered.strip
      return stripped unless stripped.empty?
    end
    nil
  end

  # The interpreter's own sys.executable, which is what Ansible's
  # missing_required_lib names (never the bare command name). Ansible's
  # module runs UNDER that interpreter, so the two are the same path;
  # asking the interpreter is just how Ansible's own message gets built.
  def self.target_python_executable : String?
    return nil unless python = discovered_target_python
    python_executable(python)
  end

  # sys.executable of one specific interpreter (a task's
  # ansible_python_interpreter pin, or discovery's hit), reported the way
  # the module process real runs under would report it.
  def self.python_executable(interpreter : String) : String
    io = IO::Memory.new
    status = Process.run(interpreter, {"-c", "import sys; print(sys.executable)"}, output: io, error: Process::Redirect::Close)
    reported = io.to_s.strip
    status.success? && !reported.empty? ? reported : interpreter
  end

  # (major, minor) of the interpreter the target's module would run
  # under: the task's ansible_python_interpreter pin, else discovery's
  # first hit. Behavior that differs between CPython stdlib versions
  # (urllib's HEAD preservation across redirects in 3.13, http_error_308
  # in 3.11, shutil.rmtree's OSError filename in 3.13) asks here so the
  # probe never gets re-worded or re-fallback'd per caller.
  def self.target_python_version(vars : Hash(String, JSON::Any)? = nil) : Tuple(Int32, Int32)?
    python = interpreter_from_vars(vars) || discovered_target_python
    return nil unless python
    python_version_of(python)
  end

  def self.python_version_of(interpreter : String) : Tuple(Int32, Int32)?
    io = IO::Memory.new
    status = Process.run(interpreter, {"-c", "import sys; print(sys.version_info[0], sys.version_info[1])"},
      output: io, error: Process::Redirect::Close)
    return nil unless status.success?
    parts = io.to_s.strip.split
    return nil unless parts.size == 2
    {parts[0].to_i, parts[1].to_i}
  rescue
    # An interpreter that cannot even be spawned (a bogus
    # ansible_python_interpreter) tells us nothing.
    nil
  end

  # community.crypto's COLLECTION_MINIMUM_CRYPTOGRAPHY_VERSION. Every module
  # in that collection builds its backend through
  # assert_required_cryptography_version, so a target whose interpreter
  # cannot import Python's `cryptography` - or has one older than this -
  # fails the task before the module reads a single file. krikri implements
  # the openssl_* modules natively and does not need the library, which is
  # why it used to carry on where Ansible stopped (issue #2024,
  # pacifica.ansible_certinfra: Ansible failed "Generate an OpenSSL private
  # key ROOT" with the missing-library message while krikri reported it
  # changed).
  CRYPTOGRAPHY_MINIMUM_VERSION = "3.3"

  # The failure text community.crypto's assert_required_cryptography_version
  # produces, or nil when the gate passes (the module would run). `python` is
  # the interpreter the task's module would run under; nil means Ansible's
  # own discovery.
  def self.cryptography_gate(python : String? = nil,
                             minimum : String = CRYPTOGRAPHY_MINIMUM_VERSION) : String?
    interpreter = python || discovered_target_python
    return nil unless interpreter

    probe = "import json\n" \
            "try:\n" \
            "    import cryptography\n" \
            "    from cryptography import x509\n" \
            "except ImportError:\n" \
            "    print(json.dumps({'found': False}))\n" \
            "else:\n" \
            "    print(json.dumps({'found': True, 'version': cryptography.__version__, 'file': cryptography.__file__}))\n"
    io = IO::Memory.new
    status = Process.run(interpreter, {"-c", probe}, output: io, error: Process::Redirect::Close)
    return nil unless status.success?

    data = begin
      JSON.parse(io.to_s)
    rescue
      return nil
    end
    found = data["found"]?.try(&.as_bool?)
    return nil if found.nil?

    unless found
      return missing_required_lib_message("cryptography >= #{minimum}", python_executable(interpreter))
    end

    version = data["version"]?.try(&.as_s?) || "0.0"
    return nil if version_at_least?(version, minimum)
    # No hostname in this branch, unlike missing_required_lib: it names the
    # version it found and the library's own file.
    file = data["file"]?.try(&.as_s?) || ""
    "Cannot detect the required Python library cryptography (>= #{minimum})." \
    " Only found a too old version (#{version}) at #{file}."
  end

  # LooseVersion's numeric comparison, which is what the collection uses
  # (`LooseVersion(minimum) > CRYPTOGRAPHY_VERSION`). Cryptography releases
  # are all dotted integers; a trailing non-numeric part is ignored the way
  # LooseVersion ranks it below the plain version.
  private def self.version_at_least?(version : String, minimum : String) : Bool
    current = version.scan(/\d+/).map(&.[0].to_i)
    required = minimum.scan(/\d+/).map(&.[0].to_i)
    [current.size, required.size].max.times do |index|
      left = current[index]? || 0
      right = required[index]? || 0
      return true if left > right
      return false if left < right
    end
    true
  end

  # Ansible's respawn.probe_interpreters_for_module(candidates, module)
  # verdict: the first candidate interpreter that imports `module`, or nil
  # when none does. Real also probes `ansible.module_utils.basic` in the
  # same import, but its probe puts the ansiballz payload root at the front
  # of PYTHONPATH, so that half always resolves on the target; krikri has
  # no payload, so requiring ansible here rejected every interpreter on a
  # target without Ansible installed (issue #3099). Real skips a candidate
  # path that does not exist and swallows any exception raised while
  # spawning one; output is discarded because callers only need the
  # respawn-or-refuse verdict.
  def self.respawn_interpreter_for_module(candidates : Array(String), module_name : String) : String?
    candidates.each do |interpreter|
      next if interpreter.empty?
      next unless File.exists?(interpreter)
      begin
        status = Process.run(interpreter, {"-c", "import #{module_name}"},
          output: Process::Redirect::Close, error: Process::Redirect::Close)
        return interpreter if status.success?
      rescue
        next
      end
    end
    nil
  end

  # nil when <import_stmt> imports cleanly under the target's Python -
  # the module carries on, exactly as Ansible's does. Otherwise Ansible's
  # exact failure text.
  #
  # `interpreter` is the Python the module ITSELF runs under when a task
  # pins one (ansible_python_interpreter / the recorded discovery), so a
  # caller that has the task's vars passes it; nil falls back to discovery.
  #
  # `detail` is the ImportError's own text for the modules that pass
  # their caught exception along (`module.fail_json(msg=
  # missing_required_lib("pexpect"), exception=PEXPECT_IMP_ERR)`), which
  # real shows in the [ERROR] block only - never in the result's msg -
  # so it is returned SEPARATELY, for the caller to pass as the
  # [ERROR]-only detail rather than appended to the message.
  def self.missing_python_library(library : String, import_stmt : String,
                                  interpreter : String? = nil, url : String? = nil,
                                  reason : String? = nil) : {msg: String, detail: String}?
    missing_python_import(library, "import #{import_stmt}", interpreter, url: url, reason: reason)
  end

  # #missing_python_library for a module whose import is a `from ... import
  # ...` statement. pip.py imports `Requirement` from packaging (falling
  # back to setuptools' pkg_resources), and a bare `import pkg_resources`
  # is NOT equivalent: uninstalling the distro setuptools can leave an
  # empty pkg_resources directory that imports as a namespace package
  # while `from pkg_resources import Requirement` raises (issue #2095,
  # observed on Rocky 9 - krikri passed its gate and installed where real
  # failed).
  def self.missing_python_import(library : String, statement : String,
                                 interpreter : String? = nil, url : String? = nil,
                                 reason : String? = nil) : {msg: String, detail: String}?
    python = interpreter || discovered_target_python
    return nil unless python

    err = IO::Memory.new
    status = Process.run(python, {"-c", statement}, error: err, output: Process::Redirect::Close)
    return nil if status.success?

    # The interpreter just proved it runs, so asking it for its own
    # sys.executable cannot come back empty; fall back to the probed
    # path rather than reaching for not_nil! on a re-probe.
    reported = python_executable(python)
    msg = missing_required_lib_message(library, reported, reason: reason, url: url)
    # Python's own ImportError tail ("No module named 'pexpect'"), which
    # is what real hands fail_json as `exception` - the traceback's last
    # line, "ModuleNotFoundError: No module named 'pexpect'".
    import_error = err.to_s.lines.last?.try(&.strip).try { |line| line.includes?("Error") ? line.split(": ", 2).last : nil }
    {msg: msg, detail: import_error ? "#{msg}: #{import_error}" : ""}
  end

  # Python's own error line for a failed import probe - the whole line,
  # exception class included ("ModuleNotFoundError: No module named
  # 'redis'") - or nil when *statement* imports cleanly under
  # *interpreter*. This is the line a `traceback.format_exc()` captured at
  # the failing import ends on (the last line real hands fail_json as its
  # `traceback` result key), so a counterfeited payload traceback anchors
  # its error line here instead of spelling the error out.
  def self.import_error_line(statement : String, interpreter : String) : String?
    err = IO::Memory.new
    status = Process.run(interpreter, {"-c", statement}, error: err, output: Process::Redirect::Close)
    return nil if status.success?
    line = err.to_s.lines.last?.try(&.strip)
    line && line.includes?("Error") ? line : nil
  end

  # The `tempfile.mkdtemp(prefix='ansible_<module>_payload_')` directory
  # ansible's own ansiballz wrapper stages a module payload in
  # (ansible/_internal/_ansiballz/_wrapper.py), spelled the way real's
  # tracebacks spell it: the target's temp dir (realpath'd - `tempfile`
  # honors TMPDIR) plus tempfile's own 8-character random suffix. A
  # traceback frame raised inside the payload names this directory, and
  # two runs of the SAME engine disagree on its suffix - so it is drawn
  # here with the same name shape (never read off any ansible run), and
  # both transcript comparators mask it (issue #3120).
  def self.ansiballz_payload_dir(module_fqcn : String) : String
    base = begin
      File.real_path(Dir.tempdir)
    rescue
      Dir.tempdir
    end
    suffix = String.build do |io|
      8.times { io << "abcdefghijklmnopqrstuvwxyz0123456789_".chars.sample }
    end
    File.join(base, "ansible_#{module_fqcn}_payload_#{suffix}")
  end

  # The traceback of an ImportError raised at a payload module_utils' own
  # module level and caught in the frame that raised it (the shape
  # community.general's module_utils/redis.py produces:
  # `try: from redis import Redis / except ImportError: REDIS_IMP_ERR =
  # traceback.format_exc()`), which real hands fail_json as its `traceback`
  # result key. Because the exception is caught in its own raising frame,
  # format_exc() carries exactly that one frame - the module_utils file,
  # its line and source - and the error line. The frame's `File` names the
  # ansiballz payload: `<payload dir>/ansible_<module>_payload.zip/<inner
  # path>`, one frame render per payload. *util_path* is the module_utils
  # file's path INSIDE the payload zip (its spelling depends on the
  # collection release - 12.5.0's `plugins/module_utils/redis.py`), *line*
  # and *source* are that file's failing import statement, and
  # *error_line* comes from #import_error_line.
  def self.payload_import_traceback(payload_dir : String, module_fqcn : String,
                                    util_path : String, line : Int32, source : String,
                                    error_line : String) : String
    zip = "ansible_#{module_fqcn}_payload.zip"
    %(Traceback (most recent call last):\n) +
      %(  File "#{payload_dir}/#{zip}/#{util_path}", line #{line}, in <module>\n) +
      %(    #{source}\n) +
      %(#{error_line}\n)
  end
end
