require "../minitest_helper"
require "../../src/krikri/plugin_helpers/apt_lock_retry"

# Regression spec for the dpkg-lock-contention retry behavior added in
# 0.9.502. Round 153 (2026-08-20) found that krikri-playbook's `apt:`
# failed fast when the host's dpkg lock was held by another process
# (Ubuntu's unattended-upgr, an in-progress apt on another shell, etc.)
# while Ansible's apt module waited it out via `lock_timeout: 60`
# (default), krikri-playbook failed fast.
#
# Tests the retry helpers via the `AptLockRetry` module directly with a
# stubbed `exec_remote` proc. Doesn't need the real plugin file (whose
# bottom-of-file entry point would fire on require, defeating the test).

# Canonical dpkg-lock-held stderr that apt-get itself emits when
# unattended-upgr or another apt process is holding the lock.
DPKG_LOCK_HELD_STDERR        = "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 1738 (unattended-upgr)\n"
APT_LISTS_LOCK_HELD_STDERR   = "E: Could not get lock /var/lib/apt/lists/lock. It is held by process 4182 (apt-get)\nE: Unable to lock directory /var/lib/apt/lists/\n"
APT_LISTS_LOCK_DENIED_STDERR = "E: Could not open lock file /var/lib/apt/lists/lock - open (13: Permission denied)\nE: Unable to lock directory /var/lib/apt/lists/\n"
# Root's view of a held dpkg frontend lock, and a non-root user's view of the
# same lock file (apt-get prints both lines in each case).
DPKG_FRONTEND_CONTENTION_STDERR = "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 1738 (unattended-upgr)\nE: Unable to acquire the dpkg frontend lock (/var/lib/dpkg/lock-frontend), is another process using it?\n"
DPKG_FRONTEND_DENIED_STDERR     = "E: Could not open lock file /var/lib/dpkg/lock-frontend - open (13: Permission denied)\nE: Unable to acquire the dpkg frontend lock (/var/lib/dpkg/lock-frontend), are you root?\n"
DPKG_LOCK_SUCCESS               = {exit_code: 0, stdout: "Setting up nginx.\n", stderr: ""}
DPKG_LOCK_STILL_HELD            = {exit_code: 100, stdout: "", stderr: DPKG_LOCK_HELD_STDERR}
DPKG_BROKEN_REPO                = {exit_code: 100, stdout: "", stderr: "E: The repository 'http://example.com/debian broken Release' does not have a Release file.\n"}
APT_LOCATE_MISS                 = {exit_code: 100, stdout: "", stderr: "E: Unable to locate package w3m\n"}
APT_CORRUPT_LISTS               = {exit_code: 100, stdout: "", stderr: "E: LZ4F: /var/lib/apt/lists/deb.debian.org_debian_dists_bookworm_main_binary-amd64_Packages.lz4 Read error (18446744073709551603: ERROR_frameType_unknown)\nE: The package lists or status file could not be parsed or opened.\n"}
APT_UPDATE_SUCCESS              = {exit_code: 0, stdout: "Hit:1 http://us.archive.ubuntu.com/ubuntu jammy InRelease\n", stderr: ""}

