require "../../src/krikri/plugin_helpers/apt_lock_retry"
require "../minitest_helper"

# Regression specs for the python-apt FetchFailedException classification
# shared by the apt and apt_repository plugins' update-cache retry loops.
#
# python-apt raises FetchFailedException two ways (verified live in a
# jammy 22.04 container against ansible-core and python3-apt):
# - BARE `FetchFailedException()` for plain network fetch failures -
#   str() empty, so retry warnings and the final msg carry NO reason
#   (round 1100002's verified shape).
# - `FetchFailedException(e)` wrapping apt_pkg's SystemError for
#   repository-level errors ("E: The repository ... is not signed.",
#   other top-level E: diagnostics). A standalone "W: GPG error ...
#   NO_PUBKEY ..." warning is NOT one of them: python-apt raises only on
#   a failed item, so a warning-only update exits 0 and succeeds. str()
#   is the W:/E: diagnostic lines, marker-space stripped, ", "-joined,
#   with each refused repo's two untrusted-repo lines placed after its
#   "E: The repository ..." refusal - except at the text's tail, where
#   they are trimmed and surface at the front of the NEXT attempt's text
#   instead. Tolerated shapes (a [trusted=yes] repo's standalone GPG
#   warning, allow-insecure W: warnings, plain index 404s) carry no
#   refusal line and keep the identical unprefixed reason on every
#   attempt, which is issue #665's real round. Round 5210000
#   (artem_shestakov.nginx): real ansible-core 2.19.11 warned five
#   times with this text and failed with "Failed to update apt cache
#   after 5 retries: W:..., E:..." while krikri classified the case as
#   a plain nonzero-exit failure and failed fast with none of it.
private class FetchRetryHarness
  include Krikri::AptLockRetry

  getter calls : Array(String) = [] of String

  def run(retries : Int32, max_delay : Int32, result,
          initial_reason : String = "", initial_trailing_refusal : Bool = false)
    exec = ->(command : String) {
      @calls << command
      result
    }
    apt_fetch_failed_update_retry(retries, max_delay, exec,
      initial_reason: initial_reason, initial_trailing_refusal: initial_trailing_refusal)
  end
end

private GPG_RESULT = {
  exit_code: 0,
  stdout:    "Hit:1 http://archive.ubuntu.com/ubuntu jammy InRelease\nErr:3 https://nginx.org/packages/ubuntu jammy InRelease\n  The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 2FD21310B49F6B46\n",
  stderr:    "W: GPG error: https://nginx.org/packages/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 2FD21310B49F6B46\nE: The repository 'https://nginx.org/packages/ubuntu jammy InRelease' is not signed.\n",
}

private GPG_WARNING_ONLY_RESULT = {
  exit_code: 0,
  stdout:    "",
  stderr:    "W: GPG error: https://mirror.rackspace.com/mariadb/mariadb-11.8.9/repo/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY F1656F24C74CD1D8\n",
}

private UNSIGNED_WARNING_RESULT = {
  exit_code: 0,
  stdout:    "",
  stderr:    "W: The repository 'file:/srv/r ./ Release' is not signed.\nW: No Hash entry in Release file /var/lib/apt/lists/_srv_r_._Release\n",
}

private BARE_FETCH_RESULT = {
  exit_code: 0,
  stdout:    "Err:2 http://bogus.invalid/ubuntu jammy InRelease\n  Could not resolve host\n",
  stderr:    "W: Failed to fetch http://bogus.invalid/ubuntu jammy InRelease\nW: Some index files failed to download. They have been ignored, or old ones used instead.\n",
}

# xe0nic.ansible_vprotect_server: a mixed GPG-warning + 404 update
# failure exactly as apt's CLI prints it.
private VPROTECT_STDERR = "W: GPG error: https://mirror.rackspace.com/mariadb/mariadb-11.8.9/repo/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY F1656F24C74CD1D8\nE: Failed to fetch http://repo.storware.eu/storware/current/el22/./Packages  404  Not Found [IP: 46.174.177.28 80]\nE: Some index files failed to download. They have been ignored, or old ones used instead.\n"

