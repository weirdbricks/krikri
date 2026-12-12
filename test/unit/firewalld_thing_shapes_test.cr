require "../minitest_helper"
require "file_utils"
require "json"

# firewalld's thing-level semantics from ansible.posix 2.1.0's main(): values
# real derives rather than echoes. These are the shapes the runtime corpus
# cases (2577-firewalld-runtime-shapes*) pin end to end; the specs here keep
# each one attributable when a later refactor breaks only one of them.
#
# Every spec drives the compiled plugin against a fake `firewall-cmd` on
# PATH and a fake python interpreter that satisfies the plugin's
# firewall-library import gate (the dev machine has no firewalld bindings).
private def with_fw_cli(&)
  dir = PluginSpecHelper.tmp_path("fw-things-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  log = File.join(dir, "calls.log")
  state = File.join(dir, "state")
  mode = File.join(dir, "mode")

  File.write(state, "")
  File.write(mode, "running")

  File.write(File.join(dir, "firewall-cmd"), <<-'SHIM')
    #!/bin/sh
    echo "$@" >> "$KRIKRI_FW_LOG"
    state="$KRIKRI_FW_STATE"
    zone=""; action=""; value=""
    for arg in "$@"; do
      case "$arg" in
        --state) action=state ;;
        --get-default-zone) action=default-zone ;;
        --zone=*) zone="${arg#--zone=}" ;;
        --list-services) action=list-services ;;
        --list-icmp-blocks) action=list-icmp-blocks ;;
        --list-protocols) action=list-protocols ;;
        --list-interfaces) action=list-interfaces ;;
        --query-masquerade) action=query-masquerade ;;
        --query-forward) action=query-forward ;;
        --query-icmp-block-inversion) action=query-icmp-block-inversion ;;
        --query-port=*) action=query-port; value="${arg#*=}" ;;
        --add-masquerade) action=add-masquerade ;;
        --remove-masquerade) action=remove-masquerade ;;
        --add-forward) action=add-forward ;;
        --remove-forward) action=remove-forward ;;
        --add-icmp-block-inversion) action=add-icmp-block-inversion ;;
        --remove-icmp-block-inversion) action=remove-icmp-block-inversion ;;
        --add-port=*) action=add-port; value="${arg#*=}" ;;
        --remove-port=*) action=remove-port; value="${arg#*=}" ;;
        --add-service=*) action=add-service; value="${arg#*=}" ;;
        --remove-service=*) action=remove-service; value="${arg#*=}" ;;
        --add-icmp-block=*) action=add-icmp-block; value="${arg#*=}" ;;
        --remove-icmp-block=*) action=remove-icmp-block; value="${arg#*=}" ;;
      esac
    done

    set_flag() {
      grep -Fv "$zone|$1|" "$state" > "$state.tmp" 2>/dev/null || true
      echo "$zone|$1|$2" >> "$state.tmp"
      mv "$state.tmp" "$state"
    }
    has_flag() { grep -Fxq "$zone|$1|true" "$state" 2>/dev/null; }
    append_entry() { echo "$zone|$1|$2" >> "$state"; }
    remove_entry() {
      grep -Fvx "$zone|$1|$2" "$state" > "$state.tmp" 2>/dev/null || true
      mv "$state.tmp" "$state"
    }
    list_entries() {
      grep -F "$zone|$1|" "$state" 2>/dev/null | cut -d'|' -f3 | tr '\n' ' '
      echo
    }

    case "$action" in
      state) cat "$KRIKRI_FW_MODE"; exit 0 ;;
      default-zone) echo public; exit 0 ;;
      list-services) list_entries service; exit 0 ;;
      list-icmp-blocks) list_entries icmp-block; exit 0 ;;
      list-protocols) list_entries protocol; exit 0 ;;
      list-interfaces) list_entries interface; exit 0 ;;
      query-masquerade) has_flag masquerade; exit $? ;;
      query-forward) has_flag forward; exit $? ;;
      query-icmp-block-inversion) has_flag icmp-block-inversion; exit $? ;;
      query-port)
        grep -Fxq "$zone|port|$value" "$state" 2>/dev/null
        exit $?
        ;;
      add-masquerade) set_flag masquerade true ;;
      remove-masquerade) set_flag masquerade false ;;
      add-forward) set_flag forward true ;;
      remove-forward) set_flag forward false ;;
      add-icmp-block-inversion) set_flag icmp-block-inversion true ;;
      remove-icmp-block-inversion) set_flag icmp-block-inversion false ;;
      add-port) append_entry port "$value" ;;
      remove-port) remove_entry port "$value" ;;
      add-service) append_entry service "$value" ;;
      remove-service) remove_entry service "$value" ;;
      add-icmp-block) append_entry icmp-block "$value" ;;
      remove-icmp-block) remove_entry icmp-block "$value" ;;
      *) echo "fake firewall-cmd: unhandled $*" >&2; exit 2 ;;
    esac
    echo success
    SHIM

  # The library gate probes the plugin process's own PATH.
  %w[python3.13 python3.12 python3 python].each do |interpreter|
    File.write(File.join(dir, interpreter), "#!/bin/sh\nexit 0\n")
  end
  %w[firewall-cmd python3.13 python3.12 python3 python].each do |exe|
    File.chmod(File.join(dir, exe), 0o755)
  end

  path = "#{dir}:#{ENV["PATH"]}"
  env = {
    "PATH"            => path,
    "KRIKRI_FW_LOG"   => log,
    "KRIKRI_FW_STATE" => state,
    "KRIKRI_FW_MODE"  => mode,
  }
  yield env, log, state, mode
