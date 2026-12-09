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
      # a real subprocess would find and exec it. *search_path* overrides the
      # PATH a bare name is resolved against, for callers whose child runs
      # with a task `environment:` PATH (subprocess's execvpe searches the
      # CHILD's PATH, not this process's).
      def exec_check(exe : String, search_path : String? = nil) : {Int32, String}?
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
          path = search_path ? find_in_path(exe, search_path) : Process.find_executable(exe)
          return {2, "No such file or directory"} unless path
          return {8, "Exec format error"} unless executable_format?(path)
          nil
        end
      end

      # The first executable regular file named *name* under the
      # colon-separated *path*, the order execvpe walks it in.
      private def find_in_path(name : String, path : String) : String?
        path.split(':').each do |dir|
          next if dir.empty?
          candidate = File.join(dir, name)
          return candidate if File::Info.executable?(candidate) && !File.directory?(candidate)
        end
        nil
      end

      # Everything either image format needs identified: a "#!" pair, an
      # ELF's class/endianness/e_machine (offset 18) or a Mach-O magic.
      FORMAT_HEADER_BYTES = 20

      # A universal ("fat") Mach-O identifies its slices in the 4 bytes
      # after the magic.
      FAT_HEADER_BYTES = 8

      # <mach-o/loader.h>: MH_MAGIC/MH_CIGAM/MH_MAGIC_64/MH_CIGAM_64, the
      # four values a file's first 4 bytes spell out in either byte order.
      MACHO_MAGICS = [0xfeedface_u32, 0xfeedfacf_u32, 0xcefaedfe_u32, 0xcffaedfe_u32]

      # <mach-o/fat.h>: FAT_MAGIC/FAT_MAGIC_64. The same two values read
      # little-endian are FAT_CIGAM/FAT_CIGAM_64. 0xcafebabe is also the
      # Java class-file magic, which is why #macho_format? sanity-checks
      # the slice count instead of trusting the magic alone.
      FAT_MAGICS = [0xcafebabe_u32, 0xcafebabf_u32]

      # Real universal binaries carry a handful of slices (an Intel
      # macOS one has 2-3); a Java class file's major version lands well
      # above this, so the bound separates the two.
      MAX_FAT_SLICES = 16

      # Whether execve() would accept *path* as a runnable image. The
      # answer is the PLATFORM's, because each kernel takes its own small
      # set of shapes: a script whose first two bytes are "#!" is one
      # everywhere, then Linux's binfmt_elf wants an ELF matching this
      # host's class and machine while macOS wants a Mach-O image (thin
      # or universal). Answering the Linux set everywhere failed EVERY
      # command on a macOS controller (issue #2104: `command: echo hi`
      # reported "[Errno 8] Exec format error: b\"/bin/cat\"", because
      # /bin/cat, /usr/bin/true and every other macOS binary is Mach-O;
      # `shell` was unaffected because it never takes this pre-check).
      # Anything else - the zero-byte restic-0.15.1 a failed
      # `bzip2 -dc > file` redirect leaves behind (l3d.restic's
      # "(INSTALL) Test the binary", round 1796026179), a truncated
      # download, a binary built for another architecture - is ENOEXEC,
      # which Ansible's run_command reports as rc 8 because its Popen
      # execve()s the file directly. This can only be a pre-check:
      # Crystal's Process.new goes through execvpe, whose glibc
      # compatibility fallback re-runs such a file through /bin/sh
      # instead of returning the errno, so an empty one exits 0 (and on
      # macOS, where there is no such fallback, the raised File::Error
      # carries no errno Crystal can read back, so ansible's rc 8 would
      # arrive as 257).
      def executable_format?(path : String) : Bool
        File.open(path, "rb") do |file|
          head = Bytes.new(FORMAT_HEADER_BYTES)
          read = file.read(head)
          return false if read < 2
          return true if head[0] == 0x23 && head[1] == 0x21
          {% if flag?(:darwin) %}
            macho_format?(head, read)
          {% else %}
            elf_format?(head, read)
          {% end %}
        end
      rescue File::Error
        # An execute-only file is still runnable (execve needs +x, not +r),
        # and one deleted between the caller's stat and this read reaches
        # the spawn's own ENOENT - either way nothing here can claim ENOEXEC.
        true
      end

      # Linux's binfmt_elf verdict: an ELF of this host's class whose
      # e_machine this host's kernel accepts.
      def elf_format?(head : Bytes, read : Int32) : Bool
        return false unless read == FORMAT_HEADER_BYTES && elf_magic?(head)
        # e_ident[EI_CLASS]: 1 is 32-bit, 2 is 64-bit.
        return false unless head[4] == (sizeof(Void*).to_u8 == 8 ? 2_u8 : 1_u8)
        machine = if head[5] == 2 # e_ident[EI_DATA]: big endian
                    (head[18].to_i << 8) | head[19]
                  else
                    (head[19].to_i << 8) | head[18]
                  end
        ELF_MACHINE == 0 || machine == ELF_MACHINE
      end

      # macOS's Mach-O verdict: a thin image of either class or byte
      # order, or a universal one naming at least one slice. The CPU type
      # is deliberately not checked - Rosetta runs an x86_64 slice on
      # Apple silicon, so a slice this build's own architecture does not
      # name is still runnable and claiming ENOEXEC for it would be wrong.
      def macho_format?(head : Bytes, read : Int32) : Bool
        return false unless read >= FAT_HEADER_BYTES
        magic_be = uint32_be(head, 0)
        magic_le = uint32_le(head, 0)
        return true if MACHO_MAGICS.includes?(magic_be) || MACHO_MAGICS.includes?(magic_le)
        count = fat_slice_count(head, magic_be, magic_le)
        !count.nil? && 1 <= count <= MAX_FAT_SLICES
      end

      private def fat_slice_count(head : Bytes, magic_be : UInt32, magic_le : UInt32) : UInt32?
        if FAT_MAGICS.includes?(magic_be)
          uint32_be(head, 4)
        elsif FAT_MAGICS.includes?(magic_le)
          uint32_le(head, 4)
        end
      end

      private def uint32_be(bytes : Bytes, offset : Int32) : UInt32
        (bytes[offset].to_u32 << 24) | (bytes[offset + 1].to_u32 << 16) |
          (bytes[offset + 2].to_u32 << 8) | bytes[offset + 3].to_u32
      end

      private def uint32_le(bytes : Bytes, offset : Int32) : UInt32
        (bytes[offset + 3].to_u32 << 24) | (bytes[offset + 2].to_u32 << 16) |
          (bytes[offset + 1].to_u32 << 8) | bytes[offset].to_u32
      end

      private def elf_magic?(head : Bytes) : Bool
        head[0] == 0x7f && head[1] == 'E'.ord && head[2] == 'L'.ord && head[3] == 'F'.ord
      end
    end
  end
end
