require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "file_utils"

# BasePlugin#add_path_info - the file-stat block every file-touching
# module's result gains at exit (Ansible's AnsibleModule.add_path_info).
# Its KEY ORDER is the order basic.py inserts the keys in, which real
# prints verbatim wherever a raw dict is rendered (a loop item line,
# `{{ r | to_json }}`) - the -v dump sorts, so order is only observable
# there. Issue #2335: on an SELinux host the block is
# `... mode, state, secontext, size` (basic.py sets secontext, THEN
# size), and ansible-lockdown.rhel9_stig's `file:` loop item line
# printed krikri's `... mode, state, size, secontext` instead.
#
# The probe fakes an SELinux-enabled host: the spec box has no
# /sys/fs/selinux, so the real lookups would return no context at all
# and the order could not be observed here.
private class PathInfoProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false, msg: "probe")
  end

  def path_info(path : String) : Krikri::PluginResult
    result = Krikri::PluginResult.new(changed: false, failed: false, path: path)
    add_path_info(result, path)
    result
  end

  protected def selinux_enabled? : Bool
    true
  end

  # A 4-part context (the level "s0") only survives current_selinux_context
  # when the policy is MLS-enabled - Rocky 9's is, and that is the shape
  # the round recorded.
  protected def selinux_mls_enabled? : Bool
    true
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    {exit_code: 0, stdout: "unconfined_u:object_r:user_home_dir_t:s0 #{File.join("/tmp", "probe")}\n", stderr: ""}
  end
end

private def path_info_probe : PathInfoProbe
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
  PathInfoProbe.new(config)
end

describe "BasePlugin#add_path_info key order" do
  it "puts secontext between state and size, the order basic.py inserts them in" do
    path = PluginSpecHelper.tmp_path("add-path-info-order")
    FileUtils.mkdir_p(path)

    result = path_info_probe.path_info(path)

    result.extra.keys.must_equal(%w[path uid gid owner group mode state secontext size])
    serialized = JSON.parse(result.to_json).as_h.keys
    state_at = serialized.index!("state")
    secontext_at = serialized.index!("secontext")
    size_at = serialized.index!("size")
    assert state_at < secontext_at
    assert secontext_at < size_at
  end
end
