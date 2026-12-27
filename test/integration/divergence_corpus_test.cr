require "../minitest_helper"
require "../../src/krikri/divergence_transcript"

# One `it` per case, in its own file: a branch capturing a case adds a file
# instead of editing this one, so concurrent branches never conflict here.
require "./divergence_cases/*"

# Cases that build a REAL virtualenv (`python3 -m venv` without
# `--without-pip`, so ensurepip runs) live in this describe instead of the
# ordinary corpus one, and it is serial! and shard_together!: one venv
# creation at a time, on one shard, rather than up to one per fiber per
# shard. A full suite's 48 fibers (six shards, eight workers each) holding
# venv builds at the same moment pushed a 16 GB box into the OOM killer,
# which SIGKILLed an ensurepip mid-build (`died with <Signals.SIGKILL: 9>`,
# issue #2848). The cases and their expected transcripts are unchanged;
# only how many of them can create a venv at once is. A new case whose
# playbook builds a venv belongs in this describe too.
describe "divergence corpus venv builders" do
  serial!
  shard_together!
end

# The divergence regression corpus: one `it` per case under
# test/fixtures/divergence/<issue>-<slug>/, each asserting that
# krikri-playbook's FULL transcript (stdout followed by stderr, after the
# scratch directory is normalized to <WORK>) equals the transcript real
# ansible-playbook 2.21.6 prints for the same role YAML.
#
# This is deliberately the opposite of the old hand-written regression tests'
# `must_include` assertions: those could only catch MISSING output, so a fix
# that started printing an extra warning block still passed. A corpus case's
# expected.out is captured from real ansible (bin/krikri-capture-case, rules in
# test/fixtures/divergence/README.md) and never from krikri's own output, which
# would enshrine the bug. Normalization, the stdout-then-stderr ordering and the
# failure report come from Krikri::DivergenceTranscript, the same module the
# capture tool writes through.
#
# The suite runs krikri-playbook as a subprocess, exactly like
# inject_facts_deprecation_test.cr.
#
# Cases that cannot run in-process (real package/service/crontab/pip mutation)
# are listed in test/fixtures/divergence/live/cases.txt for a real-host round
# instead, and are not replayed here.
private DIVERGENCE_ROOT   = File.expand_path("../fixtures/divergence", __DIR__)
private DIVERGENCE_BINARY = File.expand_path("../../bin/krikri-playbook", __DIR__)

# Every corpus case, derived from the fixtures themselves: a `<issue>-<slug>`
# directory with a playbook.yml under test/fixtures/divergence/ is a case, and
# a directory without one is not. This used to be a hand-kept list, so every
# fix branch that captured a case appended to this same array and to an `it`
# below it: branches landing together then conflicted on this file at rebase
# time and their fixes were lost (issue #1726, #1727, #1738, #1733 in one
# night). The directory is the listing; the guard below still refuses a
# directory that is not named like a case.
private DIVERGENCE_CASES = Dir.children(DIVERGENCE_ROOT)
  .select { |entry| File.directory?(File.join(DIVERGENCE_ROOT, entry)) }
  .reject { |entry| entry == "live" }
  .select { |entry| File.exists?(File.join(DIVERGENCE_ROOT, entry, "playbook.yml")) }
  .map do |entry|
    issue, slug = entry.split('-', 2)
    {issue: issue.to_i, slug: slug}
  end
  .sort_by! { |kase| {kase[:issue], kase[:slug]} }

private def divergence_case_dir(issue : Int32, slug : String) : String
  plain = "#{issue}-#{slug}"
  return plain if Dir.exists?(File.join(DIVERGENCE_ROOT, plain))
  padded = "#{issue.to_s.rjust(4, '0')}-#{slug}"
  Dir.exists?(File.join(DIVERGENCE_ROOT, padded)) ? padded : plain
end

