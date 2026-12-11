require "../minitest_helper"
require "json"

# community.libvirt.virt_net parity at the plugin boundary (issue #2635).
#
# The module talks to libvirt through its python bindings, so its execution
# paths need a daemon; krikri's port drives the `virsh` CLI instead. This spec
# replaces the daemon with a fake `virsh` on the plugin's own PATH (the same
# approach yum_versionlock_test takes for a canned dnf), and pins the shapes
# an A/B against real ansible-core 2.21.6 + community.libvirt 2.0.0 produced:
#
#   - facts()/info() register only the fact keys the network's XML carries
#     (forward_mode/domain/macaddress are skipped when absent, never null),
#     info() ignores a name and registers its dict at the TOP level, and
#     facts(name) fails on an unknown network instead of answering "unknown";
#   - `state: present` and `command: define` register `created` on a real
#     define only (define_from_xml exits inside the method under --check);
#   - an autostart toggle registers `msg: 0` outside check mode, and nothing
#     under --check (set_autostart exits/returns inside the method there);
#   - `command: modify` of a non-<host> section fails with the module's own
#     "updating this is not supported yet <xml>" msg, not krikri's plugin
#     wrapper;
#   - undefine()'s found arm has no check-mode gate: --check really removes
#     the network (its entry-not-found arm answers changed=false and
#     registers no key);
#   - list_nets() is every active network followed by every inactive one
#     (find_entry(-1) concatenates listNetworks() and listDefinedNetworks()).
#
# The live-daemon half of the round's rows is scheduled in
# test/fixtures/divergence/live/cases.txt.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private PLUGIN       = File.join(PROJECT_ROOT, "bin", "plugins", "virt_net")