private VPROTECT_RESULT = {
  exit_code: 0,
  stdout:    "",
  stderr:    VPROTECT_STDERR,
}

# Issue #2066, round 29933506 dj-wasabi.telegraf: `apt-get update` against
# an index whose served size no longer matches the Release file, exactly as
# apt's CLI prints it (captured locally against apt 3.0.4, with a clearsigned
# InRelease signed by a throwaway key so python-apt's missing-InRelease audit
# warning stays out of the comparison). apt indents one diagnostic's
# continuation lines by the marker's width; python-apt's exception text keeps
# them verbatim under the same entry.
private SIZE_MISMATCH_RESULT = {
  exit_code: 100,
  stdout:    "Get:2 http://127.0.0.1:8099 stable Release [1,417 B]\nGet:4 http://127.0.0.1:8099 stable/main amd64 Packages [115 B]\nErr:4 http://127.0.0.1:8099 stable/main amd64 Packages\n  File has unexpected size (200 != 115). Mirror sync in progress? [IP: 127.0.0.1 8099]\n  Hashes of expected file:\n   - Filesize:115 [weak]\n   - SHA512:eae9f3831b6b5f8f7247cd20a2ff9da1ef2790213731aefc270700d65cb46bfaecca27578706bd9fa3debd4baf22f209fb0140c2ae413bdf30cb18d792853586\n  Release file created at: Mon, 30 Nov 2026 04:09:45 +0000\n",
  stderr:    "W: OpenPGP signature verification failed: http://127.0.0.1:8099 stable InRelease: Sub-process /usr/bin/sqv returned an error code (1), error message is: Missing key 2F33374611572AE5C8F55BF614733B51BF463DED, which is needed to verify signature.\n" \
          "E: Failed to fetch http://127.0.0.1:8099/dists/stable/main/binary-amd64/Packages.gz  File has unexpected size (200 != 115). Mirror sync in progress? [IP: 127.0.0.1 8099]\n" \
          "   Hashes of expected file:\n" \
          "    - Filesize:115 [weak]\n" \
          "    - SHA512:eae9f3831b6b5f8f7247cd20a2ff9da1ef2790213731aefc270700d65cb46bfaecca27578706bd9fa3debd4baf22f209fb0140c2ae413bdf30cb18d792853586\n" \
          "    - SHA256:2d2d238fca27c0ac1b8ff8873770b8b43f1f91f28da8fceb8568f472f780a3ea\n" \
          "    - SHA1:cd1f788b0423039eed459fc9e17b49cfb11d97de [weak]\n" \
          "    - MD5Sum:0bbf61a0b84a98d126549c29e92013dc [weak]\n" \
          "   Release file created at: Mon, 30 Nov 2026 04:09:45 +0000\n" \
          "E: Some index files failed to download. They have been ignored, or old ones used instead.\n",
}

private def size_mismatch_reason : String
  "W:OpenPGP signature verification failed: http://127.0.0.1:8099 stable InRelease: Sub-process /usr/bin/sqv returned an error code (1), error message is: Missing key 2F33374611572AE5C8F55BF614733B51BF463DED, which is needed to verify signature., " \
  "E:Failed to fetch http://127.0.0.1:8099/dists/stable/main/binary-amd64/Packages.gz  File has unexpected size (200 != 115). Mirror sync in progress? [IP: 127.0.0.1 8099]\n" \
  "Hashes of expected file:\n" \
  " - Filesize:115 [weak]\n" \
  " - SHA512:eae9f3831b6b5f8f7247cd20a2ff9da1ef2790213731aefc270700d65cb46bfaecca27578706bd9fa3debd4baf22f209fb0140c2ae413bdf30cb18d792853586\n" \
  " - SHA256:2d2d238fca27c0ac1b8ff8873770b8b43f1f91f28da8fceb8568f472f780a3ea\n" \
  " - SHA1:cd1f788b0423039eed459fc9e17b49cfb11d97de [weak]\n" \
  " - MD5Sum:0bbf61a0b84a98d126549c29e92013dc [weak]\n" \
  "Release file created at: Mon, 30 Nov 2026 04:09:45 +0000\n" \
  ", E:Some index files failed to download. They have been ignored, or old ones used instead."
