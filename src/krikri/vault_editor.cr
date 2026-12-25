require "./ansible_config"
require "./local_tmp"
require "./vault"

module Krikri
  # ansible's VaultEditor: `ansible-vault create` and `edit`, which put the
  # plaintext in a private temporary file, run an editor on it and encrypt
  # what comes back.
  #
  # WHY so defensive: that temporary file is the decrypted secret, so it has
  # to be gone on every path out of here, including a signal. Nothing below
  # calls `exit` while it exists (exit skips `ensure`); failures are raised
  # and reported by VaultCli after the cleanup ran. The target is only ever
  # replaced whole, through *save*, after the new ciphertext exists.
  module VaultEditor
    # A failure to report as "[ERROR]: message", with ansible's exit code.
    class Error < Exception
      getter code : Int32

      def initialize(message : String, @code : Int32 = 1)
        super(message)
      end
    end

    # A signal arrived while the plaintext was on disk.
    class Interrupted < Exception
      getter signal : Signal

      def initialize(@signal : Signal)
        super("interrupted")
      end
    end

    # Writes ciphertext over a destination: path, content, mode/owner to keep.
    alias Save = Proc(String, String, File::Info?, Nil)

    SIGNALS = [Signal::INT, Signal::TERM, Signal::HUP, Signal::QUIT]

    # ansible's own exit code for an exception it did not expect.
    UNEXPECTED = 250

    # How long ansible's subprocess gives the editor after a Ctrl-C before
    # killing it (Python's Popen waits 0.25s on KeyboardInterrupt).
    EDITOR_GRACE = 250.milliseconds

    private class State
      property signal : Signal? = nil
      property process : Process? = nil

      def check : Nil
        if caught = signal
          raise Interrupted.new(caught)
        end
      end

      def stop_editor : Nil
        running = process
        return unless running
        spawn do
          sleep EDITOR_GRACE
          running.terminate(graceful: false) unless running.terminated?
        rescue RuntimeError
          # it ended between the check and the kill
        end
      end
    end

    # ansible's create_file. *target* is used as typed, not resolved.
    def self.create(target : String, password : String, label : String, save : Save) : Nil
      make_parent(File.dirname(target))
      raise Error.new("#{target} exists, please use 'edit' instead") if File.file?(target)

      session(target, nil) do |data, tmp_name|
        # ansible moves its temp file onto the target, so a directory
        # receives a file named after that temp file.
        dest = Dir.exists?(target) ? File.join(target, tmp_name) : target
        store(dest, data, password, label, save)
      end
    end

    # ansible's edit_file, after the caller has followed symlinks and
    # decrypted: *password* and *label* are the ones the file already uses.
    def self.edit(target : String, plaintext : String, password : String, label : String, save : Save) : Nil
      session(target, plaintext) do |data, _|
        store(target, data, password, label, save)
      end
    end

    private def self.store(dest : String, data : String, password : String, label : String, save : Save) : Nil
      raise Error.new("input is already encrypted") if data.starts_with?(Vault::HEADER_PREFIX) && data.ascii_only?
      content = Vault.encrypt(data, password, label)
      begin
        # the mode and owner are those the file has now, after the editing
        save.call(dest, content, File.info?(dest))
      rescue ex : File::Error | IO::Error
        raise unexpected("#{os_error_text(ex)}: #{py_repr(dest)}")
      end
    end

    private def self.make_parent(dir : String) : Nil
      return if Dir.exists?(dir) || File.exists?(dir)
      STDERR.puts "[WARNING]: #{dir} does not exist, creating..."
      full = File.expand_path(dir, home: true)
      old = LibC.umask(0o077)
      begin
        Dir.mkdir_p(full, 0o700)
      rescue ex : File::Error
        raise Error.new("Unable to create local directories '#{full}': #{os_error_text(ex)}: b'#{full}'")
      ensure
        LibC.umask(old)
      end
    end

    # Runs the editor on a temporary copy of *existing* (nothing for a new
    # file) and yields what it left behind, unless that is unchanged.
    private def self.session(target : String, existing : String?, & : String, String ->) : Nil
      state = State.new
      SIGNALS.each do |sig|
        sig.trap do |caught|
          state.signal ||= caught
          state.stop_editor
        end
      end
      # as ansible does for the whole run: whatever the editor creates
      # beside the plaintext (swap and backup files) is private too
      old_umask = LibC.umask(0o077)

      begin
        dir = make_tmp_dir
        begin
          tmp = File.join(dir, "tmp#{LocalTmp.suffix}#{File.extname(resolved(target))}")
          command = editor_command(tmp)
          write_private(tmp, existing || "")
          state.check
          run_editor(command, state)
          data = read_back(tmp)
          yield data, File.basename(tmp) unless data == existing
        ensure
          destroy(dir)
        end
      ensure
        LibC.umask(old_umask)
        # let a signal that is already pending reach its handler
        sleep 10.milliseconds
        SIGNALS.each(&.reset)
        state.check
      end
    end

    private def self.resolved(path : String) : String
      File.exists?(path) ? File.realpath(path) : File.expand_path(path)
    end

    # A fresh 0700 directory under ansible's DEFAULT_LOCAL_TMP.
    private def self.make_tmp_dir : String
      base = AnsibleConfig.local_tmp
      dir = File.join(base, "ansible-local-#{Process.pid}#{LocalTmp.suffix}")
      Dir.mkdir_p(base, 0o700)
      Dir.mkdir(dir, 0o700)
      dir
    rescue ex : File::Error
      raise Error.new("Unable to create local directories '#{dir}': #{os_error_text(ex)}: b'#{dir}'")
    end

    private def self.write_private(path : String, content : String) : Nil
      File.open(path, "w", 0o600) do |io|
        io.chmod(0o600)
        io.write(content.to_slice)
      end
    end

    private def self.editor_command(path : String) : Array(String)
      split_command(AnsibleConfig.editor) << path
    end

    private def self.run_editor(command : Array(String), state : State) : Nil
      shown = command.join(' ')
      begin
        process = Process.new(command[0], command[1..], input: Process::Redirect::Inherit,
          output: Process::Redirect::Inherit, error: Process::Redirect::Inherit)
      rescue ex : IO::Error
        raise Error.new("Unable to execute the command \"#{shown}\": #{os_error_text(ex)}: #{py_repr(command[0])}")
      end

      state.process = process
      state.stop_editor if state.signal
      status = process.wait
      state.process = nil
      sleep 10.milliseconds
      state.check
      return if status.success?

      listed = "[#{command.map { |arg| py_repr(arg) }.join(", ")}]"
      how = if sig = status.exit_signal?
              "died with <Signals.SIG#{sig}: #{sig.value}>."
            else
              "returned non-zero exit status #{status.exit_code}."
            end
      raise Error.new("Unable to execute the command \"#{shown}\": Command '#{listed}' #{how}")
    end

    # By path, not by descriptor: editors that save by renaming a new file
    # over the old one (vim) leave the original inode behind.
    private def self.read_back(path : String) : String
      File.read(path)
    rescue ex : File::Error | IO::Error
      raise Error.new("Unable to read source file (#{path}): #{os_error_text(ex)}: #{py_repr(path)}")
    end

    # Overwrites and removes everything under *path*, the editor's own swap
    # and backup files included. Symlinks are removed, never followed. One
    # failure must not leave the rest behind.
    private def self.destroy(path : String) : Nil
      info = File.info?(path, follow_symlinks: false)
      return unless info

      if info.directory?
        Dir.children(path).each { |child| destroy(File.join(path, child)) }
        Dir.delete(path)
      else
        begin
          overwrite(path, info.size) if info.file?
        rescue File::Error | IO::Error
          # still unlink it below
        end
        File.delete(path)
      end
    rescue ex : File::Error
      STDERR.puts "[WARNING]: Unable to remove temporary file '#{path}': #{ex.message}"
    end

    private def self.overwrite(path : String, size : Int) : Nil
      return if size == 0
      File.chmod(path, 0o600)
      chunk = Bytes.new(Math.min(size, 1024 * 1024).to_i)
      File.open(path, "r+") do |io|
        3.times do
          io.rewind
          left = size.to_i64
          while left > 0
            Random::Secure.random_bytes(chunk)
            count = Math.min(left, chunk.size.to_i64)
            io.write(chunk[0, count])
            left -= count
          end
          io.fsync
        end
      end
    end

    # Python's shlex.split (posix, no comments), including its two errors,
    # which ansible reports as an unexpected exception.
    def self.split_command(text : String) : Array(String)
      words = [] of String
      word = String::Builder.new
      started = false
      chars = Char::Reader.new(text)

      while chars.has_next?
        char = chars.current_char
        if char.in?(' ', '\t', '\r', '\n')
          words << word.to_s if started
          word = String::Builder.new if started
          started = false
        else
          started = true
          case char
          when '\'', '"'
            chars.next_char
            chars = read_quoted(chars, char, word)
          when '\\'
            chars.next_char
            word << escaped_char(chars)
          else word << char
          end
        end
        chars.next_char if chars.has_next?
      end

      words << word.to_s if started
      words
    end

    # Appends a quoted run to *word* and returns the reader left on the
    # closing quote. Inside double quotes a backslash escapes only a quote
    # or a backslash.
    private def self.read_quoted(chars : Char::Reader, quote : Char, word : String::Builder) : Char::Reader
      while chars.has_next?
        char = chars.current_char
        return chars if char == quote
        if char == '\\' && quote == '"'
          chars.next_char
          following = escaped_char(chars)
          word << '\\' unless following.in?('"', '\\')
          word << following
        else
          word << char
        end
        chars.next_char
      end
      raise unexpected("No closing quotation")
    end

    private def self.escaped_char(chars : Char::Reader) : Char
      raise unexpected("No escaped character") unless chars.has_next?
      chars.current_char
    end

    private def self.unexpected(cause : String) : Error
      Error.new("Unexpected Exception, this is probably a bug: #{cause}", UNEXPECTED)
    end

    # Python's "[Errno N] text" for a failed system call.
    private def self.os_error_text(ex : Exception) : String
      errno = ex.as?(IO::Error).try(&.os_error).as?(Errno)
      errno ? "[Errno #{errno.value}] #{errno.message}" : ex.message.to_s
    end

    # Python's repr() of a path or argument.
    private def self.py_repr(text : String) : String
      quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
      escaped = text.gsub('\\', "\\\\").gsub('\n', "\\n").gsub('\t', "\\t").gsub('\r', "\\r")
      escaped = escaped.gsub("'", "\\'") if quote == '\''
      "#{quote}#{escaped}#{quote}"
    end
  end
end