private FAKE_VIRSH = <<-SH
  #!/bin/sh
  # Minimal stand-in for `virsh` backed by one file per network field.
  # VNFAKE_DIR holds <name>.active/.autostart/.persistent/.bridge/.uuid/.xml.
  D="$VNFAKE_DIR"
  for a in "$@"; do :; done
  uri=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --connect) uri="$2"; shift 2 ;;
      --connect=*) shift ;;
      *) break ;;
    esac
  done
  cmd="$1"; shift
  die() { echo "error: $*" >&2; exit 1; }
  exists() { [ -f "$D/$1.active" ]; }
  case "$cmd" in
    net-list)
      inactive_only=0; all=0; names_only=0
      for a in "$@"; do
        case "$a" in
          --inactive) inactive_only=1 ;;
          --all) all=1 ;;
          --name) names_only=1 ;;
        esac
      done
      for f in "$D"/*.active; do
        [ -f "$f" ] || continue
        n=$(basename "$f" .active)
        active=$(cat "$f")
        if [ "$inactive_only" = 1 ]; then [ "$active" = 1 ] && continue
        elif [ "$all" = 0 ]; then [ "$active" = 1 ] || continue
        fi
        if [ "$names_only" = 1 ]; then
          echo "$n"
        else
          echo " $n"
        fi
      done
      ;;
    net-info)
      n="$1"; exists "$n" || die "failed to get network '$n'"
      echo "Name:           $n"
      echo "UUID:           $(cat "$D/$n.uuid")"
      if [ "$(cat "$D/$n.active")" = 1 ]; then echo "Active:         yes"; else echo "Active:         no"; fi
      if [ "$(cat "$D/$n.persistent")" = 1 ]; then echo "Persistent:     yes"; else echo "Persistent:     no"; fi
      if [ "$(cat "$D/$n.autostart")" = 1 ]; then echo "Autostart:      yes"; else echo "Autostart:      no"; fi
      [ -s "$D/$n.bridge" ] && echo "Bridge:         $(cat "$D/$n.bridge")"
      ;;
    net-dumpxml) n="$1"; exists "$n" || die "failed to get network '$n'"; cat "$D/$n.xml" ;;
    net-uuid)    n="$1"; exists "$n" || die "failed to get network '$n'"; cat "$D/$n.uuid"; echo ;;
    net-start)   n="$1"; exists "$n" || die "failed to get network '$n'"; echo 1 > "$D/$n.active" ;;
    net-destroy) n="$1"; exists "$n" || die "failed to get network '$n'"; echo 0 > "$D/$n.active" ;;
    net-undefine)
      n="$1"; exists "$n" || die "failed to get network '$n'"
      rm -f "$D/$n.active" "$D/$n.autostart" "$D/$n.persistent" "$D/$n.bridge" "$D/$n.uuid" "$D/$n.xml"
      ;;
    net-autostart)
      n="$1"; exists "$n" || die "failed to get network '$n'"
      case " $* " in *" --disable "*) echo 0 > "$D/$n.autostart" ;; *) echo 1 > "$D/$n.autostart" ;; esac
      ;;
    net-define)
      # The name comes out of the XML, like libvirt's own define.
      n=$(sed -n 's:.*<name>\\([^<]*\\)</name>.*:\\1:p' "$1" | head -1)
      echo 0 > "$D/$n.active"; echo 0 > "$D/$n.autostart"; echo 1 > "$D/$n.persistent"
      cp "$1" "$D/$n.xml"; echo "" > "$D/$n.bridge"
      echo "11111111-2222-3333-4444-555555555555" > "$D/$n.uuid"
      ;;
    net-update) n="$1"; exists "$n" || die "failed to get network '$n'" ;;
    *) die "unknown command '$cmd'" ;;
  esac
  SH

private XML_WITH_ELEMENTS = "<network>\n  <name>br_nat</name>\n  <forward mode='nat'/>\n" \
                            "  <domain name='example.lan'/>\n  <mac address='52:54:00:12:34:56'/>\n</network>\n"
private XML_PLAIN = "<network>\n  <name>quiet</name>\n</network>\n"

private def write_net(dir : String, name : String, active : Bool, autostart : Bool,
                      xml : String, bridge : String = "") : Nil
  File.write(File.join(dir, "#{name}.active"), active ? "1\n" : "0\n")
  File.write(File.join(dir, "#{name}.autostart"), autostart ? "1\n" : "0\n")
  File.write(File.join(dir, "#{name}.persistent"), "1\n")
  File.write(File.join(dir, "#{name}.bridge"), bridge.empty? ? "" : "#{bridge}\n")
  File.write(File.join(dir, "#{name}.uuid"), "22222222-3333-4444-5555-666666666666\n")
  File.write(File.join(dir, "#{name}.xml"), xml)
end

private def net_exists_in(dir : String, name : String) : Bool
  File.exists?(File.join(dir, "#{name}.active"))
end

# Runs the plugin binary with a fake `virsh` first on its PATH. The plugin
# resolves `virsh` through PATH itself, so the child's environment carries the
# shim - the suite process's own PATH is never touched.
private def run_virt_net(params : Hash(String, String), dir : String, shim : String) : JSON::Any
  config = {
    "params" => params,
    "vars"   => Hash(String, JSON::Any).new,
    "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  stdout = IO::Memory.new
  status = Process.run(PLUGIN, input: IO::Memory.new(config), output: stdout, error: stdout,
    env: {"PATH" => "#{shim}:/usr/bin:/bin", "VNFAKE_DIR" => dir})
  status.exit_code.must_equal(0)
  JSON.parse(stdout.to_s)
end

describe "virt_net plugin parity" do
  it "registers only the fact keys the network's XML carries" do
    dir = PluginSpecHelper.tmp_path("virt-net-facts")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")
    write_net(state, "br_nat", active: false, autostart: true, xml: XML_WITH_ELEMENTS, bridge: "virbr1")

    facts = run_virt_net({"command" => "facts"}, state, shim)["ansible_facts"]["ansible_libvirt_networks"]

    quiet = facts["quiet"]
    # forward_mode/domain/macaddress are absent from this network's XML: the
    # module skips those keys entirely (its getters raise ValueError).
    quiet.as_h.has_key?("forward_mode").must_equal(false)
    quiet.as_h.has_key?("domain").must_equal(false)
    quiet.as_h.has_key?("macaddress").must_equal(false)
    quiet["state"].as_s.must_equal("active")
    quiet["autostart"].as_s.must_equal("no")
    quiet["bridge"].as_s.must_equal("virbr0")

    br = facts["br_nat"]
    br["forward_mode"].as_s.must_equal("nat")
    br["domain"].as_s.must_equal("example.lan")
    br["macaddress"].as_s.must_equal("52:54:00:12:34:56")
    br["state"].as_s.must_equal("inactive")
  end

  it "registers info()'s networks dict at the top level and ignores a name" do
    dir = PluginSpecHelper.tmp_path("virt-net-info")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")
    write_net(state, "br_nat", active: false, autostart: false, xml: XML_WITH_ELEMENTS, bridge: "virbr1")

    # core() calls info() with no argument, so the named network does not
    # narrow the listing, and a dict result is never wrapped under `info`.
    result = run_virt_net({"command" => "info", "name" => "quiet"}, state, shim)
    result.as_h.has_key?("info").must_equal(false)
    result["networks"].as_h.keys.sort!.must_equal(["br_nat", "quiet"])
  end

  it "fails facts(name) on an unknown network instead of answering unknown" do
    dir = PluginSpecHelper.tmp_path("virt-net-facts-missing")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")

    result = run_virt_net({"command" => "facts", "name" => "nope"}, state, shim)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("network nope not found")
  end

  it "registers created only on a real state=present define" do
    dir = PluginSpecHelper.tmp_path("virt-net-present")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")

    real = run_virt_net({"name" => "newnet", "state" => "present", "xml" => XML_PLAIN}, state, shim)
    real["changed"].as_bool.must_equal(true)
    real["created"].as_s.must_equal("newnet")

    # A second engine run starts from scratch: --check must not register it
    # (define_from_xml exits inside the method with changed=True).
    dir2 = PluginSpecHelper.tmp_path("virt-net-present-check")
    FileUtils.mkdir_p(File.join(dir2, "state"))
    FileUtils.mkdir_p(File.join(dir2, "shim"))
    File.write(File.join(dir2, "shim", "virsh"), FAKE_VIRSH)
    File.chmod(File.join(dir2, "shim", "virsh"), 0o755)
    state2 = File.join(dir2, "state")
    write_net(state2, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")
    check = run_virt_net({"name" => "newnet", "state" => "present", "xml" => XML_PLAIN,
                          "_ansible_check_mode" => "true"}, state2, File.join(dir2, "shim"))
    check["changed"].as_bool.must_equal(true)
    check.as_h.has_key?("created").must_equal(false)
    net_exists_in(state2, "newnet").must_equal(false)

    # command: define follows the same split.
    defined = run_virt_net({"name" => "dnet", "command" => "define", "xml" => XML_PLAIN,
                            "_ansible_check_mode" => "true"}, state2, File.join(dir2, "shim"))
    defined["changed"].as_bool.must_equal(true)
    defined.as_h.has_key?("created").must_equal(false)
    net_exists_in(state2, "dnet").must_equal(false)
  end

  it "registers msg 0 for an autostart toggle only outside check mode" do
    dir = PluginSpecHelper.tmp_path("virt-net-autostart")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: true, xml: XML_PLAIN, bridge: "virbr0")

    toggled = run_virt_net({"name" => "quiet", "autostart" => "false"}, state, shim)
    toggled["changed"].as_bool.must_equal(true)
    toggled["msg"].as_i.must_equal(0)

    # set_autostart's check-mode branch exits inside the method (changed
    # only, no msg) and must not touch the daemon's autostart flag.
    checked = run_virt_net({"name" => "quiet", "autostart" => "true", "_ansible_check_mode" => "true"}, state, shim)
    checked["changed"].as_bool.must_equal(true)
    checked.as_h.has_key?("msg").must_equal(false)
    File.read(File.join(state, "quiet.autostart")).strip.must_equal("0")

    # The real toggle back registers msg 0 again...
    back = run_virt_net({"name" => "quiet", "autostart" => "true"}, state, shim)
    back["changed"].as_bool.must_equal(true)
    back["msg"].as_i.must_equal(0)

    # ...and an unchanged toggle is changed=false with no msg at all.
    same = run_virt_net({"name" => "quiet", "autostart" => "true"}, state, shim)
    same["changed"].as_bool.must_equal(false)
    same.as_h.has_key?("msg").must_equal(false)
  end

  it "fails command=modify of a non-host section with the module's own msg" do
    dir = PluginSpecHelper.tmp_path("virt-net-modify")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false,
      xml: "<network>\n  <name>quiet</name>\n  <ip><dhcp/></ip>\n</network>\n", bridge: "virbr0")

    result = run_virt_net({"name" => "quiet", "command" => "modify", "xml" => "<ip address='10.0.0.1'/>"}, state, shim)
    result["failed"].as_bool.must_equal(true)
    # The bare msg: real raises this from inside modify(), so it never grows
    # krikri's "Plugin execution failed: " plugin-crash prefix.
    result["msg"].as_s.must_equal("updating this is not supported yet <ip address='10.0.0.1'/>")
  end

  it "really undefines under --check, and reports a missing network as changed:false" do
    dir = PluginSpecHelper.tmp_path("virt-net-undefine-check")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: false, autostart: false, xml: XML_PLAIN, bridge: "virbr0")

    # command: undefine in check mode: undefine() has no check-mode gate on
    # its found arm, so the network really goes away.
    result = run_virt_net({"name" => "quiet", "command" => "undefine", "_ansible_check_mode" => "true"}, state, shim)
    result["undefine"].as_i.must_equal(0)
    net_exists_in(state, "quiet").must_equal(false)

    # ...and its not-found arm answers exit_json(changed=found): no key.
    missing = run_virt_net({"name" => "quiet", "command" => "undefine", "_ansible_check_mode" => "true"}, state, shim)
    missing["changed"].as_bool.must_equal(false)
    missing.as_h.has_key?("undefine").must_equal(false)
  end

  it "really undefines an inactive network under --check for state=absent" do
    dir = PluginSpecHelper.tmp_path("virt-net-absent-check")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: false, autostart: false, xml: XML_PLAIN, bridge: "virbr0")

    result = run_virt_net({"name" => "quiet", "state" => "absent", "_ansible_check_mode" => "true"}, state, shim)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_i.must_equal(0)
    net_exists_in(state, "quiet").must_equal(false)
  end

  it "leaves an ACTIVE network alone under --check for state=absent" do
    dir = PluginSpecHelper.tmp_path("virt-net-absent-check-active")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    write_net(state, "quiet", active: true, autostart: false, xml: XML_PLAIN, bridge: "virbr0")

    # destroy()'s check-mode branch exits inside the method, so an active
    # network is neither destroyed nor undefined.
    result = run_virt_net({"name" => "quiet", "state" => "absent", "_ansible_check_mode" => "true"}, state, shim)
    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("msg").must_equal(false)
    net_exists_in(state, "quiet").must_equal(true)
    File.read(File.join(state, "quiet.active")).strip.must_equal("1")
  end

  it "lists every active network before every inactive one" do
    dir = PluginSpecHelper.tmp_path("virt-net-list-order")
    FileUtils.mkdir_p(File.join(dir, "state"))
    shim = File.join(dir, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "virsh"), FAKE_VIRSH)
    File.chmod(File.join(shim, "virsh"), 0o755)
    state = File.join(dir, "state")
    # Names chosen so a single flat listing would interleave them.
    write_net(state, "a_inactive", active: false, autostart: false, xml: XML_PLAIN)
    write_net(state, "z_active", active: true, autostart: false, xml: XML_PLAIN)

    result = run_virt_net({"command" => "list_nets"}, state, shim)
    result["list_nets"].as_a.map(&.as_s).must_equal(["z_active", "a_inactive"])
  end
end
