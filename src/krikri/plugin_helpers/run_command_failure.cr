require "./ansible_splitlines"
require "./heuristic_log_sanitize"

module Krikri
  module PluginHelpers
    # AnsibleModule.run_command's two failure shapes, for plugins
    # that shell out the way Ansible modules do (module.run_command with
    # check_rc):
    #
    # 1. An exec that never started (missing or unexecutable binary)
    #    surfaces the caught OSError: rc=errno, empty stdout/stderr,
    #    msg "Error executing command.", the cleaned (space-joined)
    #    command string, and the exception text "[Errno N] <reason>:
    #    b'<exe>'". Ansible 2.19 composes the display header as
    #    "<msg>: <exception str>" from that exception field while the
    #    dumped result keeps the bare msg - krikri's result display
    #    mirrors that whenever a failed result carries a real
    #    `exception` value (anything but the "(traceback unavailable)"
    #    placeholder).
    # 2. A started exec that exited non-zero under check_rc=True fails
    #    with msg=stderr.rstrip() plus cmd/rc/stdout/stderr (and the
    #    _lines splits the display adds).
    #
    # The errno/reason pairs come from the execve failure the module's
    # subprocess.Popen would see: ENOENT (2, "No such file or
    # directory") for a missing file, EACCES (13, "Permission denied")
    # for an existing non-executable one, ENOEXEC (8, "Exec format
    # error") for a file the kernel will not run (see
    # #executable_format?).
    module RunCommandFailure
      extend self

      # The ELF e_machine this host's own binfmt_elf accepts; 0 when the
      # build's architecture is not named here, which skips the machine
      # half of the format check rather than guessing at it.
      ELF_MACHINE = {% if flag?(:x86_64) %} 62 {% elsif flag?(:aarch64) %} 183 {% elsif flag?(:i386) %} 3 {% elsif flag?(:arm) %} 40 {% else %} 0 {% end %}

      # exec never started (OSError shape). *errno*/*reason* describe the
      # execve failure; *exe* is the binary path exactly as the module
      # passed it (the b'...' quoting is Python's own errno repr).
      def exec_failure(exe : String, errno : Int32, reason : String, cmd : String) : Krikri::PluginResult
        res = Krikri::PluginResult.new(
          changed: false, failed: true, msg: "Error executing command.",
          cmd: cmd, rc: errno, stdout: "", stderr: "",
          stdout_lines: [] of String, stderr_lines: [] of String,
        )
        res.extra["exception"] = JSON::Any.new("[Errno #{errno}] #{reason}: b'#{exe}'")
        res
      end

      # ENOENT convenience of #exec_failure.
      def not_found(exe : String, cmd : String) : Krikri::PluginResult
        exec_failure(exe, 2, "No such file or directory", cmd)
      end

      # EACCES convenience of #exec_failure.
      def permission_denied(exe : String, cmd : String) : Krikri::PluginResult
        exec_failure(exe, 13, "Permission denied", cmd)
      end

      # Non-zero exit under check_rc=True (the sanitized stderr becomes
      # the msg). basic.py's _return_formatted derives stdout_lines/
      # stderr_lines from the raw output for every fail_json that
      # carries stdout/stderr - and krikri's fatal dump shows the
      # plugin's raw result, so the helper derives them here (Python
      # str.splitlines semantics, empty output -> []).
      def nonzero_exit(cmd : String, rc : Int32, stdout : String, stderr : String) : Krikri::PluginResult
        Krikri::PluginResult.new(
          changed: false, failed: true, msg: HeuristicLogSanitize.sanitize(stderr.rstrip),
          cmd: cmd, rc: rc, stdout: stdout, stderr: stderr,
          stdout_lines: AnsibleSplitlines.split(stdout),
          stderr_lines: AnsibleSplitlines.split(stderr),
        )
      end

      # Real the Ansible module get_bin_path's ValueError
      # when the binary is nowhere to be found. Real surfaces it as a
      # bare fail_json-style msg (live-verified vs 2.19.11: the fatal
      # msg carries no "Task failed:" chain prefix).
      def bin_path_missing(name : String, searched_paths : String) : String
        %(Failed to find required executable "#{name}" in paths: #{searched_paths})
      end

      # True when *exe* (an executable override param, used VERBATIM like
      # Ansible's `executable.split(" ")` - never a PATH search) would fail
      # execve. Returns the errno/reason pair it fails with, or nil when
      # a real subprocess would find and exec it.
      def exec_check(exe : String) : {Int32, String}?
        if exe.includes?("/")
          return {2, "No such file or directory"} unless File.exists?(exe)
          # execve on a directory fails with EACCES even when the dir bits
          # allow traversal - Ansible's npm `_exec` runs right after its own
          # os.makedirs(path), so an executable:/path pointing at the
          # freshly-created path DIRECTORY surfaces [Errno 13]
          # (live-verified vs 2.19.11, npm #184).
          return {13, "Permission denied"} if File.directory?(exe)
          return {13, "Permission denied"} unless File::Info.executable?(exe)
          return {8, "Exec format error"} unless executable_format?(exe)
          nil
        else
          # A bare name goes through the execvpe PATH search.
          path = Process.find_executable(exe)
          return {2, "No such file or directory"} unless path
          return {8, "Exec format error"} unless executable_format?(path)
          nil
        end
      end

      # Whether execve() would accept *path* as a runnable image. The
      # kernel takes exactly two shapes: a script whose first two bytes
      # are "#!" (it starts the named interpreter itself) and an ELF
      # image matching this host's class and machine. Anything else - the
      # zero-byte restic-0.15.1 a failed `bzip2 -dc > file` redirect
      # leaves behind (l3d.restic's "(INSTALL) Test the binary", round
      # 1796026179), a truncated download, a binary built for another
      # architecture - is ENOEXEC, which Ansible's run_command reports as
      # rc 8 because its Popen execve()s the file directly. This can only
      # be a pre-check: Crystal's Process.new goes through execvpe, whose
      # glibc compatibility fallback re-runs such a file through /bin/sh
      # instead of returning the errno, so an empty one exits 0.
      def executable_format?(path : String) : Bool
        File.open(path, "rb") do |file|
          head = Bytes.new(20)
          read = file.read(head)
          return false if read < 2
          return true if head[0] == 0x23 && head[1] == 0x21
          return false unless read == 20 && elf_magic?(head)
          # e_ident[EI_CLASS]: 1 is 32-bit, 2 is 64-bit.
          return false unless head[4] == (sizeof(Void*).to_u8 == 8 ? 2_u8 : 1_u8)
          machine = if head[5] == 2 # e_ident[EI_DATA]: big endian
                      (head[18].to_i << 8) | head[19]
                    else
                      (head[19].to_i << 8) | head[18]
                    end
          ELF_MACHINE == 0 || machine == ELF_MACHINE
        end
      rescue File::Error
        # An execute-only file is still runnable (execve needs +x, not +r),
        # and one deleted between the caller's stat and this read reaches
        # the spawn's own ENOENT - either way nothing here can claim ENOEXEC.
        true
      end

      private def elf_magic?(head : Bytes) : Bool
        head[0] == 0x7f && head[1] == 'E'.ord && head[2] == 'L'.ord && head[3] == 'F'.ord
      end
    end
  end
end
