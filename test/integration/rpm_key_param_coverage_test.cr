require "../minitest_helper"
require "file_utils"

# Proactive parameter-coverage pass for the rpm_key plugin's fingerprint:
# param. rpm/dnf are NOT installed on the spec host (Debian-based), so -
# like dnf_param_coverage_spec - these specs pin the decision SHAPE only:
# a fake `gpg` emits a fixed key's colon-dump, a fake `rpm` records
# --import argv, and each example asserts the import/failure decision for
# a given fingerprint: string shape.
#
# Ansible.builtin.rpm_key's own argument_spec types fingerprint: as
# LIST, so after task-param substitution a
# real YAML list arrives at the plugin as a JSON-array-shaped STRING -
# the same wire-format situation unarchive.cr's parse_list_param
# documents (a naive comma-split produced one garbage element still
# wrapped in brackets). A comma-separated scalar stays accepted too:
# Ansible's check_type_list accepts it for backward compat, not
# just a real list.
#
# Every expected outcome below was cross-checked against the real
# rpm_key.py fingerprint-check semantics (any supplied fingerprint
# matching ANY key in the material passes; otherwise the task fails with
# "does not match any key fingerprints"), not against a live RPM host.

FPR   = "ABCDEF0123456789ABCDEF0123456789ABCDEF01"
KEYID = "deadbeefcafeb00d"

