require "json"
require "../base_plugin"

module Krikri
  module PluginHelpers
    # Shared parser for dnf/yum (dnf4-backend) install-failure output,
    # turning the CLI's own stderr/stdout text into Ansible's dnf-module
    # `failures` list (observed live on Rocky, dnf 2.19 backend):
    #
    #   "Error: Unable to find a match: redhat-lsb-core"  and
    #   "No match for argument: redhat-lsb-core"          become
    #     "No package redhat-lsb-core available."
    #
    #   "All matches were filtered out by modular filtering for
    #    argument: mysql-devel"                            becomes
    #     "mysql-devel All matches were filtered out by modular
    #      filtering for argument: mysql-devel"
    #
    # (Ansible prefixes the modular-filtering line with the spec; a
    # missing-spec entry is its own canned wording, not the dnf line.)
    #
    # Ansible emits one failures entry PER REQUESTED SPEC, in request
    # order, duplicates kept (observed live: cloud3rsio.phpbuild lists
    # libmcrypt-devel twice and real Ansible reported 11 entries where
    # krikri reported 10) - dnf itself only prints each missing spec
    # once, so when the caller passes `requested` the parsed entries are
    # re-expanded against that list. Without `requested` the parsed
    # entries are returned deduped, as callers that can't supply the
    # request list have always seen.
    #
    # Returns nil when nothing in the output matches any known failure
    # line (repo-metadata/404 class errors), so the caller can keep its
    # pre-existing raw-output failure shape instead of guessing.
    module DnfInstallFailures
      # The msg ansible's dnf module fails every install-shaped goal with
      # once its `failures` list is non-empty - spelled once for every
      # emitter (the per-spec parser, the resolve-time misses and the
      # failed transaction of issue #2425).
      INSTALL_FAILURE_MSG = "Failed to install some of the specified packages"

      # Ansible's module failure key order for a transaction that failed
      # to install some of the requested packages - no stderr key.
      DNF_INSTALL_FAILURE_ORDER = %w[msg failures results rc failed]

      # The order a transaction that resolved and then FAILED while rpm
      # ran it registers in (issue #2425, live on Rocky): alphabetical -
      # changed, failures, msg, rc, results - like every other raise the
      # embedded script's to_dict() produces, with the
      # controller-appended `failed` trailing.
      DNF_FAILED_TRANSACTION_ORDER = %w[changed failures msg rc results failed]

      # Ansible's observed depsolve-failure key order (live on Rocky,
      # dnf4 backend): alphabetical - changed, failures, msg, rc,
      # results - with no stderr key, and the controller-appended
      # `failed` trailing like every other registered order. Only a
      # depsolve that still carries per-spec entries gets here (the
      # missing-spec-then-depsolve combination of issue #321); a
      # depsolve error on its own has no failures key at all.
      DNF_DEPSOLVE_FAILURE_ORDER = %w[changed failures msg rc results failed]

      # Ansible-core 2.21's dnf module wrapper re-reports the backend
      # script's failure through fail_json(msg=, results=, rc=) whenever
      # that script's `failures` list is EMPTY, so the key is absent
      # entirely: alphabetical changed/msg/rc/results with the
      # controller-appended `failed` trailing. A bare depsolve error
      # (curl against the installed curl-minimal, gremid.clojure in
      # round29902238) never marks a spec unresolvable, so it lands here
      # - live-confirmed against ansible-core 2.21.6 on Rocky 9
      # (issue #989).
      DNF_DEPSOLVE_EMPTY_FAILURE_ORDER = %w[changed msg rc results failed]

      # Ansible's observed repo-metadata-failure key order (live on
      # Rocky, dnf4 backend): alphabetical - changed, msg, rc, results -
      # with neither a stderr key NOR a `failures` key (the module's
      # metadata-download except block does a bare fail_json(msg=, rc=1)
      # - a metadata failure carries no per-spec failure list), the
      # controller-appended `failed` trailing like every other
      # registered order (issue #267).
      DNF_METADATA_FAILURE_ORDER = %w[changed msg rc results failed]

      def parse_dnf_install_failures(stdout : String, stderr : String, requested : Array(String)? = nil) : Array(String)?
        # dnf reports the same missing spec on both stderr and stdout
        # (per-argument line + summary line), so parsing itself still
        # dedupes; re-expansion against `requested` happens afterwards.
        parsed = [] of String
        add = ->(entry : String) { parsed << entry unless parsed.includes?(entry) }

        # dnf reports the per-argument lines on stdout and the summary
        # "Error:" line on stderr (matching error_lines' stderr-first
        # read order for the fallback path).
        stderr.each_line do |line|
          parse_line(line.strip, add)
        end
        stdout.each_line do |line|
          parse_line(line.strip, add)
        end

        requested_empty = requested.try(&.any?(&.empty?)) || false
        return nil if parsed.empty? && !requested_empty

        # dnf's summary line names a filtered spec too, so parsing yields
        # both wordings for that one spec. libdnf's MarkingError for it is
        # the filtering text, which ansible forwards verbatim (it never
        # carries "No match for argument:"), so that verdict is the spec's
        # only failures entry - issue #2116 (robertdebock.nextcloud on
        # Rocky 9) reported php-redis under both wordings where real
        # ansible reported one. The same holds for an exclude-filtered
        # spec.
        filtered_specs = parsed.compact_map { |entry| filtering_spec(entry) }
        unless filtered_specs.empty?
          parsed = parsed.reject do |entry|
            spec = missing_package_spec(entry)
            spec ? filtered_specs.includes?(spec) : false
          end
        end

        if req = requested
          # Ansible's failures array is one entry per requested spec, in
          # request order, duplicates kept - not one entry per dnf output
          # line, which dnf emits deduped. An empty spec (name: ",") has
          # its own mark-time verdict with no CLI line to parse.
          failures = [] of String
          req.each do |spec|
            if spec.empty?
              failures << " No match for argument"
              next
            end
            entry = spec_failure_entry(parsed, spec)
            failures << entry if entry
          end
          # Parsed entries with no requested counterpart (a spec the
          # caller never listed) trail in parse order.
          parsed.each { |entry| failures << entry unless failures.includes?(entry) }
          failures
        else
          parsed
        end
      end

      # The single verdict ansible's dnf module holds for a requested spec:
      # its per-spec install attempt is what raises, so a filtering text
      # wins over the summary line's missing-package reading when dnf
      # printed both.
      private def spec_failure_entry(parsed : Array(String), spec : String) : String?
        modular = "#{spec} All matches were filtered out by modular filtering for argument: #{spec}"
        return modular if parsed.includes?(modular)
        exclude = "#{spec} All matches were filtered out by exclude filtering for argument: #{spec}"
        return exclude if parsed.includes?(exclude)
        missing = "No package #{spec} available."
        parsed.includes?(missing) ? missing : nil
      end

      # "<spec> All matches were filtered out by (modular|exclude)
      # filtering for argument: <spec>" - the spec ansible prefixes,
      # repeated as dnf's own argument.
      private def filtering_spec(entry : String) : String?
        m = entry.match(/\A(.+) All matches were filtered out by (?:modular|exclude) filtering for argument: (.+)\z/)
        return nil unless m && m[1] == m[2]
        m[1]
      end

      # "No package <spec> available." - the canned wording for a spec the
      # repos could not name.
      private def missing_package_spec(entry : String) : String?
        if m = entry.match(/\ANo package (.+) available\.\z/)
          m[1]
        end
      end

      # Ansible's dnf module catches the libdnf DepsolveError and fails with
      # "Depsolve Error occurred: " + str(exception), which is the whole
      # "Problem: ..." block (every "- ..." detail line) and not the CLI's
      # trailing "(try to add '--allowerasing' ...)" hint (issue #60).
      def depsolve_failure_msg(output : String) : String?
        lines = output.lines.map(&.rstrip)
        start = lines.index { |line| line.lstrip.starts_with?("Problem") && line.includes?(":") }
        return nil unless start
        block = [] of String
        lines[start..].each do |line|
          # The compound `dnf ... || yum ...` prints a second "Error:" block
          # when the hint line is missing from one copy; ansible never sees it.
          break if line.lstrip.starts_with?("(try to add") || line.starts_with?("Error") || line.strip.empty?
          block << line
        end
        "Depsolve Error occurred: \n" + block.join("\n")
      end

      # Issue #321 (Rocky 9): ansible's dnf module marks every requested
      # spec the repos can't name into `failures` FIRST, then STILL
      # depsolves the survivors - a DepsolveError there (libcurl against
      # the installed libcurl-minimal) fails the task with the depsolve
      # msg AND that per-spec failures list, while the CLI aborts at the
      # missing spec before ever reaching that depsolve. Only THIS exact
      # canned wording names a spec worth re-trying without: the
      # modular-filtering form carries its own different verdict, so
      # those specs stay in the batch.
      def missing_specs_from_failures(failures : Array(String)) : Array(String)
        specs = [] of String
        failures.each do |entry|
          if spec = missing_package_spec(entry)
            specs << spec unless specs.includes?(spec)
          end
        end
        specs
      end

      # The batch that still depsolves what ansible depsolved: the
      # requested specs minus the ones the repos can't name, so a
      # --assumeno re-run can surface the Problem block the first
      # missing-spec abort hid.
      def specs_without_missing(specs : Array(String), failures : Array(String)) : Array(String)
        missing = missing_specs_from_failures(failures)
        return specs if missing.empty?
        specs.reject { |spec| spec.in?(missing) }
      end

      # Every way loading an enabled repo's repodata fails reaches
      # ansible's dnf module as JUST libdnf's own exception text: the
      # "Failed to download metadata for repo 'x': ..." summary when the
      # repo's repomd.xml 404s (issue #267), and "Cannot find a valid
      # baseurl for repo: x" when the repo is enabled with neither a
      # baseurl nor a mirrorlist (issue #2148 - robertdebock.powertools'
      # "Yum update cache" handler on Rocky 9, where the role's own
      # ini_file created a bare [powertools] section). Both are what
      # update_cache_only()'s and ensure()'s blanket handler report as
      # str(e), so dnf's "Error: " prefix and every warning line it
      # printed first are dropped, and neither carries a failures list at
      # all - not the per-spec failures shape above. The compound
      # `dnf ... || yum ...` prints the line once per package-manager
      # binary (the retry replays the identical failure against the same
      # broken repo), so only the first hit - the task's own dnf attempt
      # - is what ansible's msg holds.
      REPO_LOAD_ERROR_TEXTS = [
        "Failed to download metadata for repo",
        "Cannot find a valid baseurl for repo",
      ]

      # A repo configured skip_if_unavailable=True does NOT fail ansible's
      # dnf module: fill_sack() logs its RepoError as a warning, appends
      # the repo id to its error list, disables the repo and carries on to
      # the module's own verdicts - after the loop it prints one "Ignoring
      # repositories: <ids>" warning naming every repo it skipped. Issue
      # #3550 (khorsmann.kamailio, Rocky 9): the role's kamailio-5.4.0 repo
      # cannot download its repomd.xml, ansible marks `kamailio` missing
      # and fails with its per-spec failures list, while krikri reported
      # the skipped repo's warning line as the fatal metadata msg. A
      # non-skippable repo aborts fill_sack where it is reached, so it is
      # the last metadata error line and has no Ignoring entry; earlier
      # skip warnings may precede it without their Ignoring line ever being
      # printed, which the reverse scan keeps from masking the fatal one.
      def repo_metadata_failure_msg(output : String) : String?
        lines = output.lines.map(&.rstrip)
        ignored = ignored_repo_ids(lines)
        lines.reverse_each do |candidate|
          next unless REPO_LOAD_ERROR_TEXTS.any? { |text| candidate.includes?(text) }
          stripped = repo_load_error_line(candidate)
          repo_id = repo_load_error_repo_id(stripped)
          return stripped unless repo_id && ignored.includes?(repo_id)
        end
        nil
      end

      # The repo ids dnf reported skipping in its "Ignoring repositories:"
      # warning line (one comma-separated list after the per-repo errors).
      private def ignored_repo_ids(lines : Array(String)) : Set(String)
        ids = Set(String).new
        lines.each do |line|
          if match = line.strip.match(/\AIgnoring repositories:\s*(.+)\z/)
            match[1].split(',').each do |id|
              id = id.strip
              ids << id unless id.empty?
            end
          end
        end
        ids
      end

      private def repo_load_error_line(line : String) : String
        stripped = line.strip
        stripped = stripped[7..] if stripped.starts_with?("Error: ")
        stripped.strip
      end

      private def repo_load_error_repo_id(line : String) : String?
        if match = line.match(/\AFailed to download metadata for repo '([^']+)'/)
          match[1]
        elsif match = line.match(/\ACannot find a valid baseurl for repo: (.+)\z/)
          match[1].strip
        end
      end

      # The registered result for that metadata failure: msg = libdnf's
      # own text, results [], rc 1 and NO failures key (the module
      # wrapper only forwards non-empty failures lists - issue #980).
      # Every verdict site that can see a repo-metadata failure in some
      # dnf/yum output reports it through here, so the shape cannot
      # drift between the install batches, the check-mode probes and the
      # verbs whose own CLI output carries the same line (issue #1031).
      def repo_metadata_failure_result(msg : String) : PluginResult
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: 1,
          key_order: DNF_METADATA_FAILURE_ORDER
        )
      end

      # A transaction test that fails (the resolved packages' files
      # conflict with what is already installed) reaches ansible's dnf
      # module as a libdnf exception, never as CLI text: its embedded
      # backend script (module_utils/_embed/dnf.py) lets the exception
      # escape its own error handlers into the blanket `except Exception`,
      # which reports str(e) verbatim as the msg. That text is
      # "Transaction test error:" plus one indented "file ... conflicts
      # with file from package ..." line per conflict - the CLI's own
      # block with the "Error: " prefix and nothing else (issue #1729,
      # ekultails.ansible_role_wine's openldap.i686 against the installed
      # openldap.x86_64 on Rocky 9). The `dnf ... || yum ...` compound
      # prints the block once per binary, so only the first copy is what
      # real reports.
      def transaction_test_failure_msg(output : String) : String?
        lines = output.lines(chomp: false)
        start = lines.index { |line| line.strip.starts_with?("Error: Transaction test error:") }
        return nil unless start
        # The exception's str() keeps the trailing newline its last conflict
        # line carries, and ansible forwards it verbatim - keep the line
        # terminators instead of re-joining trimmed lines.
        block = [lines[start].sub(/\AError: /, "")]
        lines[(start + 1)..].each do |line|
          break if line.lstrip.starts_with?("Error:") || line.strip.empty?
          block << line
        end
        block.join
      end

      # Ansible's dnf module routes every local/remote .rpm FILE through
      # libdnf's add_remote_rpms (_embed/dnf.py _install_remote_rpms),
      # whose except wraps ANY failure as "Error occurred attempting
      # remote rpm operation: <e>" with results=[] and rc=1. A file that
      # is not there is caught before the CLI runs (see
      # RpmPackage#file_spec_missing?), but an existing file libdnf
      # cannot parse fails in the CLI with "Can not load RPM file: <path>."
      # and "Could not open: <path>" - the same libdnf error wrapped by
      # the module (robertdebock.atom, issue #3030). Both emitters build
      # the wrap here so its shape cannot drift between them.
      def remote_rpm_failure_result(path : String) : PluginResult
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Error occurred attempting remote rpm operation: Could not open: #{path}",
          include_empty_msg: true,
          results: [] of String,
          rc: 1,
          key_order: %w[changed msg rc failed]
        )
      end

      def local_rpm_load_failure_result(output : String, file_specs : Array(String)) : PluginResult?
        paths = file_specs.map { |spec| spec.strip.lchop("file://") }.reject(&.empty?)
        output.each_line do |raw|
          stripped = raw.strip
          candidate = if match = stripped.match(/\ACould not open: (.+)\z/)
                        match[1].strip
                      elsif match = stripped.match(/\ACan not load RPM file: (.+?)\.?\z/)
                        match[1].strip
                      end
          next unless candidate
          return remote_rpm_failure_result(candidate) if paths.includes?(candidate)
        end
        nil
      end

      # The registered result for that failure, matching the same embedded
      # script's blanket handler: results [], rc 1 and NO failures key
      # (its dict carries `failures: []`, which the module wrapper only
      # forwards when non-empty), so the shape is the ordinary
      # changed/msg/rc/results one.
      def transaction_test_failure_result(output : String, rc : Int32) : PluginResult?
        msg = transaction_test_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: rc,
          key_order: DNF_METADATA_FAILURE_ORDER
        )
      end

      # The 2.21 dnf module's blanket-handler failure order: msg, results
      # and rc from the embedded script's own dict, `changed` from the
      # module wrapper and `failed` from the controller - with no
      # `failures` key, which the wrapper only forwards when the list is
      # non-empty (issue #932, live-verified against ansible-core 2.21.6
      # on rockylinux:10).
      DNF_UNKNOWN_ERROR_ORDER = %w[msg results rc failed]

      # A transaction whose packages cannot be downloaded reaches ansible's
      # dnf module as dnf.exceptions.DownloadError around
      # base.download_packages() (_embed/dnf.py's one DownloadError catch),
      # reported as "Failed to download packages: {e}" where str(e) is the
      # errmap rendered one "<str(pkg)>: <error>" line per failing package
      # (dnf/exceptions.py DownloadError.errmap2str), with the RESOLVED
      # transaction - "Installed: <nevra>" per install_set package, entries
      # the module appended right after resolve() - in `results`, rc 1 and
      # no failures key (its `failures` is empty, and the wrapper only
      # forwards non-empty lists). The CLI wraps the same error before it
      # raises it (dnf/cli/cli.py: "Error downloading packages:" plus the
      # errmap indented two spaces per line via format.indent_block), so
      # dnf/cli/main.py's ex_Error prints "Error: Error downloading
      # packages:\n  <errmap>". The `dnf ... || yum ...` compound prints
      # the block once per binary; only the first block is what real
      # reports. Captured live against ansible-core 2.21.6 + dnf 4.14 on
      # Rocky 9.9 (issue #3028).
      DOWNLOAD_FAILURE_MARKER = "Error downloading packages:"

      def download_failure_msg(output : String) : String?
        lines = output.lines(chomp: false)
        start = lines.index do |line|
          stripped = line.strip
          stripped == "Error: #{DOWNLOAD_FAILURE_MARKER}" || stripped == DOWNLOAD_FAILURE_MARKER
        end
        return nil unless start
        block = [] of String
        lines[(start + 1)..].each do |line|
          break unless line.starts_with?("  ")
          block << line[2..].chomp
        end
        return nil if block.empty?
        "Failed to download packages: #{block.join("\n")}"
      end

      # The registered result for that failure: the module's own msg and
      # the resolved transaction in `results` (the caller's marking
      # replay - called only once the class matched, so a non-download
      # failure never pays for the probe), rc 1 and no failures key - the
      # same empty-failures fail_json wrapper shape as a bare depsolve
      # error.
      def download_failure_result(output : String, rc : Int32, results : Proc(Array(String))) : PluginResult?
        msg = download_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: results.call,
          rc: rc,
          key_order: DNF_DEPSOLVE_EMPTY_FAILURE_ORDER
        )
      end

      # A staged (commandline) rpm whose signature check says "a key might
      # help" but carries no repo key URL lands in the embedded script's
      # GPG loop as gpgres 1, which calls base._get_key_for_package - and
      # dnf/base.py raises ValueError("Unable to retrieve a key for a
      # commandline package: %s" % po) there for a _from_cmdline package
      # (dnf 4.14's _sig_check_pkg even reports the untrusted-key status as
      # "a key might help" for commandline packages). A ValueError is not a
      # dnf.exceptions.Error, so it escapes the loop's own catch AND the
      # resolve()-only handlers into the script's blanket `except Exception`
      # - the module reports it verbatim as the msg with results [], rc 1
      # and no failures key. The CLI's gpgsigcheck catches the same
      # ValueError and logs its text before raising "GPG check FAILED", so
      # the CLI prints the ValueError line (no "Error: " prefix) followed by
      # "Error: GPG check FAILED". Captured live against ansible-core 2.21.6
      # + dnf 4.14 on Rocky 9.9 (issue #3028).
      COMMANDLINE_KEY_ERROR_PREFIX = "Unable to retrieve a key for a commandline package: "

      def commandline_key_failure_msg(output : String) : String?
        output.each_line do |line|
          stripped = line.strip
          return stripped if stripped.starts_with?(COMMANDLINE_KEY_ERROR_PREFIX)
        end
        nil
      end

      # The registered result for that failure - the blanket handler's own
      # shape (see DNF_UNKNOWN_ERROR_ORDER).
      def commandline_key_failure_result(output : String, rc : Int32) : PluginResult?
        msg = commandline_key_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: rc,
          key_order: DNF_UNKNOWN_ERROR_ORDER
        )
      end

      # Every dnf exception the embedded script does NOT classify itself
      # (its blanket `except Exception`) reaches the module as str(e)
      # verbatim - and dnf/cli/main.py's ex_Error prints exactly that text
      # after "Error: " for the same exception. So the CLI's final
      # "Error: <text>" line IS the msg ansible reports, with results [],
      # rc 1 and no failures key (the blanket dict's `failures: []` is
      # dropped by the module wrapper). This is the last-resort twin of
      # repo_metadata_failure_msg/transaction_test_failure_msg for the
      # classes no dedicated parser claims - "Some packages from local
      # repository have incorrect checksum" and "Could not run
      # transaction." captured live against ansible-core 2.21.6 + dnf 4.14
      # on Rocky 9.9 (issue #3028). The LAST "Error: " line wins: earlier
      # ones can be log lines that merely look like it (fill_sack's
      # skip_if_unavailable warning, the transaction-check banner), and the
      # `dnf ... || yum ...` compound's two copies carry the same text.
      # Two CLI-only aggregate texts are never claimed: gpgsigcheck's
      # "GPG check FAILED" and the failed-transaction "Transaction failed"
      # raise are both dnf-CLI spellings ansible's module never reports
      # (its own GPG/transaction failures carry different, already-parsed
      # shapes), so an output none of those parsers claimed keeps its raw
      # fallback rather than inventing this shape for them.
      GENERAL_ERROR_LINE_EXCLUDES = ["GPG check FAILED", "Transaction failed"]

      def blanket_error_failure_msg(output : String) : String?
        msg = nil
        output.each_line do |line|
          stripped = line.strip
          next unless stripped.starts_with?("Error: ")
          text = stripped.lchop("Error: ").strip
          next if text.empty? || text.in?(GENERAL_ERROR_LINE_EXCLUDES)
          msg = text
        end
        msg
      end

      # The registered result for that general failure - the blanket
      # handler's own shape (see DNF_UNKNOWN_ERROR_ORDER).
      def blanket_error_failure_result(output : String, rc : Int32) : PluginResult?
        msg = blanket_error_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: rc,
          key_order: DNF_UNKNOWN_ERROR_ORDER
        )
      end

      # dnf5's transaction-level GPG check (libdnf5
      # Transaction.check_gpg_signatures) fails with the module's own
      # wording - ansible's dnf5 module reports
      # "Failed to validate GPG signatures: <problems>" where <problems>
      # is the libdnf5 problem strings joined by "," with NO space
      # (dnf5.py's ERROR_GPG_CHECK branch: fail_json(msg=, failures=[],
      # rc=1) - an EXPLICIT empty failures key, unlike every dnf4 shape,
      # and no results key). Each problem is the "OpenPGP check for
      # package \"<nevra>\" (<file>) from repo \"<repo>\" has failed:
      # <reason>" line (libdnf5's transaction problem template; the
      # reasons are "The repository does not have any OpenPGP keys
      # configured.", "Public key is not installed.", "The signature is
      # valid, but the key is not trusted.", "The package is not signed."
      # and "Public key import failed."), which the dnf5 CLI prints one
      # per line under its "Transaction failed: Signature verification
      # failed." marker (transaction_result_to_string of the ERROR_GPG_CHECK
      # run result) - the CLI's lines and the module's problem strings are
      # byte-identical. Captured live against ansible-core 2.21.6's dnf5
      # module and dnf5 5.4.9's CLI (issue #3028).
      DNF5_GPG_FAILURE_MARKER   = "Transaction failed: Signature verification failed."
      DNF5_GPG_PROBLEM_PREFIX   = "OpenPGP check for package "
      DNF5_GPG_FAILURE_MSG_HEAD = "Failed to validate GPG signatures: "

      def dnf5_gpg_signature_failure_msg(output : String) : String?
        return nil unless output.each_line.any? { |line| line.strip == DNF5_GPG_FAILURE_MARKER }
        problems = [] of String
        output.each_line do |line|
          stripped = line.strip
          problems << stripped if stripped.starts_with?(DNF5_GPG_PROBLEM_PREFIX)
        end
        return nil if problems.empty?
        "#{DNF5_GPG_FAILURE_MSG_HEAD}#{problems.join(",")}"
      end

      # The registered result for that failure: the module's fail_json
      # kwargs order (failures, rc) plus fail_json's failed/msg update -
      # with the EXPLICIT empty failures key dnf5.py passes and no results
      # key at all.
      DNF5_GPG_FAILURE_ORDER = %w[failures rc failed msg]

      def dnf5_gpg_signature_failure_result(output : String, rc : Int32) : PluginResult?
        msg = dnf5_gpg_signature_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          failures: [] of String,
          rc: rc,
          key_order: DNF5_GPG_FAILURE_ORDER
        )
      end

      # The last-resort classification for a failed install/update batch:
      # ansible's dnf module reports these classes in its own shapes (the
      # dnf5 GPG check, the DownloadError catch and the blanket handler),
      # never a raw CLI dump - so a caller's raw-dump fallback is only for
      # output none of them claims. `results` answers the resolved
      # transaction the download class reports; it is a lazy proc so the
      # caller's marking replay only runs for that one class (the #2973/
      # #2994 redundant-probe rule).
      def last_resort_failure_result(output : String, rc : Int32, results : Proc(Array(String))) : PluginResult?
        dnf5_gpg_signature_failure_result(output, rc) ||
          download_failure_result(output, rc, results) ||
          commandline_key_failure_result(output, rc) ||
          malformed_lock_failure_result(output, rc) ||
          blanket_error_failure_result(output, rc)
      end

      # dnf.lock.ProcessLock raises LockError with this two-line text when
      # the metadata lock file holds non-integer bytes; the CLI prints the
      # same two lines and exits 200, while the embedded script's blanket
      # handler forwards str(e) as msg with results [] and rc 1 (no
      # failures key).
      def malformed_lock_failure_msg(output : String) : String?
        lines = output.lines.map(&.rstrip)
        idx = lines.index { |line| line.strip.starts_with?("Malformed lock file found: ") }
        return nil unless idx
        block = [lines[idx].strip.lchop("Error: ").strip]
        lines[(idx + 1)..].each do |line|
          stripped = line.strip
          break if stripped.empty? || stripped.starts_with?("Malformed lock file found: ")
          block << stripped
        end
        block.join("\n")
      end

      def malformed_lock_failure_result(output : String, rc : Int32) : PluginResult?
        msg = malformed_lock_failure_msg(output) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: 1,
          key_order: DNF_METADATA_FAILURE_ORDER
        )
      end

      # The registered result for a transaction the resolved goal turned
      # into that rpm refused to run to the end - a package whose
      # %pre/%post scriptlet exited nonzero is the usual cause. Ansible's
      # module extends its `failures` list with the transaction's own
      # output (`failures.extend(transaction.output())` after
      # base.do_transaction, _embed/dnf.py) and then raises
      # INSTALL_FAILURE_MSG, so the fatal carries the scriptlet's text in
      # `failures` and the resolved install set - which it had appended
      # before the transaction ran - in `results`. Issue #2425
      # (lean_delivery.elasticsearch, Rocky 9): the elasticsearch %prein
      # scriptlet's "could not find java; set JAVA_HOME" plus rpm's own
      # "error: %prein(...) scriptlet failed" line, where this engine
      # dumped the CLI's whole transaction table.
      #
      # The CLI interleaves dnf's progress lines with the transaction's
      # raw output inside its "Running transaction" section, so the
      # scriptlet text is what in that section is not a progress line; the
      # CLI's trailing "Failed:" block names the packages for the operator
      # and is no part of the module's output. nil when no transaction ran
      # (nothing to extract) or nothing outside the progress lines was
      # printed, so the caller keeps its raw-dump fallback.
      def failed_transaction_result(stdout : String, stderr : String, rc : Int32) : PluginResult?
        combined = stdout + "\n" + stderr
        return nil unless combined.includes?(TRANSACTION_FAILED_MARKER) || combined.each_line.any? { |line| SCRIPTLET_FAILED_LINE.matches?(line.strip) }

        lines = transaction_region_lines(stdout)
        failures = lines.reject { |line| TRANSACTION_PROGRESS_LINE.matches?(line) }
        return nil if failures.empty?

        PluginResult.new(
          changed: false,
          failed: true,
          msg: INSTALL_FAILURE_MSG,
          include_empty_msg: true,
          failures: failures,
          results: transaction_install_nevras(lines),
          rc: rc,
          key_order: DNF_FAILED_TRANSACTION_ORDER
        )
      end

      # dnf's own wording for a transaction rpm refused to run to the end.
      TRANSACTION_FAILED_MARKER = "Error: Transaction failed"

      # dnf's "Running transaction" header, the section it prints the
      # transaction's own output in.
      TRANSACTION_RUNNING_MARKER = "Running transaction"

      # The CLI's tail block naming the packages the transaction failed on.
      TRANSACTION_FAILED_BLOCK_MARKER = "Failed:"

      # rpm's diagnostic for a scriptlet that exited nonzero - the line
      # dnf's transaction log always carries for that failure.
      SCRIPTLET_FAILED_LINE = /\Aerror: %[a-z]+\(.*\) scriptlet failed, exit status \d+\z/

      # One of dnf's per-package progress lines: "<Action> : <nevra> 1/2".
      # Only the label is required: a removal's "Cleanup :" loses its
      # counter in some dnf4 output modes.
      TRANSACTION_PROGRESS_LINE = /\A(?:Installing|Upgrading|Downgrading|Reinstalling|Obsoleting|Erasing|Removing|Cleanup|Preparing|Running scriptlet|Verifying)\s*:/

      # The same lines for the actions whose package ansible lists in
      # `results` ("Installed: <nevra>" - install_set, which an upgrade
      # transaction fills with the versions it moves to as well). dnf
      # names the package by the same NEVRA string the module's
      # str(package) produces.
      TRANSACTION_RESULT_NEVRA = /\A(?:Installing|Upgrading|Downgrading|Reinstalling|Running scriptlet|Verifying)\s*:\s*(\S+) +\d+\/\d+\z/

      private def transaction_region_lines(stdout : String) : Array(String)
        lines = [] of String
        in_transaction = false
        stdout.each_line do |raw|
          line = raw.strip
          unless in_transaction
            in_transaction = true if line == TRANSACTION_RUNNING_MARKER
            next
          end
          break if line == TRANSACTION_FAILED_BLOCK_MARKER
          lines << line unless line.empty?
        end
        lines
      end

      private def transaction_install_nevras(lines : Array(String)) : Array(String)
        nevras = [] of String
        lines.each do |line|
          next unless m = line.match(TRANSACTION_RESULT_NEVRA)
          nevra = m[1]
          nevras << "Installed: #{nevra}" unless nevras.includes?("Installed: #{nevra}")
        end
        nevras
      end

      # Ansible's dnf module resolves a requested GROUP spec (a leading
      # `@`) against the comps data BEFORE any transaction and, when the
      # group/environment is unknown, raises its own "No group <spec>
      # available." (group_spec is name[1:].strip) via a fail_json whose
      # empty failures list is dropped - so the result is msg/results/rc
      # only, no `failures` key. dnf's own CLI names the same condition
      # differently ("Module or Group '<name>' is not available." then
      # "Error: Nothing to do.", exit 1), so a group the repos don't
      # define used to fall through to the generic "Failed to install
      # packages" raw-output dump instead of matching ansible (issue #958,
      # AAROC.CODE-RADE-container). dnf prints one line per unknown group;
      # ansible raises on the first, so the first wins.
      def group_not_available_msg(output : String) : String?
        output.each_line do |line|
          if m = line.strip.match(/Module or Group '(.+)' is not available\.\z/)
            return "No group #{m[1]} available."
          end
        end
        nil
      end

      # Ansible's dnf module checks the signature of a remote/local .rpm
      # itself before the transaction and fails with a module-level
      # "Failed to validate GPG signature for <nevra>: <libdnf error>"
      # (issues #60, #1673) instead of the CLI's generic install failure.
      # The CLI output carries both pieces: the libdnf key error and
      # "Failing package is: <nevra>". A package that carries no signature
      # at all fails with "Package <file> is not signed" instead of the
      # missing-public-key text, and still names the failing rpm only
      # through the transaction table's @commandline row.
      #
      # Issue #2035 (sbaerlocher.do-agent, Rocky 9): a repo key that rpm
      # refuses to import at all raises dnf's own "Key import failed
      # (code N)", which dnf decorates with the failing nevra and the
      # repo's configured key URLs (_prov_key_data) - so the exception's
      # str, and therefore ansible's msg, is that whole two-line text.
      # The CLI prints the same text, but buried under libdnf/rpm's
      # "Importing GPG key ..."/"warning: Signature not supported" log
      # lines, which are not part of the exception.
      #
      # Issue #2244 (mrlesmithjr.influxdb, Rocky 9): a repo package whose
      # key sits in the rpmdb without verifying it makes dnf's key lookup
      # raise "The GPG keys listed for the "<repo>" repository are already
      # installed but they are not correct for this package.", which
      # ansible's dnf module forwards for its own first package of that
      # repo. The CLI reports the same text against ITS first package
      # (its download order puts a weak dependency ahead of the package
      # that pulled it in), so the failing nevra has to come from the
      # requested spec instead: dnf's module walks
      # base.transaction.install_set, where libsolv lists the user's own
      # packages ahead of their dependencies.
      #
      # The msg spells the package the way str(package) does:
      # name-[epoch:]version-release.arch with the epoch kept when nonzero
      # (issue #3010's "wireguard-dkms-1:1.0.20220627-1.el7.noarch"), and
      # the <libdnf error> half is either the decorated exception text of a
      # key-import attempt (gpgres 1: "<key error>. Failing package is:
      # <str(po)>\n GPG Keys are configured as: <urls>", _prov_key_data in
      # dnf/base.py) or _sig_check_pkg's own one-line error (gpgres 2,
      # fatal: "Problem opening package <file>", "Package <file> is not
      # signed" or "Public key for <file> is not installed" - each naming
      # the package FILE, basename of localPkg(), no epoch).
      #
      # The CLI (dnf/cli/cli.py's gpgsigcheck) walks its own package order
      # and prints one entry per failing package, so the entry ansible
      # raised on is picked the way pick_gpg_failure does it: the entry
      # whose nevra answers a requested spec, in request order, else the
      # first entry printed.
      private def gpg_validation_failure_msg(output : String, requested : Array(String)) : String?
        failures = gpg_failure_candidates(output)
        if chosen = pick_gpg_failure(failures, requested)
          if chosen.decorated
            # The repo-level "already installed but they are not correct"
            # text belongs to a package of the repo whose key state raised
            # it, so only a block configured with the same key URLs may
            # lend it to the chosen package.
            repo_level = failures.find do |failure|
              failure.decorated && failure.key_error.starts_with?(GPG_KEY_NOT_CORRECT) &&
                failure.key_urls == chosen.key_urls
            end
            return gpg_failure_msg(chosen.nevra, repo_level.key_error, repo_level.key_urls) if repo_level

            return gpg_failure_msg(chosen.nevra, chosen.key_error, chosen.key_urls)
          end
          return "Failed to validate GPG signature for #{chosen.nevra}: #{chosen.key_error}"
        end
        # Exotic shapes no per-line pattern claims (a "Key import failed"
        # text whose decoration wrapped) keep the historical whole-output
        # reading.
        key_err = key_error_text(output) || return nil
        nevra = output.match(/Failing package is:\s*(\S+)/).try(&.[1]) || commandline_nevra(output)
        return nil unless nevra
        "Failed to validate GPG signature for #{nevra}: #{key_err}"
      end

      # One package's GPG failure as the CLI prints it: the nevra ansible
      # names the package by, the <error> half of its msg, and whether that
      # half is the decorated key-import text (rendered with the decoration
      # re-attached from its parsed pieces) or a fatal check's bare line.
      private record GpgFailure, key_error : String, nevra : String, key_urls : String, decorated : Bool

      GPG_KEY_NOT_CORRECT = "The GPG keys listed for the "

      GPG_NOT_CORRECT_TAIL = "Check that the correct key URLs are configured for this repository."

      # Every GPG failure entry in output order, decorated key-import
      # blocks and fatal bare lines alike - the CLI's gpgsigcheck prints
      # one entry per failing package in its own package order.
      private def gpg_failure_candidates(output : String) : Array(GpgFailure)
        failures = [] of GpgFailure
        lines = output.lines
        lines.each_with_index do |line, i|
          # A key-import failure prints the decorated exception text:
          # "<key error>. Failing package is: <nevra>" with the repo's
          # configured key URLs on the line below.
          if m = line.match(/(.*)\. Failing package is: (\S+)\z/)
            urls = lines[i + 1]?.try(&.match(/\A GPG Keys are configured as: (.*)\z/)).try(&.[1])
            if urls
              key_error = m[1]
              # "not correct" is the one key error dnf prints over two lines,
              # its first half on the line above the decoration.
              if key_error == GPG_NOT_CORRECT_TAIL && i > 0 && lines[i - 1].starts_with?(GPG_KEY_NOT_CORRECT)
                key_error = "#{lines[i - 1]}\n#{key_error}"
              end
              failures << GpgFailure.new(key_error: key_error, nevra: m[2], key_urls: urls, decorated: true)
              next
            end
          end
          if bare = bare_gpg_failure(output, line)
            failures << bare
          end
        end
        failures
      end

      # A fatal _sig_check_pkg error - the one-line <file>-naming text
      # ansible forwards as gpgerr verbatim. The #60 shape decorates that
      # same line with ". Failing package is:" only (no key URLs line),
      # where ansible's msg still carries the bare text.
      private def bare_gpg_failure(output : String, line : String) : GpgFailure?
        line = line.strip
        if line.starts_with?("Problem opening package ")
          file = line.lchop("Problem opening package ")
          return nil unless file.ends_with?(".rpm")
          return bare_failure_result(output, line, "Problem opening package #{file}", file, stem_fallback: true)
        end
        if m = line.match(/(Package (\S+\.rpm) is not signed)/)
          return bare_failure_result(output, line, m[1], m[2], stem_fallback: false)
        end
        if m = line.match(/(Public key for (\S+) is not installed)/)
          return bare_failure_result(output, line, m[1], m[2], stem_fallback: false)
        end
        nil
      end

      # The bare failure's nevra: the same line's "Failing package is:"
      # decoration when it carries one (issue #60's shape), else the
      # package named by the transaction-table row the file stem matches
      # (a repo package's file is name-version-release.arch.rpm), else the
      # @commandline row (a staged file's name is arbitrary), else - for
      # "Problem opening package" only, whose historical shape always
      # reported something - the bare stem.
      private def bare_failure_result(output : String, line : String, text : String, file : String, stem_fallback : Bool) : GpgFailure?
        stem = file.ends_with?(".rpm") ? file.rchop(".rpm") : file
        nevra = line.match(/Failing package is: (\S+)/).try(&.[1]) ||
                transaction_table_nevra(output, stem) ||
                commandline_nevra(output) ||
                (stem_fallback ? stem : nil)
        return nil unless nevra
        GpgFailure.new(key_error: text, nevra: nevra, key_urls: "", decorated: false)
      end

      private def pick_gpg_failure(failures : Array(GpgFailure), requested : Array(String)) : GpgFailure?
        requested.each do |spec|
          failures.each do |failure|
            return failure if failure.nevra.starts_with?(spec)
          end
        end
        failures.first?
      end

      private def gpg_failure_msg(nevra : String, key_error : String, key_urls : String) : String
        "Failed to validate GPG signature for #{nevra}: #{key_error}" \
        ". Failing package is: #{nevra}\n GPG Keys are configured as: #{key_urls}"
      end

      # The <libdnf error> half of that msg, in the shapes ansible's dnf
      # module forwards it: the signature checks report one line, a key
      # import failure reports the decorated multi-line text.
      private def key_error_text(output : String) : String?
        if m = output.match(/(Public key for \S+ is not installed)/)
          m[1]
        elsif m = output.match(/(Package \S+\.rpm is not signed)/)
          m[1]
        else
          output.match(/Key import failed \(code \d+\)\. Failing package is: \S+\n GPG Keys are configured as: .*/).try(&.[0])
        end
      end

      # The transaction table prints each package's name, arch and
      # [epoch:]version-release; matching the downloaded file's
      # name-version-release.arch stem recovers the epoch ansible reports
      # (a repo package's cached file name carries no epoch). A long
      # package name wraps onto its own line ahead of the arch and version
      # columns.
      private def transaction_table_nevra(output : String, stem : String) : String?
        lines = output.lines
        lines.each_with_index do |line, i|
          tokens = line.split
          next if tokens.empty?
          candidates = [{tokens[0]?, tokens[1]?, tokens[2]?}]
          if i > 0 && (prev = lines[i - 1].split).size == 1
            candidates << {prev[0]?, tokens[0]?, tokens[1]?}
          end
          candidates.each do |name, arch, ver|
            next unless name && arch && ver
            next unless ver.includes?('-')
            version = ver.sub(/^0:/, "")
            next unless "#{name}-#{version.sub(/^\d+:/, "")}.#{arch}" == stem
            return "#{name}-#{version}.#{arch}"
          end
        end
        nil
      end

      # dnf 4.14 (EL9) never prints "Failing package is:" for a fatal
      # check; a staged .rpm only shows up as an "@commandline" row of the
      # transaction table (name, arch, [epoch:]version-release), and a long
      # name wraps onto its own line. Ansible renders that package the way
      # str(package) spells it - name-[epoch:]version-release.arch with the
      # epoch kept when nonzero (issue #3010), only a zero epoch dropped.
      private def commandline_nevra(output : String) : String?
        lines = output.lines
        lines.each_with_index do |line, i|
          tokens = line.split
          cmd = tokens.index("@commandline")
          next unless cmd
          if cmd == 3
            name, arch, ver = tokens[0], tokens[1], tokens[2]
          elsif cmd == 2 && i > 0 && (prev = lines[i - 1].split).size == 1
            name, arch, ver = prev[0], tokens[0], tokens[1]
          else
            next
          end
          return "#{name}-#{ver.sub(/^0:/, "")}.#{arch}"
        end
        nil
      end

      private def parse_line(stripped : String, add : Proc(String, Nil)) : Nil
        return if stripped.empty?
        if m = stripped.match(/All matches were filtered out by (?:modular|exclude) filtering for argument: (.+)\z/)
          add.call("#{m[1]} #{stripped}")
        elsif m = stripped.match(/No match for argument: (.+)\z/)
          add.call("No package #{m[1]} available.")
        elsif m = stripped.match(/Error: Unable to find a match: (.+)\z/)
          # dnf4 space-joins the unresolved specs in its summary line
          # ("Error: Unable to find a match: foo bar"), while the
          # per-argument "No match for argument:" lines above already
          # carry each spec verbatim; the split keeps both shapes
          # yielding one entry per spec (re-expanded per requested
          # occurrence by the caller when it can supply the list).
          m[1].split(/\s+/).each { |spec| add.call("No package #{spec} available.") }
        end
      end
    end
  end
end
