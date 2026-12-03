module Krikri
  module PluginHelpers
    # ModprobeCommand - pure logic for building the `modprobe` load and
    # unload command lines. No I/O here - the plugin itself runs the
    # resulting command.
    module ModprobeCommand
      # `params:` (real community.general modprobe.py's own extra
      # modprobe arguments, e.g. "numdummies=2") is appended verbatim
      # after the module name, matching `modprobe <name> <params>` -
      # verified against the Ansible module's source: `command.extend([
      # self.name] + shlex.split(self.params))`, only ever called when
      # the module isn't already loaded. Real modprobe.py also resolves
      # the binary once via get_bin_path and invokes THAT path
      # (self.modprobe_bin), so the resolved path is passed in rather
      # than a bare "modprobe" hoping for $PATH lookup.
      #
      # *check_mode* is modprobe's own dry-run flag (`-n`), and real
      # modprobe.py STILL RUNS the command with it in check mode: its
      # load_module() builds `command = [self.modprobe_bin]`, appends
      # "-n" when `self.check_mode`, and only then extends with the
      # module name and params - so -n sits between the binary and the
      # name, not at the end.
      def self.load_command(bin_path : String, name : String, params : String?, check_mode : Bool = false) : String
        # One quoted shell word per token: real modprobe.py shlex-splits
        # `params:` into separate argv elements, so each token gets its
        # own quoting (Process.quote leaves safe tokens verbatim).
        params_tokens = params && !params.empty? ? params.split(' ').reject(&.empty?).map { |token| Process.quote(token) }.join(" ") : ""
        command = [bin_path, check_mode ? "-n" : nil, Process.quote(name)]
        command << params_tokens unless params_tokens.empty?
        command.compact.join(' ')
      end

      # Real modprobe.py's unload_module(): `command = [self.modprobe_bin,
      # "-r", self.name]`, then `command.append("-n")` in check mode - the
      # dry-run flag trails the module name here, the opposite of the load
      # command's position. Only reached when module_loaded() reported the
      # module present, which includes the builtin modules module_loaded()
      # recognizes through /lib/modules/<release>/modules.builtin: `modprobe
      # -r -n` on one of those fails ("Module <name> is builtin.") and real
      # ansible fails the task with it even in check mode, so skipping the
      # dry run in check mode turns a fatal task into a `changed` one.
      def self.unload_command(bin_path : String, name : String, check_mode : Bool = false) : String
        command = [bin_path, "-r", Process.quote(name)]
        command << "-n" if check_mode
        command.join(' ')
      end

      # Parses the ModprobePlugin binary-resolution probe's output
      # (`searched=`/`found=` lines): the resolved modprobe path (nil
      # when the binary is missing - the caller must then fail with
      # Ansible's get_bin_path(required=True) message BEFORE any
      # state check, not report "already unloaded" success) and the
      # colon-joined list of directories actually searched, for that
      # message's "in paths: ..." tail.
      def self.parse_bin_probe(stdout : String) : NamedTuple(path: String?, searched_paths: String)
        path = nil
        searched = ""
        stdout.each_line do |line|
          key, _, value = line.strip.partition('=')
          path = value.empty? ? nil : value if key == "found"
          searched = value if key == "searched"
        end
        {path: path, searched_paths: searched}
      end
    end
  end
end
