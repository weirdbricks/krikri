require "../minitest_helper"
require "../../src/krikri/plugin_helpers/modprobe_command"

# Real bug found via a proactive scope-cut audit: params: (extra
# modprobe arguments, e.g. "numdummies=2") was entirely unimplemented.
# Verified against real community.general the Ansible module's observed behavior:
# only ever applied at initial load time (`load_module` is only called
# from `not modprobe.module_loaded()`), never re-checked against an
# already-loaded module.
describe Krikri::PluginHelpers::ModprobeCommand do
  describe ".load_command" do
    it "invokes the resolved binary path, appends params: verbatim after the module name" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", "numdummies=2").must_equal("/usr/sbin/modprobe dummy numdummies=2")
    end

    it "omits the trailing space when params: is nil" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", nil).must_equal("/usr/sbin/modprobe dummy")
    end

    it "omits the trailing space when params: is an empty string" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", "").must_equal("/usr/sbin/modprobe dummy")
    end

    it "supports multiple space-separated params" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", "numdummies=2 foo=bar").must_equal("/usr/sbin/modprobe dummy numdummies=2 foo=bar")
    end

    # modprobe.py's load_module(): command = [self.modprobe_bin], then
    # command.append("-n") when self.check_mode, then
    # command.extend([self.name] + shlex.split(self.params)) - so the
    # dry-run flag sits BETWEEN the binary and the module name, and the
    # command is still run in check mode.
    it "puts check mode's -n between the binary and the module name (params still trailing)" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", "numdummies=2", true).must_equal("/usr/sbin/modprobe -n dummy numdummies=2")
    end

    it "still runs check mode's load command when params: is empty" do
      Krikri::PluginHelpers::ModprobeCommand.load_command("/usr/sbin/modprobe", "dummy", nil, true).must_equal("/usr/sbin/modprobe -n dummy")
    end
  end

  # modprobe.py's unload_module(): command = [self.modprobe_bin, "-r",
  # self.name], then command.append("-n") when self.check_mode - the
  # dry-run flag trails the module name, unlike load_command's position.
  # This is the command real ansible still runs in check mode against a
  # module module_loaded() found in modules.builtin, whose
  # "modprobe: FATAL: Module <name> is builtin." failure is issue #2277.
  describe ".unload_command" do
    it "invokes the resolved binary path with -r and the module name" do
      Krikri::PluginHelpers::ModprobeCommand.unload_command("/usr/sbin/modprobe", "squashfs").must_equal("/usr/sbin/modprobe -r squashfs")
    end

    it "appends check mode's -n after the module name" do
      Krikri::PluginHelpers::ModprobeCommand.unload_command("/usr/sbin/modprobe", "squashfs", true).must_equal("/usr/sbin/modprobe -r squashfs -n")
    end

    it "quotes a module name with shell metacharacters" do
      Krikri::PluginHelpers::ModprobeCommand.unload_command("/usr/sbin/modprobe", "a b", true).must_equal("/usr/sbin/modprobe -r 'a b' -n")
    end
  end

  # Regression anchor for the 2026-09-13 ad-hoc CLI comparison sweep:
  # the plugin used to short-circuit on its own /sys/module state check
  # and report "already unloaded" SUCCESS on a host with no modprobe
  # binary at all, where Ansible resolves - and requires - the
  # binary before any state check. parse_bin_probe is the piece that
  # turns the resolution probe's output into that decision: a missing
  # binary must come back as path: nil (fail), never as a usable path.
  describe ".parse_bin_probe" do
    it "yields the resolved path and the searched-dir list" do
      parsed = Krikri::PluginHelpers::ModprobeCommand.parse_bin_probe(<<-OUT)
      searched=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
      found=/sbin/modprobe
      OUT

      parsed[:path].must_equal("/sbin/modprobe")
      parsed[:searched_paths].must_equal("/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
    end

    it "yields a nil path when the binary is missing (must fail, not short-circuit to success)" do
      parsed = Krikri::PluginHelpers::ModprobeCommand.parse_bin_probe(<<-OUT)
      searched=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
      found=
      OUT

      parsed[:path].must_be_nil
      parsed[:searched_paths].must_equal("/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
    end

    it "yields a nil path for empty probe output (probe itself failed)" do
      parsed = Krikri::PluginHelpers::ModprobeCommand.parse_bin_probe("")

      parsed[:path].must_be_nil
    end
  end
end