end

# Two [trusted=yes] GPG-broken repos plus a 404 one, exactly as apt's CLI
# prints that combination: two adjacent "W: GPG error ..." warnings with
# no refusal line under either (live-verified in-process on jammy 22.04,
# issue #665's repo family: python-apt's exception text joins the two GPG
# lines DIRECTLY, with no untrusted-repo pair between them).
private TWO_TOLERATED_GPG_RESULT = {
  exit_code: 100,
  stdout:    "",
  stderr:    "W: GPG error: http://127.0.0.1:8765/a stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4\nW: GPG error: http://127.0.0.1:8765/e stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4\nE: Failed to fetch http://127.0.0.1:8765/b/./Packages  404  File not found [IP: 127.0.0.1 8765]\nE: Some index files failed to download. They have been ignored, or old ones used instead.\n",
}

# One REFUSED repo (no [trusted=yes], so apt emits the top-level
# "E: The repository ... is not signed." refusal) followed by one
# tolerated [trusted=yes] GPG-warning repo - live-verified in-process on
# jammy 22.04: python-apt's exception text puts the untrusted-repo pair
# between the refused block and the next block, whatever that next block
# is, and repeats that same text on every attempt.
private MIXED_GPG_RESULT = {
  exit_code: 100,
  stdout:    "",
  stderr:    "W: GPG error: http://127.0.0.1:8765/a stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4\nE: The repository 'http://127.0.0.1:8765/a stable InRelease' is not signed.\nW: GPG error: http://127.0.0.1:8765/e stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4\n",
}

# Three GPG-broken repositories, the round-29883431 amottier.debian_minimal
# shape (issue #408): the CLI stderr carries one "W: GPG error ..." +
# "E: ... is not signed." block per repo with no untrusted-repo lines.
private MULTI_GPG_RESULT = {
  exit_code: 0,
  stdout:    "",
  stderr:    "W: GPG error: https://deb.debian.org/debian trixie InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 6ED0E7B82643E131 NO_PUBKEY 78DBA3BC47EF2265 NO_PUBKEY 762F67A0B2C39DE4\nE: The repository 'https://deb.debian.org/debian trixie InRelease' is not signed.\nW: GPG error: https://security.debian.org/debian-security trixie-security InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY BDE6D2B9216EC7A8 NO_PUBKEY 8E9F831205B4BA95\nE: The repository 'https://security.debian.org/debian-security trixie-security InRelease' is not signed.\nW: GPG error: https://deb.debian.org/debian trixie-updates InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 6ED0E7B82643E131 NO_PUBKEY 78DBA3BC47EF2265\nE: The repository 'https://deb.debian.org/debian trixie-updates InRelease' is not signed.\n",
}

# Issue #1025, round 29903261 marauderxtreme.local_system's "Activate all
# neat PPAs" failure, exactly as apt's CLI printed it: one refused repo
# ("E: The repository ... does not have a Release file.") followed by a
# second repo's mere legacy-keyring warning. Real ansible-core's five
# attempt texts all read "E:..., W:Updating..., W:See..., W:keyring...":
# the refusal's untrusted-repo pair sits right after its line even though
# the next line is not another "W: GPG error ..." block start, and the
# text ends on the keyring warning, so no attempt ever gains a front pair.
private RELEASE_THEN_KEYRING_RESULT = {
  exit_code: 100,
  stdout:    "",
  stderr:    "E: The repository 'https://ppa.launchpadcontent.net/hvr/ghc/ubuntu jammy Release' does not have a Release file.\nW: https://ppa.launchpadcontent.net/git-core/ppa/ubuntu/dists/jammy/InRelease: Key is stored in legacy trusted.gpg keyring (/etc/apt/trusted.gpg), see the DEPRECATION section in apt-key(8) for details.\n",
}

