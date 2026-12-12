require "../minitest_helper"
require "json"

# ansible.builtin.mount_facts is read-only, so these specs run the real
# plugin binary directly against the host they run on (/proc/mounts and
# /etc/fstab exist on every Linux benchmark/dev box), pinning the documented
# output shape rather than mocking the filesystem.
private def run_mount_facts(params_json : String = "{}") : JSON::Any
  config = {
    "params" => JSON.parse(params_json),
    "vars"   => Hash(String, JSON::Any).new,
    "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  stdout = IO::Memory.new
  Process.run("bin/plugins/mount_facts", input: IO::Memory.new(config), output: stdout, error: stdout)
  JSON.parse(stdout.to_s)
end

describe "mount_facts: ansible_facts shape" do
  it "returns mount_points and aggregate_mounts, unfiltered, on a real host" do
    result = run_mount_facts
    result["failed"]?.try(&.as_bool).must_equal(false) if result["failed"]?
    facts = result["ansible_facts"]?
    facts.wont_be_nil("no ansible_facts returned: #{result}")

    mount_points = facts.not_nil!["mount_points"]?
    mount_points.wont_be_nil
    mount_points.not_nil!.as_h?.wont_be_nil
    # Every Linux host reading /proc/mounts yields at least one entry.
    expect((mount_points.not_nil!.as_h.size) > (0)).must_equal(true)

    # aggregate_mounts is always present (empty unless requested).
    facts.not_nil!["aggregate_mounts"]?.not_nil!.as_a?.wont_be_nil
  end

  it "tags each entry with its mount/device/fstype and source ansible_context" do
    mount_points = run_mount_facts["ansible_facts"]["mount_points"].as_h
    mount_points.each do |point, entry|
      h = entry.as_h
      h["mount"].as_s.must_equal(point)
      h.has_key?("device").must_equal(true)
      h.has_key?("fstype").must_equal(true)
      ctx = h["ansible_context"].as_h
      ctx["source"].as_s.wont_be_empty
      ctx.has_key?("source_data").must_equal(true)
      # The dynamic /proc/mounts source carries statvfs-derived size fields.
      if ctx["source"].as_s == "/proc/mounts"
        h.has_key?("block_total").must_equal(true)
        expect((h["inode_total"].as_i64) >= (0i64)).must_equal(true)
      end
    end
  end

  it "filters by fstypes, dropping every non-matching mount" do
    mount_points = run_mount_facts(%q({"fstypes": "[\"zzz-no-such-fs\"]"}))["ansible_facts"]["mount_points"].as_h
    mount_points.size.must_equal(0)
  end

  it "filters by devices, dropping every non-matching mount" do
    mount_points = run_mount_facts(%q({"devices": "[\"zzz-no-such-device-*\"]"}))["ansible_facts"]["mount_points"].as_h
    mount_points.size.must_equal(0)
  end

  it "honours an fnmatch fstype glob" do
    # "pro*" must match proc; the result must be a subset of the unfiltered
    # set and every entry must be of a matching fstype. List params reach
    # the plugin as a JSON-encoded string (the executor's wire format),
    # not a nested JSON array.
    filtered = run_mount_facts(%q({"fstypes": "[\"pro*\"]"}))["ansible_facts"]["mount_points"].as_h
    unfiltered = run_mount_facts["ansible_facts"]["mount_points"].as_h
    expect((filtered.size) > (0)).must_equal(true)
    expect((filtered.size) <= (unfiltered.size)).must_equal(true)
    filtered.each do |_point, entry|
      entry.as_h["fstype"].as_s.starts_with?("pro").must_equal(true)
    end
  end
end

describe "mount_facts: mount_facts.py main() argument guards" do
  # mount_facts.py declares mount_binary `type: raw` and timeout `type:
  # float`, so AnsibleModule's generic argspec checks let a wrong-typed
  # value through and main() rejects it itself. An unquoted YAML scalar
  # crosses the strings-only plugin wire under NON_STRING_PARAM_PREFIX,
  # which is the only place the native type survives.
  it "fails an unquoted non-string mount_binary like Ansible's own main() check" do
    {
      Krikri::NON_STRING_PARAM_PREFIX + "81"   => "81",
      Krikri::NON_STRING_PARAM_PREFIX + "81.5" => "81.5",
      Krikri::NON_STRING_PARAM_PREFIX + "true" => "True",
    }.each do |value, printed|
      result = run_mount_facts({"mount_binary" => value}.to_json)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("argument 'mount_binary' must be a string or null, not #{printed}")
    end
  end

  # A list arg whose members the parser marked reaches the wire comma-joined
  # with NON_STRING_MEMBER_PREFIX; main()'s f-string prints Python's repr of
  # the whole list, so the string members are single-quoted.
  it "fails a list mount_binary with Python's repr of it" do
    {
      "a," + Krikri::NON_STRING_MEMBER_PREFIX + "1" => "['a', 1]",
      Krikri::NON_STRING_MEMBER_PREFIX + "81"       => "[81]",
    }.each do |value, printed|
      result = run_mount_facts({"mount_binary" => value}.to_json)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("argument 'mount_binary' must be a string or null, not #{printed}")
    end
  end

  it "fails a non-positive timeout like Ansible's own main() check" do
    result = run_mount_facts({"timeout" => "0"}.to_json)
    result["failed"].as_bool.must_equal(true)
    # Ansible reports the argspec-converted float, so an int 0 prints 0.0.
    result["msg"].as_s.must_equal("argument 'timeout' must be a positive number or null, not 0.0")
  end

  it "converts a native bool timeout the way Ansible's float checker does" do
    result = run_mount_facts({"timeout" => Krikri::NON_STRING_PARAM_PREFIX + "false"}.to_json)
    result["msg"].as_s.must_equal("argument 'timeout' must be a positive number or null, not 0.0")
  end

  it "keeps accepting a string mount_binary and an explicit null" do
    ["mount", "81", Krikri::NONE_SENTINEL].each do |binary|
      result = run_mount_facts({"mount_binary" => binary}.to_json)
      result["failed"]?.try(&.as_bool).must_equal(false) if result["failed"]?
      result["ansible_facts"]?.wont_be_nil
    end
  end
end

# ansible.builtin.mount_facts reads whichever file `sources:` names, so a
# pinned fixture file (and a fake `blkid` on PATH) makes every one of these
# assertions host-independent - unlike the /proc/mounts-driven specs above.
describe "mount_facts: mount_facts.py collection semantics" do
  private def fixture_fstab(content : String) : String
    path = PluginSpecHelper.tmp_path("mount-facts-#{Random::Secure.hex(4)}.fstab")
    File.write(path, content)
    path
  end

  # blkid --uuid <u> names the device on its own line; Ansible reads that
  # through subprocess.check_output, whose text stdout keeps the newline.
  private def fake_blkid_dir : String
    dir = PluginSpecHelper.tmp_path("mount-facts-fake-bin-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    script = File.join(dir, "blkid")
    File.write(script, "#!/bin/sh\nprintf '/dev/krikri-fakedisk\\n'\n")
    File.chmod(script, 0o755)
    dir
  end

  it "keeps the fstab UUID= device text while the device filter sees the resolved path" do
    fstab = fixture_fstab("UUID=fixture-uuid /nonexistent/2591-alpha ext4 defaults 0 0\n")
    path = "#{fake_blkid_dir}:#{ENV["PATH"]? || ""}"

    # The resolved path carries blkid's trailing newline, so an exact
    # pattern misses it exactly like Ansible's fnmatch does.
    exact = PluginSpecHelper.run("mount_facts",
      {"sources" => [fstab].to_json, "devices" => ["/dev/krikri-fakedisk"].to_json},
      env: {"PATH" => path})
    exact["ansible_facts"]["mount_points"].as_h.must_be_empty

    glob = PluginSpecHelper.run("mount_facts",
      {"sources" => [fstab].to_json, "devices" => ["/dev/krikri-fakedisk*"].to_json},
      env: {"PATH" => path})
    entry = glob["ansible_facts"]["mount_points"].as_h["/nonexistent/2591-alpha"]
    # The parsed field is never rewritten: real resolves the device only
    # for the filter and publishes the fstab text itself.
    entry["device"].as_s.must_equal("UUID=fixture-uuid")
    entry["uuid"].as_s.must_equal("fixture-uuid")
  end

  it "treats an empty devices or fstypes member as a pattern that matches nothing" do
    fstab = fixture_fstab("/dev/krikri-fixture0 /nonexistent/2591-beta xfs rw 0 0\n")
    {"devices", "fstypes"}.each do |key|
      result = PluginSpecHelper.run("mount_facts",
        {"sources" => [fstab].to_json, key => [""].to_json})
      result["ansible_facts"]["mount_points"].as_h.must_be_empty
    end
  end

  it "warns about duplicate sources after expanding the all alias" do
    # Real checks the EXPANDED source list, so `all` plus an explicit
    # /proc/mounts lists every default source and then /proc/mounts again.
    result = PluginSpecHelper.run("mount_facts", {"sources" => ["all", "/proc/mounts"].to_json})
    result["warnings"].as_a.map(&.as_s).first.must_equal(
      "mount_facts option 'sources' contains duplicate entries, repeat sources will be ignored: " +
      "['/etc/mtab', '/proc/mounts', '/etc/mnttab', '/etc/fstab', '/etc/vfstab', '/etc/filesystems', '/proc/mounts']")
  end

  it "warns about a source file listed twice" do
    fstab = fixture_fstab("/dev/krikri-fixture0 /nonexistent/2591-beta xfs rw 0 0\n")
    result = PluginSpecHelper.run("mount_facts", {"sources" => [fstab, fstab].to_json})
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["mount_facts option 'sources' contains duplicate entries, repeat sources will be ignored: " +
       "['#{fstab}', '#{fstab}']"])
  end

  it "fails an empty sources entry with Ansible's message" do
    result = PluginSpecHelper.run("mount_facts", {"sources" => [""].to_json})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("sources contains an empty string")
  end

  it "fails an unresolvable mount_binary with get_bin_path's message" do
    result = PluginSpecHelper.run("mount_facts",
      {"sources" => ["mount"].to_json, "mount_binary" => "no-such-mount-binary-2591"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "no-such-mount-binary-2591" in paths: ))
      .must_equal(true)
  end

  it "fails a mount_binary that exits non-zero with check_output's message" do
    skip "no /bin/false on this host" unless File.exists?("/bin/false")
    result = PluginSpecHelper.run("mount_facts",
      {"sources" => ["mount"].to_json, "mount_binary" => "/bin/false"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to execute /bin/false: Command '/bin/false' returned non-zero exit status 1.")
  end
end
