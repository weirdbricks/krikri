require "../minitest_helper"
require "../../src/krikri/divergence_transcript"

# The divergence corpus compares whole transcripts, so the one piece of
# post-processing both sides share - normalize the scratch path, concatenate
# stdout then stderr, report the first diverging line - is what these specs
# pin. If the capture tool and the replay spec ever normalized differently,
# every case would fail (or worse, pass for the wrong reason).
describe "divergence transcript" do
  it "recognizes a Beryl TLS 1.3-only refusal from the engine transcript (issue #2444)" do
    beryl = "failed: [testhost]: FAILED! => {\"msg\": \"Request failed: <urlopen error subgit.com did not agree to TLS 1.3 (the peer sent the alert HandshakeFailure). HTTP::Client speaks TLS 1.3 only; the server needs to support TLS 1.3>\"}\n"
    Krikri::DivergenceTranscript.beryl_tls13_refusal?(beryl).must_equal(true)
    Krikri::DivergenceTranscript.beryl_tls13_refusal?("changed: [testhost]\n").must_equal(false)
    Krikri::DivergenceTranscript.beryl_tls13_refusal?(
      "failed: [testhost]: FAILED! => {\"msg\": \"Request failed: <urlopen error SSL_shutdown: error:0A000197:SSL routines::shutdown while in init>\"}\n"
    ).must_equal(false)
  end

  it "rewrites the scratch directory to <WORK>, everywhere it appears" do
    text = "Origin: /tmp/case/roles/r/tasks/main.yml:3:1\n" \
           "included: /tmp/case/roles/r/tasks/x.yml for localhost\n"
    Krikri::DivergenceTranscript
      .normalize(text, "/tmp/case")
      .must_equal("Origin: <WORK>/roles/r/tasks/main.yml:3:1\n" \
                  "included: <WORK>/roles/r/tasks/x.yml for localhost\n")
  end

  it "leaves every other path in the transcript alone" do
    text = "Origin: /tmp/other/case/playbook.yml:8:13\n" \
           "and /tmp/case-lookalike/playbook.yml\n"
    # Only the exact scratch path is normalized: a different directory that
    # merely shares a prefix must keep its own spelling, or two engines'
    # transcripts could be forced equal by an over-broad replacement.
    Krikri::DivergenceTranscript
      .normalize(text, "/tmp/case")
      .must_equal("Origin: /tmp/other/case/playbook.yml:8:13\n" \
                  "and /tmp/case-lookalike/playbook.yml\n")
  end

  it "masks the random mkstemp basename inside a module tmpdir (issue #3964)" do
    # atomic_move's "Could not replace ..." crash names the staged source;
    # tempfile.mkstemp(prefix="tmp") draws its 8-char suffix per run, so only
    # the suffix collapses while the tmpdir shape and message compare.
    text = "Could not replace '/etc/apt/x/repo.sources' with " \
           "'/home/u/.ansible/tmp/ansible-tmp-1798863867.2730405-3579919-144876585480326/tmpygfdnbhn': " \
           "[Errno 2] No such file or directory: " \
           "b'/home/u/.ansible/tmp/ansible-tmp-1798863867.2730405-3579919-144876585480326/tmpygfdnbhn' -> " \
           "b'/etc/apt/x/repo.sources'\n"
    normalized = Krikri::DivergenceTranscript.normalize(text, "")
    normalized.must_include(
      "<ANSIBLE_HOME>/.ansible/tmp/ansible-tmp-<RND>/tmp<RND>")
    normalized.must_include("[Errno 2] No such file or directory: b'<ANSIBLE_HOME>/.ansible/tmp/ansible-tmp-<RND>/tmp<RND>'")
    # A different staged basename must still differ outside that one slot.
    Krikri::DivergenceTranscript.normalize(text.sub("/etc/apt/x", "/etc/apt/y"), "")
      .wont_equal(normalized)
  end

  it "returns the text unchanged for an empty work directory" do
    text = "PLAY RECAP\nlocalhost : ok=1\n"
    Krikri::DivergenceTranscript.normalize(text, "").must_equal(text)
  end

  it "hides the recording machine's name in a missing-library message" do
    # missing_required_lib reports "on <platform.node()>'s Python <interpreter>",
    # and both engines report the run machine's own name; a committed recording
    # that kept it could only replay where it was captured (issue #2029).
    text = "Failed to import the required Python library (apt) on build-host's Python " \
           "/usr/bin/python3. Please read the module documentation.\n"
    Krikri::DivergenceTranscript
      .normalize(text, "", "build-host")
      .must_equal("Failed to import the required Python library (apt) on <HOST>'s Python " \
                  "/usr/bin/python3. Please read the module documentation.\n")
  end

  it "leaves the machine's name alone outside a missing-library message" do
    # The hostname shows up in plenty of other output where both engines already
    # agree on it, and a case must not be forced equal by an over-broad replace.
    text = "hostname = build-host\nchanged: [build-host]\n"
    Krikri::DivergenceTranscript.normalize(text, "", "build-host").must_equal(text)
  end

  it "masks the heap address in a Python function's repr" do
    # ASLR draws the address per process, so two consecutive real ansible
    # runs of the same bare `undef` already disagree on it (issue #2815).
    first = "<function _undef at 0x7f43b4940680>\n"
    second = "<function _undef at 0x55d0a1c1e680>\n"
    Krikri::DivergenceTranscript.normalize(first, "")
      .must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
    Krikri::DivergenceTranscript.normalize(first, "").must_equal("<function _undef at <ADDR>>\n")
    # The function's name is part of the repr and must still differ.
    Krikri::DivergenceTranscript.normalize("<function _other at 0x1>\n", "")
      .wont_equal(Krikri::DivergenceTranscript.normalize(first, ""))
  end

  it "masks the two failure tails a blackholed MySQL connect can produce (issue #2844)" do
    # A bounded connect to a TEST-NET-1 address either expires (PyMySQL's
    # "(timed out)") or is refused at once by an ICMP unreachable, and which
    # one happens changes between two runs of the same engine on the same
    # host, so both spellings - plain and JSON-escaped - normalize the same.
    timed_out = %(fatal: [localhost]: FAILED! => {"msg": "Exception message: (2003, \\"Can't connect to MySQL server on '192.0.2.1' (timed out)\\")"}\n)
    unreachable = %(fatal: [localhost]: FAILED! => {"msg": "Exception message: (2003, \\"Can't connect to MySQL server on '192.0.2.1' ([Errno 113] No route to host)\\")"}\n)
    normalized = Krikri::DivergenceTranscript.normalize(timed_out, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(unreachable, ""))
    normalized.must_include(%("Exception message: (2003, \\"Can't connect to MySQL server on '192.0.2.1' (<MYSQL_CONNECT_RACE>)\\")))
    # A stable failure stays in the transcript, and so does the empty tail the
    # message-loss bug left behind.
    refused = %("Exception message: (2003, \\"Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection refused)\\")"\n)
    Krikri::DivergenceTranscript.normalize(refused, "").must_equal(refused)
    empty = %("Exception message: (2003, \\"Can't connect to MySQL server on '192.0.2.1' )"\n)
    Krikri::DivergenceTranscript.normalize(empty, "").must_equal(empty)
  end

  it "masks the SDK version keys fail_json_aws merges in (issue #3118)" do
    # gather_sdk_versions() reads the TARGET interpreter's installed
    # boto3/botocore, so the values describe the machine's SDKs (a dev
    # box's pip boto3, a CI container's Debian python3-boto3) while both
    # engines report the same pair on the same machine.
    one = %(fatal: [localhost]: FAILED! => {"boto3_version": "1.37.9", "botocore_version": "1.37.9", "changed": false, "msg": "Failed to list users: Unable to locate credentials"}\n)
    other = %(fatal: [localhost]: FAILED! => {"boto3_version": "1.35.99", "botocore_version": "1.35.99", "changed": false, "msg": "Failed to list users: Unable to locate credentials"}\n)
    normalized = Krikri::DivergenceTranscript.normalize(one, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(other, ""))
    normalized.must_include(%("boto3_version": "<SDK_VERSION>", "botocore_version": "<SDK_VERSION>"))
  end

  it "keeps the SDK version keys and every value outside them comparing" do
    # The keys and their presence are the parity surface: a result missing
    # them still diverges, and so does any other message or a lookalike
    # key the mask must not reach.
    missing = %(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to list users: Unable to locate credentials"}\n)
    with_keys = %(fatal: [localhost]: FAILED! => {"boto3_version": "1.37.9", "changed": false, "msg": "Failed to list users: Unable to locate credentials"}\n)
    Krikri::DivergenceTranscript.normalize(missing, "")
      .wont_equal(Krikri::DivergenceTranscript.normalize(with_keys, ""))
    lookalike = %({"my_boto3_version": "1.37.9"}\n)
    Krikri::DivergenceTranscript.normalize(lookalike, "").must_equal(lookalike)
  end

  it "sorts the boolean enumeration, whose order real randomizes per process" do
    # convert_bool iterates a frozenset, so two real ansible runs disagree on
    # this tail; sorting is what makes a recording and its replays comparable.
    first = "argument 'x' is of type str and we were unable to convert to bool: " \
            "The value 'bogus' is not a valid boolean. Valid booleans include: 'y', 1, 0, 'n'\n"
    second = "argument 'x' is of type str and we were unable to convert to bool: " \
             "The value 'bogus' is not a valid boolean. Valid booleans include: 0, 'n', 'y', 1\n"
    normalized = Krikri::DivergenceTranscript.normalize(first, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
    # Membership is part of the message: a different set must still differ.
    Krikri::DivergenceTranscript.normalize(first.sub("'n'", "'maybe'"), "")
      .wont_equal(normalized)
  end

  it "sorts the debugger choice list, whose order real randomizes per process" do
    first = "'x' is not a valid value for debugger. Must be one of never, always, on_failed\n"
    second = "'x' is not a valid value for debugger. Must be one of on_failed, never, always\n"
    Krikri::DivergenceTranscript.normalize(first, "")
      .must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
  end

  it "sorts a boolean enumeration nested inside a debug dump's JSON string" do
    # A registered failure dumped by a later debug task carries the
    # enumeration inside an escaped JSON string, ending at \" rather
    # than a bare quote (issue #2572's selinux bool cases).
    first = %q{    "msg": "[false, true, \"The value 'bogus' is not a valid boolean. Valid booleans include: 'y', 1, 0, 'n'\"]}

    second = %q{    "msg": "[false, true, \"The value 'bogus' is not a valid boolean. Valid booleans include: 0, 'n', 'y', 1\"]}

    Krikri::DivergenceTranscript.normalize(first, "")
      .must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
  end

  it "sorts the available-algorithms list, whose order real randomizes per process" do
    # digest_from_file joins a dict built from hashlib's algorithm SET,
    # so two real runs of an unknown-algorithm get_url already disagree
    # on this tail; sorting is what makes a recording and its replays
    # comparable, and membership stays part of the message.
    first = "Could not hash file '/tmp/x' with algorithm 'sha257'. " \
            "Available algorithms: sha256, md5, sha1\n"
    second = "Could not hash file '/tmp/x' with algorithm 'sha257'. " \
             "Available algorithms: md5, sha1, sha256\n"
    normalized = Krikri::DivergenceTranscript.normalize(first, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
    Krikri::DivergenceTranscript.normalize(first.sub("sha256", "ripemd160"), "")
      .wont_equal(normalized)
    # The JSON form (list ends at the closing quote) sorts the same way.
    line = %(fatal: [localhost]: FAILED! => {"msg": "Available algorithms: sha256, md5, sha1"}\n)
    Krikri::DivergenceTranscript.normalize(line, "")
      .must_equal(%(fatal: [localhost]: FAILED! => {"msg": "Available algorithms: md5, sha1, sha256"}\n))
    # And the escaped form: a registered failure's msg re-printed inside
    # a debug dump ends the list at \" instead of a bare quote.
    nested = %("msg": "r={'msg': \\"Available algorithms: sha256, md5, sha1\\"}"\n)
    Krikri::DivergenceTranscript.normalize(nested, "")
      .must_equal(%("msg": "r={'msg': \\"Available algorithms: md5, sha1, sha256\\"}"\n))
  end

  it "sorts the enumeration without swallowing the JSON after it" do
    # A fatal line is a JSON dump: the list is followed by `"}`, which is not
    # a member and must keep its place when the members are reordered.
    line = %(fatal: [localhost]: FAILED! => {"msg": "Valid booleans include: 'y', 1, 0"}\n)
    Krikri::DivergenceTranscript.normalize(line, "")
      .must_equal(%(fatal: [localhost]: FAILED! => {"msg": "Valid booleans include: 'y', 0, 1"}\n))
  end

  it "masks a command result's start/end/delta values, which follow each run's clock" do
    # command/shell set these three from the module process's own clock, so two
    # runs of real ansible disagree on the values exactly like the two engines
    # do; the keys, the quoting and the surrounding JSON stay in the transcript.
    line = %(fatal: [localhost]: FAILED! => {"delta": "0:00:00.003192", "end": "2026-11-24 20:17:42.853082", "start": "2026-11-24 20:17:42.849890"}\n)
    Krikri::DivergenceTranscript.normalize(line, "").must_equal(
      %(fatal: [localhost]: FAILED! => {"delta": "<TIME>", "end": "<TIME>", "start": "<TIME>"}\n))
  end

  it "masks only those three keys, in either quoting, and keeps every other value" do
    text = "'delta': '1 day, 0:00:01.500000', 'start': '2026-11-24 20:17:42'\n" \
           "\"atime\": \"2026-11-24 20:17:42.849890\", \"finished_at\": \"2026-11-24 20:17:42.849890\"\n"
    Krikri::DivergenceTranscript.normalize(text, "").must_equal(
      "'delta': '<TIME>', 'start': '<TIME>'\n" \
      "\"atime\": \"2026-11-24 20:17:42.849890\", \"finished_at\": \"2026-11-24 20:17:42.849890\"\n")
  end

  it "masks npm's debug-log stamp, which is the moment that install started" do
    # npm writes its log to `$HOME/.npm/_logs/<stamp>-debug-0.log` and repeats
    # that path in the failure, so two runs of real ansible disagree on it
    # exactly like the two engines do (issue #1970: ansible's own runs printed
    # ...T08_30_32_869Z and ...T09_29_21_959Z with every other byte equal).
    first = "npm ERR!     /home/u/.npm/_logs/2026-11-28T08_30_32_869Z-debug-0.log\n"
    second = "npm ERR!     /home/u/.npm/_logs/2026-11-28T09_29_21_959Z-debug-0.log\n"
    normalized = Krikri::DivergenceTranscript.normalize(first, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
    normalized.must_equal("npm ERR!     /home/u/.npm/_logs/<NPM_LOG_TIME>-debug-0.log\n")
  end

  it "masks only npm's log stamp, not the log path around it" do
    line = "npm ERR!     /home/u/.npm/_logs/2026-11-28T08_30_32_869Z-debug-0.log\n"
    # The log directory and the log number are compared: a case has to keep
    # catching a wrong path or a wrong suffix, and a bare stamp that is not a
    # log file name is not volatile at all.
    Krikri::DivergenceTranscript.normalize(line.sub("/home/u/.npm", "/root/.npm"), "")
      .must_equal("npm ERR!     /root/.npm/_logs/<NPM_LOG_TIME>-debug-0.log\n")
    Krikri::DivergenceTranscript.normalize(line.sub("-debug-0.log", "-debug-1.log"), "")
      .wont_equal(Krikri::DivergenceTranscript.normalize(line, ""))
    Krikri::DivergenceTranscript.normalize("started 2026-11-28T08_30_32_869Z\n", "")
      .must_equal("started 2026-11-28T08_30_32_869Z\n")
  end

  it "masks apt's package-cache mtime, which moves with the host's apt lists" do
    # The apt module reports `cache_update_time` on every result it prints: the
    # mtime of the run host's own apt package cache. Issue #2289's case was
    # recorded with one value and replayed with another (3295 bytes against
    # 3295 bytes), so a committed recording could only replay on the machine
    # that captured it, until its lists were updated.
    recorded = %(failed: [localhost] => {"changed": false, "cache_update_time": 1795915346, "msg": "x"}\n)
    replayed = %(failed: [localhost] => {"changed": false, "cache_update_time": 1796362962, "msg": "x"}\n)
    normalized = Krikri::DivergenceTranscript.normalize(recorded, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(replayed, ""))
    normalized.must_equal(%(failed: [localhost] => {"changed": false, "cache_update_time": <APT_CACHE_TIME>, "msg": "x"}\n))
  end

  it "leaves a cache_update_time-like value alone outside that key" do
    line = %({"cache_updated": false, "cache_update_time_ago": 1795915346}\n)
    Krikri::DivergenceTranscript.normalize(line, "").must_equal(line)
  end

  it "masks copy's content staging path, which every run draws at random" do
    # DEFAULT_LOCAL_TMP is a fresh ansible-local-<pid><rnd> per process and the
    # staged file is a tempfile.mkstemp(prefix='.') name, so two real ansible
    # runs disagree on this header exactly like the two engines do (issue
    # #2050: a FALSY content copy heads its diff with it).
    first = "+++ after: /home/u/.ansible/tmp/ansible-local-1790872lp9s8cr9/.l8aw_xu2\n"
    second = "+++ after: /home/u/.ansible/tmp/ansible-local-18004496qngpsjv/.n5i4_bu2\n"
    normalized = Krikri::DivergenceTranscript.normalize(first, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(second, ""))
    normalized.must_equal("+++ after: /home/u/.ansible/tmp/ansible-local-<RND>/.<RND>\n")
  end

  it "leaves a named staged path, like template's, alone" do
    line = "+++ after: /home/u/.ansible/tmp/ansible-local-30zo8p_sgn/tmpvmed4a7p/template.j2\n"
    Krikri::DivergenceTranscript.normalize(line, "").must_equal(line)
  end

  it "masks the per-task staging directory a module was handed (issue #2314)" do
    # unarchive's action plugin copies a controller-side src: into the shell
    # plugin's mkdtemp dir and the module reports THAT path, so the name is new
    # on every run; two real ansible runs disagree on it like the two engines
    # do. The home above it is masked too: real resolves `~` from the passwd
    # entry rather than $HOME, so a replay's scratch HOME moves only krikri's.
    recorded = %({"cmd": ["/usr/bin/tar", "-f", "/home/u/.ansible/tmp/ansible-tmp-1796377327.1617637-2374483-162505585278327/source"]}\n)
    replayed = %({"cmd": ["/usr/bin/tar", "-f", "/tmp/case/home/.ansible/tmp/ansible-tmp-1796390854.32979-3169169-204308426691228/source"]}\n)
    normalized = Krikri::DivergenceTranscript.normalize(recorded, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(replayed, ""))
    normalized.must_equal(%({"cmd": ["/usr/bin/tar", "-f", "<ANSIBLE_HOME>/.ansible/tmp/ansible-tmp-<RND>/source"]}\n))
  end

  it "masks every path inside the staging directory, but no lookalike name" do
    line = "src: /home/u/.ansible/tmp/ansible-tmp-1796377327.1617637-2374483-162505585278327/notes.txt\n"
    Krikri::DivergenceTranscript.normalize(line, "").must_equal(
      "src: <ANSIBLE_HOME>/.ansible/tmp/ansible-tmp-<RND>/notes.txt\n")
    untouched = "src: /home/u/.ansible/tmp/ansible-tmp-archive.tar.gz\n"
    Krikri::DivergenceTranscript.normalize(untouched, "").must_equal(untouched)
  end

  it "masks fetch_file's random suffix on a staged deb/rpm, but no role-named path (issue #3557)" do
    # apt's `deb:` URL installs fetch_file's download, staged as
    # `<stem><rand8>.deb` inside the module tmpdir, and the failure msg
    # quotes that path verbatim - the 8 random chars move on every run
    # of either engine. A local deb: path the role names itself (no
    # module tmpdir above it) must keep comparing byte for byte.
    recorded = "dpkg --force-confold -i /home/u/.ansible/tmp/ansible-tmp-1796377327.1617637-2374483-162505585278327/plexmediaserver_1.5.6.3790-4613ce077_amd645mq88lgb.deb failed\n"
    replayed = "dpkg --force-confold -i /tmp/case/home/.ansible/tmp/ansible-tmp-1796390854.32979-3169169-204308426691228/plexmediaserver_1.5.6.3790-4613ce077_amd64aaaaaaaa.deb failed\n"
    normalized = Krikri::DivergenceTranscript.normalize(recorded, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(replayed, ""))
    normalized.must_equal("dpkg --force-confold -i <ANSIBLE_HOME>/.ansible/tmp/ansible-tmp-<RND>/plexmediaserver_1.5.6.3790-4613ce077_amd64<RND>.deb failed\n")
    local = "dpkg --force-confold -i /tmp/plexmediaserver_1.5.6.3790-4613ce077_amd645mq88lgb.deb failed\n"
    Krikri::DivergenceTranscript.normalize(local, "").must_equal(local)
  end

  it "masks the staged file a validate: command was handed, on both engines (issue #2482)" do
    # Each engine stages the source at a random path and then names THAT path
    # in the failure's `cmd` (run_command echoes the argv it exec'd), so the two
    # runs disagree on the path exactly like they do on copy's diff header. A
    # validator that never starts fails on this result, and nothing else in the
    # fatal move between runs.
    ansible = %(failed: {... "cmd": "/usr/sbin/named-checkzone db.root /home/u/.ansible/tmp/ansible-tmp-1796828985.6805012-2385517-237671517607062/.source.root", "msg": "Error executing command.", "rc": 2 ...}\n)
    krikri = %(failed: {... "cmd": "/usr/sbin/named-checkzone db.root /tmp/krikri-spec/.krikri-playbook-copy-6e19e5bc410ec2ba.tmp", "msg": "Error executing command.", "rc": 2 ...}\n)
    normalized = Krikri::DivergenceTranscript.normalize(ansible, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(krikri, ""))
    normalized.must_equal(
      %(failed: {... "cmd": "/usr/sbin/named-checkzone db.root <VALIDATE_TMP>", "msg": "Error executing command.", "rc": 2 ...}\n))
  end

  it "masks the ansiballz payload directory a missing-library traceback names (issue #3120)" do
    # real stages the module payload in tempfile.mkdtemp(prefix='ansible_
    # <module>_payload_') under the TARGET's temp dir and a traceback built
    # from inside the payload names that directory, so two runs of the same
    # task disagree on the random suffix - and on the temp dir above it,
    # which the suite's own TMPDIR re-points at a scratch tree. The zip
    # basename, the frame's inner path, its line number and the error line
    # all keep comparing.
    ansible = %("traceback": "Traceback (most recent call last):\\n  File \\"/tmp/ansible_community.general.redis_payload_rd5djzn7/ansible_community.general.redis_payload.zip/ansible_collections/community/general/plugins/module_utils/redis.py\\", line 18, in <module>\\n    from redis import Redis\\nModuleNotFoundError: No module named 'redis'\\n"\n)
    krikri = %("traceback": "Traceback (most recent call last):\\n  File \\"/tmp/krikri-spec/s3/ansible_community.general.redis_payload_i0acific/ansible_community.general.redis_payload.zip/ansible_collections/community/general/plugins/module_utils/redis.py\\", line 18, in <module>\\n    from redis import Redis\\nModuleNotFoundError: No module named 'redis'\\n"\n)
    normalized = Krikri::DivergenceTranscript.normalize(ansible, "")
    normalized.must_equal(Krikri::DivergenceTranscript.normalize(krikri, ""))
    normalized.must_include(
      %(File \\"<PAYLOAD>/ansible_community.general.redis_payload.zip/ansible_collections/community/general/plugins/module_utils/redis.py\\", line 18))
  end

  it "keeps the payload zip name and any other path beside the payload dir" do
    # The mask covers exactly one directory; a zip basename on its own (no
    # directory in front of it) is not a payload path and keeps comparing.
    text = %(expanded: ansible_community.general.redis_payload.zip\n)
    Krikri::DivergenceTranscript.normalize(text, "").must_equal(text)
  end

  it "concatenates stdout then stderr and normalizes both" do
    stdout = "PLAY [/tmp/case/play.yml] ***\nok: [localhost]\n"
    stderr = "[WARNING]: /tmp/case/roles/r/defaults/main.yml:2:22\n"
    Krikri::DivergenceTranscript
      .combine(stdout, stderr, "/tmp/case")
      .must_equal("PLAY [<WORK>/play.yml] ***\nok: [localhost]\n" \
                  "[WARNING]: <WORK>/roles/r/defaults/main.yml:2:22\n")
  end

  it "keeps stderr after stdout even when stderr came first chronologically" do
    # Real ansible block-buffers stdout when redirected, so its stderr lands
    # after the whole of stdout; krikri line-buffers and interleaves. The
    # combine step is what makes the two comparable, so the order is
    # stdout-then-stderr by definition, never by arrival time.
    combined = Krikri::DivergenceTranscript.combine("out\n", "err\n", "/tmp/case")
    combined.must_equal("out\nerr\n")
  end

  it "reports nothing when the transcripts are identical" do
    Krikri::DivergenceTranscript.report("a\nb\n", "a\nb\n").must_equal("")
  end

  it "reports the first diverging line with context and both sizes" do
    expected = "1\n2\n3\n4\n5\n6\n7\n8\n"
    actual = "1\n2\n3\n4\nCHANGED\n6\n7\n8\n"
    report = Krikri::DivergenceTranscript.report(expected, actual)

    report.must_include("transcript diverges at line 5")
    report.must_include("- 5\n")
    report.must_include("+ CHANGED\n")
    report.must_include("  2\n")
    report.must_include("  7\n")
    report.must_include("expected #{expected.bytesize} bytes, got #{actual.bytesize} bytes")
  end

  it "reports a transcript that stops early" do
    report = Krikri::DivergenceTranscript.report("a\nb\n", "a\n")
    report.must_include("transcript diverges at line 2")
    report.must_include("- b\n")
    # An extra blank line real printed and krikri did not is a divergence in
    # its own right (the transcript is exact), so the missing side shows as
    # an empty `+` line rather than being smoothed over.
    Krikri::DivergenceTranscript.report("a\n", "a\n\n").must_include("- \n")
  end
end

describe "divergence case invocation" do
  it "reads flags.txt as one CLI argument per line, ignoring blanks" do
    dir = PluginSpecHelper.tmp_path("divergence-case-flags-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "flags.txt"), "--check\n\n  -e  \nsudo_pair_unpack_directory=x\n")
    Krikri::DivergenceCase.flags(dir).must_equal(["--check", "-e", "sudo_pair_unpack_directory=x"])
  end

  it "uses no flags for a case without flags.txt" do
    dir = PluginSpecHelper.tmp_path("divergence-case-noflags-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    Krikri::DivergenceCase.flags(dir).must_equal([] of String)
  end

  it "prefers a case's own inventory over the implicit localhost" do
    dir = PluginSpecHelper.tmp_path("divergence-case-inv-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    Krikri::DivergenceCase.inventory_args(dir).must_equal(["-i", "localhost,"])
    File.write(File.join(dir, "inventory.ini"), "[local]\nlocalhost ansible_connection=local\n")
    Krikri::DivergenceCase.inventory_args(dir).must_equal(["-i", "inventory.ini"])
  end

  it "builds inventory, connection, flags and the playbook in that order" do
    dir = PluginSpecHelper.tmp_path("divergence-case-args-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "flags.txt"), "--check\n")
    File.write(File.join(dir, "inventory.ini"), "[local]\nlocalhost ansible_connection=local\n")
    Krikri::DivergenceCase.run_args(dir).must_equal(
      ["-i", "inventory.ini", "-c", "local", "--check", "playbook.yml"])
  end

  it "pins the environment and clears the fact-gathering variables" do
    env = Krikri::DivergenceCase.env("/tmp/case/home", "/tmp/case")
    env["ANSIBLE_NOCOLOR"].must_equal("1")
    env["HOME"].must_equal("/tmp/case/home")
    # nil removes the variable: this box exports these, and either one changes
    # the task list or the facts a case runs against.
    env["ANSIBLE_GATHERING"]?.must_be_nil
    env["ANSIBLE_CACHE_PLUGIN"]?.must_be_nil
    env["ANSIBLE_CACHE_PLUGIN_CONNECTION"]?.must_be_nil
    env.has_key?("ANSIBLE_GATHERING").must_equal(true)
  end

  it "clears the docker daemon selectors a case's recording and replay must share" do
    env = Krikri::DivergenceCase.env("/tmp/case/home", "/tmp/case")
    # DOCKER_HOST alone flips a docker_* case between "unreachable socket" and
    # "rootless podman answers": the same role succeeded in a capture and
    # failed in the replay, and the capture gate called the case's expected.out
    # unreproducible (issue #1611).
    Krikri::DivergenceCase::DOCKER_ENV.each do |name|
      env.has_key?(name).must_equal(true)
      env[name]?.must_be_nil
    end
  end

  it "pins PATH so a get_bin_path failure names the same directories every run" do
    env = Krikri::DivergenceCase.env("/tmp/case/home", "/tmp/case")
    # get_bin_path's failure text lists the directories it searched, so an
    # inherited PATH would put this developer shell's own entries (a random
    # AppImage mount point included) into the recording and into every replay.
    env["PATH"].must_equal("/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
  end

  it "lets a case's env.txt override the harness environment" do
    dir = PluginSpecHelper.tmp_path("divergence-case-env-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    # Issue #1643's synchronize case is triggered by the RUNNING process's
    # PATH, not by the play's environment: keyword, which only the module
    # process sees - so the case has to be able to move PATH itself.
    File.write(File.join(dir, "env.txt"), "# no rsync here\nPATH=/nonexistent/case-bin\nKRIKRI_CASE_FLAG=1\n")

    env = Krikri::DivergenceCase.env(File.join(dir, "home"), dir)
    env["PATH"].must_equal("/nonexistent/case-bin")
    env["KRIKRI_CASE_FLAG"].must_equal("1")
    # The rest of the pinned environment is untouched by an override file.
    env["HOME"].must_equal(File.join(dir, "home"))
    env["ANSIBLE_GATHERING"]?.must_be_nil
  end

  it "pins PYTHONHASHSEED so set-order output is deterministic across runs" do
    env = Krikri::DivergenceCase.env("/tmp/case/home", "/tmp/case")
    # CPython randomizes its string hash secret per process unless
    # PYTHONHASHSEED pins it, so any transcript built from set order
    # (issue #2621's firewalld_info zones, #2232's docker intersect, #2161's
    # illegal-key order) flips between a recording and its replay.
    env["PYTHONHASHSEED"].must_equal("0")
  end

  it "lets a case's env.txt override the pinned PYTHONHASHSEED" do
    dir = PluginSpecHelper.tmp_path("divergence-case-hashseed-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    # A case that deliberately exercises hash randomization opts out of the
    # harness pin by naming its own seed in env.txt; the case value is
    # applied last, so it wins over the default.
    File.write(File.join(dir, "env.txt"), "PYTHONHASHSEED=4242\n")

    env = Krikri::DivergenceCase.env(File.join(dir, "home"), dir)
    env["PYTHONHASHSEED"].must_equal("4242")
  end

  it "treats expected.out and NOTES.md as recorded results, not input" do
    Krikri::DivergenceCase::RECORDED.includes?("expected.out").must_equal(true)
    Krikri::DivergenceCase::RECORDED.includes?("NOTES.md").must_equal(true)
    Krikri::DivergenceCase::RECORDED.includes?("playbook.yml").must_equal(false)
  end

  describe "environment identity" do
    it "masks the recorded and the running identity in owner/group/uid/gid" do
      me = Krikri::DivergenceTranscript.current_user
      text = %({"gid": 1000, "group": "labros", "owner": "labros", "uid": 1000}\n) +
             %({"gid": #{Krikri::DivergenceTranscript.current_gid}, "group": "#{Krikri::DivergenceTranscript.current_group}", "owner": "#{me}", "uid": #{LibC.getuid}}\n)
      masked = %({"gid": <ID>, "group": "<GROUP>", "owner": "<USER>", "uid": <ID>}\n)
      Krikri::DivergenceTranscript.normalize(text, "").must_equal(masked * 2)
    end

    it "leaves any other owner, group, uid or gid alone" do
      text = %({"gid": 0, "group": "root", "owner": "root", "uid": 4242, "name": "labros"}\n)
      Krikri::DivergenceTranscript.normalize(text, "").must_equal(text)
    end

    it "masks the recorded and given hostname, whole quoted values only" do
      text = "\"name\": \"floridian-goat\" 'value': 'crushworker01' 'crushworker011' [crushworker01]\n"
      Krikri::DivergenceTranscript.normalize(text, "", "crushworker01")
        .must_equal("\"name\": \"<HOSTNAME>\" 'value': '<HOSTNAME>' 'crushworker011' [crushworker01]\n")
    end

    it "masks the running fqdn when socket.getfqdn differs from the hostname" do
      fqdn = "fe80::4ff:c4ff:fe5a:9215%2"
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "node1", [1_i64], "u", fqdn) }
      n.call("skipping: [localhost] => (item={'name': 'ServerName', 'value': 'fe80::4ff:c4ff:fe5a:9215%2'})\n")
        .must_equal("skipping: [localhost] => (item={'name': 'ServerName', 'value': '<HOSTNAME>'})\n")
      n.call(%("ansible_fqdn": "#{fqdn}"\n)).must_equal(%("ansible_fqdn": "<HOSTNAME>"\n))
    end

    it "masks only the ssh_host_keys fact list" do
      a = %("ssh_host_keys": [])
      b = %("ssh_host_keys": ["ansible_ssh_host_key_rsa_public"])
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "") }
      n.call(a).must_equal(n.call(b))
      n.call(a).must_equal(%("ssh_host_keys": <SSH_HOST_KEYS>))
    end

    it "masks MaxClientsPerIP's value when it is the recorded or running core count" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "h", [6_i64]) }
      line = ->(v : Int32) { "changed: [localhost] => (item={'key': 'MaxClientsPerIP', 'value': #{v}})\n" }
      masked = "changed: [localhost] => (item={'key': 'MaxClientsPerIP', 'value': <CORES>})\n"
      n.call(line.call(8)).must_equal(masked)
      n.call(line.call(6)).must_equal(masked)
    end

    it "leaves other core counts and other keys alone" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "h", [6_i64]) }
      a = "(item={'key': 'MaxClientsPerIP', 'value': 7})\n"
      b = "(item={'key': 'MaxClients', 'value': 8})\n"
      c = "(item={'key': 'MaxClientsPerIP', 'value': 68})\n"
      [a, b, c].each { |text| n.call(text).must_equal(text) }
    end

    it "masks identity inside a JSON string nested in a msg" do
      text = %("msg": "{\\"uid\\": 1000, \\"gid\\": 1000, \\"owner\\": \\"labros\\", \\"group\\": \\"labros\\", \\"mode\\": \\"0644\\"}"\n)
      Krikri::DivergenceTranscript.normalize(text, "").must_equal(
        %("msg": "{\\"uid\\": <ID>, \\"gid\\": <ID>, \\"owner\\": \\"<USER>\\", \\"group\\": \\"<GROUP>\\", \\"mode\\": \\"0644\\"}"\n))
    end

    it "masks the user name as a dict key or item echo, not inside other words" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "h", [1_i64]) }
      n.call("ok: [localhost] => (item=labros)\n").must_equal("ok: [localhost] => (item=<USER>)\n")
      n.call(%("getent_passwd": {"labros": ["x"]}\n)).must_equal(%("getent_passwd": {"<USER>": ["x"]}\n))
      other = "ok: (item=labrose) (item=root) /home/labros\n"
      n.call(other).must_equal(other)
    end

    it "masks the recorded hostname as a bare word and the running one only in item/path shapes" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "crushworker01", [1_i64]) }
      n.call("checking floridian-goat in /node/floridian-goat\n").must_equal("checking <HOSTNAME> in /node/<HOSTNAME>\n")
      n.call("(item=crushworker01) node-crushworker01.json\n").must_equal("(item=<HOSTNAME>) node-<HOSTNAME>.json\n")
      keep = "changed: [crushworker01] crushworker011 floridian-goats\n"
      n.call(keep).must_equal(keep.sub("floridian-goats", "floridian-goats"))
    end

    it "masks the worker's identity and host in the shapes the recorded transcripts carry" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "crushworker01", [1_i64], "crush") }
      # getent_passwd result for the running user, and the recorded one
      n.call(%("getent_passwd": {"crush": ["x", "999", "989", "", "/home/crush", "/bin/sh"]})).must_equal(
        n.call(%("getent_passwd": {"labros": ["x", "1000", "1000", "Labros", "/home/labros", "/bin/bash"]})))
      n.call(%("getent_passwd": {"crush": ["x", "999", "989", "", "/home/crush", "/bin/sh"]}))
        .must_equal(%("getent_passwd": {"<USER>": ["x", <GETENT_FIELDS>]}))
      # a debug msg that is exactly the user name
      n.call(%(    "msg": "crush"\n)).must_equal(n.call(%(    "msg": "labros"\n)))
      n.call(%(    "msg": "crush"\n)).must_equal(%(    "msg": "<USER>"\n))
      # a loop item dict's `user` field, in either quote spelling
      n.call(%(included: [localhost] => (item={'user': 'crush', 'home': '/x'})\n))
        .must_equal(n.call(%(included: [localhost] => (item={'user': 'labros', 'home': '/x'})\n)))
      n.call(%(=> (item={"user": "crush"})\n)).must_equal(%(=> (item={"user": "<USER>"})\n))
      n.call(%(=> (item={'user': 'guest'})\n)).must_equal(%(=> (item={'user': 'guest'})\n))
      n.call(%("msg": "{\\"item\\": {\\"user\\": \\"crush\\"}}"\n))
        .must_equal(n.call(%("msg": "{\\"item\\": {\\"user\\": \\"labros\\"}}"\n)))
      # escaped JSON carrying the fqdn
      n.call(%(\\"ansible_fqdn\\": \\"crushworker01\\")).must_equal(n.call(%(\\"ansible_fqdn\\": \\"floridian-goat\\")))
      # banner padding follows the hostname's length
      a = "TASK [r : Check: floridian-goat] *************\n"
      b = "TASK [r : Check: crushworker01] ***********\n"
      n.call(a).must_equal(n.call(b))
    end

    it "keeps other messages, getent users and banners as they are" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "crushworker01", [1_i64], "crush") }
      keep = %(    "msg": "root"\n"getent_passwd": {"root": ["x", "0", "0", "root", "/root", "/bin/bash"]}\nTASK [r : Other] *****\n)
      n.call(keep).must_equal(keep)
    end

    it "makes the worker's real 2177, 2376 and 2537 lines equal the recorded ones" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "crushworker01", [1_i64], "crush") }
      n.call(%(    "msg": "checking crushworker01"\n)).must_equal(n.call(%(    "msg": "checking floridian-goat"\n)))
      n.call(%(..., "failed": false, "item": "crush"}, "msg": "x"\n))
        .must_equal(n.call(%(..., "failed": false, "item": "labros"}, "msg": "x"\n)))
      worker = %(    "msg": "{\\"ansible_fqdn\\": \\"crushworker01\\", \\"diff\\": {\\"after\\": \\"hostname = somename\\\\n\\", \\"before\\": \\"hostname = crushworker01\\\\n\\"}}"\n)
      n.call(worker).must_equal(n.call(worker.gsub("crushworker01", "floridian-goat")))
    end

    it "keeps other hosts and users in the same shapes" do
      n = ->(x : String) { Krikri::DivergenceTranscript.normalize(x, "", "crushworker01", [1_i64], "crush") }
      keep = %("msg": "checking otherhost"\n"item": "root"\n\\"before\\": \\"hostname = otherhost\\\\n\\"\n)
      n.call(keep).must_equal(keep)
    end
  end
end