private def release_then_keyring_reason : String
  "E:The repository 'https://ppa.launchpadcontent.net/hvr/ghc/ubuntu jammy Release' does not have a Release file., #{Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND}, W:https://ppa.launchpadcontent.net/git-core/ppa/ubuntu/dists/jammy/InRelease: Key is stored in legacy trusted.gpg keyring (/etc/apt/trusted.gpg), see the DEPRECATION section in apt-key(8) for details."
end

private def multi_gpg_blocks : Array(String)
  [
    "W:GPG error: https://deb.debian.org/debian trixie InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 6ED0E7B82643E131 NO_PUBKEY 78DBA3BC47EF2265 NO_PUBKEY 762F67A0B2C39DE4",
    "E:The repository 'https://deb.debian.org/debian trixie InRelease' is not signed.",
    "W:GPG error: https://security.debian.org/debian-security trixie-security InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY BDE6D2B9216EC7A8 NO_PUBKEY 8E9F831205B4BA95",
    "E:The repository 'https://security.debian.org/debian-security trixie-security InRelease' is not signed.",
    "W:GPG error: https://deb.debian.org/debian trixie-updates InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 6ED0E7B82643E131 NO_PUBKEY 78DBA3BC47EF2265",
    "E:The repository 'https://deb.debian.org/debian trixie-updates InRelease' is not signed.",
  ]
end

private def multi_gpg_separated_reason : String
  pair = Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND
  blocks = multi_gpg_blocks
  [blocks[0], blocks[1], pair, blocks[2], blocks[3], pair, blocks[4], blocks[5]].join(", ")
end

