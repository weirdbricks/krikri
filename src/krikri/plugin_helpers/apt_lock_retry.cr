require "./apt_repository_cache_retry"
require "./python_lib_gate"
require "../shell"

module Krikri
  # Helpers for the `apt` plugin's dpkg-lock-contention retry behavior.
  # Ansible waits out a lock held by another process for `lock_timeout`
  # (default 60) instead of failing fast; these helpers mirror that,
  # with the same parameter names so playbooks work on either engine.
  #
  # These helpers are mixed into AptPlugin via the `extend`/`include`
  # mechanism below so AptPlugin can call them as private methods
  # (`apt_with_lock_retry`, `apt_get_update_with_retry`,
  # `apt_lock_held?`) without exposing them publicly, while still
  # letting the regression spec require this file directly without
  # firing apt.cr's entry point. The spec exercises the retry logic
  # through this module by stubbing `remote_exec` on a test subclass
  # of AptPlugin.
  module AptLockRetry
    # Defaults for `apt-get update` - match Ansible's `apt` module
    # defaults exactly.
    DEFAULT_UPDATE_CACHE_RETRIES         =  5
    DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY = 12

    # Detects the dpkg/apt lock-contention stderr patterns `apt-get`
    # itself emits (the same class Ansible's python-apt wait checks on
    # `OSError` from apt's `cache_lock`/`system_lock`). Any other
    # stderr is not contention and fails fast, so bogus lock messages
    # don't trigger a retry.
    def apt_lock_held?(stderr : String) : Bool
      apt_dpkg_lock_held?(stderr) || apt_lists_lock_held?(stderr)
    end

    # dpkg lock contention, in the wordings apt-get prints for it: the
    # holder line ("Could not get lock /var/lib/dpkg/lock-frontend. It is
    # held by process N"), the root-only "is another process using it?"
    # hint, and the EAGAIN form on the bare lock ("Unable to lock
    # /var/lib/dpkg/lock - open (11: Resource temporarily unavailable)").
    # A lock file the user cannot open is not contention: apt prints
    # "Could not open lock file /var/lib/dpkg/lock-frontend - open (13:
    # Permission denied)" then "Unable to acquire the dpkg frontend lock
    # (...), are you root?", which matches none of these and fails at once.
    # Ansible's apt module does not wait on that either: install/remove run
    # `apt-get` once with `-o DPkg::Lock::Timeout=<lock_timeout>`, and apt
    # only honours that timeout for contention (issue #3512).
    private def apt_dpkg_lock_held?(stderr : String) : Bool
      stderr.includes?("Could not get lock /var/lib/dpkg/lock") ||
        stderr.includes?("is another process using it?") ||
        (stderr.includes?("/var/lib/dpkg/lock") && stderr.includes?("Resource temporarily unavailable"))
    end

    # `apt-get update` takes the lists lock before fetching, so a collision
    # with another apt process prints the lists-lock wording instead of the
    # dpkg one. python-apt raises LockFailedException for it and apt.py's
    # outer loop retries until lock_timeout (issue #3166). Matching "Could
    # not get lock" keeps the permission-denied diagnostic ("Could not open
    # lock file ...") out, since that names the same path but is not
    # contention and must fail fast.
    private def apt_lists_lock_held?(stderr : String) : Bool
      stderr.includes?("Could not get lock") &&
        stderr.includes?("/var/lib/apt/lists/lock")
    end

    # Matches Ansible's `apt` module's `lock_timeout` retry behavior
    # on install/remove/upgrade operations: retry only while stderr
    # indicates lock contention, sleeping at most
    # `LOCK_POLL_INTERVAL` seconds between attempts, and return the
    # last lock error once the budget is spent. Other failures
    # (broken repo, missing package, signature mismatch) fail fast.
    def apt_with_lock_retry(cmd : String, lock_timeout : Int32,
                            exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                            sleeper : Proc(Time::Span, Nil)? = nil)
      apt_lock_wait_retry(cmd, lock_timeout, exec_remote, sleeper, LOCK_POLL_INTERVAL)
    end

    # apt.py's outer-loop lock wait for cache.update(): LockFailedException
    # is caught by the `while True` loop, which retries until
    # start + lock_timeout, then fails with "Failed to lock apt for
    # exclusive operation". apt-get update itself does not honor a lock
    # timeout for the lists lock, so retry here until the budget is spent.
    def apt_get_update_with_lock_timeout(cmd : String, lock_timeout : Int32,
                                         exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                         sleeper : Proc(Time::Span, Nil)? = nil)
      apt_lock_wait_retry(cmd, lock_timeout, exec_remote, sleeper, UPDATE_LOCK_POLL_INTERVAL)
    end

    # Inter-attempt poll intervals for the two waits above: 3s bounds
    # controller-fiber blocking on installs, 1s matches the lists-lock
    # wait's tighter loop.
    LOCK_POLL_INTERVAL        = 3.0
    UPDATE_LOCK_POLL_INTERVAL = 1.0

    private def apt_lock_wait_retry(cmd : String, lock_timeout : Int32,
                                    exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                    sleeper : Proc(Time::Span, Nil)?,
                                    poll_interval : Float64)
      start = Time.instant
      loop do
        result = exec_remote.call(cmd)
        return result if result[:exit_code] == 0 || !apt_lock_held?(result[:stderr])
        elapsed = (Time.instant - start).total_seconds
        return result if elapsed >= lock_timeout
        sleep_for = Math.min(poll_interval, lock_timeout - elapsed)
        if sl = sleeper
          sl.call(sleep_for.seconds)
        else
          retry_sleep(sleep_for)
        end
      end
    end

    # python-apt's LockFailedException text for a lists-lock acquisition
    # failure: "Failed to lock directory /var/lib/apt/lists/: <apt_pkg.Error>".
    # apt_pkg.Error carries the CLI's "E: Could not get lock ..." line with
    # the space after "E:" stripped; from the second attempt in one process
    # it also carries apt's "W:Be aware that removing the lock file..."
    # prefix (verified against apt 2.8.4). lock_timeout > 0 always affords a
    # retry in-process (each attempt is immediate), so the warning is present
    # exactly then.
    def apt_lock_failed_detail(stderr : String, lock_timeout : Int32) : String
      error_line = stderr.each_line.map(&.strip).find { |line| line.starts_with?("E: Could not get lock /var/lib/apt/lists/lock") }
      apt_error = error_line ? error_line.sub(/\AE: /, "E:") : stderr.strip
      apt_error = "W:Be aware that removing the lock file is not a solution and may break your system., #{apt_error}" if lock_timeout > 0
      "Failed to lock directory /var/lib/apt/lists/: #{apt_error}"
    end

    # Matches Ansible's `apt` module's `update_cache_retries` +
    # `update_cache_retry_max_delay` on `apt-get update`. Exponential
    # backoff starting at 1s, doubled each attempt, capped at
    # `retry_max_delay`. Only retries on lock contention - other
    # apt-get update failures (broken repo, network) fail-fast,
    # matching Ansible's selective-retry behavior.
    def apt_get_update_with_retry(cmd : String, retries : Int32, retry_max_delay : Int32,
                                  exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)))
      delay = 1
      result = exec_remote.call(cmd)
      return result if result[:exit_code] == 0 || !apt_lock_held?(result[:stderr])

      retries.times do
        retry_sleep(delay)
        delay = Math.min(delay * 2, retry_max_delay)
        result = exec_remote.call(cmd)
        return result if result[:exit_code] == 0 || !apt_lock_held?(result[:stderr])
      end

      result
    end

    # The helpers' inter-attempt sleep, scaled by KRIKRI_TEST_SLEEP_SCALE
    # when the environment sets it (e.g. "0.01"). Test-only: the suite's
    # retry-exhaustion specs exercise the retry/booking logic, not the
    # wall-clock backoff, and without the scale they pay the real 1-3s
    # sleeps per attempt. Unset (production), this is an exact ::sleep.
    # A garbage scale is ignored (full sleep); a valid one is clamped
    # to [0, 1], so it must only ever be set around stub-command tests.
    private def retry_sleep(seconds : Float64) : Nil
      if scale = ENV["KRIKRI_TEST_SLEEP_SCALE"]?.try(&.to_f?)
        seconds *= scale.clamp(0.0, 1.0)
      end
      ::sleep(seconds.seconds)
    end

    # python-apt's Cache.update() - what real apt.py's update_cache pass
    # actually runs - raises a bare FetchFailedException() the moment ANY
    # acquire item failed, while the CLI `apt-get update` this plugin
    # shells out to treats that same partial failure as WARNING-level and
    # still exits 0 (verified on jammy's apt 2.4: a sources.list.d entry
    # pointing at an unresolvable host prints "W: Failed to fetch ..." /
    # "W: Some index files failed to download." and exits 0 - even when it
    # is the only configured source). Trusting the exit code alone made
    # `update_cache: true` against a bogus repo report success where
    # Ansible fails after its retries (round 1100002 kop_apt_fail
    # apt_fail_bogus_source). The CLI-observable equivalent of
    # python-apt's "res == failed" check is the failed-item markers apt
    # itself prints: an `Err:` line per failed item plus the W: summary.
    # python-apt raises ONLY on a failed item - the E:/Err: markers; a
    # warning-only line (a standalone "W: GPG error ... NO_PUBKEY ..."
    # with no failed item) exits 0 and python-apt raises nothing, so the
    # update succeeds just as real ansible reports it changed.
    def apt_fetch_failed?(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Bool
      combined = apt_combined_output(result)
      combined.includes?("Err:") ||
        combined.includes?("W: Failed to fetch") ||
        combined.includes?("W: Some index files failed to download") ||
        apt_fetch_signature_failure_text?(combined)
    end

    # apt's own "The list of sources could not be read." line, printed by
    # `pkgSourceList::ReadMainList` whenever the source list as a whole was
    # unreadable - a malformed entry, an unknown type, or two entries for
    # one repo whose Signed-By values conflict - a DIFFERENT failure class
    # from a fetch. python-apt reports it as an apt_pkg.Error (a
    # SystemError) raised by `apt.Cache()` CONSTRUCTION, i.e. before either
    # update_cache retry loop's first attempt, so neither loop's
    # `except FetchFailedException` bridge ever sees it. apt_repository.py's
    # enclosing handler is `except OSError` alone, so the module dies on
    # it: the task fails at once with "Task failed: Module failed:
    # <diagnostics>" and no retry warnings (issue #2364,
    # darkwizard242.keybase warm, where the keybase package's own
    # `signed-by=` line and the role's plain one coexist), while apt.py's
    # get_cache() turns the same exception into
    # `fail_json(msg=to_native(e))` - the bare diagnostics, again with no
    # retries (its SystemError branch only re-creates a corrupt
    # /var/lib/apt/lists index, which apt_corrupt_lists? owns).
    def apt_source_list_unreadable?(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Bool
      apt_combined_output(result).includes?("The list of sources could not be read")
    end

    # stdout and stderr joined on separate lines, so a marker split
    # across the boundary cannot read as one line.
    private def apt_combined_output(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : String
      "#{result[:stdout]}\n#{result[:stderr]}"
    end

    # stdout then stderr for the line-oriented import probes. They run with
    # `2>&1`, so stderr is normally empty and the text is stdout unchanged
    # (a blanket newline join would add a blank line that the probes' trailing
    # traceback detail picks up). A line break goes between the streams only
    # when stdout does not already end one, so a line cannot join across the
    # boundary.
    private def apt_joined_streams(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : String
      stdout = result[:stdout]
      stderr = result[:stderr]
      if stdout.empty? || stderr.empty? || stdout.ends_with?("\n")
        stdout + stderr
      else
        "#{stdout}\n#{stderr}"
      end
    end

    # The msg an unreadable source list reports. Real's text is python-apt's
    # own exception text (`apt.Cache()` construction, see
    # apt_source_list_unreadable?), so read it from there rather than
    # reconstructing it from apt-get's CLI output: the CLI renders that same
    # text with every continuation line indented by three spaces, which both
    # drops a blank line inside it and re-flows where its lines break. apt's
    # Signed-By conflict diagnostic quotes an armored key block, so its
    # blank line after the BEGIN header vanished and its trailing
    # ` != <other>, E:...` split in two (issue #2395's ecgalaxy.php warm
    # run). *cli_reason* is what the apt-get scrape produced, kept as the
    # fallback for a host whose interpreter cannot open a cache at all
    # (missing bindings), where the traceback carries no text to report.
    def apt_unreadable_sources_reason(cli_reason : String,
                                      exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                      vars : Hash(String, JSON::Any)? = nil) : String
      apt_cache_open_crash(exec_remote, vars) || cli_reason
    end

    # The SECOND FetchFailedException shape python-apt raises:
    # `raise FetchFailedException(e)` around the SystemError apt_pkg throws
    # for repository-level errors, which the CLI surfaces as a top-level
    # "E:" diagnostic line ("E: The repository ... is not signed.").
    # python-apt raises only on a failed item, and a top-level E: line is
    # exactly how a failed item prints, so the E: form is the whole
    # detection. Every warning-only shape exits 0 and must succeed, the
    # same changed outcome real ansible reports: a standalone "W: GPG
    # error ... NO_PUBKEY ..." line raises nothing, and the W: form of
    # the unsigned-repo message (apt's allow-insecure path, "W: The
    # repository ... is not signed.") likewise never marks the update
    # failed. Unlike the bare `raise FetchFailedException()` a plain
    # network fetch failure takes, this shape CARRIES the diagnostic
    # lines as its str() text, so the retry warnings and the final
    # failure message quote them (round 5210000, artem_shestakov.nginx:
    # real ansible-core 2.19.11 warned five times with the GPG/E: text
    # and failed with "Failed to update apt cache after 5 retries:
    # W:... , E:..." while krikri classified the case as a plain
    # nonzero-exit failure and failed fast).
    def apt_fetch_signature_failure?(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Bool
      apt_fetch_signature_failure_text?(apt_combined_output(result))
    end

    # The detector over already-joined output, so callers that hold the
    # combined text do not join the two streams again.
    private def apt_fetch_signature_failure_text?(combined : String) : Bool
      # A bare top-level "E: " diagnostic line is python-apt's
      # SystemError-wrapped shape - EXCEPT the lock-contention one
      # ("E: Could not get lock /var/lib/dpkg/lock-frontend ..."), which
      # apt_lock_held? already owns and which the caller's
      # (exit==0 || !lock_held) gate excludes anyway; classifying it as a
      # fetch failure would retry lock contention as if the repo were
      # broken.
      combined.split('\n').any? do |line|
        line.starts_with?("E:") && !line.includes?("lock")
      end
    end

    # The str() text of python-apt's SystemError-wrapped FetchFailedException:
    # the W:/E: diagnostics of that update attempt, with the space after the
    # letter marker stripped (python-apt reports "W:GPG error ...", the CLI
    # prints "W: GPG error ..." - verified live in a jammy container: attempt
    # 0's exception text was exactly the two CLI W:/E: lines so transformed),
    # each diagnostic's own continuation lines kept under it (see the
    # three-space note in the method), and all of them joined with ", ".
    # Empty for the bare-exception class (plain fetch failures), whose
    # warnings and final msg stay empty - the round-1100002-verified shape.
    #
    # Every REFUSED repo ("E: The repository ..." - apt's
    # MessageInsecureRepository pushes the refusal error followed by the
    # same two untrusted-repo notices, which python-apt reports as W:
    # entries) has its pair directly after its refusal line - but the
    # notices that end up at the very tail of the text are trimmed from
    # it, so a refusal that is the text's LAST line carries no pair at
    # all (probed live on noble and trixie: a single missing-Release repo
    # quotes just its E: line, while round 29903261's
    # marauderxtreme.local_system - a missing-Release repo whose text ends
    # on git-core's legacy-keyring warning - quotes "E:..., W:Updating...,
    # W:See..., W:keyring..." on all five attempts). The CLI stderr
    # carries the same W:/E: lines with NO untrusted-repo lines at all,
    # so re-insert the pair after every refusal line and drop it again
    # when it lands at the tail.
    #
    # Tolerated shapes carry no refusal line - a [trusted=yes] repo's
    # standalone "W: GPG error ..." warning, allow-insecure W: warnings,
    # plain index 404s - and gain no pair anywhere (issue #665's repo
    # family, live-verified: python-apt joins those lines directly, the
    # two GPG lines sitting adjacent). The clearsigned shape (issue
    # #712) prints an "E: The repository ... is not signed." line but
    # through a path that pushes no untrusted-repo notices at all (real
    # ansible quotes it bare on all five attempts), and
    # apt_fetch_reason_refused_repo? counts it as not-refused, so it
    # gains no pair either.
    def apt_fetch_failure_reason(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : String
      combined = apt_combined_output(result)
      return "" unless apt_fetch_signature_failure_text?(combined)
      entries = [] of String
      in_entry = false
      combined.split('\n').each do |line|
        if line.starts_with?("W:") || line.starts_with?("E:")
          entries << line.sub(/\A([WE]): /, "\\1:")
          in_entry = true
        elsif in_entry && line.starts_with?("   ")
          # apt's CLI prints one diagnostic as "<MARKER> <text>" and
          # indents each following text line by three spaces (the
          # marker's width, error.cc's display form), while python-apt's
          # exception text keeps that diagnostic's own text verbatim
          # under the marker - so a "File has unexpected size ..."
          # failure's "Hashes of expected file:" / " - Filesize:..." /
          # "Release file created at: ..." lines are part of the SAME
          # ", "-joined entry, not lines to drop (round 29933506,
          # dj-wasabi.telegraf: real ansible quoted them all five
          # times, krikri only the first line).
          entries[entries.size - 1] += "\n#{line[3..]}"
        else
          in_entry = false
        end
      end
      separated = [] of String
      entries.each do |entry|
        # apt builds a multi-line acquire diagnostic's text by appending
        # every continuation line WITH its newline ("formatHashsum" and the
        # "Release file created at: ..." append "\n" after the text), and
        # its CLI display swallows that final newline; python-apt keeps it
        # inside the entry, so "..., release line\n, E:Some index files
        # failed ..." is the shape real ansible quotes. Single-line
        # diagnostics carry no trailing newline.
        text = entry.includes?('\n') ? "#{entry}\n" : entry
        separated << text
        separated << APT_FETCH_SECURE_REPO_PREPEND if apt_fetch_reason_refused_repo?(text)
      end
      separated.pop if separated.last? == APT_FETCH_SECURE_REPO_PREPEND
      separated.join(", ")
    end

    # The two untrusted-repo notices apt pushes right after every refused
    # repo's "E: The repository ..." error (MessageInsecureRepository),
    # re-quoted at the front of the NEXT update's exception text whenever
    # they were trimmed off the previous text's tail (see
    # apt_fetch_failure_reason / apt_fetch_reason_trailing_refusal?).
    # Emitted in python-apt's own marker form (no space after "W:").
    APT_FETCH_SECURE_REPO_PREPEND = "W:Updating from such a repository can't be done securely, and is therefore disabled by default., W:See apt-secure(8) manpage for repository creation and user configuration details."

    # One failed attempt's reason bookkeeping, shared by the apt and
    # apt_repository update-cache retry loops: returns the attempt's
    # warning/final-msg text paired with whether IT leaves an unspent
    # untrusted-repo pair at its tail for the NEXT attempt (see
    # apt_fetch_reason_trailing_refusal?). The prepend decision uses the
    # PREVIOUS attempt's trailing state - the very first failed attempt's
    # text is quoted bare (verified against ansible-core 2.19.11: attempt
    # 1's warn carries only the GPG/E: lines, the two untrusted-repo lines
    # appear from attempt 2 on). Encapsulated here so both loops
    # structurally cannot compose the text from the CURRENT attempt's own
    # state - the apt_repository loop used to do exactly that and warned
    # with the prepend from its very first failure.
    #
    # The pair turns up only where a repo was REFUSED. The tolerated
    # failure shapes never get one - a [trusted=yes] repo's standalone
    # "W: GPG error ... NO_PUBKEY ..." warning, the allow-insecure "W:
    # ... potentially dangerous" lines, and plain index 404s keep the
    # identical unprefixed reason on every attempt (all live-verified
    # in-process, jammy 22.04 apt 2.4.14). That tolerated shape is
    # exactly issue #665's real round (xe0nic.ansible_vprotect_server):
    # both of the role's repos are `deb [trusted=yes]`, so real ansible
    # warned with the same unprefixed mixed GPG-warning + 404 text five
    # times and failed with it unprefixed, while the previous flag
    # trigger (any non-empty reason) prefixed the later attempts and the
    # final msg. The pair placement is in-process state: a separate
    # `apt-get update` CLI process never prints the pair (live-verified,
    # three consecutive CLI runs), so the placement stays a synthesis and
    # stays CLI-safe. The reason text arrives marker-space-stripped from
    # apt_fetch_failure_reason ("E: The" -> "E:The"), which is why the
    # probes have no space.
    def apt_fetch_reason_refused_repo?(reason : String) : Bool
      # An InRelease that fetched but is not a valid clearsigned file
      # ("E:Failed to fetch .../InRelease  Clearsigned file isn't valid,
      # got 'NOSPLIT'", e.g. an HTML login/error page served in its place)
      # never marks the repo untrusted even though the "is not signed" E:
      # line follows: real ansible quotes it bare on all five attempts and
      # in the final msg (issue #712, hax0rbana_adam.apt_repo).
      return false if reason.includes?("Clearsigned file isn't valid")
      reason.includes?("E:The repository '")
    end

    # Whether the text ENDS on a refusal line - i.e. that refusal's two
    # untrusted-repo notices were trimmed off the tail (see
    # apt_fetch_failure_reason) and surface at the front of the NEXT
    # in-process update's exception text instead. Probed live on noble
    # and trixie: a single missing-Release repo quotes just "E:..." on the
    # first update and "W:Updating..., W:See..., E:..." on every later
    # one, while round 29903261's marauderxtreme.local_system - whose text
    # ends on git-core's keyring warning instead - quoted the identical
    # text on all five attempts, no front pair ever. The clearsigned
    # shape (issue #712) pushes no notices at all and stays bare on every
    # attempt, hence the apt_fetch_reason_refused_repo? gate.
    def apt_fetch_reason_trailing_refusal?(reason : String) : Bool
      return false unless apt_fetch_reason_refused_repo?(reason)
      reason.matches?(/E:The repository '[^']*' [^.]*\.\z/)
    end

    # See the bookkeeping comment above apt_fetch_reason_refused_repo?:
    # prev_trailing_refusal is the PREVIOUS attempt's
    # apt_fetch_reason_trailing_refusal?, and the returned flag is this
    # attempt's own.
    def apt_fetch_attempt_reason(reason : String, prev_trailing_refusal : Bool) : {String, Bool}
      last_reason = prev_trailing_refusal && !reason.empty? ? "#{APT_FETCH_SECURE_REPO_PREPEND}, #{reason}" : reason
      {last_reason, apt_fetch_reason_trailing_refusal?(reason)}
    end

    # apt.py's FetchFailedException retry loop verbatim: `for retry in
    # range(update_cache_retries)` around cache.update(), exponential
    # backoff (2**retry plus a random sub-second jitter, capped at
    # update_cache_retry_max_delay plus jitter), one warn pair per failed
    # attempt (the fail warn before the sleep, the sleeping warn after
    # it). python-apt raises FetchFailedException() BARE - str() is the
    # empty string - so both the warning's "due to <e>" and the final
    # msg's reason come out EMPTY (round 1100002's py capture: "due to ,
    # retrying" / "Failed to update apt cache after 5 retries: "); the
    # 'unknown reason' fallback in apt.py's msg only fires when no
    # attempt ever raised (update_cache_retries=0 leaves err == '').
    # The caller only enters here after an attempt already failed, so
    # iteration 0's "after 1 retries" warn refers to that attempt - and
    # quotes ITS exception text when the failure was the SystemError-
    # wrapped signature class (see apt_fetch_failure_reason). Each later
    # failed attempt warns with its own text, gaining the two
    # untrusted-repo lines at the front whenever the previous attempt's
    # text ended on a refusal and left its pair unspent
    # (APT_FETCH_SECURE_REPO_PREPEND).
    # Returns recovered: true as soon as an attempt succeeds, with the
    # warnings emitted so far (they persist in the registered result
    # exactly like module.warn() texts do in Ansible) and last_reason -
    # the final attempt's exception text, which apt.py's final msg
    # quotes ("Failed to update apt cache after N retries: <reason>",
    # empty for the bare-exception class).
    def apt_fetch_failed_update_retry(retries : Int32, retry_max_delay : Int32,
                                      exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                      initial_reason : String = "", initial_trailing_refusal : Bool = false,
                                      jitter : Float64 = rand(1000) / 1000.0)
      warnings = [] of String
      recovered = false
      trailing_refusal = initial_trailing_refusal
      last_reason = initial_reason
      warned_reason = initial_reason
      retries.times do |attempt|
        warnings << "Failed to update cache after #{attempt + 1} retries due to #{warned_reason}, retrying"
        # apt.py draws `randomize` once before its loop, so every attempt
        # shares the same fractional part (observed 2,3,5,9,13 in one run)
        delay = 2.0 ** attempt + jitter
        delay = retry_max_delay + jitter if delay > retry_max_delay
        retry_sleep(delay)
        # ansible formats the delay with int(round(delay)) (Python round,
        # ties-to-even: 1.7s -> "2"), NOT %i truncation
        warnings << "Sleeping for #{AptRepositoryCacheRetry.sleeping_seconds(delay)} seconds, before attempting to refresh the cache again"
        result = exec_remote.call("apt-get update")
        if result[:exit_code] == 0 && !apt_fetch_failed?(result)
          recovered = true
          break
        end
        reason = apt_fetch_failure_reason(result)
        last_reason, trailing_refusal = apt_fetch_attempt_reason(reason, trailing_refusal)
        warned_reason = last_reason
      end
      {recovered: recovered, warnings: warnings, last_reason: last_reason}
    end

    # Detects the CLI-observable signature of a genuinely corrupt/
    # unparseable on-disk package index - NOT a plain "package doesn't
    # exist in an otherwise-valid cache" miss.
    #
    # Ansible's apt module (python-apt-backed) only retries when
    # `apt.Cache()` itself raises a `SystemError` whose message mentions
    # `/var/lib/apt/lists/` (`get_cache()` in ansible's `apt.py`) - that
    # is specifically a cache *open/parse* failure (corrupt or
    # unreadable index files), not "no candidate for this name". A
    # simple locate-miss on a valid-but-empty or valid-but-outdated
    # cache does NOT trigger it: `package_status()` fails straight to
    # `fail_json("No package matching '%s' is available")` with no
    # retry at all - confirmed live against a genuinely empty
    # `/var/lib/apt/lists/`, where ansible-playbook failed outright
    # on `package: {name: w3m, state: present}` with that exact message.
    #
    # The corrupt-lists SystemError's apt-get-CLI equivalent was
    # confirmed live by corrupting a downloaded index file (an
    # unreadable `.lz4` list) and reproducing the exact python-apt
    # exception text via both `apt.Cache()` directly and
    # `apt-get install`: `E: The package lists or status file could not
    # be parsed or opened.` - genuinely different from, and much
    # narrower than, "Unable to locate package".
    def apt_corrupt_lists?(stderr : String) : Bool
      stderr.includes?("The package lists or status file could not be parsed or opened")
    end

    # Same mtime probe Ansible's `get_cache_mtime()`/
    # `get_updated_cache_time()` use: the update-success-stamp if
    # present, else the /var/lib/apt/lists directory's own mtime.
    # Shared between apt.cr's own before/after cache-update comparison
    # and `apt_cache_stale?` below (apt.cr's `should_update_cache?`
    # implements the same gate - see there).
    def apt_cache_mtime(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)))
      result = exec_remote.call(
        "p=/var/lib/apt/periodic/update-success-stamp; " \
        "[ -e \"$p\" ] || p=/var/lib/apt/lists; " \
        "t=$(stat -c %Y \"$p\" 2>/dev/null || stat -f %m \"$p\" 2>/dev/null) || t=; " \
        "case \"$t\" in ''|*[!0-9]*) echo 0;; *) echo \"$t\";; esac"
      )
      result[:stdout].strip.to_i? || 0
    end

    # respawn.probe_interpreters_for_module's system candidates, in the
    # order apt.py passes them. The module's OWN interpreter is not one of
    # them: real's module-level `import apt` is a separate, silent
    # try/except and only its failure enters this ladder.
    APT_RESPAWN_PROBE_INTERPRETERS = ["/usr/bin/python3", "/usr/bin/python"]

    # The ladder's argv for a target that cannot see the bindings, run
    # verbatim because the probe's own stderr is the observable part:
    # probe_interpreters_for_module does not capture its subprocess's
    # stderr, so every failing candidate's traceback lands on the module's
    # stderr, and a `-c` traceback renders the offending source line from
    # python 3.13 on - real's text carries these exact words.
    # `ansible.module_utils.basic` is real's own compatibility import (its
    # probe makes the ansiballz payload importable through PYTHONPATH);
    # krikri has no payload, so a failure naming ansible - never apt - still
    # means that interpreter can see the bindings.
    APT_RESPAWN_PROBE_SCRIPT = "import apt, ansible.module_utils.basic"

    # Whether this instance already printed the ladder's tracebacks: real
    # runs that ladder ONCE per module invocation, and a krikri plugin asks
    # its probe more than once per task (apt.cr's module-start read and its
    # cache-present? re-read; package.cr's check-mode refusal and its
    # auto-install), each of which would otherwise reprint them into the
    # async job file.
    @apt_respawn_probe_reported : Bool = false

    # Can the target's Python see the python3-apt bindings? The
    # interpreter the MODULE would run under is consulted first: real
    # apt.py's module-level `import apt` runs under exactly that
    # interpreter (ansible_python_interpreter when pinned, else the
    # interpreter discovery recorded in discovered_interpreter_python,
    # else the INTERPRETER_FALLBACK scan - see Krikri.interpreter_from_
    # vars), and only when that import fails does apt.py probe the two
    # system interpreters
    # (probe_interpreters_for_module(['/usr/bin/python3', '/usr/bin/python'],
    # 'apt')) before deciding whether to auto-install python3-apt and
    # respawn under an interpreter that can see it. A target whose
    # bindings are visible only from the module's own interpreter (e.g.
    # /usr/bin/python3.10 with python3-apt but no usable
    # /usr/bin/python3) therefore still counts as present, exactly as
    # real's module run does - see apt.cr's own `#execute` for the long
    # comment on which changed-reporting path that decides. Found via
    # ajgarlag.logstash's check phase (round 29908288): ansible's
    # check-mode apt task resolved its cache under the discovered
    # interpreter ("No package matching 'openjdk-7-jre-headless' is
    # available") while this probe only looked at the two literals and
    # answered absent, failing the task with the check-mode refusal
    # instead.
    def apt_python_apt_present?(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                vars : Hash(String, JSON::Any)? = nil) : Bool
      apt_python_apt_import(exec_remote, vars)[:present]
    end

    # What that module-level `import apt` actually did, which is not a
    # yes/no question. python-apt parses /etc/apt/apt.conf and every
    # apt.conf.d part while importing (apt_pkg.init_config), so a host whose
    # apt configuration will not parse raises apt_pkg.Error there - a
    # SystemError subclass, which slips through apt.py's own module-level
    # `except ImportError`. That is a different outcome from missing
    # bindings: real's module dies at its first line with the exception's
    # text as the task's only msg (issue #2163: claranet.apt's own rendered
    # 99ansible part), where an ImportError takes the auto-install-and-
    # respawn path instead. `crash` carries that text; `present` stays what
    # the auto-install ladder needs.
    #
    # `stderr` is where the missing-bindings ladder's tracebacks go - the
    # module's own stream, which async_wrapper folds into the job file
    # (`if stderr: result['stderr'] = stderr`) while a sync run drops it,
    # exactly as real does (issue #2200, pacifica.ansible_pacifica: the
    # module ran under a python apt.py could not import the bindings from,
    # so the ladder printed a traceback that real's async result carried and
    # krikri's did not).
    def apt_python_apt_import(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                              vars : Hash(String, JSON::Any)? = nil,
                              *, stderr : IO = STDERR) : NamedTuple(present: Bool, crash: String?)
      if python = apt_module_interpreter(vars)
        # stderr rides along with stdout here (rather than /dev/null)
        # because the traceback's last line IS the exception whose text real
        # reports.
        result = exec_remote.call("#{Shell.quote_arg(python)} -c 'import apt' 2>&1")
        return {present: true, crash: nil} if result[:exit_code] == 0
        if crash = apt_python_apt_import_crash(apt_joined_streams(result))
          return {present: false, crash: crash}
        end
      end
      probe = apt_respawn_probe(exec_remote, APT_RESPAWN_PROBE_INTERPRETERS)
      unless @apt_respawn_probe_reported
        @apt_respawn_probe_reported = true
        stderr.print(probe[:stderr])
      end
      {present: probe[:present], crash: nil}
    end

    # The python-apt call apt.py's get_cache() makes, run verbatim: only
    # constructing the cache parses apt's source list, so this is what turns a
    # source list apt itself refuses ("The list of sources could not be read.")
    # into the task failure real reports.
    APT_CACHE_OPEN_SCRIPT = "import apt; apt.Cache()"

    # apt.py's get_cache(): the FIRST thing its `while True:` loop does for
    # every task that is not a clean-only one (aptclean() runs and exits before
    # the loop) is build the python-apt cache, whose construction reads
    # /etc/apt/sources.list and every sources.list.d file. A list apt cannot
    # read at all - two entries for one repo with conflicting Signed-By values,
    # a malformed line, an unknown type - raises apt_pkg.Error (a SystemError)
    # right there, and get_cache's handler re-creates the cache only when the
    # text names /var/lib/apt/lists/ (the corrupt-index case apt_corrupt_lists?
    # owns); everything else is `fail_json(msg=to_native(e))`, i.e. the task
    # dies with the exception's own text as its only msg.
    #
    # Nothing else in this engine's apt path covers that: its `apt-get update`
    # shells only run when a cache flag asks for one, so a check-mode task (the
    # cache pass just claims "Would update apt cache") and a plain name install
    # both reached their package work with apt's list unread - issue #2365,
    # darkwizard242.keybase's check run against the list its own warm run broke.
    #
    # Returns the text real's fail_json carries, or nil when the cache opens (or
    # no interpreter can import the bindings, which the import probe's own
    # ladder already answered). `vars` picks the interpreter the module runs
    # under; the respawn ladder's candidates follow it, exactly as in
    # apt_python_apt_import, because real's cache open happens in whichever
    # interpreter survived that ladder. Every cache-open failure python-apt
    # produces is apt_pkg.Error, the SystemError subclass get_cache converts
    # into that fail_json; an exception of another class would kill real's
    # module instead, and no round has produced one.
    def apt_cache_open_crash(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                             vars : Hash(String, JSON::Any)? = nil) : String?
      candidates = [apt_module_interpreter(vars)].compact + APT_RESPAWN_PROBE_INTERPRETERS
      candidates.each do |interpreter|
        result = exec_remote.call("#{Shell.quote_arg(interpreter)} -c '#{APT_CACHE_OPEN_SCRIPT}' 2>&1")
        return nil if result[:exit_code] == 0
        detail = apt_python_apt_import_crash(apt_joined_streams(result))
        # No detectable exception: this interpreter could not even import the
        # bindings, which is a different failure the import ladder owns.
        next unless detail
        # apt.Cache()'s corrupt-index SystemError: get_cache() re-creates the
        # cache and carries on instead of failing (apt_corrupt_lists?).
        return nil if detail.downcase.includes?("/var/lib/apt/lists/")
        return detail
      end
      nil
    end

    # The python-apt call apt.py's default_release handling makes, run the same
    # way: main() assigns the option to APT::Default-Release and reopens the
    # cache, whose policy build validates the name against the configured
    # sources. A name no source carries raises apt_pkg.Error right there - an
    # uncaught module exception, so the task dies with "Task failed: Module
    # failed: E:The value ..." and nothing else (that reopen happens before the
    # update_cache pass and before any state handling, so even a task that would
    # have changed nothing fails).
    #
    # It has to be python-apt, not an apt-get invocation: `apt-get check` (what
    # this engine probed with before) takes the dpkg frontend lock first, so as
    # the target user it exits on "Unable to acquire the dpkg frontend lock" and
    # never reaches the policy build carrying the verdict - the divergence stayed
    # invisible in every non-root run.
    APT_DEFAULT_RELEASE_SCRIPT = "import sys, apt, apt_pkg; apt_pkg.config[\"APT::Default-Release\"] = sys.argv[1]; apt.Cache()"

    # The default_release verdict real's cache reopen produces: the exception's
    # own text, or nil when the release resolves (or no interpreter can import
    # the bindings, which the import ladder owns). The release rides in as argv
    # so it needs no quoting inside the script, and the interpreter candidates
    # follow apt_cache_open_crash's ladder for the same reason.
    def apt_default_release_crash(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                  release : String, vars : Hash(String, JSON::Any)? = nil) : String?
      candidates = [apt_module_interpreter(vars)].compact + APT_RESPAWN_PROBE_INTERPRETERS
      candidates.each do |interpreter|
        result = exec_remote.call("#{Shell.quote_arg(interpreter)} -c '#{APT_DEFAULT_RELEASE_SCRIPT}' #{Shell.quote_arg(release)} 2>&1")
        return nil if result[:exit_code] == 0
        detail = apt_python_apt_import_crash(apt_joined_streams(result))
        next unless detail
        # Any other cache-open failure is apt_cache_open_crash's verdict, which
        # already ran; this probe only owns the release-name one.
        return detail if detail.includes?("is invalid for APT::Default-Release")
      end
      nil
    end

    # The interpreter apt.py's own module body runs under - the pinned or
    # discovered one, which is where its module-level `import apt` happens and
    # (after a respawn) where its cache open happens too. Both the import probe
    # above and apt_cache_open_crash consult it first, so the two agree on which
    # python real would be running.
    private def apt_module_interpreter(vars : Hash(String, JSON::Any)?) : String?
      Krikri.interpreter_from_vars(vars) || Krikri.discovered_target_python
    end

    # real's ladder over *interpreters*, run for both of its outcomes: the
    # verdict (what decides whether apt.py auto-installs python3-apt and
    # respawns, which the caller mirrors) and the tracebacks every failing
    # candidate leaves on the module's stderr. A path that does not exist is
    # skipped without output (`test -x` is real's os.path.exists; an
    # interpreter that is there but cannot be executed prints nothing for
    # real's probe either), and the ladder stops at the first candidate that
    # can import the bindings - python's own subprocess output is the text,
    # so no formatting is guessed at here.
    private def apt_respawn_probe(exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                  interpreters : Array(String)) : NamedTuple(present: Bool, stderr: String)
      captured = IO::Memory.new
      interpreters.each do |interpreter|
        result = exec_remote.call(
          "test -x #{Shell.quote_arg(interpreter)} && " \
          "#{Shell.quote_arg(interpreter)} -c #{Shell.quote_arg(APT_RESPAWN_PROBE_SCRIPT)}"
        )
        if result[:exit_code] == 0 || apt_respawn_probe_only_missed_payload?(result[:stderr])
          return {present: true, stderr: captured.to_s}
        end
        captured.print(result[:stderr])
      end
      {present: false, stderr: captured.to_s}
    end

    # Did this failed probe name only the payload module real's own probe
    # provides (ansible.module_utils.basic), never the bindings? Then the
    # interpreter CAN import apt, real's probe found it and respawned
    # silently - see APT_RESPAWN_PROBE_SCRIPT.
    private def apt_respawn_probe_only_missed_payload?(output : String) : Bool
      output.lines.reverse_each do |line|
        match = line.strip.match(/\AModuleNotFoundError: No module named '(?<name>[^']+)'\z/)
        next unless match
        name = match["name"]
        return name == "ansible" || name.starts_with?("ansible.")
      end
      false
    end

    # One line of a Python traceback's exception summary, `<class>: <str>`.
    # python prints a multi-line exception text's remaining lines raw (no
    # indent, no marker), so a fresh summary line is the only boundary
    # between one failure's text and anything the stream carries after it.
    PYTHON_EXCEPTION_LINE = /\A(?<klass>[A-Za-z_][\w.]*(?:Error|Exception)): (?<detail>.+)\z/

    # The text a failed `import apt` would report as real's task msg, when
    # that failure was NOT missing bindings, else nil. That text is the whole
    # `str(exception)` - what apt.py's get_cache fail_json hands the task - so
    # a message spanning lines keeps ALL of them, not just the summary line's
    # own (`E:Conflicting values set for option Signed-By regarding source
    # ... noble: -----BEGIN PGP PUBLIC KEY BLOCK-----` followed by the key
    # block's own lines and apt's trailing `, E:The list of sources could not
    # be read.`; issue #2395's ecgalaxy.php reported only that first line).
    # Every line is scanned, not just the last one: an interpreter that is not
    # installed ("open ...: No such file or directory") or a plain "No module
    # named 'apt'" can follow the real failure in the same stream, and neither
    # names an exception class the module import raises, so both stay a plain
    # "absent".
    private def apt_python_apt_import_crash(output : String) : String?
      lines = output.lines
      header_index = nil.as(Int32?)
      detail = ""
      lines.each_with_index do |candidate, index|
        match = candidate.strip.match(PYTHON_EXCEPTION_LINE)
        next unless match
        klass = match["klass"].split('.').last
        next if klass.ends_with?("ImportError") || klass == "ModuleNotFoundError"
        header_index = index
        detail = match["detail"]
      end
      return nil unless index = header_index

      rest = lines[(index + 1)..].take_while { |line| !line.strip.matches?(PYTHON_EXCEPTION_LINE) }
      ([detail] + rest).join('\n')
    end

    # Emulates Ansible's apt module module-start auto-install of the
    # python3-apt bindings (apt.py's probe_interpreters_for_module +
    # "Updating cache and auto-installing missing dependency" path): a
    # real, PERSISTENT host mutation that changes every later apt
    # invocation's changed-reporting path. When the bindings are missing
    # this runs the same `apt-get update` prefetch (skipped only when the
    # task explicitly passed update_cache: false, per apt.py's own
    # `if module.params.get('update_cache') is False` guard), then
    # `apt-get install python3-apt -y -q ...`, exactly the two commands
    # Ansible runs before respawning itself. Returns nil when the
    # bindings were already present (a no-op) or the install succeeded;
    # returns the failed stage's raw command result plus its reported cmd
    # string when either command failed, mirroring Ansible's check_rc=True
    # hard failure.
    #
    # Without the install, a host that started without the bindings
    # would stay on the absent path forever, while Ansible moves to
    # the mtime-diff path after its first apt task.
    #
    # `force_absent` is a spec seam only (never set by real playbooks): it
    # short-circuits the live probe so a spec running on a dev box that really
    # has the bindings can still drive the absent path through the plugin's
    # own call site.
    #
    # A failed stage returns the raw command result PLUS the cmd string
    # Ansible's own fail_json carries for that stage (issue #522): apt.py
    # resolves apt-get via module.get_bin_path(..., required=True), so the
    # reported cmd is the absolute /usr/bin/apt-get path even though this
    # engine executes the bare name through PATH - the reported string only,
    # what actually runs on the host is unchanged.
    #
    # `present` lets a caller that has already run #apt_python_apt_import
    # for this task (apt.cr does, at module-start, to mirror real's own
    # import) reuse that answer instead of paying a second probe round trip;
    # nil probes here, which is what every other caller wants.
    def apt_auto_install_python_apt(skip_prefetch : Bool,
                                    exec_remote : Proc(String, AptLockRetry::AptCmdResult),
                                    force_absent : Bool = false,
                                    vars : Hash(String, JSON::Any)? = nil,
                                    present : Bool? = nil,
                                    dpkg_options : String = DPKG_OPTIONS_DEFAULT,
                                    lock_timeout : Int32 = APT_LOCK_TIMEOUT_DEFAULT,
                                    install_recommends : Bool? = nil) : NamedTuple(result: AptLockRetry::AptCmdResult, cmd: String)?
      bindings_present = present.nil? ? apt_python_apt_present?(exec_remote, vars) : present
      return nil if !force_absent && bindings_present

      unless skip_prefetch
        result = exec_remote.call("apt-get update")
        return {result: result, cmd: APT_AUTO_INSTALL_UPDATE_CMD} if result[:exit_code] != 0
      end

      install_argv = apt_auto_install_install_argv(dpkg_options, lock_timeout, install_recommends)
      # apt.py's reported cmd quotes APT_GET_CMD as get_bin_path resolved it
      # (/usr/bin/apt-get on a stock host); this engine still executes the
      # bare name through PATH, so a spec can shim the binary.
      result = exec_remote.call(apt_shell_command(["apt-get"] + install_argv))
      if result[:exit_code] != 0
        return {result: result, cmd: apt_shell_command([APT_AUTO_INSTALL_APT_GET_CMD] + install_argv)}
      end
      nil
    end

    # apt.py's `apt_pkg_cmd` for that install stage:
    # `[APT_GET_CMD, 'install', apt_pkg_name, '-y', '-q', dpkg_options]`,
    # then a `-o APT::Install-Recommends=<yes|no>` pair when the task set
    # install_recommends. dpkg_options is ONE argv element (the list
    # literal), expand_dpkg_options' `-o "Dpkg::Options::=--<opt>"` pairs
    # with `-o DPkg::Lock::Timeout=<n>` appended into that same string, so
    # run_command reports it shlex-quoted as a single word and the shell
    # hands apt exactly that one argument. thulium_drake.apt's
    # cold run (issue #2395) quoted real's `install python3-apt -y -q
    # '<bundle>'` against this engine's `install --no-install-recommends
    # python3-apt -y -q`, a shape no ansible-core ever emits.
    def apt_auto_install_install_cmd(dpkg_options : String = DPKG_OPTIONS_DEFAULT,
                                     lock_timeout : Int32 = APT_LOCK_TIMEOUT_DEFAULT,
                                     install_recommends : Bool? = nil) : String
      apt_shell_command([APT_AUTO_INSTALL_APT_GET_CMD] +
                        apt_auto_install_install_argv(dpkg_options, lock_timeout, install_recommends))
    end

    private def apt_auto_install_install_argv(dpkg_options : String, lock_timeout : Int32,
                                              install_recommends : Bool?) : Array(String)
      argv = ["install", "python3-apt", "-y", "-q", apt_dpkg_options_bundle(dpkg_options, lock_timeout)]
      unless install_recommends.nil?
        argv << "-o"
        argv << (install_recommends ? "APT::Install-Recommends=yes" : "APT::Install-Recommends=no")
      end
      argv
    end

    # run_command's reported form: every argv element shlex-quoted and joined,
    # so one element carrying spaces and double quotes (the dpkg bundle) stays
    # a single word the shell hands over intact.
    private def apt_shell_command(argv : Array(String)) : String
      argv.map { |word| Shell.quote_arg(word) }.join(' ')
    end

    # apt.py's expand_dpkg_options() plus the lock-timeout override, i.e.
    # the single bundle word apt's auto-install argv carries (real's
    # double-quoted -o values included, since that text is quoted verbatim
    # wherever the command is reported).
    private def apt_dpkg_options_bundle(dpkg_options : String, lock_timeout : Int32) : String
      opts = dpkg_options.split(',')
        .map { |opt| "-o \"Dpkg::Options::=--#{opt}\"" }.join(" ")
      "#{opts} -o DPkg::Lock::Timeout=#{lock_timeout}"
    end

    # Raw command-result shape every exec_remote in this module speaks.
    alias AptCmdResult = NamedTuple(exit_code: Int32, stdout: String, stderr: String)

    # The update stage's reported cmd (apt.py resolves the absolute
    # /usr/bin/apt-get path for its fail_json, this engine runs the bare
    # name through PATH), the resolved path the install stage is spelled
    # with, plus the warning apt.py emits BEFORE attempting the
    # auto-install - module.warn("Updating cache and auto-installing
    # missing dependency: python3-apt") - which shows up as the final
    # "[WARNING]: ..." line after the PLAY RECAP when a stage fails.
    APT_AUTO_INSTALL_UPDATE_CMD     = "/usr/bin/apt-get update"
    APT_AUTO_INSTALL_APT_GET_CMD    = "/usr/bin/apt-get"
    PYTHON_APT_AUTO_INSTALL_WARNING = "Updating cache and auto-installing missing dependency: python3-apt"

    # apt.py's argument_spec defaults for the two params its auto-install
    # argv is built from. A caller that never received them (the
    # `package:` action has no such parameters at all - real's package:
    # delegates to apt, so apt's own defaults apply) still has to spell
    # the command real would.
    DPKG_OPTIONS_DEFAULT     = "force-confdef,force-confold"
    APT_LOCK_TIMEOUT_DEFAULT = 60

    # Builds the PluginResult a failed auto-install stage reports, shared by
    # apt.cr's and package.cr's three call sites so the shape can't drift.
    # Shaped like Ansible's own fail_json for a check_rc=True run_command
    # failure (issue #522, observed on the update stage): msg is the stderr with its
    # trailing newline stripped - NO "Failed to auto-install" prefix - the
    # keys dump in fail_json's sorted order, and there is NO cache_updated
    # key (the module never got to touch the cache). The result.extra
    # warnings carry the module's pre-failure warning so the final
    # "[WARNING]: Updating cache and auto-installing missing dependency:
    # python3-apt" line renders like real ansible's.
    def apt_auto_install_failure_result(failure : NamedTuple(result: AptLockRetry::AptCmdResult, cmd: String)) : PluginResult
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: failure[:result][:stderr].rstrip,
        cmd: failure[:cmd],
        rc: failure[:result][:exit_code],
        stdout: failure[:result][:stdout],
        stderr: failure[:result][:stderr],
        stdout_lines: failure[:result][:stdout].lines,
        stderr_lines: failure[:result][:stderr].lines,
        key_order: ["changed", "cmd", "msg", "rc", "stderr", "stderr_lines", "stdout", "stdout_lines"]
      )
      result.extra["warnings"] = JSON.parse([PYTHON_APT_AUTO_INSTALL_WARNING].to_json)
      result
    end

    # Ansible's apt module cannot run at all in check mode when it
    # can't see the python3-apt bindings: its auto-install fallback
    # (apt_auto_install_python_apt above) is a real, PERSISTENT host
    # mutation, and check mode must never mutate the target - so the
    # module fails fast with this exact message instead. Shared between
    # apt.cr's own update-cache block and package.cr's cache-refresh-only
    # path (real `package:` delegates to the apt module on apt hosts, so
    # it refuses identically) rather than duplicating the literal in two
    # places and letting them drift.
    CHECK_MODE_NO_PYTHON_APT_MSG = "python3-apt must be installed to use check mode. If run normally this module can auto-install it, see the auto_install_module_deps option."

    # Returns the refusal message above when a check-mode run must fail
    # because the bindings are absent, else nil (not check mode, or the
    # bindings are already there and nothing needs installing).
    def apt_check_mode_python_apt_refusal(check_mode : Bool,
                                          exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                          vars : Hash(String, JSON::Any)? = nil) : String?
      return nil unless check_mode
      return nil if apt_python_apt_present?(exec_remote, vars)
      CHECK_MODE_NO_PYTHON_APT_MSG
    end

    # Ansible's `changed` semantics for a cache-refresh-ONLY apt
    # invocation (no name:/upgrade:/deb: alongside it): WITHOUT
    # python3-apt, Ansible auto-installs it before its own
    # measurement window opens (that auto-install runs a full `apt-get
    # update` first, then respawns and reads mtime entirely AFTER the
    # prefetch) - so it always reports `changed: false` here regardless
    # of whether anything was actually fetched. WITH python3-apt, it
    # reports `changed: true` only if the cache mtime genuinely moved.
    # See apt.cr's own `#execute` for the live verification this
    # mirrors (round 30001) - shared here so `package:`'s own
    # cache-refresh path (`update_cache: true` with no `name:`) doesn't
    # duplicate-and-drift from this logic the way it previously did
    # (found via robertdebock.update_package_cache: this engine
    # hardcoded `changed: true` for apt unconditionally, Ansible's
    # `ok`/`changed: false` on an already-fresh mirror).
    def apt_cache_refresh_changed?(pre_mtime : Int32, post_mtime : Int32,
                                   exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)),
                                   vars : Hash(String, JSON::Any)? = nil)
      return false unless apt_python_apt_present?(exec_remote, vars)
      post_mtime != pre_mtime
    end

    # Ansible's apt module silently recovers from an install
    # failure caused by a corrupt/unparseable on-disk package index:
    # `get_cache()` catches the `apt.Cache()` `SystemError` and retries
    # `apt-get update` (up to twice) before re-opening the cache. Only
    # retries ONCE here, and only on the corrupt-lists stderr pattern -
    # any other failure (broken repo, signature mismatch, a plain
    # locate-miss on a valid cache, a held lock that outlives
    # `lock_timeout`) fails fast exactly as before. Returns the retry
    # result when the refresh helped, else the original failure.
    def apt_install_with_implicit_cache_retry(cmd : String, lock_timeout : Int32,
                                              exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)))
      result = apt_with_lock_retry(cmd, lock_timeout, exec_remote)
      return result if result[:exit_code] == 0 || !apt_corrupt_lists?(result[:stderr])

      update_result = exec_remote.call("apt-get update")
      return result if update_result[:exit_code] != 0

      exec_remote.call(cmd)
    end

    # Ansible's apt.py main() runs the cache refresh BEFORE any
    # install/remove/upgrade whenever `update_cache:` is set (or any
    # `cache_valid_time:` is) - unconditionally with the default
    # cache_valid_time: 0 (only the stamp-mtime + cache_valid_time < now
    # staleness gate can skip it), and even when every requested package
    # is already installed. Returns nil when no refresh is needed
    # (check mode - apt.py's own `if not module.check_mode: cache.update()`
    # guard skips it; no relevant params; still-fresh cache), else runs
    # `apt-get update` through `apt_get_update_with_retry` with
    # Ansible's update_cache_retries/update_cache_retry_max_delay
    # semantics, returning the failed result so the caller can fail the
    # task BEFORE touching any package state.
    def apt_update_cache_before_operation(update_cache : Bool, cache_valid_time : Int32,
                                          update_cache_retries : Int32, update_cache_retry_max_delay : Int32,
                                          check_mode : Bool,
                                          exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)))
      return nil if check_mode
      return nil unless update_cache || cache_valid_time > 0
      return nil unless apt_cache_stale?(cache_valid_time, exec_remote)

      result = apt_get_update_with_retry("apt-get update", update_cache_retries, update_cache_retry_max_delay, exec_remote)
      return result if result[:exit_code] != 0

      nil
    end

    # Same freshness gate apt.cr's own should_update_cache? implements
    # (see there for the full real-Ansible apt.py rationale): with the
    # default cache_valid_time: 0 the refresh always runs; with a
    # positive cache_valid_time it only runs when the update-success-
    # stamp/lists-dir mtime is older than the validity window.
    def apt_cache_stale?(cache_valid_time : Int32,
                         exec_remote : Proc(String, NamedTuple(exit_code: Int32, stdout: String, stderr: String)))
      return true if cache_valid_time == 0

      age = Time.utc.to_unix - apt_cache_mtime(exec_remote)
      age > cache_valid_time
    end
  end
end
