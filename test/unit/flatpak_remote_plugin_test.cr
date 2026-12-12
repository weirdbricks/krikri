require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/flatpak_remote.cr, the native port of
# community.general.flatpak_remote added for issue #1774
# (alvistack.firefox).
#
# Before the port the task was dropped as an unimplemented plugin -
# krikri skipped every loop item and ran on (rc=4) where real ansible ran
# the module and failed it with the module's own "Executable 'flatpak'
# was not found on the system." (failed=1, rc=2). The module queries run
# in check mode too, so both engines have to reach the binary probe.
#
# Shapes pinned here (all live-verified against real
# community.general.flatpak_remote with ansible-core 2.21.6):
# - a missing binary is a fail_json with the module's wording (NOT
#   get_bin_path's "Failed to find required executable"), and the
#   `executable:` value is echoed verbatim;
# - remote-add/remote-delete/remote-modify are check-mode noops, while
#   remote-list always runs;
# - the exit_json dict keeps command/rc/stdout/stderr from the LAST
#   command, queries included (changed, command, rc, stdout, stderr);
# - a nonzero `flatpak` exit under run_command(check_rc=True) fails with
#   stderr.rstrip as msg plus the shell-quoted cmd/rc/stdout/stderr;
# - argspec order: required, bool conversion, choices, unsupported params
#   (real appends the Unsupported-parameters error LAST and only reports
#   errors[0], so a missing required argument or a bad value outranks a
#   typo'd key - issues #1857, #1858, #1859).
describe "flatpak_remote plugin" do
  # A fake `flatpak` the tests steer through marker files: `state/` holds
  # the remote-list output and records every mutating command that ran.
  FLATPAK_SHIM = <<-SHIM
    #!/bin/bash
    dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
    state="$dir/state"
    mkdir -p "$state"
    sub="$1"
    # Every argv the module actually exec'd, one bracketed word per element:
    # what run_command's expansion/word-splitting handed the child, as
    # opposed to the unexpanded `command` the module reports.
    printf 'ARGV' >> "$state/argv.txt"
    for arg in "$@"; do printf ' <%s>' "$arg" >> "$state/argv.txt"; done
    printf '\n' >> "$state/argv.txt"
    if [ "$sub" = "--version" ]; then echo "Flatpak 1.16.6"; exit 0; fi
    if [ -f "$state/fail-on" ] && [ "$sub" = "$(cat "$state/fail-on")" ]; then cat "$state/fail" >&2; exit 1; fi
    if [ -f "$state/fail-empty-on" ] && [ "$sub" = "$(cat "$state/fail-empty-on")" ]; then exit 9; fi
    if [ -f "$state/fail-bytes-on" ] && [ "$sub" = "$(cat "$state/fail-bytes-on")" ]; then printf 'bad \377\376 bytes\n' >&2; exit 9; fi
    if [ ! -f "$state/fail-on" ] && [ ! -f "$state/fail-empty-on" ] && [ ! -f "$state/fail-bytes-on" ] && [ -f "$state/fail" ]; then
      cat "$state/fail" >&2; exit 1
    fi
    cmd="$1"; shift
    case "$cmd" in
      remote-list)
        if [ -f "$state/list-bytes" ]; then printf 'bad \377\376 bytes\nflathub\thttps://x\n'; exit 0; fi
        cat "$state/remote-list.txt" 2>/dev/null; exit 0 ;;
      remote-add|remote-delete|remote-modify) echo "$cmd $*" >> "$state/ran.txt"; exit 0 ;;
    esac
    exit 0
    SHIM

  private def with_flatpak_shim(&)
    dir = PluginSpecHelper.tmp_path("flatpak-remote-shim")
    bin_dir = File.join(dir, "bin")
    FileUtils.mkdir_p(bin_dir)
    File.write(File.join(bin_dir, "flatpak"), FLATPAK_SHIM)
    File.chmod(File.join(bin_dir, "flatpak"), 0o755)
    yield dir, bin_dir
  ensure
    FileUtils.rm_rf(dir) if dir.is_a?(String)
  end

  # A PATH the module's get_bin_path probe searches: the shim dir first,
  # then the system dirs the shim itself needs for cat/dirname.
  private def shim_path(bin_dir : String) : String
    "#{bin_dir}:/usr/bin:/bin"
  end

  it "fails a missing flatpak with the module's own wording" do
    empty = PluginSpecHelper.tmp_path("flatpak-remote-no-path")
    FileUtils.mkdir_p(empty)
    begin
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => empty})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Executable 'flatpak' was not found on the system.")
    ensure
      FileUtils.rm_rf(empty)
    end
  end

  it "echoes an explicit executable path in the missing-binary failure" do
    result = PluginSpecHelper.run("flatpak_remote", {
      "name"       => "flathub",
      "state"      => "present",
      "executable" => "/nonexistent/flatpak",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Executable '/nonexistent/flatpak' was not found on the system.")
  end

  it "adds a missing remote in check mode without running the mutating command" do
    with_flatpak_shim do |dir, bin_dir|
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"                => "flathub",
        "flatpakrepo_url"     => "https://dl.flathub.org/repo/flathub.flatpakrepo",
        "state"               => "present",
        "_ansible_check_mode" => "true",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["changed"].as_bool.must_equal(true)
      # enabled defaults to true and a remote that does not exist is not
      # enabled, so the LAST recorded command is the enable noop.
      result["command"].as_s.must_equal("#{bin_dir}/flatpak remote-modify --enable --system flathub")
      result["rc"].as_i.must_equal(0)
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      File.exists?(File.join(dir, "state", "ran.txt")).must_equal(false)
    end
  end

  it "reports an existing enabled remote unchanged" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "flathub\thttps://dl.flathub.org/repo/\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["changed"].as_bool.must_equal(false)
      result["command"].as_s.must_equal("#{bin_dir}/flatpak remote-list --show-disabled --system")
      File.exists?(File.join(dir, "state", "ran.txt")).must_equal(false)
    end
  end

  it "enables a disabled remote in check mode" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "flathub\tdisabled\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"                => "flathub",
        "state"               => "present",
        "_ansible_check_mode" => "true",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["changed"].as_bool.must_equal(true)
      result["command"].as_s.must_equal("#{bin_dir}/flatpak remote-modify --enable --system flathub")
    end
  end

  it "disables an existing enabled remote when enabled is false" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "flathub\thttps://dl.flathub.org/repo/\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"                => "flathub",
        "state"               => "present",
        "enabled"             => "false",
        "_ansible_check_mode" => "true",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["changed"].as_bool.must_equal(true)
      result["command"].as_s.must_equal("#{bin_dir}/flatpak remote-modify --disable --system flathub")
    end
  end

  it "removes an existing remote in check mode" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "flathub\thttps://dl.flathub.org/repo/\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"                => "flathub",
        "state"               => "absent",
        "_ansible_check_mode" => "true",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["changed"].as_bool.must_equal(true)
      result["command"].as_s.must_equal("#{bin_dir}/flatpak remote-delete --system --force flathub")
      File.exists?(File.join(dir, "state", "ran.txt")).must_equal(false)
    end
  end

  it "fails a nonzero flatpak exit with run_command's check_rc shape" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "fail"), "boom: remote-list failed\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("boom: remote-list failed")
      result["rc"].as_i.must_equal(1)
      result["cmd"].as_s.must_equal("#{bin_dir}/flatpak remote-list --show-disabled --system")
      result["stderr"].as_s.must_equal("boom: remote-list failed\n")
      result["stdout"].as_s.must_equal("")
    end
  end

  it "fails missing name before an out-of-spec state" do
    result = PluginSpecHelper.run("flatpak_remote", {"state" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails out-of-spec method and state with the argspec wording" do
    method = PluginSpecHelper.run("flatpak_remote", {"name" => "flathub", "method" => "bogus"})
    method["msg"].as_s.must_equal("value of method must be one of: user, system, got: bogus")

    state = PluginSpecHelper.run("flatpak_remote", {"name" => "flathub", "state" => "bogus"})
    state["msg"].as_s.must_equal("value of state must be one of: absent, present, got: bogus")
  end

  it "fails missing name ahead of a typo'd parameter and its other errors" do
    typo = PluginSpecHelper.run("flatpak_remote", {"nmae" => "jvwrzl"})
    typo["failed"].as_bool.must_equal(true)
    typo["msg"].as_s.must_equal("missing required arguments: name")

    everything = PluginSpecHelper.run(
      "flatpak_remote", {"nmae" => "jvwrzl", "enabled" => "bogus", "state" => "bogus"})
    everything["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails an unsupported parameter once the other arguments validate" do
    result = PluginSpecHelper.run("flatpak_remote", {"name" => "flathub", "nope" => "1"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (community.general.flatpak_remote) module: nope. " \
      "Supported parameters include: enabled, executable, flatpakrepo_url, method, name, state."
    )
  end

  # The kpg chaos shape: an int-typed value on the str-typed `state` plus a
  # hallucinated key. Real reports the choices failure, not the typo.
  it "fails a bad state before an unsupported parameter" do
    result = PluginSpecHelper.run("flatpak_remote", {
      "name"            => "msawmz",
      "flatpakrepo_url" => "ptvuco",
      "method"          => "system",
      "state"           => "51",
      "enabled"         => "true",
      "enabled_bogus"   => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: 51")
  end

  it "fails a bad bool before an unsupported parameter" do
    result = PluginSpecHelper.run("flatpak_remote", {
      "name"    => "flathub",
      "enabled" => "bogus",
      "nope"    => "1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(
      "argument 'enabled' is of type str and we were unable to convert to bool: "
    ).must_equal(true)
  end

  it "fails a non-boolean enabled with the bool-param wording" do
    result = PluginSpecHelper.run("flatpak_remote", {"name" => "flathub", "enabled" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(
      "argument 'enabled' is of type str and we were unable to convert to bool: " \
      "The value 'bogus' is not a valid boolean."
    ).must_equal(true)
  end

  # Issue #2589: run_command's expand_user_and_vars (on by default) expands
  # every argv word with os.path.expanduser(os.path.expandvars) before the
  # exec, while exit_json's `command` keeps the module's own unexpanded argv.
  it "expands ~ and $VAR in the argv but not in the reported command" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"            => "~/remote $HOME",
        "flatpakrepo_url" => "$HOME/repo.flatpakrepo plus space",
        "state"           => "present",
        "_environment"    => %({"HOME":"/tmp/krikri-2589-home","PATH":"#{bin_dir}:/usr/bin:/bin"}),
      })

      result["command"].as_s.must_equal(
        "#{bin_dir}/flatpak remote-modify --enable --system ~/remote $HOME")
      argv = File.read(File.join(dir, "state", "argv.txt"))
      argv.must_include(
        "<remote-add> <--system> </tmp/krikri-2589-home/remote /tmp/krikri-2589-home> " \
        "</tmp/krikri-2589-home/repo.flatpakrepo plus space>")
      argv.must_include(
        "<remote-modify> <--enable> <--system> </tmp/krikri-2589-home/remote /tmp/krikri-2589-home>")
    end
  end

  # Issue #2589: a failing flatpak's `cmd` is run_command's _clean_args over
  # the EXPANDED argv - password-ish values censored and each word
  # shlex.quote'd (an embedded apostrophe becomes '"'"', where krikri's
  # POSIX backslash-escaped spelling is equivalent to a shell but not
  # byte-identical).
  it "reports a failing command's cmd censored and quoted like shlex.quote" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "")
      File.write(File.join(dir, "state", "fail-on"), "remote-add")
      File.write(File.join(dir, "state", "fail"), "boom\n")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"            => "--password=sekrit",
        "flatpakrepo_url" => "https://user:supersecret@example.invalid/a b'c",
        "state"           => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["failed"].as_bool.must_equal(true)
      result["cmd"].as_s.must_equal(
        "#{bin_dir}/flatpak remote-add --system '--password=********' " \
        "'https://user:********@example.invalid/a b'\"'\"'c'")
      result["stderr"].as_s.must_equal("boom\n")
      result["msg"].as_s.must_equal("boom")
    end
  end

  # Issue #2589: get_bin_path's os.path.join does not add a second separator
  # to a PATH entry that already ends in one.
  it "resolves a PATH entry with a trailing slash without doubling it" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "remote-list.txt"), "")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => "#{bin_dir}/:/usr/bin:/bin"})

      result["changed"].as_bool.must_equal(true)
      result["command"].as_s.must_equal(
        "#{bin_dir}/flatpak remote-modify --enable --system flathub")
    end
  end

  # Issue #2589: a non-zero exit with EMPTY stderr gives real a msg-less module
  # result, which ansible-core 2.21's task-result build refills with its own
  # "Unknown error." brief (both the registered composed msg and the block's
  # bare detail).
  it "refills a silent failure with real's Unknown error message" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "fail-empty-on"), "remote-list")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: Unknown error.")
      result["_ansible_error_detail_plain"].as_s.must_equal("Unknown error.")
      result["cmd"].as_s.must_equal("#{bin_dir}/flatpak remote-list --show-disabled --system")
      result["rc"].as_i.must_equal(9)
    end
  end

  # Issue #2589: ansible-core 2.21 serializes the module's response through
  # its strict profile JSON, so an undecodable byte in the output fails the
  # task with the serializer's refusal instead of shipping the bytes.
  it "refuses a flatpak result that is not valid UTF-8" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "list-bytes"), "")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      detail = "Refusing to deserialize an invalid UTF8 string value: " \
               "'utf-8' codec can't encode characters in position 4-5: surrogates not allowed"
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Task failed: #{detail}")
      result["_ansible_error_detail"].as_s.must_equal(detail)
      result.as_h.has_key?("cmd").must_equal(false)
    end
  end

  # The same refusal on the failure path: stderr precedes fail_json's msg in
  # the result dict, so its byte positions are the ones reported.
  it "refuses a failing flatpak result that is not valid UTF-8" do
    with_flatpak_shim do |dir, bin_dir|
      FileUtils.mkdir_p(File.join(dir, "state"))
      File.write(File.join(dir, "state", "fail-bytes-on"), "remote-list")
      result = PluginSpecHelper.run("flatpak_remote", {
        "name"  => "flathub",
        "state" => "present",
      }, env: {"PATH" => shim_path(bin_dir)})

      detail = "Refusing to deserialize an invalid UTF8 string value: " \
               "'utf-8' codec can't encode characters in position 4-5: surrogates not allowed"
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: #{detail}")
      result["_ansible_error_detail"].as_s.must_equal(detail)
    end
  end
end