describe Krikri::AptLockRetry do
  describe "#apt_fetch_signature_failure?" do
    it "detects the GPG/unsigned-repo shape" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_signature_failure?(GPG_RESULT).must_equal(true)
    end

    it "does not classify a plain fetch failure as signature-shaped" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_signature_failure?(BARE_FETCH_RESULT).must_equal(false)
    end

    it "ignores the allow-insecure W: unsigned-repo warning" do
      probe = Krikri::AptLockRetryTestProbe.new
      probe.apt_fetch_signature_failure?(UNSIGNED_WARNING_RESULT).must_equal(false)
      probe.apt_fetch_failed?(UNSIGNED_WARNING_RESULT).must_equal(false)
    end

    it "ignores a standalone GPG warning with no failed item" do
      probe = Krikri::AptLockRetryTestProbe.new
      probe.apt_fetch_signature_failure?(GPG_WARNING_ONLY_RESULT).must_equal(false)
      probe.apt_fetch_failed?(GPG_WARNING_ONLY_RESULT).must_equal(false)
    end
  end

  describe "#apt_fetch_failure_reason" do
    it "extracts the W:/E: lines python-apt puts in the exception text" do
      probe = Krikri::AptLockRetryTestProbe.new
      probe.apt_fetch_failure_reason(GPG_RESULT).must_equal(
        "W:GPG error: https://nginx.org/packages/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 2FD21310B49F6B46, E:The repository 'https://nginx.org/packages/ubuntu jammy InRelease' is not signed."
      )
    end

    it "stays empty for the bare-exception class" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(BARE_FETCH_RESULT).must_equal("")
    end

    # Issue #2066: python-apt's exception text keeps each diagnostic's own
    # continuation lines ("Hashes of expected file:", the hash list, "Release
    # file created at:") under the same ", "-joined entry - only the leading
    # three spaces apt's CLI adds for display are dropped.
    it "keeps a diagnostic's continuation lines under the same entry" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(SIZE_MISMATCH_RESULT).must_equal(size_mismatch_reason)
    end

    it "returns the vprotect repo's W:/E: lines unchanged, with no untrusted-repo prefix" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(VPROTECT_RESULT).must_equal(
        "W:GPG error: https://mirror.rackspace.com/mariadb/mariadb-11.8.9/repo/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY F1656F24C74CD1D8, E:Failed to fetch http://repo.storware.eu/storware/current/el22/./Packages  404  Not Found [IP: 46.174.177.28 80], E:Some index files failed to download. They have been ignored, or old ones used instead."
      )
    end

    # python-apt separates each failed repository's GPG block with its
    # two untrusted-repo lines (probed live in a trixie container,
    # issue #408) - the CLI stderr carries none of them
    it "separates each failed repo's GPG block with the untrusted-repo pair" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(MULTI_GPG_RESULT).must_equal(multi_gpg_separated_reason)
    end

    it "keeps a single GPG block bare without the untrusted-repo pair" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(GPG_RESULT).must_equal(
        "W:GPG error: https://nginx.org/packages/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 2FD21310B49F6B46, E:The repository 'https://nginx.org/packages/ubuntu jammy InRelease' is not signed."
      )
    end

    # Tolerated [trusted=yes] GPG warnings carry no refusal line, so apt
    # never marks those repos unauthenticated and its exception text
    # joins the two GPG lines directly (live-verified in-process, jammy
    # 22.04) - inserting the pair there would diverge from real ansible
    # on exactly the issue-#665 repo family.
    it "does not insert the pair between tolerated trusted-repo GPG blocks" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(TWO_TOLERATED_GPG_RESULT).must_equal(
        "W:GPG error: http://127.0.0.1:8765/a stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4, W:GPG error: http://127.0.0.1:8765/e stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4, E:Failed to fetch http://127.0.0.1:8765/b/./Packages  404  File not found [IP: 127.0.0.1 8765], E:Some index files failed to download. They have been ignored, or old ones used instead."
      )
    end

    # The pair follows a REFUSED block whatever comes next - live-verified
    # in-process (jammy 22.04) with a refused repo followed by a
    # tolerated [trusted=yes] GPG-warning repo.
    it "inserts the pair after a refused GPG block, before the next block" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(MIXED_GPG_RESULT).must_equal(
        "W:GPG error: http://127.0.0.1:8765/a stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4, E:The repository 'http://127.0.0.1:8765/a stable InRelease' is not signed., #{Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND}, W:GPG error: http://127.0.0.1:8765/e stable InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 1105AB94A44953F4"
      )
    end

    # Issue #1025 (round 29903261): the pair follows the missing-Release
    # refusal even though the next line is a different repo's keyring
    # warning rather than another "W: GPG error ..." block start - krikri
    # keyed the insertion on GPG block starts and quoted this shape's two
    # CLI lines adjacent, with no pair anywhere.
    it "inserts the pair after a missing-Release refusal followed by a keyring warning" do
      Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(RELEASE_THEN_KEYRING_RESULT).must_equal(release_then_keyring_reason)
    end
  end

  describe "#apt_fetch_attempt_reason" do
    it "quotes the first failed attempt's text bare and flips the flag only for later attempts" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(GPG_RESULT)

      first = probe.apt_fetch_attempt_reason(reason, false)
      first[0].must_equal(reason)
      first[1].must_equal(true)

      second = probe.apt_fetch_attempt_reason(reason, first[1])
      second[0].must_equal("#{Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND}, #{reason}")
      second[1].must_equal(true)
    end

    it "keeps the bare-exception class empty and the flag untouched" do
      probe = Krikri::AptLockRetryTestProbe.new
      outcome = probe.apt_fetch_attempt_reason("", false)
      outcome[0].must_equal("")
      outcome[1].must_equal(false)
    end

    # Issue #665 (xe0nic.ansible_vprotect_server), round 29884722's real
    # diff: both of the role's repos are `deb [trusted=yes]`, so the
    # failing update's reason is the mariadb repo's tolerated standalone
    # "W: GPG error ..." warning plus the storware 404 E: lines - a
    # reason apt never marks a repo unauthenticated for, and real ansible
    # quoted it UNPREFIXED on every attempt (and in the final msg) while
    # the previous flag trigger (any non-empty reason) prefixed the later
    # ones. Live-verified in-process on jammy 22.04: five identical
    # unprefixed exception texts for exactly this repo combination.
    it "keeps the flag down for a tolerated trusted-repo GPG-warning + 404 reason" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = probe.apt_fetch_failure_reason(VPROTECT_RESULT)

      outcome = probe.apt_fetch_attempt_reason(reason, false)
      outcome[0].must_equal(reason)
      outcome[1].must_equal(false)
    end

    # The flag's second refusal shape, live-verified in-process on jammy
    # 22.04: a repo with no metadata at all is refused with a top-level
    # "E: The repository ... does not have a Release file." line and
    # gains the same two-line untrusted-repo prefix from the second
    # update call onward.
    it "flips the flag for a refused missing-Release-file reason" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = "E:The repository 'http://127.0.0.1:8765/c stable Release' does not have a Release file."

      outcome = probe.apt_fetch_attempt_reason(reason, false)
      outcome[0].must_equal(reason)
      outcome[1].must_equal(true)
    end

    # Issue #1025 (round 29903261): the text ends on git-core's keyring
    # warning rather than on a refusal, so nothing is left unspent and
    # every attempt quotes the identical text - real ansible's five
    # warnings and final msg carry no front pair anywhere.
    it "keeps a keyring-warning-tailed reason unprefixed on every attempt" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = probe.apt_fetch_failure_reason(RELEASE_THEN_KEYRING_RESULT)
      reason.must_equal(release_then_keyring_reason)

      outcome = probe.apt_fetch_attempt_reason(reason, false)
      outcome[0].must_equal(reason)
      outcome[1].must_equal(false)

      again = probe.apt_fetch_attempt_reason(reason, outcome[1])
      again[0].must_equal(reason)
      again[1].must_equal(false)
    end
  end

  describe "#apt_fetch_reason_refused_repo? clearsigned" do
    it "keeps the flag down for an invalid clearsigned InRelease reason" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = "E:Failed to fetch https://repo.example.org/debian/dists/jammy/InRelease  Clearsigned file isn't valid, got 'NOSPLIT' (does the network require authentication?), E:The repository 'https://repo.example.org/debian jammy InRelease' is not signed."

      outcome = probe.apt_fetch_attempt_reason(reason, false)
      outcome[0].must_equal(reason)
      outcome[1].must_equal(false)
      probe.apt_fetch_attempt_reason(reason, outcome[1])[0].must_equal(reason)
    end
  end

  describe "#apt_fetch_failed_update_retry" do
    it "quotes the failed attempt's exception text in the warnings and final reason" do
      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, GPG_RESULT,
        initial_reason: Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(GPG_RESULT),
        initial_trailing_refusal: true)
      outcome[:recovered].must_equal(false)
      outcome[:warnings][0].must_equal("Failed to update cache after 1 retries due to W:GPG error: https://nginx.org/packages/ubuntu jammy InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 2FD21310B49F6B46, E:The repository 'https://nginx.org/packages/ubuntu jammy InRelease' is not signed., retrying")
      # the backoff delay carries a random jitter, so only the wording is pinned
      outcome[:warnings][1].starts_with?("Sleeping for ").must_equal(true)
      outcome[:warnings][1].ends_with?(" seconds, before attempting to refresh the cache again").must_equal(true)
      # from the second failed attempt on, apt prepends the two
      # untrusted-repo diagnostic lines to the exception text
      outcome[:warnings][2].starts_with?("Failed to update cache after 2 retries due to W:Updating from such a repository can't be done securely").must_equal(true)
      outcome[:last_reason].starts_with?("W:Updating from such a repository can't be done securely").must_equal(true)
    end

    # Issue #2066 (round 29933506): the multi-line exception text of a
    # size-mismatched index rides into every retry warning and the final
    # "Failed to update apt cache after N retries" reason, exactly as real
    # ansible's module.warn() pairs printed it.
    it "quotes a size-mismatch failure's continuation lines in the warnings" do
      reason = Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(SIZE_MISMATCH_RESULT)
      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, SIZE_MISMATCH_RESULT, initial_reason: reason)
      outcome[:recovered].must_equal(false)
      outcome[:warnings][0].must_equal("Failed to update cache after 1 retries due to #{reason}, retrying")
      outcome[:warnings][2].must_equal("Failed to update cache after 2 retries due to #{reason}, retrying")
      outcome[:last_reason].must_equal(reason)
    end

    it "recovers on a GPG-warning-only update that exits 0" do
      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, GPG_WARNING_ONLY_RESULT)
      outcome[:recovered].must_equal(true)
      outcome[:last_reason].must_equal("")
    end

    it "recovers on the allow-insecure W: unsigned-repo warning with no retry" do
      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, UNSIGNED_WARNING_RESULT)
      outcome[:recovered].must_equal(true)
      harness.calls.size.must_equal(1)
    end

    it "keeps the empty-reason bare-exception shape" do
      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, BARE_FETCH_RESULT)
      outcome[:recovered].must_equal(false)
      outcome[:warnings][0].must_equal("Failed to update cache after 1 retries due to , retrying")
      outcome[:warnings][2].must_equal("Failed to update cache after 2 retries due to , retrying")
      outcome[:last_reason].must_equal("")
    end

    # Issue #665's harness-level regression: with no refusal anywhere in
    # the reason, no attempt's warning and no final reason ever carry the
    # untrusted-repo prefix (live-verified in-process on jammy 22.04:
    # five identical unprefixed exception texts).
    it "never prepends the tolerated trusted-repo + 404 shape across attempts" do
      harness = FetchRetryHarness.new
      reason = Krikri::AptLockRetryTestProbe.new.apt_fetch_failure_reason(VPROTECT_RESULT)
      outcome = harness.run(2, 0, VPROTECT_RESULT, initial_reason: reason)
      outcome[:recovered].must_equal(false)
      outcome[:warnings][0].must_equal("Failed to update cache after 1 retries due to #{reason}, retrying")
      outcome[:warnings][2].must_equal("Failed to update cache after 2 retries due to #{reason}, retrying")
      outcome[:last_reason].must_equal(reason)
    end

    # Multi-repo shape (issue #408): every attempt's text is the
    # block-per-repo reason with the untrusted-repo pair between the
    # blocks, and from the second failed attempt on the pair is ALSO
    # prepended once - live-verified against ansible-core 2.19.11 on a
    # GPG-broken trixie container (attempt 1 quoted two pairs, attempts
    # 2+ quoted three, one before each repo's block)
    it "quotes the multi-repo separated reason bare, then with the prepend" do
      probe = Krikri::AptLockRetryTestProbe.new
      reason = probe.apt_fetch_failure_reason(MULTI_GPG_RESULT)
      reason.must_equal(multi_gpg_separated_reason)

      harness = FetchRetryHarness.new
      outcome = harness.run(2, 0, MULTI_GPG_RESULT,
        initial_reason: reason,
        initial_trailing_refusal: true)
      outcome[:recovered].must_equal(false)
      outcome[:warnings][0].must_equal("Failed to update cache after 1 retries due to #{reason}, retrying")
      outcome[:warnings][2].must_equal("Failed to update cache after 2 retries due to #{Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND}, #{reason}, retrying")
      outcome[:last_reason].must_equal("#{Krikri::AptLockRetry::APT_FETCH_SECURE_REPO_PREPEND}, #{reason}")
    end
  end
end

# The AptLockRetry methods are mixed into AptPlugin (whose entry point
# this file must not fire); a bare includer exposes them for direct calls.
class Krikri::AptLockRetryTestProbe
  include Krikri::AptLockRetry
end
