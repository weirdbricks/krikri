require "./python_lib_gate"

module Krikri
  # CPython's `shutil.rmtree` OSError text, as ansible's modules print it
  # inside `rmtree failed: <OSError>` (ansible.builtin.file's state=absent
  # and community.general.deploy_helper's state=absent both do).
  #
  # The filename in that text depends on the interpreter the module would
  # run under, because shutil.rmtree removes children relative to a
  # directory descriptor:
  #   - Python 3.12 (ubuntu 24.04's /usr/bin/python3) hands the BARE child
  #     name to os.unlink/os.rmdir/os.open, so the bind-mounted
  #     authorized_keys of issue #2942's ryanlelek.sshd round fails as
  #     "[Errno 16] Device or resource busy: 'authorized_keys'".
  #   - Python 3.13 rewrites err.filename to the full path of the frame that
  #     failed, so the same unlink failure reports the PARENT directory
  #     while a failing rmdir/scandir/open reports the directory itself.
  # A krikri plugin IS the target's own process, so the shape is picked from
  # the interpreter ansible's module would use there - the same
  # target-Python arbitration get_url's redirect method and
  # AnsibleInstall's caret lines already do.
  module RmtreeErrors
    # An unknown host (no interpreter to ask) gets 3.13: it is what distros
    # ship now, and it is the shape a wrong guess changes least.
    DEFAULT_PYTHON_MINOR = 13

    # The path CPython puts in str(OSError) when rmtree rooted at *root*
    # fails on the entry Crystal's FileUtils.rm_r reported as *failing*
    # (nil when the error names no file).
    def self.reported_path(root : String, failing : String?, python_minor : Int32) : String
      entry = failing || root
      # The root's own scandir/rmdir runs on the absolute path under both
      # versions, so it always reports the root.
      return root if entry == root
      # 3.12's fd-relative syscalls only ever see the entry name.
      return File.basename(entry) if python_minor < 13
      # 3.13 names the failing frame: an unlink runs in the parent's frame,
      # an rmdir/open/scandir in the entry's own.
      directory_entry?(entry) ? entry : File.dirname(entry)
    end

    # OSError.__str__: "[Errno 13] Permission denied: '<path>'".
    def self.oserror_text(root : String, ex : File::Error, python_minor : Int32) : String
      error = ex.os_error
      return ex.message || "OSError" unless error
      "[Errno #{error.value}] #{error.message}: '#{reported_path(root, ex.file, python_minor)}'"
    end

    # Minor version of the interpreter the target's module would run under:
    # the task's ansible_python_interpreter pin, else discovery's first hit.
    def self.target_python_minor(vars : Hash(String, JSON::Any)?) : Int32
      python = Krikri.interpreter_from_vars(vars) || Krikri.discovered_target_python
      return DEFAULT_PYTHON_MINOR unless python

      io = IO::Memory.new
      status = Process.run(python, {"-c", "import sys; print(sys.version_info[0], sys.version_info[1])"},
        output: io, error: Process::Redirect::Close)
      parts = io.to_s.strip.split
      return DEFAULT_PYTHON_MINOR unless status.success? && parts.size == 2 && parts[0].to_i == 3

      parts[1].to_i
    rescue
      # An interpreter that cannot even be spawned (a bogus
      # ansible_python_interpreter) tells us nothing; keep the modern
      # stdlib's shape.
      DEFAULT_PYTHON_MINOR
    end

    private def self.directory_entry?(path : String) : Bool
      info = File.info?(path, follow_symlinks: false)
      info ? info.type.directory? : false
    rescue File::Error
      # An entry that vanished or cannot be probed is treated as a file:
      # that is the branch CPython's blind os.unlink takes when its own
      # is_dir() probe fails.
      false
    end
  end
end