GPG_SHIM = <<-SH
#!/bin/sh
if [ -n "${KRIKRI_FAKE_GPG_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$KRIKRI_FAKE_GPG_LOG"
fi
echo "pub::::#{KEYID}:::"
echo "fpr:::::::::#{FPR}:"
exit 0
SH

RPM_SHIM = <<-'SH'
#!/bin/sh
if [ "$1" = "-q" ]; then
  if [ -n "${KRIKRI_FAKE_RPM_INSTALLED:-}" ]; then
    echo "$KRIKRI_FAKE_RPM_INSTALLED"
    exit 0
  fi
  exit 1
fi
if [ "$1" = "--import" ] || [ "$1" = "--erase" ]; then
  printf '%s\n' "$*" >> "${KRIKRI_FAKE_RPM_LOG:?}"
  exit 0
fi
exit 1
SH

# Installs fake `gpg` (fixed colon-dump for any key file) and `rpm`
# ("no gpg-pubkey packages installed" for -q unless *installed* names one,
# records --import/--erase argv) at the front of PATH. The plugin's local
# remote_exec shells out via bash and inherits the spec process's
# environment. The gpg shim's argv log lives beside the rpm one, as
# "#{log}.gpg".
def with_rpm_key_shims(installed : String? = nil, &)
  bin_dir = File.tempname("krikri-fake-rpmkey")
  Dir.mkdir_p(bin_dir)
  gpg = File.join(bin_dir, "gpg")
  File.write(gpg, GPG_SHIM)
  File.chmod(gpg, 0o755)
  rpm = File.join(bin_dir, "rpm")
  File.write(rpm, RPM_SHIM)
  File.chmod(rpm, 0o755)

  log = File.tempname("krikri-fake-rpmkey-log")
  gpg_log = "#{log}.gpg"
  previous_path = ENV["PATH"]?
  previous_log = ENV["KRIKRI_FAKE_RPM_LOG"]?
  previous_gpg_log = ENV["KRIKRI_FAKE_GPG_LOG"]?
  previous_installed = ENV["KRIKRI_FAKE_RPM_INSTALLED"]?
  ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
  ENV["KRIKRI_FAKE_RPM_LOG"] = log
  ENV["KRIKRI_FAKE_GPG_LOG"] = gpg_log
  installed ? (ENV["KRIKRI_FAKE_RPM_INSTALLED"] = installed) : ENV.delete("KRIKRI_FAKE_RPM_INSTALLED")
  begin
    yield log
  ensure
    previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
    previous_log ? (ENV["KRIKRI_FAKE_RPM_LOG"] = previous_log) : ENV.delete("KRIKRI_FAKE_RPM_LOG")
    previous_gpg_log ? (ENV["KRIKRI_FAKE_GPG_LOG"] = previous_gpg_log) : ENV.delete("KRIKRI_FAKE_GPG_LOG")
    previous_installed ? (ENV["KRIKRI_FAKE_RPM_INSTALLED"] = previous_installed) : ENV.delete("KRIKRI_FAKE_RPM_INSTALLED")
    FileUtils.rm_r(bin_dir)
    File.delete(log) if File.exists?(log)
    File.delete(gpg_log) if File.exists?(gpg_log)
  end
end

def with_key_file(&)
  path = File.tempname("krikri-spec-rpm-key")
  File.write(path, "fake key material\n")
  begin
    yield path
  ensure
    File.delete(path) rescue nil
  end
end

describe "rpm_key plugin fingerprint param" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "accepts a JSON-array-shaped list (a real YAML list after task-param substitution)" do
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => %(["#{FPR}"]),
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        # Ansible 2.19.11 success exits carry no msg key (bare exit_json(changed=...),
        # key_order_sweep8): the borrowed "Key imported" msg was dropped.
        result["msg"]?.must_be_nil
      end
    end
  end

  it "keeps a Python-repr fingerprint list a plain string (never re-parsed into a list)" do
    # ansible-core's native typing requires a template's whole
    # parsed AST to be exactly one output node wrapping one expression,
    # so a value that merely LOOKS like a container - a literal
    # `"['<fp>']"` string, or a `{% if %}...{% else %}['<fp>']{% endif
    # %}` block's rendered output - is a plain STRING (live-verified vs
    # ansible-playbook 2.19.11 for the same bug class on apt's name:
    # Ansible comma-splits the repr-looking string and fails
    # looking the garbage names up). A whole-value `{{ list_var }}`
    # container arg arrives as double-quoted JSON (see
    # substitute_task_params's whole-single-span comment), so the
    # single-quote "repair" this spec used to assert was only ever
    # reachable for values that are strings in Ansible - here the
    # garbage fingerprint text then fails the match exactly like
    # Ansible's own comma-split would.
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "['#{FPR}']",
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include("does not match any key fingerprints")
      end
    end
  end

  it "accepts a comma-separated fingerprint string (Ansible's check_type_list backward compat)" do
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "0000000000000000000000000000000000000000,#{FPR}",
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        # Ansible 2.19.11 success exits carry no msg key (bare exit_json(changed=...),
        # key_order_sweep8): the borrowed "Key imported" msg was dropped.
        result["msg"]?.must_be_nil
      end
    end
  end

  it "normalizes fingerprints with embedded spaces like Ansible" do
    spaced = FPR.scan(/.{4}/).map(&.[0]).join(" ")
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => spaced,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
      end
    end
  end

  it "fails and does not import when a JSON-array fingerprint list matches no key" do
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => %(["0000000000000000000000000000000000000000"]),
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_include("does not match any key fingerprints")
        result["msg"].as_s.must_include("fingerprint, '{'0000000000000000000000000000000000000000'}', does not match any key fingerprints in 'frozenset({'")
        (!File.exists?(log) || File.read(log).empty?).must_equal(true)
      end
    end
  end

  it "renders the key material's fingerprints as a Python frozenset like ansible" do
    # rpm_key.py puts the `fingerprint:` param in a plain `set` but
    # getfingerprints returns `frozenset(fingerprints)`, and both reach the
    # message through %s - so only the key material's half carries the
    # frozenset wrapper (the round transcript in issue #2491 shows real
    # ansible printing exactly that wrapper on a Rocky host).
    with_rpm_key_shims do
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"         => key_path,
          "fingerprint" => "0000000000000000000000000000000000000000",
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "The specified fingerprint, '{'0000000000000000000000000000000000000000'}', " \
          "does not match any key fingerprints in 'frozenset({'#{FPR}'})'"
        )
      end
    end
  end

  # rpm_key declares supports_check_mode=True and import_key/drop_key skip
  # ONLY the rpm call itself: Ansible reports changed=True for the key it
  # would have imported and leaves the database untouched, so a second
  # --check pass is still "changed" (kpg rpm_key happy, issue #1508).
  it "reports changed in check mode without importing the key" do
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        result = PluginSpecHelper.run("rpm_key", {
          "key"                 => key_path,
          "_ansible_check_mode" => "True",
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        (!File.exists?(log) || File.read(log).empty?).must_equal(true)
      end
    end
  end

  it "reports changed in check mode for an installed key it would drop, without erasing it" do
    with_rpm_key_shims(installed: KEYID[-8..]) do |log|
      result = PluginSpecHelper.run("rpm_key", {
        "key"                 => KEYID,
        "state"               => "absent",
        "_ansible_check_mode" => "True",
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (!File.exists?(log) || File.read(log).empty?).must_equal(true)
    end
  end

  # Ansible reads key material through librpm in-process; krikri's gpg
  # fallback must not leave behind the ~/.gnupg tree a gpg with no
  # configured homedir creates - a host-state difference the kpg generator
  # reports even when every line of task output matches (issue #1508).
  it "parses key material in a throwaway GNUPGHOME it removes again" do
    with_rpm_key_shims do |log|
      with_key_file do |key_path|
        PluginSpecHelper.run("rpm_key", {"key" => key_path})
        argv = File.read("#{log}.gpg")
        argv.must_include("--homedir")
        home = argv[/--homedir '?([^ '\n]+)'?/, 1]? || ""
        home.must_include("krikri-rpm-key-gnupg")
        Dir.exists?(home).must_equal(false)
      end
    end
  end
end