# Returns canned responses in order; if the list is exhausted, the
# last response is returned repeatedly. Tracks how many times it was
# invoked. Crystal's Proc.call type-promotes to a callable block, so
# the method signature below doubles as the proc type.
class StubExec
  getter exec_count : Int32 = 0
  @responses : Array(NamedTuple(exit_code: Int32, stdout: String, stderr: String))
  @idx : Int32 = 0

  def initialize(@responses)
  end

  def call(cmd : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    @exec_count += 1
    resp = @responses[@idx]? || @responses.last
    @idx += 1 unless @idx >= @responses.size - 1
    resp
  end
end

# Mixes the module into a host class so we can call the instance
# methods naturally. AptPlugin does the same `include AptLockRetry`
# dance (plugins/apt.cr:33).
class HostClass
  include Krikri::AptLockRetry
end

describe "apt lock-contention retry helpers (round 153 follow-up, 0.9.502)" do
  describe "#apt_lock_held?" do
    it "returns true for the canonical 'Could not get lock' pattern" do
      HostClass.new.apt_lock_held?(DPKG_LOCK_HELD_STDERR).must_equal(true)
    end

    # Was "returns true for any stderr mentioning /var/lib/dpkg/lock": that
    # made a permission-denied diagnostic naming the same path retry for the
    # whole lock_timeout. Contention wording is what counts (issue #3512).
    it "returns true for the EAGAIN contention wording on /var/lib/dpkg/lock" do
      HostClass.new.apt_lock_held?("E: Unable to lock /var/lib/dpkg/lock - open (11: Resource temporarily unavailable)").must_equal(true)
    end

    it "returns true for the root-only 'is another process using it?' dpkg hint" do
      HostClass.new.apt_lock_held?(DPKG_FRONTEND_CONTENTION_STDERR).must_equal(true)
    end

    it "returns false for permission denied on the dpkg frontend lock (non-root)" do
      HostClass.new.apt_lock_held?(DPKG_FRONTEND_DENIED_STDERR).must_equal(false)
    end

    it "returns false for permission denied on the bare /var/lib/dpkg/lock path" do
      HostClass.new.apt_lock_held?("E: Could not open lock file /var/lib/dpkg/lock - open (13: Permission denied)\n").must_equal(false)
    end

    it "returns false for the 'are you root?' dpkg hint alone" do
      HostClass.new.apt_lock_held?("E: Unable to acquire the dpkg frontend lock (/var/lib/dpkg/lock-frontend), are you root?\n").must_equal(false)
    end

    it "returns true for the apt lists lock contention pattern" do
      HostClass.new.apt_lock_held?(APT_LISTS_LOCK_HELD_STDERR).must_equal(true)
    end

    it "returns false for permission denied on the apt lists lock path" do
      HostClass.new.apt_lock_held?(APT_LISTS_LOCK_DENIED_STDERR).must_equal(false)
    end

    it "returns false for non-lock failures (broken repo, signature mismatch)" do
      HostClass.new.apt_lock_held?(DPKG_BROKEN_REPO[:stderr]).must_equal(false)
    end

    it "returns false for empty stderr" do
      HostClass.new.apt_lock_held?("").must_equal(false)
    end
  end

  describe "#apt_lock_failed_detail" do
    it "formats python-apt's LockFailedException text with the apt warning after a retry" do
      detail = HostClass.new.apt_lock_failed_detail(APT_LISTS_LOCK_HELD_STDERR, 60)
      detail.must_equal("Failed to lock directory /var/lib/apt/lists/: W:Be aware that removing the lock file is not a solution and may break your system., E:Could not get lock /var/lib/apt/lists/lock. It is held by process 4182 (apt-get)")
    end

    it "omits the retry warning when lock_timeout is zero" do
      detail = HostClass.new.apt_lock_failed_detail(APT_LISTS_LOCK_HELD_STDERR, 0)
      detail.must_equal("Failed to lock directory /var/lib/apt/lists/: E:Could not get lock /var/lib/apt/lists/lock. It is held by process 4182 (apt-get)")
    end
  end

  describe "#apt_get_update_with_lock_timeout" do
    it "retries lists-lock contention until the lock clears" do
      held = {exit_code: 100, stdout: "", stderr: APT_LISTS_LOCK_HELD_STDERR}
      stub = StubExec.new([held, APT_UPDATE_SUCCESS])
      r = HostClass.new.apt_get_update_with_lock_timeout("apt-get update", 30, ->(c : String) { stub.call(c) }, ->(_s : Time::Span) { })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end

    it "returns immediately when lock_timeout is zero" do
      held = {exit_code: 100, stdout: "", stderr: APT_LISTS_LOCK_HELD_STDERR}
      stub = StubExec.new([held] * 5)
      r = HostClass.new.apt_get_update_with_lock_timeout("apt-get update", 0, ->(c : String) { stub.call(c) }, ->(_s : Time::Span) { })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end
  end

  describe "#apt_with_lock_retry" do
    it "returns immediately on success" do
      stub = StubExec.new([DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(1)
    end

    it "retries on lock contention and succeeds when the lock clears" do
      stub = StubExec.new([DPKG_LOCK_STILL_HELD, DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end

    it "retries on alternate '/var/lib/dpkg/lock' lock-held stderr" do
      alt = {exit_code: 100, stdout: "", stderr: "E: Unable to lock /var/lib/dpkg/lock - open (11: Resource temporarily unavailable)\n"}
      stub = StubExec.new([alt, DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end

    it "fails at once on a dpkg permission denied (non-root), without waiting out lock_timeout" do
      stub = StubExec.new([{exit_code: 100, stdout: "", stderr: DPKG_FRONTEND_DENIED_STDERR}])
      sleeps = 0
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 60, ->(c : String) { stub.call(c) }, ->(_s : Time::Span) { sleeps += 1 })
      r[:exit_code].must_equal(100)
      r[:stderr].must_equal(DPKG_FRONTEND_DENIED_STDERR)
      stub.exec_count.must_equal(1)
      sleeps.must_equal(0)
    end

    it "does NOT retry on non-lock failures - matches Ansible's selective retry" do
      stub = StubExec.new([DPKG_BROKEN_REPO])
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end

    it "does NOT retry on empty stderr" do
      empty_err = {exit_code: 1, stdout: "", stderr: ""}
      stub = StubExec.new([empty_err])
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(1)
      stub.exec_count.must_equal(1)
    end

    it "respects lock_timeout - returns the last error when budget exhausted" do
      stub = StubExec.new([DPKG_LOCK_STILL_HELD] * 20)
      # Real (unscaled) sleeps: this is the one spec that pins the
      # wall-clock budget itself. The suite's KRIKRI_TEST_SLEEP_SCALE
      # would shrink the inter-attempt sleeps until the loop spun
      # through the whole stub queue without ever reaching the budget,
      # so this test opts out via the sleeper param.
      r = HostClass.new.apt_with_lock_retry("apt-get -y install nginx", 2,
        ->(c : String) { stub.call(c) }, ->(s : Time::Span) { sleep s })
      r[:exit_code].must_equal(100)
      expect((stub.exec_count) >= (2)).must_equal(true)
      expect((stub.exec_count) <= (3)).must_equal(true)
    end

    it "passes the exact command through to exec_remote" do
      stub = StubExec.new([DPKG_LOCK_SUCCESS])
      HostClass.new.apt_with_lock_retry("DEBIAN_FRONTEND=noninteractive apt-get install -y nginx", 30, ->(c : String) { stub.call(c) })
      stub.exec_count.must_equal(1)
    end
  end

  describe "#apt_get_update_with_retry" do
    it "returns immediately on success" do
      stub = StubExec.new([DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 5, 12, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(1)
    end

    it "retries up to `retries` times on lock contention (1 initial + retries)" do
      stub = StubExec.new([DPKG_LOCK_STILL_HELD] * 5)
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 1, 1, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(2)
    end

    it "succeeds within the retry budget when contention clears" do
      stub = StubExec.new([DPKG_LOCK_STILL_HELD, DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 5, 1, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end

    it "does NOT retry on non-lock failures (broken repo) - matches Ansible" do
      stub = StubExec.new([DPKG_BROKEN_REPO])
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 5, 1, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end

    it "fails at once on a dpkg permission denied instead of retrying the update (issue #3512)" do
      stub = StubExec.new([{exit_code: 100, stdout: "", stderr: DPKG_FRONTEND_DENIED_STDERR}] * 5)
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 5, 12, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end

    it "retries apt lists lock contention on update_cache and succeeds" do
      held = {exit_code: 100, stdout: "", stderr: APT_LISTS_LOCK_HELD_STDERR}
      stub = StubExec.new([held, APT_UPDATE_SUCCESS])
      r = HostClass.new.apt_get_update_with_retry("apt-get update", 5, 1, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end
  end

  describe "apt lists lock contention in install retries" do
    it "retries apt_with_lock_retry until the lists lock clears" do
      held = {exit_code: 100, stdout: "", stderr: APT_LISTS_LOCK_HELD_STDERR}
      stub = StubExec.new([held, DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_with_lock_retry("DEBIAN_FRONTEND=noninteractive apt-get -y install nginx", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(2)
    end
  end

  describe "default constants match Ansible's apt module" do
    it "DEFAULT_UPDATE_CACHE_RETRIES = 5" do
      Krikri::AptLockRetry::DEFAULT_UPDATE_CACHE_RETRIES.must_equal(5)
    end

    it "DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY = 12" do
      Krikri::AptLockRetry::DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY.must_equal(12)
    end
  end

  describe "#apt_corrupt_lists?" do
    it "returns true for the canonical corrupt-lists parse-error pattern" do
      HostClass.new.apt_corrupt_lists?(APT_CORRUPT_LISTS[:stderr]).must_equal(true)
    end

    it "returns false for a plain locate-miss on a valid (even if empty) cache" do
      # Confirmed live (0.9.737): ansible-playbook does NOT retry
      # here - `package_status()` fails straight to fail_json with "No
      # package matching '%s' is available", no implicit update at all.
      HostClass.new.apt_corrupt_lists?(APT_LOCATE_MISS[:stderr]).must_equal(false)
    end

    it "returns false for non-corruption failures (broken repo, lock held)" do
      HostClass.new.apt_corrupt_lists?(DPKG_BROKEN_REPO[:stderr]).must_equal(false)
      HostClass.new.apt_corrupt_lists?(DPKG_LOCK_HELD_STDERR).must_equal(false)
      HostClass.new.apt_corrupt_lists?("").must_equal(false)
    end
  end

  describe "#apt_install_with_implicit_cache_retry" do
    it "does not update the cache when the install succeeds" do
      stub = StubExec.new([DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(1)
    end

    it "does not retry on a non-corruption failure (broken repo)" do
      stub = StubExec.new([DPKG_BROKEN_REPO])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end

    it "does NOT retry on a plain locate-miss - matches Ansible's fail-fast on a valid cache" do
      # This is the exact scenario the original (0.9.736) gate got
      # wrong: it retried-and-succeeded here, while ansible-playbook
      # fails outright with "No package matching 'w3m' is available" -
      # confirmed live against both `package: {name: w3m, state: present}`
      # and the buluma.httpd role's `apache2` install, both on a
      # genuinely empty (not corrupt) /var/lib/apt/lists/.
      stub = StubExec.new([APT_LOCATE_MISS])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(1)
    end

    it "retries once behind an implicit 'apt-get update' on corrupt lists and succeeds" do
      # Confirmed live (0.9.737): corrupting a downloaded index file
      # (an unreadable .lz4 list) reproduces python-apt's SystemError
      # both directly and via `apt-get install`'s own stderr.
      stub = StubExec.new([APT_CORRUPT_LISTS, {exit_code: 0, stdout: "", stderr: ""}, DPKG_LOCK_SUCCESS])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(0)
      stub.exec_count.must_equal(3)
    end

    it "fails with the ORIGINAL error when the implicit update itself fails" do
      stub = StubExec.new([APT_CORRUPT_LISTS, DPKG_BROKEN_REPO])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      r[:stderr].must_equal(APT_CORRUPT_LISTS[:stderr])
      stub.exec_count.must_equal(2)
    end

    it "fails with the RETRY error when the refresh succeeded but the lists are still unreadable" do
      stub = StubExec.new([APT_CORRUPT_LISTS, {exit_code: 0, stdout: "", stderr: ""}, APT_CORRUPT_LISTS])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      r[:exit_code].must_equal(100)
      stub.exec_count.must_equal(3)
    end

    it "retries only ONCE - a second corrupt-lists failure is terminal" do
      stub = StubExec.new([APT_CORRUPT_LISTS, {exit_code: 0, stdout: "", stderr: ""}, APT_CORRUPT_LISTS, APT_CORRUPT_LISTS])
      r = HostClass.new.apt_install_with_implicit_cache_retry("apt-get -y install w3m", 30, ->(c : String) { stub.call(c) })
      stub.exec_count.must_equal(3)
      r[:exit_code].must_equal(100)
    end
  end

  # Regression spec for robertdebock.update_package_cache's 0.9.825
  # regression: `package: {update_cache: true}` hardcoded `changed: true`
  # for apt unconditionally instead of sharing apt.cr's own python3-apt-
  # aware, mtime-diff-aware logic - see apt.cr's own long comment (round
  # 30001) for the full real-Ansible semantics this mirrors.
  describe "#apt_cache_refresh_changed?" do
    it "is always false when python3-apt is absent, regardless of mtime movement" do
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: ""}])
      HostClass.new.apt_cache_refresh_changed?(100, 200, ->(c : String) { stub.call(c) }).must_equal(false)
    end

    it "is false when python3-apt is present but the mtime did not move (an all-Hit run)" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      HostClass.new.apt_cache_refresh_changed?(100, 100, ->(c : String) { stub.call(c) }).must_equal(false)
    end

    it "is true when python3-apt is present and the mtime moved" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      HostClass.new.apt_cache_refresh_changed?(100, 200, ->(c : String) { stub.call(c) }).must_equal(true)
    end
  end

  describe "#apt_python_apt_present?" do
    it "is true when either python3 or python2 can import apt" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      HostClass.new.apt_python_apt_present?(->(c : String) { stub.call(c) }).must_equal(true)
    end

    it "is false when neither interpreter can import apt" do
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: ""}])
      HostClass.new.apt_python_apt_present?(->(c : String) { stub.call(c) }).must_equal(false)
    end

    # apt.py's module-level `import apt` runs under the interpreter the
    # MODULE runs under first, and only when that fails does it probe
    # /usr/bin/python3 and /usr/bin/python - a target whose bindings are
    # visible only from the discovered/pinned interpreter still counts as
    # present (found via ajgarlag.logstash's check phase, round 29908288:
    # ansible resolved its cache under the discovered interpreter while
    # this probe only looked at the two literals and answered absent,
    # failing the task with the check-mode python3-apt refusal). The two
    # literals are real's respawn ladder, probed one candidate at a time so
    # each one's own traceback can be reported (issue #2200).
    it "probes the module's own interpreter, then real's respawn ladder" do
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: ""}])
      probed = [] of String
      recorder = ->(c : String) {
        probed << c
        stub.call(c)
      }
      vars = {"discovered_interpreter_python" => JSON::Any.new("/usr/bin/python3.10")}
      HostClass.new.apt_python_apt_present?(recorder, vars).must_equal(false)
      probed.size.must_equal(3)
      probed[0].must_equal("/usr/bin/python3.10 -c 'import apt' 2>&1")
      probed[1].must_equal("test -x /usr/bin/python3 && /usr/bin/python3 -c 'import apt, ansible.module_utils.basic'")
      probed[2].must_equal("test -x /usr/bin/python && /usr/bin/python -c 'import apt, ansible.module_utils.basic'")
    end

    it "prefers a pinned ansible_python_interpreter over the discovery fallback" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      probed = [] of String
      recorder = ->(c : String) {
        probed << c
        stub.call(c)
      }
      vars = {"ansible_python_interpreter" => JSON::Any.new("/opt/venv/bin/python")}
      HostClass.new.apt_python_apt_present?(recorder, vars).must_equal(true)
      probed.first.starts_with?("/opt/venv/bin/python -c 'import apt'").must_equal(true)
    end
  end

  # Issue #2163 (claranet.apt, round29935706): python-apt parses
  # /etc/apt/apt.conf and every apt.conf.d part while IMPORTING, so a
  # malformed part makes the module-level `import apt` raise apt_pkg.Error -
  # a SystemError subclass that apt.py's own `except ImportError` does not
  # catch, so real's module dies before AnsibleModule exists and the task
  # reports only that exception's text. The probe must not read that as
  # "python3-apt is missing" (which sent this engine down the auto-install
  # path and reported apt-get update's cmd/rc/stderr shape instead).
  describe "#apt_python_apt_import" do
    it "reports present, with no crash, when an interpreter imports apt" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) })
      result[:present].must_equal(true)
      result[:crash].must_be_nil
    end

    it "reports absent, with no crash, for a missing-bindings traceback" do
      stub = StubExec.new([{exit_code: 1, stdout: "Traceback (most recent call last):\n" \
                                                  "  File \"<string>\", line 1, in <module>\n" \
                                                  "ModuleNotFoundError: No module named 'apt'\n" \
                                                  "open /usr/bin/python: no such file or directory\n", stderr: ""}])
      result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) })
      result[:present].must_equal(false)
      result[:crash].must_be_nil
    end

    it "carries the exception text when apt's own configuration kills the import" do
      stderr = "Traceback (most recent call last):\n" \
               "  File \"<string>\", line 1, in <module>\n" \
               "  File \"/usr/lib/python3/dist-packages/apt/__init__.py\", line 37, in <module>\n" \
               "    apt_pkg.init_config()\n" \
               "apt_pkg.Error: E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value\n"
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: stderr}])
      result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) })
      result[:present].must_equal(false)
      # apt's own "E:" spelling, which is what real reports (not the CLI's
      # "E: Syntax error ...") and what the plugin's msg quotes.
      result[:crash].must_equal("E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value")
    end

    it "does not let a later interpreter's missing-bindings line mask the crash" do
      stderr = "apt_pkg.Error: E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value\n" \
               "ModuleNotFoundError: No module named 'apt'\n"
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: stderr}])
      result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) })
      result[:crash].must_equal("E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value")
    end

    # Issue #2395 (ecgalaxy.php, round round29942275): the source list holds
    # one repo's Signed-By as an INLINE armored key, so apt's conflict
    # diagnostic quotes the key block - python prints the exception text's
    # remaining lines raw, and real reports all of them in the task's msg.
    # Taking only the summary line dropped everything from the key's first
    # line on, which is what krikri's fatal: line and [ERROR] block showed.
    it "keeps every line of an exception whose text spans lines" do
      key = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n" \
            "\n" \
            "mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH\n" \
            "-----END PGP PUBLIC KEY BLOCK-----"
      text = "E:Conflicting values set for option Signed-By regarding source " \
             "https://ppa.launchpadcontent.net/ondrej/php/ubuntu/ noble: #{key} != " \
             "/etc/apt/keyrings/a.gpg, E:The list of sources could not be read."
      stderr = "Traceback (most recent call last):\n" \
               "  File \"<string>\", line 1, in <module>\n" \
               "    import apt; apt.Cache()\n" \
               "apt_pkg.Error: #{text}\n"
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: stderr}])
      result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) })
      result[:present].must_equal(false)
      result[:crash].must_equal(text)
      result[:crash].not_nil!.lines.size.must_equal(4)
    end
  end

  describe "#apt_cache_mtime" do
    it "parses the probe command's stdout as an integer" do
      stub = StubExec.new([{exit_code: 0, stdout: "1735689600\n", stderr: ""}])
      HostClass.new.apt_cache_mtime(->(c : String) { stub.call(c) }).must_equal(1735689600)
    end
  end

  # Regression spec for the geerlingguy.kubernetes changed-count gap
  # (rounds 65166/65311, fixed 0.9.835): Ansible's apt module
  # auto-installs python3-apt at module start and respawns, so its host
  # moves to the mtime-diff changed-reporting path after the first apt
  # task; this engine previously never installed the bindings, so it
  # stayed on the "absent → changed=false" path forever and a later
  # `apt: {update_cache: true}` task reported ok where Ansible
  # reported changed.
  describe "#apt_auto_install_python_apt" do
    it "is a no-op when the bindings are already importable" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      HostClass.new.apt_auto_install_python_apt(false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(1)
    end

    it "runs the prefetch then the install when the bindings are missing" do
      commands = [] of String
      responses = [
        {exit_code: 1, stdout: "", stderr: "No module named 'apt'"},
        # /usr/bin/python3 and /usr/bin/python: real's respawn ladder, which
        # finds neither able to import the bindings.
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 0, stdout: "Hit:1 http://archive.ubuntu.com jammy InRelease\n", stderr: ""},
        {exit_code: 0, stdout: "Setting up python3-apt ...\n", stderr: ""},
      ]
      result = HostClass.new.apt_auto_install_python_apt(false, ->(c : String) {
        commands << c
        responses.shift
      })
      result.must_be_nil
      commands.size.must_equal(5)
      commands[3].must_equal("apt-get update")
      commands[4].must_include("python3-apt")
    end

    it "skips the prefetch when the task explicitly passed update_cache: false" do
      commands = [] of String
      responses = [
        {exit_code: 1, stdout: "", stderr: "No module named 'apt'"},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 0, stdout: "Setting up python3-apt ...\n", stderr: ""},
      ]
      result = HostClass.new.apt_auto_install_python_apt(true, ->(c : String) {
        commands << c
        responses.shift
      })
      result.must_be_nil
      commands.size.must_equal(4)
      commands[3].must_include("python3-apt")
    end

    it "returns the failed prefetch result (check_rc=True hard failure)" do
      stub = StubExec.new([
        {exit_code: 1, stdout: "", stderr: "No module named 'apt'"},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 100, stdout: "", stderr: "E: Some index files failed to download.\n"},
      ])
      result = HostClass.new.apt_auto_install_python_apt(false, ->(c : String) { stub.call(c) })
      result.wont_be_nil
      result.not_nil![:result][:exit_code].must_equal(100)
      result.not_nil![:result][:stderr].must_include("failed to download")
      # The reported cmd is apt.py's own resolved absolute path, not the
      # bare name this engine executes through PATH.
      result.not_nil![:cmd].must_equal("/usr/bin/apt-get update")
    end

    it "returns the failed install result" do
      commands = [] of String
      stub = StubExec.new([
        {exit_code: 1, stdout: "", stderr: "No module named 'apt'"},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 0, stdout: "", stderr: ""},
        {exit_code: 100, stdout: "", stderr: "E: Unable to locate package python3-apt\n"},
      ])
      result = HostClass.new.apt_auto_install_python_apt(false, ->(c : String) {
        commands << c
        stub.call(c)
      })
      result.wont_be_nil
      result.not_nil![:result][:stderr].must_include("Unable to locate package python3-apt")
      # apt.py's auto-install argv: `[APT_GET_CMD, 'install', apt_pkg_name,
      # '-y', '-q', dpkg_options]`, where dpkg_options is ONE element and
      # run_command reports it shlex-quoted as one word. The reported cmd
      # spells APT_GET_CMD as resolved (/usr/bin/apt-get) while the executed
      # command keeps the bare name on PATH, so a spec can shim it.
      dpkg_bundle = "'-o \"Dpkg::Options::=--force-confdef\" -o " \
                    "\"Dpkg::Options::=--force-confold\" -o DPkg::Lock::Timeout=60'"
      result.not_nil![:cmd].must_equal("/usr/bin/apt-get install python3-apt -y -q #{dpkg_bundle}")
      commands.last.must_equal("apt-get install python3-apt -y -q #{dpkg_bundle}")
    end

    it "appends apt.py's Install-Recommends pair only when the task set it" do
      default_cmd = "/usr/bin/apt-get install python3-apt -y -q " \
                    "'-o \"Dpkg::Options::=--force-confdef\" -o " \
                    "\"Dpkg::Options::=--force-confold\" -o DPkg::Lock::Timeout=60'"

      HostClass.new.apt_auto_install_install_cmd.must_equal(default_cmd)
      HostClass.new.apt_auto_install_install_cmd(install_recommends: false)
        .must_equal("#{default_cmd} -o APT::Install-Recommends=no")
      HostClass.new.apt_auto_install_install_cmd(install_recommends: true)
        .must_equal("#{default_cmd} -o APT::Install-Recommends=yes")
    end

    it "spells the task's own dpkg_options and lock_timeout like apt.py" do
      stub = StubExec.new([
        {exit_code: 1, stdout: "", stderr: "No module named 'apt'"},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 1, stdout: "", stderr: ""},
        {exit_code: 0, stdout: "", stderr: ""},
        {exit_code: 100, stdout: "", stderr: "E: Unable to locate package python3-apt\n"},
      ])
      result = HostClass.new.apt_auto_install_python_apt(false, ->(c : String) { stub.call(c) },
        dpkg_options: "force-confold", lock_timeout: 30)
      result.not_nil![:cmd].must_equal("/usr/bin/apt-get install python3-apt -y -q " \
                                       "'-o \"Dpkg::Options::=--force-confold\" -o DPkg::Lock::Timeout=30'")
    end
  end

  # The auto-install above is a real, persistent host mutation, so it
  # must never run under --check. apt.cr gates its own call with
  # `unless @check_mode` and refuses the task outright when the
  # bindings are absent; package.cr's cache-refresh-only path
  # (`package: {update_cache: true}`, which Ansible delegates to
  # the apt module) shipped without any gate at all for one commit -
  # a dry run would have installed python3-apt for real.
  describe "#apt_check_mode_python_apt_refusal" do
    it "returns nil outside check mode without probing anything" do
      stub = StubExec.new([{exit_code: 1, stdout: "", stderr: "No module named 'apt'"}])
      HostClass.new.apt_check_mode_python_apt_refusal(false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(0)
    end

    it "returns nil in check mode when the bindings are already present" do
      stub = StubExec.new([{exit_code: 0, stdout: "", stderr: ""}])
      HostClass.new.apt_check_mode_python_apt_refusal(true, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(1)
    end

    it "returns Ansible's own refusal message in check mode when the bindings are missing, without installing anything" do
      commands = [] of String
      msg = HostClass.new.apt_check_mode_python_apt_refusal(true, ->(c : String) {
        commands << c
        {exit_code: 1, stdout: "", stderr: ""}
      })
      msg.must_equal(Krikri::AptLockRetry::CHECK_MODE_NO_PYTHON_APT_MSG)
      msg.not_nil!.must_include("python3-apt must be installed to use check mode")
      commands.none?(&.includes?("apt-get")).must_equal(true)
    end

    # coopdevs.zulip_role (#468): `package: {name: certbot}` with
    # check_mode: true and no update_cache at all. Real apt.py fails at
    # module start for any task in check mode, so the refusal takes
    # nothing but the check-mode flag and the python3-apt probe.
    it "refuses a plain name install in check mode, with no cache flag involved" do
      probes = [] of String
      msg = HostClass.new.apt_check_mode_python_apt_refusal(true, ->(c : String) {
        probes << c
        {exit_code: 1, stdout: "", stderr: ""}
      })
      msg.must_equal(Krikri::AptLockRetry::CHECK_MODE_NO_PYTHON_APT_MSG)
      # the module's own interpreter, then real's two-candidate respawn
      # ladder - nothing else
      probes.size.must_equal(3)
      probes.first.must_include("import apt")
      probes.none?(&.includes?("apt-get")).must_equal(true)
    end
  end

  # Regression spec for the apt-404-on-krikri-host-only pattern (rounds
  # 72311/72313/72363 - lfit.lf-dev-libs, lfit.mono-install,
  # markosamuli.pyenv). Ansible's `package:` action plugin
  # delegates to the apt module, whose main() refreshes the cache
  # BEFORE install() whenever update_cache: is set - all three roles
  # pass `update_cache: true` in the same task as the install. This
  # engine's package: module used to install straight off the host
  # image's stale package index (it only honored update_cache: on the
  # name-less cache-refresh-only path), so apt resolved names to
  # long-superseded versions (linux-libc-dev 5.15.0-33.34,
  # libdpkg-perl 1.21.1ubuntu2.1 - all 2022-era) and 404'd fetching
  # their .debs from the live mirror, which only carries current
  # versions. Ansible on a simultaneously-provisioned host ran
  # the refresh first, resolved current versions, and succeeded.
  describe "#apt_update_cache_before_operation" do
    it "returns nil in check mode without running anything" do
      stub = StubExec.new([APT_UPDATE_SUCCESS])
      HostClass.new.apt_update_cache_before_operation(true, 0, 5, 12, true, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(0)
    end

    it "returns nil without running anything when update_cache is false and no cache_valid_time is given" do
      stub = StubExec.new([APT_UPDATE_SUCCESS])
      HostClass.new.apt_update_cache_before_operation(false, 0, 5, 12, false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(0)
    end

    it "runs apt-get update when update_cache is true (default cache_valid_time: 0 = always stale)" do
      stub = StubExec.new([APT_UPDATE_SUCCESS])
      HostClass.new.apt_update_cache_before_operation(true, 0, 5, 12, false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(1)
    end

    it "returns the failed update result so the caller fails the task before any install" do
      stub = StubExec.new([DPKG_BROKEN_REPO])
      result = HostClass.new.apt_update_cache_before_operation(true, 0, 5, 12, false, ->(c : String) { stub.call(c) })
      result.wont_be_nil
      result.not_nil![:exit_code].must_equal(100)
      result.not_nil![:stderr].must_include("does not have a Release file")
    end

    it "skips the refresh when a positive cache_valid_time window is still fresh" do
      now = Time.utc.to_unix
      stub = StubExec.new([{exit_code: 0, stdout: now.to_s, stderr: ""}])
      HostClass.new.apt_update_cache_before_operation(false, 3600, 5, 12, false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(1) # only the mtime probe, no apt-get update
    end

    it "refreshes when a positive cache_valid_time window has gone stale" do
      stale = Time.utc.to_unix - 7200
      stub = StubExec.new([
        {exit_code: 0, stdout: stale.to_s, stderr: ""},
        APT_UPDATE_SUCCESS,
      ])
      HostClass.new.apt_update_cache_before_operation(false, 3600, 5, 12, false, ->(c : String) { stub.call(c) }).must_be_nil
      stub.exec_count.must_equal(2)
    end
  end
end

# AptProbeStub answers the probe sequence in order, recording every command;
# once the queue is drained it answers like real's ladder does for a
# candidate path that does not exist at all (`test -x` fails, no output).
class AptProbeStub
  getter commands = [] of String
  @queue : Array(NamedTuple(exit_code: Int32, stdout: String, stderr: String))

  def initialize(@queue)
  end

  def call(cmd : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    @commands << cmd
    @queue.shift? || {exit_code: 1, stdout: "", stderr: ""}
  end
end

# Byte-for-byte what a target whose python cannot import the bindings prints:
# the probe's argv is visible from python 3.13 on (the offending source line),
# which is why krikri runs real's probe script verbatim.
private APT_PROBE_TRACEBACK = "Traceback (most recent call last):\n" \
                              "  File \"<string>\", line 1, in <module>\n" \
                              "    import apt, ansible.module_utils.basic\n" \
                              "ModuleNotFoundError: No module named 'apt'\n"

private APT_PROBE_MODULE_FAILED = {exit_code: 1, stdout: "", stderr: APT_PROBE_TRACEBACK}

private APT_PROBE_VARS = {"ansible_python_interpreter" => JSON::Any.new("/usr/bin/module-python")}

# Issue #2200 (pacifica.ansible_pacifica, split off #2196's verification):
# apt.py's !HAVE_PYTHON_APT branch runs
# respawn.probe_interpreters_for_module(['/usr/bin/python3',
# '/usr/bin/python'], 'apt'), which does not capture its subprocess's stderr
# - so every failing candidate leaves a python traceback on the MODULE's own
# stderr. async_wrapper copies a module's stderr into the job file
# (`if stderr: result['stderr'] = stderr`) while a sync run discards it, so
# real's async apt result carries the traceback and krikri's was "" (the
# round's only remaining difference, and the same async-wrapper channel
# issue #2122 opened for dnf's probe).
describe "apt python3-apt respawn-probe stderr (issue #2200)" do
  it "writes every failing candidate's traceback to the module's stderr" do
    stub = AptProbeStub.new([APT_PROBE_MODULE_FAILED, APT_PROBE_MODULE_FAILED])
    captured = IO::Memory.new

    result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)

    result[:present].must_equal(false)
    # /usr/bin/python3 fails and prints; /usr/bin/python is not there at all
    # and prints nothing.
    captured.to_s.must_equal(APT_PROBE_TRACEBACK)
    stub.commands[1].must_equal(
      "test -x /usr/bin/python3 && /usr/bin/python3 -c 'import apt, ansible.module_utils.basic'")
    stub.commands[2].must_equal(
      "test -x /usr/bin/python && /usr/bin/python -c 'import apt, ansible.module_utils.basic'")
  end

  it "stops printing at the first candidate that can see the bindings" do
    stub = AptProbeStub.new([APT_PROBE_MODULE_FAILED, {exit_code: 0, stdout: "", stderr: ""}])
    captured = IO::Memory.new

    result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)

    result[:present].must_equal(true)
    captured.to_s.must_equal("")
    stub.commands.size.must_equal(2)
  end

  # real's probe imports ansible.module_utils.basic from its own ansiballz
  # payload through PYTHONPATH; krikri has no payload, so a candidate that
  # gets past `apt` and only misses that name did import the bindings.
  it "reads a failure on the payload module alone as bindings present, printing nothing" do
    stub = AptProbeStub.new([
      APT_PROBE_MODULE_FAILED,
      {exit_code: 1, stdout: "", stderr: "ModuleNotFoundError: No module named 'ansible'\n"},
    ])
    captured = IO::Memory.new

    result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)

    result[:present].must_equal(true)
    captured.to_s.must_equal("")
  end

  # Real runs the ladder once per module invocation; krikri's plugins ask the
  # probe more than once per task (apt.cr's module-start read plus its
  # cache-present? re-read, package.cr's check-mode refusal plus its
  # auto-install).
  it "prints it once even when the same task asks again" do
    stub = AptProbeStub.new([APT_PROBE_MODULE_FAILED, APT_PROBE_MODULE_FAILED])
    captured = IO::Memory.new
    plugin = HostClass.new

    plugin.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)
    plugin.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)

    captured.to_s.must_equal(APT_PROBE_TRACEBACK)
  end

  it "never reaches the ladder when the module's own interpreter has the bindings" do
    stub = AptProbeStub.new([{exit_code: 0, stdout: "", stderr: ""}])
    captured = IO::Memory.new

    result = HostClass.new.apt_python_apt_import(->(c : String) { stub.call(c) }, APT_PROBE_VARS, stderr: captured)

    result[:present].must_equal(true)
    captured.to_s.must_equal("")
    stub.commands.size.must_equal(1)
  end
end

# Byte-for-byte what `python3 -c 'import apt; apt.Cache()'` prints on a host
# whose source list apt refuses: python-apt raises apt_pkg.Error (a
# SystemError) from Cache()'s construction, and get_cache()'s handler answers
# it with fail_json(msg=to_native(e)) - the exception's own text.
private APT_CACHE_SOURCE_LIST_CONFLICT = "Traceback (most recent call last):\n" \
                                         "  File \"<string>\", line 1, in <module>\n" \
                                         "    import apt; apt.Cache()\n" \
                                         "  File \"/usr/lib/python3/dist-packages/apt/cache.py\", line 152, in __init__\n" \
                                         "    self._cache = apt_pkg.Cache(progress)\n" \
                                         "apt_pkg.Error: E:Conflicting values set for option Signed-By regarding source http://prerelease.keybase.io/deb/ stable: /usr/share/keyrings/keybase.asc != , E:The list of sources could not be read.\n"

# The corrupt-index SystemError get_cache() answers differently: the text
# names /var/lib/apt/lists/, so it runs `apt-get update -q` (twice at most)
# and re-opens the cache instead of failing the task.
private APT_CACHE_CORRUPT_LISTS_TRACEBACK = "Traceback (most recent call last):\n" \
                                            "apt_pkg.Error: E:Unable to write /var/lib/apt/lists/lock - open (13: Permission denied), E:The package lists or status file could not be parsed or opened.\n"

# Issue #2365 (darkwizard242.keybase, round29941459, check phase): apt.py's
# get_cache() builds the python-apt cache at the top of its `while True:`
# loop, and Cache()'s construction is what parses apt's source list - so a
# list apt refuses ("The list of sources could not be read.") fails the task
# with the exception's own text, BEFORE the check-mode cache pass (which only
# claims "Would update apt cache") and before any install shell. The round's
# check run re-ran the role against the list its own warm run had broken (two
# entries for keybase's repo, conflicting Signed-By values); real failed
# there while this engine reported ok.
describe "apt cache open (get_cache) crash (issue #2365)" do
  it "reports the exception text when the module interpreter's cache open raises" do
    stub = AptProbeStub.new([{exit_code: 1, stdout: APT_CACHE_SOURCE_LIST_CONFLICT, stderr: ""}])

    detail = HostClass.new.apt_cache_open_crash(->(c : String) { stub.call(c) }, APT_PROBE_VARS)

    detail.must_equal("E:Conflicting values set for option Signed-By regarding source " \
                      "http://prerelease.keybase.io/deb/ stable: /usr/share/keyrings/keybase.asc != , " \
                      "E:The list of sources could not be read.")
    # one probe, under the interpreter the module itself would run in
    stub.commands.must_equal(["/usr/bin/module-python -c 'import apt; apt.Cache()' 2>&1"])
  end

  it "reports nothing when the cache opens, running only that one probe" do
    stub = AptProbeStub.new([{exit_code: 0, stdout: "", stderr: ""}])

    HostClass.new.apt_cache_open_crash(->(c : String) { stub.call(c) }, APT_PROBE_VARS).must_be_nil
    stub.commands.size.must_equal(1)
  end

  it "reports nothing for the corrupt-lists SystemError get_cache repairs and retries" do
    stub = AptProbeStub.new([{exit_code: 1, stdout: APT_CACHE_CORRUPT_LISTS_TRACEBACK, stderr: ""}])

    HostClass.new.apt_cache_open_crash(->(c : String) { stub.call(c) }, APT_PROBE_VARS).must_be_nil
    # and it stops there rather than asking the next interpreter
    stub.commands.size.must_equal(1)
  end

  # A respawned module opens its cache under the interpreter real's ladder
  # found, which is not the discovered one when that one cannot see the
  # bindings at all.
  it "falls back to real's respawn ladder when the module interpreter cannot import apt" do
    stub = AptProbeStub.new([
      APT_PROBE_MODULE_FAILED,
      {exit_code: 1, stdout: APT_CACHE_SOURCE_LIST_CONFLICT, stderr: ""},
    ])

    detail = HostClass.new.apt_cache_open_crash(->(c : String) { stub.call(c) }, APT_PROBE_VARS)

    detail.not_nil!.must_include("The list of sources could not be read.")
    stub.commands[1].must_equal("/usr/bin/python3 -c 'import apt; apt.Cache()' 2>&1")
  end

  it "reports nothing when no interpreter can see the bindings at all" do
    stub = AptProbeStub.new([APT_PROBE_MODULE_FAILED])

    HostClass.new.apt_cache_open_crash(->(c : String) { stub.call(c) }, APT_PROBE_VARS).must_be_nil
    stub.commands.size.must_equal(3)
  end
end

# Issue #2395 (ecgalaxy.php, round round29942275, warm run): the same
# unreadable source list reported two DIFFERENT texts depending on which
# reader produced it. apt-get's CLI renders python-apt's exception with every
# continuation line indented by three spaces, which drops a blank line inside
# the text and re-flows where its lines break - the role's repo quotes an
# armored Signed-By key, so the CLI's rendering lost the blank line after the
# BEGIN header and split its trailing ` != <other>, E:...` in two. Real's msg
# is python-apt's own exception text, so the cache-open probe's answer must
# win over anything scraped off the CLI.
private APT_CACHE_SIGNED_BY_KEY_CONFLICT = "Traceback (most recent call last):\n" \
                                           "  File \"<string>\", line 1, in <module>\n" \
                                           "    import apt; apt.Cache()\n" \
                                           "apt_pkg.Error: E:Conflicting values set for option Signed-By regarding source https://ppa.launchpadcontent.net/ondrej/php/ubuntu/ noble: -----BEGIN PGP PUBLIC KEY BLOCK-----\n" \
                                           "\n" \
                                           "mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH\n" \
                                           "-----END PGP PUBLIC KEY BLOCK-----\n" \
                                           " != , E:The list of sources could not be read.\n"

# The same failure as `apt-get update` prints it, and the shape this engine
# reported from it (the ecgalaxy.php warm run's krikri side): apt's CLI
# indenting drops the blank line that the key block opens with.
private APT_CLI_SIGNED_BY_KEY_CONFLICT = "E:Conflicting values set for option Signed-By regarding source https://ppa.launchpadcontent.net/ondrej/php/ubuntu/ noble: -----BEGIN PGP PUBLIC KEY BLOCK-----\n" \
                                         "   mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH\n" \
                                         "   -----END PGP PUBLIC KEY BLOCK-----\n" \
                                         "    != \n" \
                                         "E: The list of sources could not be read.\n"

describe "apt unreadable source list reason (issue #2395)" do
  it "prefers python-apt's own exception text over the CLI's rendering of it" do
    stub = AptProbeStub.new([{exit_code: 1, stdout: APT_CACHE_SIGNED_BY_KEY_CONFLICT, stderr: ""}])
    cli_reason = HostClass.new.apt_fetch_failure_reason({exit_code: 100, stdout: "",
                                                         stderr: APT_CLI_SIGNED_BY_KEY_CONFLICT})

    reason = HostClass.new.apt_unreadable_sources_reason(cli_reason, ->(c : String) { stub.call(c) },
      APT_PROBE_VARS)

    reason.must_equal("E:Conflicting values set for option Signed-By regarding source " \
                      "https://ppa.launchpadcontent.net/ondrej/php/ubuntu/ noble: " \
                      "-----BEGIN PGP PUBLIC KEY BLOCK-----\n" \
                      "\n" \
                      "mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH\n" \
                      "-----END PGP PUBLIC KEY BLOCK-----\n" \
                      " != , E:The list of sources could not be read.")
    # What the CLI scrape alone produces - the round's krikri side.
    cli_reason.must_equal("E:Conflicting values set for option Signed-By regarding source " \
                          "https://ppa.launchpadcontent.net/ondrej/php/ubuntu/ noble: " \
                          "-----BEGIN PGP PUBLIC KEY BLOCK-----\n" \
                          "mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH\n" \
                          "-----END PGP PUBLIC KEY BLOCK-----\n" \
                          " != \n, E:The list of sources could not be read.")
  end

  it "falls back to the CLI reason when no interpreter can open a cache" do
    stub = AptProbeStub.new([APT_PROBE_MODULE_FAILED])

    HostClass.new.apt_unreadable_sources_reason("E:The list of sources could not be read.",
      ->(c : String) { stub.call(c) }, APT_PROBE_VARS)
      .must_equal("E:The list of sources could not be read.")
  end
end
