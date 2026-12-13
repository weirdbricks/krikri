#!/usr/bin/env crystal

# tempfile module (ansible.builtin.tempfile) - creates a temporary file or
# directory on the target and returns its path. Always reports changed:
# true (there is no idempotency concept - a fresh, uniquely-named path is
# created on every run, matching Ansible's own tempfile.mkstemp/
# mkdtemp-backed module).
#
# Parameters:
#   state (optional): "file" (default) or "directory"
#   path (optional): parent dir to create the tempfile/dir under (defaults
#     to the target's own tmp dir, same as Python's tempfile module default)
#   prefix (optional): filename prefix (default "ansible.")
#   suffix (optional): filename suffix (default "")

require "json"
require "../src/krikri/base_plugin"

module Krikri
  class TempfilePlugin < BasePlugin
    # Python's tempfile.gettempdir() found no usable directory at all -
    # its FileNotFoundError text is the module's own failure message.
    private class NoUsableTempDir < Exception
    end

    def execute : PluginResult
      # Real tempfile passes no supports_check_mode=True to its
      # AnsibleModule, so Ansible's action plugin never runs the
      # module under check mode at all - the task skips with "check mode
      # not supported for this module" (podman-diff tempfile_edge_cases
      # T6). This plugin used to run the real mktemp remotely AND report
      # changed:true: a genuine side effect under check mode plus a
      # wrong skip/ok accounting.
      if true?(@params["_ansible_check_mode"]?)
        invoked = @params["_module_name"]? || "ansible.builtin.tempfile"
        return PluginResult.new(changed: false, failed: false, msg: "remote module (#{invoked}) does not support check mode", skipped: true)
      end

      state = normalized_state
      unless {"file", "directory"}.includes?(state)
        return PluginResult.new(changed: false, failed: true, msg: "value of state must be one of: file, directory, got: #{state}")
      end

      # 2.21 added a validity gate: prefix/suffix must be single file-name
      # components (no path separators), checked BEFORE any creation.
      # Python's truthiness applies - an empty string passes. The message
      # renders the value with Python's repr() (quoted, escaped), never
      # as the raw bytes: a prefix holding a newline prints as 'a\nb'.
      {"prefix", "suffix"}.each do |param|
        value = @params[param]?
        next if value.nil? || value.empty?
        unless value == File.basename(value)
          return PluginResult.new(changed: false, failed: true, msg: "#{param} must be a valid file name component, got #{py_repr(value)}")
        end
      end

      dir = target_dir
      begin
        dir ||= default_temp_dir
      rescue ex : NoUsableTempDir
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "No usable temporary directory found")
      end

      # Creation is attempted FIRST and its own errno reported, the way
      # Python's mkstemp/mkdtemp lets os.open/os.mkdir raise. Pre-checking
      # the directory with a stat/`test -d` pair answered ENOENT for every
      # failure it did not recognize, so a too-long path reported "No such
      # file or directory" where real reported "File name too long", and a
      # plain unwritable directory escaped as Crystal's own File::Error
      # text instead of str(OSError).
      path = begin
        create_unique(state, dir)
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true, msg: creation_failure(ex, dir, state))
      end
      # Real tempfile's success result runs changed, path, then the
      # add_path_info stat block, then failed (live-verified vs 2.19.11
      # via a registered result, state file and directory alike; msg: ""
      # never serializes). add_path_info re-derives state from the stat,
      # so the explicit state: only covers the not-yet-statable edge.
      res = PluginResult.new(changed: true, failed: false, msg: "", path: path, state: state, key_order: SUCCESS_KEY_ORDER)
      add_path_info(res, path)
      res
    end

    private SUCCESS_KEY_ORDER = %w[changed path uid gid owner group mode state secontext size failed]

    private def normalized_state : String
      state = @params["state"]?
      state = "file" if state.nil? || state.empty?
      state
    end

    # AnsibleModule's own type='path' conversion is just
    # os.path.expanduser(os.path.expandvars(value)) - it neither makes the
    # path absolute nor normalizes it, so `77`, `./x` and `77/` all survive
    # as written. That verbatim string is what mkdtemp hands to
    # os.mkdir() and therefore what its failure message quotes.
    private def raw_dir : String?
      # An explicit `path: null` is NOT an empty string to real: path has
      # no default, so basic.py's type check skips the None and mkstemp/
      # mkdtemp receive dir=None - i.e. Python's default temp dir. The
      # str-typed prefix/suffix differ: their '' default makes
      # check_type_str turn null into '' (see #name_prefix).
      return nil if explicit_null_param?("path")

      @params["path"]?.try { |pth| expand_tilde(expand_vars(pth)) }
    end

    # os.path.expandvars, which AnsibleModule's type='path' applies to
    # `path` BEFORE expanduser: `$NAME`/`${NAME}` are replaced from the
    # module process's environment, and a name that is unset (or malformed:
    # `$1`, `${A-B}`) is left in place verbatim - never an error. That
    # environment is the task's `environment:` overlaid on the connection's
    # own, but this plugin process only inherits the latter
    # (BasePlugin#remote_exec applies the overlay to shelled-out commands
    # only), so the overlay is read off the wire like command.cr's own
    # expand_vars does.
    private def expand_vars(text : String) : String
      return text unless text.includes?('$')

      env = task_environment
      text.gsub(/\$(?:\{[^}]*\}|[A-Za-z0-9_]+)/) do |matched|
        name = matched.starts_with?("${") ? matched[2..-2] : matched[1..]
        env.try(&.[]?(name)) || ENV[name]? || matched
      end
    end

    # Python's repr() of a str, which is how 2.21's prefix/suffix gate
    # renders the offending value: single quotes unless the value holds a
    # ' and no ", with backslashes doubled and control characters escaped
    # ('a\nb/c', never a raw newline). Same rules as
    # ResultDisplay.python_repr_string, duplicated here because a plugin
    # binary cannot require the controller's task_executor tree.
    private def py_repr(raw : String) : String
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
            if char.printable?
              io << char
            elsif char.ord < 0x100
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            elsif char.ord < 0x10000
              io << "\\u" << char.ord.to_s(16).rjust(4, '0')
            else
              io << "\\U" << char.ord.to_s(16).rjust(8, '0')
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # Where the tempfile is actually created: a relative path resolves
    # against the module's own working directory and `.`, `..` and
    # duplicate/trailing slashes collapse, matching Python's
    # os.path.abspath (which Ansible's mkstemp applies to `dir`, and which
    # both mkstemp and mkdtemp apply to the path they return - so the
    # absolute form is also what the mktemp template must use to get an
    # absolute path back). Only mkdtemp's failure message still shows
    # the verbatim form - see #creation_failure.
    private def target_dir : String?
      raw_dir.try { |pth| unfrackpath(pth) }
    end

    private def unfrackpath(path : String) : String
      normpath(path.starts_with?('/') ? path : "#{base_dir}/#{path}")
    end

    # The working directory a Ansible module resolves a relative
    # path against. Under a local connection that is the playbook's own
    # directory (ansible's local connection plugin runs every module with
    # cwd = the playbook's basedir) - NOT the shell the playbook happened
    # to be launched from, which is what a bare Dir.current would use.
    # Over SSH the module runs with the remote user's home as its cwd,
    # which is exactly where the uploaded plugin binary is itself
    # running, so Dir.current is already right there.
    private def base_dir : String
      if local_connection? && (dir = @vars["playbook_dir"]?.try(&.as_s?))
        dir
      else
        Dir.current
      end
    end

    private def normpath(path : String) : String
      parts = [] of String
      path.split('/').each do |part|
        next if part.empty? || part == "."
        if part == ".."
          parts.pop unless parts.empty?
        else
          parts << part
        end
      end
      # POSIX normpath's one special case: exactly two leading slashes are
      # an implementation-defined root and survive normalization; three or
      # more collapse to one.
      prefix = path.starts_with?("//") && !path.starts_with?("///") ? "//" : "/"
      prefix + parts.join('/')
    end

    # Python's tempfile.gettempdir() when `path` is absent: the first
    # candidate a probe write actually succeeds in. Crystal's Dir.tempdir
    # returns the TMPDIR value unconditionally, so a TMPDIR pointing at a
    # missing or unwritable directory failed the task where real falls
    # through to /tmp, and a relative TMPDIR produced a relative path where
    # real abspaths it. Candidate order and the writability probe are
    # _candidate_tempdir_list/_get_default_tempdir's.
    private def default_temp_dir : String
      env = task_environment
      candidates = [] of String
      {"TMPDIR", "TEMP", "TMP"}.each do |name|
        value = env.try(&.[]?(name)) || ENV[name]?
        candidates << value if value && !value.empty?
      end
      candidates.concat(["/tmp", "/var/tmp", "/usr/tmp"])
      candidates << base_dir

      candidates.each do |candidate|
        dir = unfrackpath(candidate)
        return dir if temp_dir_usable?(dir)
      end

      # FileNotFoundError(ENOENT, "No usable temporary directory found in
      # %s" % dirlist) - the list keeps the candidates as they were built
      # (env values verbatim, cwd last), rendered with Python's list repr.
      raise NoUsableTempDir.new(
        "[Errno 2] No usable temporary directory found in [#{candidates.map { |candidate| py_repr(candidate) }.join(", ")}]")
    end

    # _get_default_tempdir's probe: a candidate is usable only if a file
    # can be created (0600), written and unlinked there. EEXIST means the
    # random name was taken, so try another; any other errno (EACCES,
    # ENOENT, EROFS, ENAMETOOLONG...) disqualifies the candidate.
    private def temp_dir_usable?(dir : String) : Bool
      100.times do
        probe = os_path_join(dir, random_name)
        begin
          next if File.info?(probe, follow_symlinks: false)
          File.open(probe, "w", 0o600) { |io| io << "blat" }
          File.delete(probe)
          return true
        rescue ex : File::Error
          next if ex.os_error == Errno::EEXIST
          return false
        end
      end
      false
    end

    # Ansible's failure text is str(OSError) from the failed open/mkdir, i.e.
    # "[Errno 2] No such file or directory: '<path>/<prefix><8 random
    # chars><suffix>'" - and the two states legitimately quote DIFFERENT
    # directory forms. Python's tempfile does
    #   mkstemp (state: file):      dir = _os.path.abspath(dir)  <- first
    #   mkdtemp (state: directory): file = _os.path.join(dir, name)
    # so only mkstemp resolves and normalizes `path` up front; mkdtemp
    # joins the user's own string and its OSError names that string as
    # written. The 8 characters are mkstemp's own random name (lowercase
    # letters, digits and underscore, exactly Python's
    # tempfile._RandomNameSequence), which is why this reproduces the
    # shape and not the same bytes Ansible would have picked.
    private def creation_failure(ex : File::Error, dir : String, state : String) : String
      errno = ex.os_error
      # Every failure this plugin constructs carries a real errno; the
      # Crystal text is only a fallback for a non-POSIX os_error.
      return "Failed to create temporary #{state}: #{ex.message}" unless errno.is_a?(Errno)

      # The name is the one the failed syscall actually used, so the
      # message quotes exactly the attempt real would have made.
      name = File.basename(ex.file)
      quoted = os_path_join(state == "directory" ? (raw_dir || dir) : dir, name)
      "[Errno #{errno.value}] #{errno.message}: '#{quoted}'"
    end

    # os.path.join's two-argument form: a directory already ending in a
    # separator absorbs the extra one, and an empty directory is ignored
    # entirely (`os.path.join('', name)` is just `name`).
    private def os_path_join(dir : String, name : String) : String
      return name if dir.empty?
      dir.ends_with?('/') ? "#{dir}#{name}" : "#{dir}/#{name}"
    end

    # basic.py's check_type_str turns the None of `prefix: ~` into '' (an
    # option WITH a default still goes through the type check), and an
    # explicit `prefix: ""` is '' too - both leave mkstemp without any
    # prefix, since Python's _sanitize_params only substitutes its
    # "ansible." template for a None. The default therefore applies to an
    # ABSENT parameter alone.
    private def name_prefix : String
      @params["prefix"]? || "ansible."
    end

    private def name_suffix : String
      @params["suffix"]? || ""
    end

    private def random_name : String
      alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_"
      String.build do |io|
        8.times { io << alphabet[Random::Secure.rand(alphabet.size).to_i] }
      end
    end

    # coreutils mktemp would hand back 6 mixed-case characters; Python's
    # mkstemp/mkdtemp name is 8 lowercase/digit/underscore characters, and
    # that name is echoed in later task output (e.g. an unarchive "Failed to
    # find handler" message), so its length shows in the bytes. Created
    # exclusively with the same 0600 (file) / 0700 (directory) modes.
    private def create_unique(state : String, dir : String) : String
      base = dir.chomp('/')
      loop do
        path = "#{base}/#{name_prefix}#{random_name}#{name_suffix}"
        next if File.info?(path, follow_symlinks: false)
        if state == "directory"
          Dir.mkdir(path, 0o700)
        else
          File.open(path, "w", 0o600) { }
        end
        return path
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::TempfilePlugin.new(config)
plugin.run