ensure
  FileUtils.rm_rf(dir) if dir
end

# One runtime (non-permanent) task, the context every transaction below
# actually runs in.
private def run_fw(env : Hash(String, String), params : Hash(String, String),
                   permanent : String = "false", immediate : String = "true",
                   check_mode : String? = nil) : JSON::Any
  merged = params.merge({
    "permanent"    => permanent,
    "immediate"    => immediate,
    "_environment" => env.to_json,
  })
  merged["_ansible_check_mode"] = check_mode if check_mode
  PluginSpecHelper.run("firewalld", merged, env: {"PATH" => env["PATH"]})
end

describe "firewalld thing values - ansible.posix 2.1.0 semantics" do
  it "disables masquerade for masquerade: false, state: enabled" do
    with_fw_cli do |env, log, state, _mode|
      File.write(state, "public|masquerade|true\n")
      result = run_fw(env, {"zone" => "public", "masquerade" => "false", "state" => "enabled"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Removed masquerade from zone public")
      File.read(log).includes?("--zone=public --remove-masquerade").must_equal(true)
    end
  end

  it "enables masquerade for masquerade: false, state: disabled (double negative)" do
    with_fw_cli do |env, log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "masquerade" => "false", "state" => "disabled"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Added masquerade to zone public")
      File.read(log).includes?("--zone=public --add-masquerade").must_equal(true)
    end
  end

  it "disables forward for forward: false, state: enabled" do
    with_fw_cli do |env, _log, state, _mode|
      File.write(state, "work|forward|true\n")
      result = run_fw(env, {"zone" => "work", "forward" => "false", "state" => "enabled"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Removed forward from zone work")
    end
  end

  it "reports the icmp-block-inversion detail with the user's bool and state" do
    with_fw_cli do |env, _log, state, _mode|
      result = run_fw(env, {"zone" => "public", "icmp_block_inversion" => "true", "state" => "enabled"})
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Changed icmp-block-inversion True to enabled")

      # public now has the inversion set; `false, enabled` means "disabled".
      File.write(state, "public|icmp-block-inversion|true\n")
      result = run_fw(env, {"zone" => "public", "icmp_block_inversion" => "false", "state" => "enabled"})
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Changed icmp-block-inversion False to enabled")
    end
  end

  it "strips a padded port and reports the split value" do
    with_fw_cli do |env, log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "port" => " 8080/tcp ", "state" => "enabled"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Non-permanent operation, Changed port 8080/tcp to enabled")
      File.read(log).includes?("--zone=public --add-port=8080/tcp").must_equal(true)
    end
  end

  it "rejects a port without a protocol" do
    with_fw_cli do |env, _log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "port" => "8081", "state" => "enabled"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("improper port format (missing protocol?)")
    end
  end

  it "crashes like Python's tuple unpack on a second slash" do
    with_fw_cli do |env, _log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "port" => "8081/tcp/udp", "state" => "enabled"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: too many values to unpack (expected 2)")
      result["exception"].as_s.must_equal("(traceback unavailable)")
    end
  end

  it "crashes on an empty port_forward list like main()'s [0]" do
    with_fw_cli do |env, _log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "port_forward" => "[]", "state" => "enabled"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: list index out of range")
    end
  end

  it "still rejects a truthy thing with state: present" do
    with_fw_cli do |env, _log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "service" => "http", "state" => "present"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("absent and present state can only be used in zone level operations")
    end
  end

  it "lets an empty service with state: present reach the zone transaction" do
    with_fw_cli do |env, _log, _state, _mode|
      result = run_fw(env, {"zone" => "public", "service" => "", "state" => "present"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Zone operations must be permanent. Make sure you didn't set the 'permanent' flag to 'false' or the 'immediate' flag to 'true'.")
    end
  end

  it "checks the daemon before resolving a default zone" do
    # permanent/immediate validation precedes any transaction (and therefore
    # zone resolution), so with firewalld down the immediate error wins even
    # though this host has no firewalld.conf to derive a default zone from.
    with_fw_cli do |env, _log, _state, mode|
      File.write(mode, "not running")
      result = run_fw(env, {"service" => "http", "state" => "enabled"},
        permanent: "false", immediate: "false")

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "firewall is not currently running, unable to perform immediate actions without a running firewall daemon")
    end
  end
end