# The issue numbers `live/cases.txt` schedules for a real-host round. A
# live-only case still gets a `<issue>-<slug>/` directory from the
# extractor, but no playbook.yml: its `task.yml` is run there instead, so
# the guard below must not read it as a silently skipped replay case.
private def divergence_live_issues : Set(Int32)
  path = File.join(DIVERGENCE_ROOT, "live", "cases.txt")
  return Set(Int32).new unless File.exists?(path)
  File.read_lines(path).compact_map do |line|
    next if line.empty? || line.starts_with?("#")
    key = line.split('\t', 2).first
    key.to_i if key.matches?(/\A\d+\z/)
  end.to_set
end

# Run krikri-playbook over a copy of the case in private scratch space, the
# way the suite runs every playbook, and return its normalized transcript plus
# its exit status (a case whose `exit_code.txt` records real's rc needs
# both: a refusal shape can differ in process status alone).
#
# The scratch root keeps the path short enough: HOME is dir/home, and ansible's
# ~/.ansible/cp/<sha1> ControlPath is a unix socket path OpenSSH caps at 108
# bytes. Under the checkout's deep test/tmp tree that path overflows and ssh
# fails with "ControlPath too long" instead of the connection error the short
# capture directory recorded. The replay dir still has to be at least as long
# as the capture tool's (44+ bytes): a TASK banner naming the work dir is
# clamped to ansible's minimum three stars there, and a shorter path would
# leave extra stars in the actual transcript.
private DIVERGENCE_SCRATCH_ROOT = "/var/tmp"

private def replay_divergence_case_with_status(issue : Int32, slug : String) : {String, Int32}
  name = divergence_case_dir(issue, slug)
  source = File.join(DIVERGENCE_ROOT, name)
  dir = File.join(DIVERGENCE_SCRATCH_ROOT, "krikri-divergence-replay-#{Random::Secure.hex(8)}")
  FileUtils.mkdir_p(dir)
  begin
    # expected.out/NOTES.md are the case's recorded result, not its input.
    # copy_inputs also normalizes the copied tree's directory and file modes,
    # which keeps an external plugin root (issues #1757, #1758) non-writable
    # and a copied fixture's reported mode independent of the checkout umask
    # (issue #2563).
    # It runs BEFORE the home dir is ensured: a case that ships its own home/
    # tree (issue #2460's fake ~/.aws) must land as dir/home itself, and
    # creating dir/home first would nest the copy one level down.
    Krikri::DivergenceCase.copy_inputs(source, dir)
    FileUtils.mkdir_p(File.join(dir, "home"))

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    # The invocation and environment are Krikri::DivergenceCase's: the case's
    # optional flags.txt/inventory.ini decide the argv, HOME is the case's own
    # scratch dir (a `~/...` path must never reach the developer's real home),
    # an optional env.txt may move the case's own environment, and the
    # fact-gathering env vars are cleared. An optional umask.txt applies that
    # umask to the engine child only.
    command, args = Krikri::DivergenceCase.run_command(
      DIVERGENCE_BINARY,
      Krikri::DivergenceCase.run_args(dir),
      Krikri::DivergenceCase.umask(dir))
    status = Process.run(
      command,
      args,
      output: stdout,
      error: stderr,
      chdir: dir,
      env: Krikri::DivergenceCase.env(File.join(dir, "home"), dir),
    )

    # stdout then stderr, normalized to <WORK>: the same combine the capture
    # tool writes expected.out with.
    transcript = Krikri::DivergenceTranscript.combine(stdout.to_s, stderr.to_s, dir)
    {transcript, status.exit_code}
  ensure
    PluginSpecHelper.force_rm_rf(dir)
  end
end

private def replay_divergence_case(issue : Int32, slug : String) : String
  replay_divergence_case_with_status(issue, slug).first
end

