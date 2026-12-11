require "../minitest_helper"

# community.general.seport under --check must answer "changed" from the
# same read-only queries real seport.py uses and never run the mutating
# `semanage port -a/-m/-d` call (issue #757): an already-mapped port 22
# reported changed, and an unassigned port 4999 failed outright because
# the plugin's containment-based lookup sent it to `semanage port -m`,
# which real semanage rejects with "ValueError: Port tcp/4999 is not
# defined". The fake getenforce/semanage on PATH stand in for a real
# SELinux host; the journal records every mutation the plugin attempts.
#
# The verdict itself is 12.5.0's - the release the rounds pin - which
# compares the requested text against the (setype, proto) entry list
# VERBATIM and never by range containment (issue #2656; live-verified on
# Rocky 10: `ports: 20-30, setype: reserved_port_t` is changed against
# that type's own "1-511" entry).
describe "seport check mode and port-ownership semantics" do
  LISTING = <<-LISTING
    SELinux Port Type              Proto    Port Number
    reserved_port_t                tcp      1-511
    ssh_port_t                     tcp      22
    unreserved_port_t              tcp      1024-32767
    LISTING

  LOCAL_LISTING = <<-LISTING
    SELinux Port Type              Proto    Port Number
    LISTING

  def with_fake_selinux(local_listing : String = LOCAL_LISTING)
    bin = PluginSpecHelper.tmp_path("bin")
    Dir.mkdir_p(bin)
    listing = PluginSpecHelper.tmp_path("listing")
    File.write(listing, LISTING)
    local = PluginSpecHelper.tmp_path("local_listing")
    File.write(local, local_listing)
    File.write(File.join(bin, "getenforce"), "#!/bin/bash\necho Enforcing\n")
    # seport's data path only runs once the module's libselinux/seobject
    # import gates pass (issue #1416), so the fake host needs an
    # interpreter that imports both.
    File.write(File.join(bin, "python3.13"), "#!/bin/sh\nexit 0\n")
    File.chmod(File.join(bin, "python3.13"), 0o755)
    File.write(File.join(bin, "semanage"), <<-SH)
      #!/bin/bash
      if [ "$1 $2" = "port -l" ]; then
        if [ "$3" = "-C" ]; then
          cat "$KRIKRI_SEPORT_FAKE_LOCAL_LISTING"
        else
          cat "$KRIKRI_SEPORT_FAKE_LISTING"
        fi
        exit 0
      fi
      echo "$*" >> "$KRIKRI_SEPORT_FAKE_JOURNAL"
      if [ -n "$KRIKRI_SEPORT_FAKE_DELETE_ERROR" ] && [ "$2" = "-d" ]; then
        echo "$KRIKRI_SEPORT_FAKE_DELETE_ERROR" >&2
        exit 1
      fi
      exit 0
      SH
    File.chmod(File.join(bin, "getenforce"), 0o755)
    File.chmod(File.join(bin, "semanage"), 0o755)
    {bin: bin, listing: listing, local_listing: local}
  end

  def run_seport(params, fake, journal, delete_error : String? = nil)
    env = {
      "PATH"                             => "#{fake[:bin]}:#{ENV["PATH"]}",
      "KRIKRI_SEPORT_FAKE_JOURNAL"       => journal,
      "KRIKRI_SEPORT_FAKE_LISTING"       => fake[:listing],
      "KRIKRI_SEPORT_FAKE_LOCAL_LISTING" => fake[:local_listing],
    }
    env["KRIKRI_SEPORT_FAKE_DELETE_ERROR"] = delete_error if delete_error
    PluginSpecHelper.run("seport", params, env: env)
  end

  it "reports ok for an already-mapped port under --check without mutating" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_mapped")
    result = run_seport({
      "ports"               => "22",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(false)
    File.exists?(journal).must_equal(false)
  end

  it "reports changed for an unassigned port inside another type's range under --check without mutating" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_unassigned")
    result = run_seport({
      "ports"               => "4999",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    File.exists?(journal).must_equal(false)
  end

  it "reports changed for an exact-entry absent under --check without mutating" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_absent")
    result = run_seport({
      "ports"               => "22",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "absent",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    File.exists?(journal).must_equal(false)
  end

  it "takes the add path (not modify) for an unassigned port on a real run" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_add")
    result = run_seport({
      "ports"  => "4999",
      "proto"  => "tcp",
      "setype" => "ssh_port_t",
      "state"  => "present",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    journal_text = File.read(journal)
    journal_text.includes?("-a -t").must_equal(true)
    journal_text.includes?("-m -t").must_equal(false)
  end

  it "treats a port inside the target type's own range as changed, not covered" do
    # 12.5.0's `if port in ports_by_type`: "22" is not an entry of
    # reserved_port_t (only "1-511" is), so the task is changed - and the
    # write goes through modify because an exact (22, 22, tcp) record
    # exists in the whole listing (ssh_port_t's own "22").
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_covered")
    result = run_seport({
      "ports"  => "22",
      "proto"  => "tcp",
      "setype" => "reserved_port_t",
      "state"  => "present",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    journal_text = File.read(journal)
    journal_text.includes?("-m -t reserved_port_t -p tcp 22").must_equal(true)
    journal_text.includes?("-a ").must_equal(false)
  end

  it "treats a range request as changed against the type's own covering range" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_range")
    result = run_seport({
      "ports"  => "20-30",
      "proto"  => "tcp",
      "setype" => "reserved_port_t",
      "state"  => "present",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    journal_text = File.read(journal)
    journal_text.includes?("-a ").must_equal(true)
    journal_text.includes?("20-30").must_equal(true)
    journal_text.includes?("-m ").must_equal(false)
  end

  it "reports ok for a range that is an exact entry of the target type" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_range_entry")
    result = run_seport({
      "ports"  => "1-511",
      "proto"  => "tcp",
      "setype" => "reserved_port_t",
      "state"  => "present",
    }, fake, journal)

    result["changed"].as_bool.must_equal(false)
    File.exists?(journal).must_equal(false)
  end

  it "compares a non-numeric entry as text for state absent and reports ok" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_absent_junk")
    result = run_seport({
      "ports"  => "ysvdyc",
      "proto"  => "tcp",
      "setype" => "ssh_port_t",
      "state"  => "absent",
    }, fake, journal)

    result["changed"].as_bool.must_equal(false)
    result["failed"]?.must_be_nil
    File.exists?(journal).must_equal(false)
  end

  it "reports changed for a non-numeric present entry under --check without parsing it" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_present_junk_check")
    result = run_seport({
      "ports"               => "ysvdyc",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    File.exists?(journal).must_equal(false)
  end

  it "fails a non-numeric present entry on a real run with seport's int() ValueError" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_present_junk")
    result = run_seport({
      "ports"  => "ysvdyc",
      "proto"  => "tcp",
      "setype" => "ssh_port_t",
      "state"  => "present",
    }, fake, journal)

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("ValueError: invalid literal for int() with base 10: 'ysvdyc'\n")
  end

  it "reads only the local modifications for local: true" do
    # The shipped policy already maps 22 to ssh_port_t, but a local: true
    # task compares against this host's own modifications, where nothing
    # is defined yet.
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_local")
    result = run_seport({
      "ports"               => "22",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "present",
      "local"               => "true",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    File.exists?(journal).must_equal(false)
  end

  it "reports ok for a port already present in the local modifications" do
    fake = with_fake_selinux(<<-LISTING)
      SELinux Port Type              Proto    Port Number
      ssh_port_t                     tcp      22
      LISTING
    journal = PluginSpecHelper.tmp_path("journal_local_present")
    result = run_seport({
      "ports"               => "22",
      "proto"               => "tcp",
      "setype"              => "ssh_port_t",
      "state"               => "present",
      "local"               => "true",
      "_ansible_check_mode" => "true",
    }, fake, journal)

    result["changed"].as_bool.must_equal(false)
    File.exists?(journal).must_equal(false)
  end

  it "echoes the module's ports/proto/setype/state on a successful run" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_echo")
    result = run_seport({
      "ports"  => "8080",
      "proto"  => "tcp",
      "setype" => "ssh_port_t",
      "state"  => "present",
    }, fake, journal)

    result["changed"].as_bool.must_equal(true)
    # exit_json(**result) carries seport.py's own four echoed params; a
    # registered result used to have only changed/failed (issue #2656).
    result["ports"].as_a.map(&.as_s).must_equal(["8080"])
    result["proto"].as_s.must_equal("tcp")
    result["setype"].as_s.must_equal("ssh_port_t")
    result["state"].as_s.must_equal("present")
    result["msg"]?.must_be_nil
  end

  it "reports a failed delete with libsemanage's own text" do
    fake = with_fake_selinux
    journal = PluginSpecHelper.tmp_path("journal_delete_error")
    result = run_seport({
      "ports"  => "22",
      "proto"  => "tcp",
      "setype" => "ssh_port_t",
      "state"  => "absent",
    }, fake, journal, "ValueError: Port tcp/22 is defined in policy, cannot be deleted")

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("ValueError: Port tcp/22 is defined in policy, cannot be deleted\n")
  end
end
