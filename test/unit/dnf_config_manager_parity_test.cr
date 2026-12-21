require "../minitest_helper"
require "file_utils"

# Issue #3138 full-parity regressions for plugins/dnf_config_manager.cr
# against community.general 12.5.0. The module hard-codes /usr/bin/dnf, so
# these specs use the plugin's _dnf_bin spec seam (rejected by the
# controller-side argspec check for any real playbook).
describe "dnf_config_manager parity (issue 3138)" do
  private def setup_dnf(name : String, state : String = "baseos enabled\ncrb disabled\n") : {String, String, String}
    dir = PluginSpecHelper.tmp_path("dnf-parity-#{name}")
    FileUtils.mkdir_p(dir)
    state_path = File.join(dir, "state")
    log_path = File.join(dir, "log")
    script = File.join(dir, "dnf")
    File.write(state_path, state)
    File.write(log_path, "")
    body = <<-SH
      #!/bin/sh
      DIR='#{dir}'
      STATE="$DIR/state"
      LOG="$DIR/log"
      { for a in "$@"; do printf '%s|' "$a"; done; printf '\\n'; } >> "$LOG"
      if [ -f "$DIR/repolist_override" ]; then
        cat "$DIR/repolist_override"
        [ -f "$DIR/repolist_override_err" ] && cat "$DIR/repolist_override_err" >&2
        exit "$(cat "$DIR/repolist_override_rc" 2>/dev/null || echo 0)"
      fi
      case "$1" in
        repolist)
          if [ -f "$DIR/repolist_rc" ]; then
            [ -f "$DIR/repolist_out" ] && cat "$DIR/repolist_out"
            [ -f "$DIR/repolist_err" ] && cat "$DIR/repolist_err" >&2
            exit "$(cat "$DIR/repolist_rc")"
          fi
          while read -r r s; do
            [ -z "$r" ] && continue
            printf 'Repo-id            : %s\\nRepo-name          : %s\\nRepo-status        : %s\\n' "$r" "$r" "$s"
          done < "$STATE"
          ;;
        config-manager)
          if [ -f "$DIR/cm_rc" ]; then
            [ -f "$DIR/cm_out" ] && cat "$DIR/cm_out"
            [ -f "$DIR/cm_err" ] && cat "$DIR/cm_err" >&2
            exit "$(cat "$DIR/cm_rc")"
          fi
          [ -f "$DIR/cm_noop" ] && exit 0
          shift
          newstate=""
          for a in "$@"; do
            case "$a" in --set-*) newstate="${a#--set-}" ;; esac
          done
          for a in "$@"; do
            case "$a" in -*) continue ;; esac
            if [ -f "$DIR/delete_repo" ] && [ "$a" = "$(cat "$DIR/delete_repo")" ]; then
              grep -v "^$a " "$STATE" > "$STATE.tmp" || true
              mv "$STATE.tmp" "$STATE"
              continue
            fi
            grep -v "^$a " "$STATE" > "$STATE.tmp" || true
            echo "$a $newstate" >> "$STATE.tmp"
            mv "$STATE.tmp" "$STATE"
          done
          ;;
      esac
      SH
    File.write(script, body)
    File.chmod(script, 0o755)
    {script, dir, log_path}
  end

  private def run_dnf(script : String, params : Hash(String, String)) : JSON::Any
    PluginSpecHelper.run("dnf_config_manager", params.merge({"_dnf_bin" => script}))
  end

  it "enables repos, returns the exact result key order and calls dnf once per phase" do
    script, _dir, log = setup_dnf("enable")
    result = run_dnf(script, {"name" => "crb", "state" => "enabled"})
    result.to_json.must_equal(
      "{\"changed\":true,\"repo_states_pre\":{\"enabled\":[\"baseos\"],\"disabled\":[\"crb\"]}," \
      "\"changed_repos\":[\"crb\"],\"repo_states_post\":{\"enabled\":[\"baseos\",\"crb\"],\"disabled\":[]}}")
    File.read_lines(log).must_equal([
      "repolist|--all|--verbose|",
      "config-manager|--assumeyes|--set-enabled|crb|",
      "repolist|--all|--verbose|",
    ])
  end

  it "is idempotent and still performs the post read" do
    script, _dir, log = setup_dnf("idempotent")
    result = run_dnf(script, {"name" => "baseos"})
    result["changed"].as_bool.must_equal(false)
    result["changed_repos"].as_a.must_equal([] of JSON::Any)
    result["repo_states_post"]["enabled"].as_a.map(&.as_s).must_equal(["baseos"])
    File.read_lines(log).size.must_equal(2)
  end

  it "check mode reports changes and omits repo_states_post" do
    script, _dir, log = setup_dnf("check")
    result = run_dnf(script, {"name" => "crb", "_ansible_check_mode" => "true"})
    result.to_json.must_equal(
      "{\"changed\":true,\"repo_states_pre\":{\"enabled\":[\"baseos\"],\"disabled\":[\"crb\"]}," \
      "\"changed_repos\":[\"crb\"]}")
    File.read_lines(log).must_equal(["repolist|--all|--verbose|"])
  end

  it "keeps a list member containing a comma as one repo id" do
    script, _dir, log = setup_dnf("comma", "baseos enabled\na,b disabled\n")
    marker = Krikri::NON_STRING_PARAM_PREFIX + ["a,b"].to_json
    result = run_dnf(script, {"name" => marker})
    result["changed_repos"].as_a.map(&.as_s).must_equal(["a,b"])
    File.read_lines(log)[1].must_equal("config-manager|--assumeyes|--set-enabled|a,b|")
  end

  it "treats a native empty list as no names and a quoted [] as one repo id" do
    script, _dir, log = setup_dnf("empty-list")
    empty = run_dnf(script, {"name" => Krikri::NON_STRING_PARAM_PREFIX + "[]"})
    empty["changed"].as_bool.must_equal(false)
    File.read_lines(log).size.must_equal(2)

    File.write(log, "")
    quoted = run_dnf(script, {"name" => "[]"})
    quoted["failed"].as_bool.must_equal(true)
    quoted["msg"].as_s.must_equal("did not find repo with ID '[]' in dnf repolist --all --verbose")
  end

  it "rejects null and dict names at argument validation" do
    script, _dir, _log = setup_dnf("bad-name")
    null = PluginSpecHelper.run_raw("dnf_config_manager", {
      "name"     => JSON::Any.new(nil),
      "_dnf_bin" => JSON::Any.new(script),
    })
    null["msg"].as_s.must_equal(
      "argument 'name' is of type NoneType and we were unable to convert to list: " \
      "<class 'NoneType'> cannot be converted to a list")

    dict = PluginSpecHelper.run_raw("dnf_config_manager", {
      "name"     => JSON::Any.new({"a" => JSON::Any.new("b")}),
      "_dnf_bin" => JSON::Any.new(script),
    })
    dict["msg"].as_s.must_equal(
      "argument 'name' is of type dict and we were unable to convert to list: " \
      "<class 'dict'> cannot be converted to a list")
  end

  it "reports repolist and config-manager nonzero exits with run_command fields" do
    script, dir, _log = setup_dnf("repolist-fail")
    File.write(File.join(dir, "repolist_rc"), "1")
    File.write(File.join(dir, "repolist_err"), "error line\nsecond\n")
    result = run_dnf(script, {"name" => "crb"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("error line\nsecond")
    result["rc"].as_i64.must_equal(1)
    result["cmd"].as_s.must_equal("#{script} repolist --all --verbose")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("error line\nsecond\n")
    result["stdout_lines"].as_a.must_equal([] of JSON::Any)
    result["stderr_lines"].as_a.map(&.as_s).must_equal(["error line", "second"])

    script2, dir2, _log2 = setup_dnf("cm-fail")
    File.write(File.join(dir2, "cm_rc"), "1")
    File.write(File.join(dir2, "cm_out"), "out here\n")
    File.write(File.join(dir2, "cm_err"), "cm bad\n")
    cm = run_dnf(script2, {"name" => "crb"})
    cm["msg"].as_s.must_equal("cm bad")
    cm["rc"].as_i64.must_equal(1)
    cm["cmd"].as_s.must_equal("#{script2} config-manager --assumeyes --set-enabled crb")
    cm["stdout"].as_s.must_equal("out here\n")
    cm["stderr"].as_s.must_equal("cm bad\n")
    cm["stdout_lines"].as_a.map(&.as_s).must_equal(["out here"])
    cm["stderr_lines"].as_a.map(&.as_s).must_equal(["cm bad"])
  end

  it "reports post-check failure and a vanished repo as real does" do
    script, dir, _log = setup_dnf("post-noop")
    File.write(File.join(dir, "cm_noop"), "1")
    noop = run_dnf(script, {"name" => "crb"})
    noop["msg"].as_s.must_equal("dnf config-manager failed to make 'crb' enabled")
    noop["changed"].as_bool.must_equal(false)

    script2, dir2, _log2 = setup_dnf("post-drop")
    File.write(File.join(dir2, "delete_repo"), "crb")
    dropped = run_dnf(script2, {"name" => "crb"})
    dropped["msg"].as_s.must_equal("Task failed: Module failed: 'crb'")
    dropped["changed"].as_bool.must_equal(false)
  end

  it "reports parse failures with the module's wording" do
    script, dir, _log = setup_dnf("parse")
    File.write(File.join(dir, "repolist_override"), "Repo-id : a\nRepo-id : b\n")
    dup = run_dnf(script, {"name" => "a"})
    dup["msg"].as_s.must_equal("dnf repolist parse failure: parsed another repo id before next status")

    File.write(File.join(dir, "repolist_override"), "Repo-status : enabled\n")
    status = run_dnf(script, {"name" => "a"})
    status["msg"].as_s.must_equal("dnf repolist parse failure: parsed status before repo id")
  end

  it "reports spawn errors with their errno and Error executing command" do
    dir = PluginSpecHelper.tmp_path("dnf-parity-badbin")
    FileUtils.mkdir_p(dir)

    directory = run_dnf(dir, {"name" => "crb"})
    directory["msg"].as_s.must_equal("Error executing command.")
    directory["rc"].as_i64.must_equal(13)
    directory["cmd"].as_s.must_equal("#{dir} repolist --all --verbose")

    nonexec = File.join(dir, "nonexec")
    File.write(nonexec, "#!/bin/sh\necho hi\n")
    File.chmod(nonexec, 0o644)
    denied = run_dnf(nonexec, {"name" => "crb"})
    denied["msg"].as_s.must_equal("Error executing command.")
    denied["rc"].as_i64.must_equal(13)

    badexec = File.join(dir, "badexec")
    File.write(badexec, "not an executable image\n")
    File.chmod(badexec, 0o755)
    e8 = run_dnf(badexec, {"name" => "crb"})
    e8["msg"].as_s.must_equal("Error executing command.")
    e8["rc"].as_i64.must_equal(8)
  end
end
