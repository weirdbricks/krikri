require "system/user"
require "system/group"
require "./plugin_helpers/getfqdn"

# Shared transcript handling for the divergence regression corpus.
#
# A corpus case records ONE transcript per divergence: what real
# ansible-playbook printed, normalized so it can be compared against what
# krikri-playbook prints for the same case in a different scratch directory.
# Both sides go through this module - the capture tool
# (`bin/krikri-capture-case`) writes `expected.out` with it, and the replay
# spec (`test/integration/divergence_corpus_test.cr`) reads/replays through it
# - so the two can never drift into different placeholder spellings, stream
# orderings or failure reports.
module Krikri
  module DivergenceTranscript
    # What a case's scratch directory is rewritten to. The scratch path, the
    # order of convert_bool's boolean enumeration, the values of command/shell's
    # three timing fields, the stamp in npm's own debug-log file name, apt's
    # cache_update_time, copy's random content-staging path, rsync's racy
    # sender error classification and the recording machine's name in a
    # missing-library message below are the only normalized things; everything
    # else in a transcript has to match byte for byte.
    WORK = "<WORK>"

    # command/shell report `start`/`end`/`delta`, and all three are the wall
    # clock at each engine's OWN run moment: two runs of real ansible disagree
    # on them exactly like the two engines do, so a case whose transcript
    # carries a failed (or otherwise printed) command result could never match
    # without this. The round harness masks the same three fields as `<TIME>`.
    # The ISO-8601 `T` spelling with a UTC offset (reboot's `start` stamp,
    # issue #2556) masks the same way - only the digits are noise, the key,
    # its quoting and the value's format keep comparing.
    # Keys, quoting and the value's format stay in the transcript; only the
    # per-run numbers are replaced. A registered result dumped through
    # `{{ r | to_json }}` reaches the transcript as a JSON string, where
    # every quote of the nested dict is backslash-escaped (`\"start\":`),
    # so the optional leading backslash on each quote covers both spellings.
    TIMING_FIELD = /(\\?["'](?:start|end|delta)\\?["']: \\?["'])(?:\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:?\d\d)?|(?:\d+ days?, )?\d+:\d\d:\d\d(?:\.\d+)?)(\\?["'])/
    TIME         = "<TIME>"

    # convert_bool builds "Valid booleans include:" by iterating a Python
    # frozenset, so its order is randomized per module process (string hash
    # randomization): two consecutive real ansible runs of the same play
    # already disagree byte for byte. Only the ORDER is noise - membership is
    # part of the message - so the members are sorted into one deterministic
    # order for the recording and every replay. Only the repr'd members are
    # captured: a JSON fatal line continues after the list, and its closing
    # `"}` must stay outside the sort. The lookahead likewise accepts the
    # escaped quote of a JSON string nested inside a registered failure's
    # debug dump (2572's selinux bool cases), where the list ends at `\"`
    # rather than a bare `" - the same situation HASH_ALGORITHM_LIST
    # already handled.
    BOOLEAN_ENUMERATION = /(Valid booleans include: )((?:'[^']*'|True|False|\d+(?:\.\d+)?)(?:, (?:'[^']*'|True|False|\d+(?:\.\d+)?))*)(?=\n|\\?"|\z)/

    # _post_validate_debugger lists its choices out of a frozenset too, so
    # the order differs between two real runs of the same playbook.
    DEBUGGER_CHOICE_LIST = /(is not a valid value for debugger\. Must be one of )((?:always|never|on_failed|on_skipped|on_unreachable)(?:, (?:always|never|on_failed|on_skipped|on_unreachable))*)/

    # digest_from_file builds "Available algorithms: ..." by joining
    # AVAILABLE_HASH_ALGORITHMS, a dict built by iterating
    # hashlib.algorithms_available (a set), so its order is randomized
    # per module process exactly like the boolean enumeration above -
    # two consecutive real runs of an unknown-algorithm get_url already
    # disagree byte for byte. Only the ORDER is noise - membership is
    # part of the message - so the bare algorithm names are sorted the
    # same way. Anchored on the wording so an ordinary comma list
    # elsewhere is never reordered. The lookahead also accepts the
    # escaped quote of a JSON string nested inside another result's
    # debug dump (a registered failure printed by a later debug task),
    # where the list ends at `\"` rather than a bare `"`.
    HASH_ALGORITHM_LIST = /(Available algorithms: )([a-z0-9_]+(?:, [a-z0-9_]+)*)(?=\n|\\?"|\z)/

    # rsync's sender classifies the SAME dead ssh as either "unexplained error
    # (code 255)" when it sees the child's exit status, or "error in rsync
    # protocol data stream (code 12)" when its next write hits the already
    # closed pipe first. Which one wins is a race inside rsync between wait()
    # and EPIPE, so two real ansible runs of issue #2669's case disagree on it
    # exactly like a replay does. Only the classification and its code are
    # noise: the "rsync error:" prefix, the io.c location, the sender version
    # and every other rsync failure (code 23's "some files/attrs were not
    # transferred", for example) still compare.
    RSYNC_SENDER_RACE       = /(rsync error: )(?:unexplained error \(code 255\)|error in rsync protocol data stream \(code 12\))(?= at )/
    RSYNC_SENDER_RACE_LABEL = "<RSYNC_SENDER_ERROR>"

    # `-vvv` prints ansible's own environment banner, whose install paths and
    # bundled-library versions describe the MACHINE the recording ran on (a
    # site-packages vs dist-packages ansible, its PyYAML build). Those lines
    # are not the engine's behaviour, so they are masked: a case that needs
    # -vvv for its per-source "Parsed ... plugin" lines must replay on any
    # controller (issue #2722).
    ANSIBLE_MODULE_LOCATION = /(ansible python module location = )[^\n]*/
    ANSIBLE_EXECUTABLE      = /(executable location = )[^\n]*/
    ANSIBLE_PYYAML          = /(pyyaml version = )[^\n]*/
    ANSIBLE_ENV_VALUE       = "<ANSIBLE_ENV>"

    # The failed result's own rc is that same child status, so it races with
    # the message above. Mask it only on the result line whose msg has already
    # been reduced to RSYNC_SENDER_RACE_LABEL; any other rc keeps comparing.
    RSYNC_SENDER_RC       = /(rsync error: <RSYNC_SENDER_ERROR> at io\.c\(\d+\) \[sender=[^\]]+\]\\n", )"rc": (?:12|255)/
    RSYNC_SENDER_RC_LABEL = "<RSYNC_SENDER_RC>"

    # npm names its debug log after the wall-clock moment it started
    # (`$HOME/.npm/_logs/<stamp>-debug-0.log`) and repeats that path in the
    # failure's msg, stderr and stderr_lines, so two runs of EITHER engine
    # disagree on it (issue #1970: two real ansible runs printed
    # `...T08_30_32_869Z` and `...T09_29_21_959Z` while every other byte of the
    # task matched). Only the stamp inside an `_logs/` file name is replaced:
    # the directory, the `-debug-<n>.log` suffix and the wording around it stay
    # in the transcript, which is what still catches a wrong log path.
    NPM_LOG_STAMP = /(\.npm\/_logs\/)\d{4}-\d\d-\d\dT\d\d_\d\d_\d\d_\d+Z(?=-debug-)/
    NPM_LOG_TIME  = "<NPM_LOG_TIME>"

    # apt's module reports `cache_update_time`, the mtime of the host's own apt
    # package cache, on every result it prints. A recording could only replay
    # where that cache still carried the recorded mtime: package-list updates
    # move it, so issue #2289's case diverged on this value alone (3295 bytes
    # against 3295 bytes) long after it was recorded. Only the integer after
    # that JSON key is replaced; the key, its quoting and the rest of the
    # result still have to match.
    APT_CACHE_TIME  = /"cache_update_time": \d+/
    APT_CACHE_STAMP = %("cache_update_time": <APT_CACHE_TIME>)

    # copy's content staging file (issue #2050): DEFAULT_LOCAL_TMP is a fresh
    # `ansible-local-<pid><rnd>` per process and the file inside it is a
    # tempfile.mkstemp(prefix='.') name, so the whole staged path is drawn at
    # random on every run - two real ansible runs disagree on it exactly like
    # the two engines do. A copy whose content value is falsy heads its diff
    # with this file (see CopyPlugin#content_diff_after_header); the rest of
    # the hunk, the dest and the source text still have to match.
    STAGED_CONTENT_TEMPFILE = /ansible-local-[a-z0-9_]+\/\.[a-z0-9_]{8}(?![a-z0-9_])/
    STAGED_CONTENT_RND      = "ansible-local-<RND>/.<RND>"

    # The staged file a `validate:` command is handed (issue #2482): the copy
    # module's source is staged as
    # `<home>/.ansible/tmp/ansible-tmp-<time>-<pid>-<rnd>/.source<dest-ext>`,
    # and whichever file a module actually ran is named in the failure's `cmd`
    # (run_command echoes the argv it exec'd). Both engines name it randomly
    # and per run, and krikri stages under its own
    # `<dir>/.krikri-playbook-<module>-<hex>.tmp` names, so each side's is
    # replaced by one shared token: the command's words, its quoting and every
    # result key around it still have to match.
    STAGED_VALIDATE_ANSIBLE = /[^\s"',]*\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/\.source[^\s"',]*/
    STAGED_VALIDATE_KRIKRI  = /[^\s"',]*\/\.krikri-playbook-[a-z]+-[0-9a-f]+\.tmp/
    STAGED_VALIDATE_PATH    = "<VALIDATE_TMP>"

    # Ansible's per-task staging directory (issue #2314): the shell plugin's own
    # mkdtemp dir is named `ansible-tmp-<time.time()>-<pid>-<rand48>`, so both
    # the name and the staged `source` file inside it are drawn at random on
    # every run - by either engine. It sits under the configured remote_tmp
    # (~/.ansible/tmp by default, but ANSIBLE_REMOTE_TMP/ansible.cfg can move
    # that base, issue #3749), so only the directory name after any separator
    # is replaced: the configured base, the staged basename and every message
    # around it still have to match.
    STAGED_ANSIBLE_TMP = /(\/)ansible-tmp-[\d.]+-\d+-\d+(?=\/)/
    STAGED_ANSIBLE_RND = "\\1ansible-tmp-<RND>"

    # A failed tmpdir creation command names its generated directory three
    # times, including once in the final `echo ansible-tmp-...=...` with no
    # trailing separator. Normalize all occurrences of the same exact name so
    # the stable command wording remains comparable while its time/pid/random
    # components stay volatile.
    STAGED_ANSIBLE_TMP_NAME     = /ansible-tmp-\d+\.\d+-\d+-\d+/
    STAGED_ANSIBLE_TMP_NAME_RND = "ansible-tmp-<RND>"

    # fetch_file's staged download (issue #3557): the URL download apt's
    # `deb:` / dnf's remote-rpm paths install from is named
    # `<stem><rand8><ext>` (tempfile.NamedTemporaryFile under the module
    # tmpdir above), and apt's `dpkg ... -i <path> failed` message quotes
    # it verbatim - the 8 random characters differ on every run of either
    # engine. real stages the file in its module tmpdir, which
    # STAGED_ANSIBLE_TMP already collapses; only the suffix is replaced
    # here, so the stem, the `.deb`/`.rpm` suffix and both messages around
    # it still compare, and a path outside the module tmpdir (a local
    # `deb:` path the role names itself) is untouched.
    FETCH_FILE_RAND8 = %r{(\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/[^\s"']*?)[a-z0-9_]{8}(\.(?:deb|rpm))(?![a-z0-9_])}

    # atomic_move's sibling stage tempfile (basic.py's
    # tempfile.mkstemp(prefix=b'.ansible_tmp', suffix=b_dest_basename)): the
    # 8-character random middle differs every run of either engine and is
    # echoed in the unwritable-destination OSError (issue #3963). Only the
    # random middle is masked - the prefix, destination basename and wording
    # around it still compare.
    ATOMIC_MOVE_STAGE_RAND = /(\.ansible_tmp)[a-z0-9_]{8}/

    # tempfile.mkstemp(dir=module.tmpdir)'s default "tmp" + 8 random chars
    # (issue #3964): an atomic_move crash names the staged source, so the
    # per-run basename inside the already-masked ansible-tmp dir moves
    # between runs of either engine. The "tmp" prefix and the surrounding
    # paths/messages still compare.
    MODULE_TMPFILE     = /(\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/)tmp[a-z0-9_]{8}(?![a-z0-9_])/
    MODULE_TMPFILE_RND = "\\1tmp<RND>"

    # Ansible's per-module ansiballz payload directory (issue #3120): the
    # wrapper stages the module payload in
    # `tempfile.mkdtemp(prefix='ansible_<module>_payload_')` under the
    # TARGET's temp dir, so a missing-library traceback real builds from
    # inside the payload names it
    # (`/tmp/ansible_community.general.redis_payload_<rnd>/ansible_community.general.redis_payload.zip/...`)
    # and two runs of the SAME engine disagree on the random suffix - and
    # on the temp dir above it, which the suite's own per-run TMPDIR
    # re-points at a scratch tree. krikri counterfeits the same name shape
    # (Krikri.ansiballz_payload_dir) with its own random draw, so exactly
    # the payload directory collapses to one token here; the
    # `ansible_<module>_payload.zip` basename, the frame's inner path, its
    # line number and the error line all keep comparing.
    ANSIBLE_PAYLOAD_DIR = %r{[^\s"']*/ansible_[a-z0-9._-]+_payload_[a-z0-9_]{8}(?=/ansible_[a-z0-9._-]+_payload\.zip)}
    ANSIBLE_PAYLOAD_RND = "<PAYLOAD>"

    # The home that directory sits under is the passwd entry's, not $HOME
    # (ShellBase.expand_user: "We just ignore $HOME"), so real stages under the
    # capturing user's real home while a replay's scratch HOME sends krikri's
    # copy somewhere else. Masked for the same reason as HOST below: a
    # committed recording that kept the name could only replay where it was
    # captured.
    STAGED_ANSIBLE_HOME = /[^\s"',]+(?=\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/)/
    ANSIBLE_HOME        = "<ANSIBLE_HOME>"

    # Ansible's missing_required_lib text names the target's own machine
    # (`platform.node()`) and the module interpreter's sys.executable, and both
    # engines report the same pair on the same machine - but a committed
    # recording that keeps the name could only replay where it was captured,
    # not on CI. Cases whose trigger is a missing Python library have avoided
    # it by recording a message variant that omits the name (issue #2024);
    # #2029's unusable-manager warning has no such variant, so the name is
    # normalized in that one context. The interpreter path, the library name
    # and every surrounding word still have to match.
    HOST = "<HOST>"

    # A Python function's repr carries the object's heap address
    # (`<function _undef at 0x7f43b4940680>`), which ASLR redraws on every
    # run of the SAME engine - two consecutive real ansible runs already
    # disagree on it, exactly like the timing fields above (issue #2815's
    # bare `undef`). Only the address is noise: the function's name and the
    # rest of the repr still have to match.
    FUNCTION_REPR = /(<function [A-Za-z_][A-Za-z0-9_]* at )0x[0-9a-f]+(>)/
    FUNCTION_ADDR = "<ADDR>"

    # A connect to a blackholed TEST-NET-1 address (RFC 5737) fails one of
    # two ways on the same host: the SYN goes unanswered until the bounded
    # connect expires, which PyMySQL words as str(TimeoutError('timed out')),
    # or the last hop answers at once with an ICMP unreachable, which reaches
    # the message as the kernel errno's OSError text. Which one a run sees is
    # not stable - the gateway's ICMP is intermittent, so two runs of the SAME
    # engine on the SAME machine disagree (issue #2844: krikri's mysql corpus
    # cases alternated between "(timed out)" and "([Errno 113] No route to
    # host)" against a recording that saw the other one). Only those
    # parenthesized tails are replaced, and only inside the 2003
    # connect-failure wording: a stable failure such as a refused port
    # ([Errno 111]) still compares, and an EMPTY tail (the message loss this
    # same issue fixed) still fails.
    MYSQL_CONNECT_TAIL       = /(Can't connect to MySQL server on '[^']*' )\((?:timed out|\[Errno (?:101|110|113)\] [^)]*)\)/
    MYSQL_CONNECT_TAIL_LABEL = "(<MYSQL_CONNECT_RACE>)"

    # amazon.aws's fail_json_aws merges `gather_sdk_versions()` - the
    # TARGET interpreter's installed boto3/botocore versions - into every
    # SDK failure result (issue #3118). Both engines read the same pair
    # from the same interpreter on the same machine, but the VALUES
    # describe the machine's installed SDKs (the recording box's 1.37.9, a
    # CI container's Debian python3-boto3, a target without either), not
    # the engine's behavior - masked for the same reason as the PyYAML
    # version above. The keys, their quoting, their presence and every
    # word around them still have to match.
    SDK_VERSION       = /("(?:boto3|botocore)_version": ")[^"]*(")/
    SDK_VERSION_LABEL = "<SDK_VERSION>"

    # The identity the corpus was recorded under (user labros, uid/gid 1000,
    # machine floridian-goat). A recording that captured a file's owner or
    # the machine's fqdn can only replay where those match, so exactly these
    # values - and the replaying process's own user, group, uid, gid and
    # hostname - collapse to placeholders. Nothing else does: a task that
    # reports `owner: root` or `uid: 0` where the recording says labros
    # still diverges, so a real ownership bug is not hidden.
    RECORDED_USER     = "labros"
    RECORDED_GROUP    = "labros"
    RECORDED_ID       = 1000_i64
    RECORDED_HOSTNAME = "floridian-goat"
    USER_LABEL        = "<USER>"
    GROUP_LABEL       = "<GROUP>"
    ID_LABEL          = "<ID>"
    HOSTNAME_LABEL    = "<HOSTNAME>"

    # `ansible_fqdn` is socket.getfqdn(), which can differ from the machine's
    # hostname (a CI host whose address reverse-resolves to an IPv6 link-local
    # name); both identify the running machine, so both collapse to
    # <HOSTNAME>.
    RUNNING_FQDN = PluginHelpers::Getfqdn.lookup(System.hostname)

    # The ssh host keys a `setup` fact gather finds depend on whether the
    # machine runs sshd (issue #2379 recorded `[]` on a key-less laptop; a
    # server lists ansible_ssh_host_key_*_public). Only the bracketed list of
    # those fact names is masked; the key and its surrounding output compare.
    SSH_HOST_KEYS       = /("ssh_host_keys": )\[[^\]]*\]/
    SSH_HOST_KEYS_LABEL = "<SSH_HOST_KEYS>"

    # `ansible_processor_cores` is the host's core count (issue #2451's
    # pure_ftpd role sets MaxClientsPerIP from it), so a recording made on an
    # 8-core machine can only replay there. Only the `value` of the one loop
    # item whose key is exactly MaxClientsPerIP is masked, and only when it
    # equals the recorded count or what this machine reports (krikri's own
    # `cpu cores` read, else its vcpu count); any other number still diverges.
    RECORDED_CORES = 8_i64
    CORES_ITEM     = /(\\?['"]key\\?['"]: \\?['"]MaxClientsPerIP\\?['"], \\?['"]value\\?['"]: )(\d+)(?!\d)/
    CORES_LABEL    = "<CORES>"

    def self.running_cores : Array(Int64)
      counts = [System.cpu_count.to_i64]
      if File.exists?("/proc/cpuinfo") && (m = File.read("/proc/cpuinfo").match(/cpu cores\s+:\s+(\d+)/))
        counts << m[1].to_i64
      end
      counts
    end

    def self.mask_cores(text : String, running : Array(Int64)) : String
      known = [RECORDED_CORES] + running
      text.gsub(CORES_ITEM) do |match, caps|
        known.includes?(caps[2].to_i64) ? "#{caps[1]}#{CORES_LABEL}" : match
      end
    end

    def self.current_user : String
      ::System::User.find_by?(id: LibC.getuid.to_s).try(&.username) || ""
    end

    # The primary group id of the running user (the passwd entry's gid).
    def self.current_gid : Int64
      ::System::User.find_by?(id: LibC.getuid.to_s).try(&.group_id.to_i64) || -1_i64
    end

    def self.current_group : String
      ::System::Group.find_by?(id: current_gid.to_s).try(&.name) || ""
    end

    # Replace owner/group/uid/gid values in JSON-ish result dicts (also the
    # backslash-escaped spelling inside a nested string) when they are exactly
    # the recorded or the current identity.
    def self.mask_identity(text : String) : String
      users = [RECORDED_USER, current_user].reject(&.empty?).uniq!
      groups = [RECORDED_GROUP, current_group].reject(&.empty?).uniq!
      ids = [RECORDED_ID, LibC.getuid.to_i64, current_gid].uniq!
      text = text.gsub(/(\\?["']owner\\?["']: \\?["'])([^"'\\]*)(\\?["'])/) do |match, caps|
        users.includes?(caps[2]) ? "#{caps[1]}#{USER_LABEL}#{caps[3]}" : match
      end
      text = text.gsub(/(\\?["']group\\?["']: \\?["'])([^"'\\]*)(\\?["'])/) do |match, caps|
        groups.includes?(caps[2]) ? "#{caps[1]}#{GROUP_LABEL}#{caps[3]}" : match
      end
      text.gsub(/(\\?["'](?:uid|gid)\\?["']: )(\d+)(?!\d)/) do |match, caps|
        ids.includes?(caps[2].to_i64) ? "#{caps[1]}#{ID_LABEL}" : match
      end
    end

    # The recorded or running user's name as a fact or loop item
    # (ansible_user_id, a getent key): a quoted dict key (`"NAME": `), or the
    # bare `(item=NAME)` echo. Names inside longer words or paths keep comparing.
    def self.mask_user_names(text : String, user : String = current_user) : String
      [RECORDED_USER, user].reject(&.empty?).uniq!.each do |name|
        escaped = Regex.escape(name)
        text = text.gsub(Regex.new(%(\\(item=#{escaped}\\))), "(item=#{USER_LABEL})")
        # getent_passwd's entry for that user: uid, gid, gecos, home and shell
        # all belong to the machine's account, not to the task.
        text = text.gsub(Regex.new(%(("getent_passwd": \\{")#{escaped}(": \\["x", )"\\d+", "\\d+", "[^"]*", "[^"]*", "[^"]*"\\])), "\\1#{USER_LABEL}\\2#{GETENT_FIELDS}]")
        text = text.gsub(Regex.new(%((["'])#{escaped}\\1(?=: ))), "\\1#{USER_LABEL}\\1")
        # A loop item echoed as a JSON field: `"item": "NAME"`.
        text = text.gsub(Regex.new(%((\\\\?"item\\\\?": \\\\?")#{escaped}(\\\\?"))), "\\1#{USER_LABEL}\\2")
        # A debug `msg` that is exactly the user's name (ansible_user_id).
        text = text.gsub(Regex.new(%((\\\\?"msg\\\\?": \\\\?")#{escaped}(\\\\?"))), "\\1#{USER_LABEL}\\2")
        # A loop item dict naming the user in a `user` field, as fact-derived
        # items print (`(item={'user': 'labros', ...})`): the field name is
        # the anchor, so other users' values keep comparing.
        text = text.gsub(Regex.new(%((\\\\?['"]user\\\\?['"]: \\\\?['"])#{escaped}(\\\\?(?:'|")))), "\\1#{USER_LABEL}\\2")
      end
      text
    end

    GETENT_FIELDS = "<GETENT_FIELDS>"

    # A `TASK [...] ***` banner is padded with asterisks to a fixed width, so
    # a hostname in the task name changes the star count with its length.
    # Only banners that name the recorded or running hostname are collapsed.
    def self.mask_banner_padding(text : String, hostnames : Array(String)) : String
      names = ([RECORDED_HOSTNAME] + hostnames).reject(&.empty?).uniq!
      text.gsub(/^(TASK \[[^\n]*\]) \*+$/m) do |match, caps|
        names.any? { |name| caps[1].includes?(name) } ? "#{caps[1]} ***" : match
      end
    end

    # The recorded machine name is a distinctive string, so it is masked
    # wherever it stands as a whole word (task names, echoed items, paths such
    # as `/node/floridian-goat`). The running machine's name is masked only as
    # a whole quoted value, `(item=NAME)`, or after `/`, `-` or `: ` - never
    # as a bare word such as a host label in `changed: [host]`, which both
    # engines already agree on.
    def self.mask_hostname(text : String, hostnames : Array(String)) : String
      text = text.gsub(Regex.new("(?<![A-Za-z0-9])#{Regex.escape(RECORDED_HOSTNAME)}(?![A-Za-z0-9])"), HOSTNAME_LABEL)
      hostnames.each { |hostname| text = mask_running_hostname(text, hostname) }
      text
    end

    private def self.mask_running_hostname(text : String, hostname : String) : String
      return text if hostname.empty? || hostname == RECORDED_HOSTNAME
      name = Regex.escape(hostname)
      text = text.gsub(Regex.new(%((\\\\?["'])#{name}\\1)), "\\1#{HOSTNAME_LABEL}\\1")
      text = text.gsub(Regex.new(%(\\(item=#{name}\\))), "(item=#{HOSTNAME_LABEL})")
      text = text.gsub(Regex.new(%((/|-|: |checking )#{name}(?![A-Za-z0-9]))), "\\1#{HOSTNAME_LABEL}")
      # `hostname = NAME\\n` inside a JSON-escaped diff string (a literal
      # backslash-n; a real line `hostname = NAME` keeps comparing).
      text.gsub(Regex.new(%((= )#{name}(?=\\\\\\\\n))), "\\1#{HOSTNAME_LABEL}")
    end

    private def self.default_fqdn(hostname : String) : String
      hostname == System.hostname ? RUNNING_FQDN : ""
    end

    # Rewrite *work_dir* (and everything under it) to `<WORK>`, sort the
    # boolean enumeration and the available-algorithms list, blank the
    # command timing values, mask npm's
    # debug-log stamp, mask apt's package-cache mtime, mask rsync's racy
    # sender error classification and the result rc that carries it, mask the
    # file a `validate:` command was handed, mask the per-task
    # staging directory (and the home it sits under), mask a blackholed
    # MySQL connect's two possible failure tails and hide the recording
    # machine's name. A transcript can name the case directory dozens of times
    # (Origin blocks, `included:` lines, every copied role path) and each run
    # happens in a fresh directory, so the path is the one path that cannot be
    # pinned verbatim.
    def self.normalize(text : String, work_dir : String, hostname : String = System.hostname,
                       cores : Array(Int64) = running_cores,
                       user : String = current_user,
                       fqdn : String = default_fqdn(hostname)) : String
      text = text.gsub(BOOLEAN_ENUMERATION) do |_match, captures|
        "#{captures[1]}#{captures[2].to_s.split(", ").sort!.join(", ")}"
      end
      text = text.gsub(DEBUGGER_CHOICE_LIST) do |_match, captures|
        "#{captures[1]}#{captures[2].to_s.split(", ").sort!.join(", ")}"
      end
      text = text.gsub(HASH_ALGORITHM_LIST) do |_match, captures|
        "#{captures[1]}#{captures[2].to_s.split(", ").sort!.join(", ")}"
      end
      text = text.gsub(RSYNC_SENDER_RACE) do |_match, captures|
        "#{captures[1]}#{RSYNC_SENDER_RACE_LABEL}"
      end
      text = text.gsub(RSYNC_SENDER_RC) do |_match, captures|
        %(#{captures[1]}"rc": #{RSYNC_SENDER_RC_LABEL})
      end
      text = text.gsub(MYSQL_CONNECT_TAIL) do |_match, captures|
        "#{captures[1]}#{MYSQL_CONNECT_TAIL_LABEL}"
      end
      text = text.gsub(SDK_VERSION) do |_match, captures|
        "#{captures[1]}#{SDK_VERSION_LABEL}#{captures[2]}"
      end
      text = text.gsub(TIMING_FIELD) do |_match, captures|
        "#{captures[1]}#{TIME}#{captures[2]}"
      end
      text = text.gsub(NPM_LOG_STAMP) do |_match, captures|
        "#{captures[1]}#{NPM_LOG_TIME}"
      end
      text = text.gsub(APT_CACHE_TIME, APT_CACHE_STAMP)
      text = text.gsub(FUNCTION_REPR) do |_match, captures|
        "#{captures[1]}#{FUNCTION_ADDR}#{captures[2]}"
      end
      text = text.gsub(STAGED_CONTENT_TEMPFILE, STAGED_CONTENT_RND)
      text = text.gsub(STAGED_VALIDATE_ANSIBLE, STAGED_VALIDATE_PATH)
      text = text.gsub(STAGED_VALIDATE_KRIKRI, STAGED_VALIDATE_PATH)
      text = text.gsub(STAGED_ANSIBLE_HOME, ANSIBLE_HOME)
      text = text.gsub(FETCH_FILE_RAND8, "\\1<RND>\\2")
      text = text.gsub(ATOMIC_MOVE_STAGE_RAND) do |_match, captures|
        "#{captures[1]}<RND>"
      end
      text = text.gsub(MODULE_TMPFILE, MODULE_TMPFILE_RND)
      text = text.gsub(STAGED_ANSIBLE_TMP, STAGED_ANSIBLE_RND)
      text = text.gsub(STAGED_ANSIBLE_TMP_NAME, STAGED_ANSIBLE_TMP_NAME_RND)
      text = text.gsub(ANSIBLE_PAYLOAD_DIR, ANSIBLE_PAYLOAD_RND)
      text = text.gsub(ANSIBLE_MODULE_LOCATION, "\\1#{ANSIBLE_ENV_VALUE}")
      text = text.gsub(ANSIBLE_EXECUTABLE, "\\1#{ANSIBLE_ENV_VALUE}")
      text = text.gsub(ANSIBLE_PYYAML, "\\1#{ANSIBLE_ENV_VALUE}")
      hostnames = [hostname, fqdn].reject(&.empty?).uniq!
      hostnames.each do |name|
        text = text.gsub("on #{name}'s Python ", "on #{HOST}'s Python ")
      end
      text = text.gsub(SSH_HOST_KEYS) { |_match, caps| "#{caps[1]}#{SSH_HOST_KEYS_LABEL}" }
      text = mask_identity(text)
      text = mask_cores(text, cores)
      text = mask_user_names(text, user)
      text = mask_banner_padding(text, hostnames)
      text = mask_hostname(text, hostnames)
      return text if work_dir.empty?
      # Only rewrite *work_dir* when it is a whole path, not a prefix of a
      # longer one: a lookalike sibling like `<work_dir>-lookalike` or
      # `<work_dir>2` is a different directory and must keep its own spelling,
      # or two engines' transcripts could be forced equal by an over-broad
      # replacement. A real use is followed by `/` (a child path) or by a
      # non-name character (space, quote, end of string).
      text.gsub(Regex.new("#{Regex.escape(work_dir)}(?![A-Za-z0-9._-])"), WORK)
    end

    # A transcript is stdout followed by stderr. A `2>&1` capture is NOT
    # reproducible across the two engines: python block-buffers stdout when it
    # is redirected, so real ansible's stderr arrives as one block after all of
    # stdout, while krikri's line-buffered stream interleaves with its own.
    # Concatenating the two streams each engine wrote keeps both deterministic.
    def self.combine(stdout : String, stderr : String, work_dir : String) : String
      normalize("#{stdout}#{stderr}", work_dir)
    end

    # The failure message for a replay whose transcript differs: the first
    # diverging line with three lines of context on either side, plus both
    # sizes. Comparing two whole transcripts through assert_equal alone buries
    # that one line in ~100 identical ones.
    def self.report(expected : String, actual : String) : String
      return "" if expected == actual

      expected_lines = expected.lines
      actual_lines = actual.lines
      index = (0...Math.max(expected_lines.size, actual_lines.size)).find do |position|
        expected_lines[position]? != actual_lines[position]?
      end || 0

      out = IO::Memory.new
      out << "transcript diverges at line #{index + 1}\n"
      (Math.max(0, index - 3)...index).each do |position|
        out << "  #{expected_lines[position]?}\n"
      end
      out << "- #{expected_lines[index]?}\n"
      out << "+ #{actual_lines[index]?}\n"
      (index + 1...[index + 4, actual_lines.size].min).each do |position|
        out << "  #{actual_lines[position]?}\n"
      end
      out << "expected #{expected.bytesize} bytes, got #{actual.bytesize} bytes\n"
      out.to_s
    end

    # The refusal a Beryl-built krikri-playbook prints for an endpoint that
    # only speaks TLS 1.2: the Crimson Knight fork's default TLS backend is
    # TLS 1.3-only (issue #2444, subgit.com asks for TLS 1.2 renegotiation).
    # A replay test binary can be compiled with OpenSSL while the engine
    # binary under test was built with Beryl, since each build reads its own
    # flags, so the compile-time guard cannot tell which backend the engine
    # runs. The engine's own transcript is the authoritative signal.
    BERYL_TLS13_REFUSAL = "HTTP::Client speaks TLS 1.3 only"

    def self.beryl_tls13_refusal?(transcript : String) : Bool
      transcript.includes?(BERYL_TLS13_REFUSAL)
    end
  end
end

# A divergence corpus case's INPUT conventions: which files are the case (and
# which are its recorded result), how a case's optional `flags.txt` and
# `inventory.ini` turn into ansible/krikri command-line arguments, and the
# environment every capture and replay runs under. Shared for the same reason
# the transcript handling is: the capture tool and the replay spec must agree
# on the invocation, or a case would be captured under one and replayed under
# another.
module Krikri
  module DivergenceCase
    PLAYBOOK  = "playbook.yml"
    INVENTORY = "inventory.ini"
    FLAGS     = "flags.txt"
    ENV_FILE  = "env.txt"
    UMASK     = "umask.txt"
    EXIT_CODE = "exit_code.txt"

    # The case's recorded result, not part of its input. Never copied into a
    # scratch run and never fed back into a capture.
    RECORDED = {"expected.out", "NOTES.md", EXIT_CODE}

    # Some divergences are in the PROCESS STATUS, not the transcript: an
    # import_playbook: load refusal is rc=1 for a missing file or a vault
    # blob with no secret and rc=4 for the parser-error shapes, and the
    # transcript alone cannot distinguish those exits. A case whose rc is
    # part of its behaviour ships `exit_code.txt`, written by the capture
    # tool from real ansible's exit status (so a zero-exit case has none).
    def self.expected_exit_code(case_dir : String) : Int32?
      path = File.join(case_dir, EXIT_CODE)
      return unless File.exists?(path)
      File.read(path).strip.to_i?
    end

    # One CLI flag per line, e.g. `--check` or `-e` followed by
    # `name=value` on the next line. Blank lines and surrounding whitespace
    # are ignored so the files stay readable.
    def self.flags(case_dir : String) : Array(String)
      path = File.join(case_dir, FLAGS)
      return [] of String unless File.exists?(path)
      File.read_lines(path).map(&.strip).reject(&.empty?)
    end

    # A module's new file is 0666 & ~umask, and the corpus runs under
    # whatever umask its developer's shell has - so a case that pins that
    # mode (archive's dest, issue #2545) states the umask it needs here, as
    # one octal line. Returned nil for the usual umask-independent case.
    def self.umask(case_dir : String) : Int32?
      path = File.join(case_dir, UMASK)
      return unless File.exists?(path)
      File.read(path).strip.to_i?(base: 8)
    end

    # The command/argv pair that runs *binary* under *umask*. The umask is
    # applied to the engine child only, never to the suite process, whose
    # process-wide umask would leak across worker fibers - the same
    # `/bin/sh -c` wrapper PluginSpecHelper uses. A case without umask.txt
    # runs the plain command.
    def self.run_command(binary : String, args : Array(String), umask : Int32?) : {String, Array(String)}
      return {binary, args} unless umask
      {"/bin/sh", ["-c", "umask #{umask.to_s(8).rjust(3, '0')} && exec \"$0\" \"$@\"", binary] + args}
    end

    # Copy a case's INPUT (everything but RECORDED) into *work_dir*, which must
    # already exist. `FileUtils.cp_r` copies a file's permission bits but
    # creates directories with the process umask's mode - and a case's own
    # directory and file modes in the checkout come from the umask too, since
    # git records only 100644/100755 at file level and no directory mode at
    # all. Mirroring either one made a case's replay depend on who checked the
    # tree out: a `plugins/` root that is 0755 in one checkout is 0775 under
    # umask 002, and krikri's external plugin registry refuses a
    # group/world-writable root, failing the replay before the playbook runs
    # (issue #1757); a regular fixture copied from a umask-002 checkout is
    # 0664, so a module that reports its mode (known_hosts, issue #2563)
    # printed 0664 where the recording made on a umask-022 checkout said 0644.
    # Normalize instead of trusting either side; a mode no recording can
    # reproduce is not part of the case. Preserve the one distinction git DOES
    # record for a file - its executable bit - so a stub transport like
    # `always-fail` stays runnable.
    def self.copy_inputs(case_dir : String, work_dir : String) : Nil
      Dir.children(case_dir).each do |entry|
        next if RECORDED.includes?(entry)
        source = File.join(case_dir, entry)
        dest = File.join(work_dir, entry)
        FileUtils.cp_r(source, dest)
        normalize_input_modes(dest) unless File.symlink?(source)
      end
    end

    private def self.normalize_input_modes(path : String) : Nil
      if File.directory?(path)
        File.chmod(path, 0o755)
        Dir.each_child(path) do |entry|
          child = File.join(path, entry)
          normalize_input_modes(child) unless File.symlink?(child)
        end
      else
        executable = (File.info(path).permissions.value.to_i & 0o111) != 0
        File.chmod(path, executable ? 0o755 : 0o644)
      end
    end

    # A case that executes modules ships an inventory whose `[local]` host pins
    # ansible_connection/ansible_python_interpreter - the one placement both
    # engines resolve identically, and what keeps the interpreter-discovery
    # warning (unmatchable by design, see KNOWN_MISSING.md) out of the
    # transcript. Cases without one run against the implicit localhost.
    def self.inventory_args(case_dir : String) : Array(String)
      if File.exists?(File.join(case_dir, INVENTORY))
        ["-i", INVENTORY]
      else
        ["-i", "localhost,"]
      end
    end

    # One NAME=value per line. A case whose trigger is the RUNNING process's
    # own environment - not the play's `environment:` keyword, which only the
    # module process sees - has to state it here or it would be recorded
    # against, and replayed on, whatever PATH the capturing shell happened to
    # have. Issue #1643's synchronize case needs a PATH with no rsync on it.
    def self.env_overrides(case_dir : String) : Hash(String, String)
      path = File.join(case_dir, ENV_FILE)
      return {} of String => String unless File.exists?(path)

      overrides = {} of String => String
      File.read_lines(path).each do |line|
        line = line.strip
        next if line.empty? || line.starts_with?('#')
        name, separator, value = line.partition('=')
        next unless separator == "=" && !name.strip.empty?
        overrides[name.strip] = value.strip
      end
      overrides
    end

    # The full argument list after the binary name, run from inside the case's
    # scratch directory.
    def self.run_args(case_dir : String) : Array(String)
      inventory_args(case_dir) + ["-c", "local"] + flags(case_dir) + [PLAYBOOK]
    end

    # The PATH a case runs under. A module's get_bin_path failure names every
    # directory it searched, so an inherited PATH (this box's carries a random
    # AppImage mount point) would make the transcript differ between the
    # recording and every replay; the standard system directories are the same
    # on every host and already include the three sbin dirs get_bin_path
    # appends.
    CASE_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    # A container client's daemon is part of a case's input, not of the
    # developer's or the runner's shell: with DOCKER_HOST inherited, a case
    # recorded against an unreachable socket connected to rootless podman
    # instead - real ansible then succeeded where the recording failed, and
    # the capture gate reported the case's expected.out as not reproducible
    # (issue #1611). Unset, the docker CLI/SDK falls back to
    # /var/run/docker.sock, the one target a recording and its replays share.
    DOCKER_ENV = [
      "DOCKER_HOST",
      "DOCKER_CONTEXT",
      "DOCKER_CONFIG",
      "DOCKER_TLS",
      "DOCKER_TLS_VERIFY",
      "DOCKER_TLS_HOSTNAME",
      "DOCKER_CERT_PATH",
      "DOCKER_API_VERSION",
    ]

    # Everything a run must not inherit from the developer's or the runner's
    # shell: this box exports ANSIBLE_GATHERING/ANSIBLE_CACHE_PLUGIN, which
    # change both the task list and the facts, HOME decides where `~` points
    # (a case may use `~/...`, and must never write into the real home
    # directory), PATH is pinned for the reason above, and the docker daemon
    # selectors are cleared for the reason in DOCKER_ENV. PYTHONHASHSEED is
    # pinned to 0 so CPython's per-process string-hash randomization cannot
    # reorder set iteration between the recording and a replay (issue
    # #2670): two real runs of the same play otherwise disagree on any output
    # built from set order. The case's own env.txt overrides go on top, so a
    # case may need a different PATH than the harness default (see
    # DivergenceCase.env_overrides) - and a case that deliberately exercises
    # hash randomization may likewise set its own PYTHONHASHSEED there.
    def self.env(home_dir : String, case_dir : String) : Hash(String, String?)
      env = {
        "ANSIBLE_NOCOLOR"                 => "1",
        "HOME"                            => home_dir,
        "PATH"                            => CASE_PATH,
        "PYTHONHASHSEED"                  => "0",
        "ANSIBLE_GATHERING"               => nil,
        "ANSIBLE_CACHE_PLUGIN"            => nil,
        "ANSIBLE_CACHE_PLUGIN_CONNECTION" => nil,
      }
      DOCKER_ENV.each { |name| env[name] = nil }
      env_overrides(case_dir).each { |name, value| env[name] = value }
      env
    end
  end
end