# The whole point of the corpus: the FULL transcript must equal real ansible's,
# so an extra warning block fails exactly like a missing one. Returns the
# recorded and replayed transcripts plus the failure report, which each `it`
# hands to assert_equal (minitest's assertions are only available inside a
# spec).
# Public because each case's `it` lives in its own required file, and a
# private top-level def is only visible in the file that defines it.
def divergence_transcripts(issue : Int32, slug : String) : {String, String, String}
  name = divergence_case_dir(issue, slug)
  # expected.out is stored already-normalized by the capture tool, but
  # normalizing it again here keeps the comparison symmetric for any
  # line the capture-time normalization could not reach (issue #2572:
  # a boolean enumeration nested inside a debug dump's JSON string,
  # whose sort the capture tool now also applies - the stored text and
  # the freshly normalized one must agree either way).
  expected = Krikri::DivergenceTranscript.normalize(File.read(File.join(DIVERGENCE_ROOT, name, "expected.out")), "")
  actual = replay_divergence_case(issue, slug)
  {expected, actual, "#{name}: #{Krikri::DivergenceTranscript.report(expected, actual)}"}
end

# The same replay, plus the process-status half of a case that recorded one
# (`exit_code.txt` from the capture tool). Returns the recorded/actual
# transcripts and the expected/actual exit codes; expected is nil for every
# case whose exit status is not part of its behaviour.
def divergence_transcripts_and_exit(issue : Int32, slug : String) : {String, String, String, Int32?, Int32}
  name = divergence_case_dir(issue, slug)
  expected = Krikri::DivergenceTranscript.normalize(File.read(File.join(DIVERGENCE_ROOT, name, "expected.out")), "")
  actual, actual_rc = replay_divergence_case_with_status(issue, slug)
  expected_rc = Krikri::DivergenceCase.expected_exit_code(File.join(DIVERGENCE_ROOT, name))
  {expected, actual, "#{name}: #{Krikri::DivergenceTranscript.report(expected, actual)}", expected_rc, actual_rc}
end

describe "divergence corpus" do
  it "replays every case directory exactly once" do
    replayed = Dir.children(File.join(__DIR__, "divergence_cases"))
      .select { |entry| entry.ends_with?(".cr") }
      .map { |entry| entry.rchop(".cr") }
    expected = DIVERGENCE_CASES.map { |kase| divergence_case_dir(kase[:issue], kase[:slug]) }
    replayed.sort.must_equal(expected.sort)
    # The file name alone is not enough: the gate selects a case by its test
    # method name, and a replay run that matches no test exits 0 - a hand-written
    # file with a misspelled `it` would pass the gate without replaying anything.
    replayed.each do |name|
      body = File.read(File.join(__DIR__, "divergence_cases", "#{name}.cr"))
      body.scan(/it "replays [^"]+"/).size.must_equal(1, "divergence_cases/#{name}.cr must declare exactly one replay")
      body.must_include(%(it "replays #{name}" do))
    end
    # Two slugs that fold to the same minitest method would silently drop one.
    methods = replayed.map { |name| name.strip.gsub(/[^\p{L}\p{N}]+/, "_") }
    methods.uniq.size.must_equal(methods.size, "two cases fold to the same test method name")
  end

  it "names every case directory <issue>-<slug> and ships its playbook" do
    live_issues = divergence_live_issues
    Dir.children(DIVERGENCE_ROOT)
      .select { |entry| File.directory?(File.join(DIVERGENCE_ROOT, entry)) }
      .reject { |entry| entry == "live" }
      .each do |entry|
        entry.matches?(/\A\d+-\S+\z/).must_equal(true, "#{entry} is not named <issue>-<slug>")
        next if File.exists?(File.join(DIVERGENCE_ROOT, entry, "playbook.yml"))
        # A live-only case ships task.yml instead of a playbook: it cannot
        # run in-process, and live/cases.txt (keyed by issue) schedules it.
        issue = entry.split('-', 2).first.to_i
        live_case = File.exists?(File.join(DIVERGENCE_ROOT, entry, "task.yml")) && live_issues.includes?(issue)
        live_case.must_equal(true, "#{entry} has no playbook.yml, so the corpus would silently skip it")
      end
  end
end
