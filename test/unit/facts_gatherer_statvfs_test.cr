require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Perf follow-up: gather_mount_space_stats now reads statvfs(2) directly
# instead of forking `stat -f` per mount, and the /proc, /sys file reads
# that used to fork `cat` now read directly. Both changes are pure
# plumbing, so these tests pin the VALUES, not the mechanism: the mount
# numbers must stay identical to `stat -f` (== os.statvfs), and the file
# read must keep capture("cat", ...)'s contract (stripped content, ""
# when the file is missing or unreadable).
describe "Krikri::FactsGatherer statvfs and file reads (facts_gatherer_statvfs_test.cr)" do
  # These specs read state the rest of the suite owns: the live occupancy of
  # `/` and `/tmp`, and whichever `stat`, `cat` and `python3` PATH resolves to
  # at that moment. `serial!` only orders serial tests against each other, so
  # it would leave a concurrent test's ENV window (a shimmed python3, a PATH
  # without /usr/bin) free to land between these readings; exclusive! quiesces
  # the process for the few milliseconds each reading needs.
  exclusive!

  # Even quiesced, this process is one of several shard processes, so the
  # reference is still read from a filesystem the others write to. What this
  # spec pins is FIELD SELECTION and ARITHMETIC, not instantaneous occupancy:
  # the invariant fields (block size, block total, inode total, and the
  # products built from them) stay pinned exactly, while a field that moves
  # under concurrent writes need only match the reference within a small
  # absolute drift budget - orders of magnitude below the gap a confused
  # field (f_bfree vs f_bavail) or a wrong multiplier produces.
  private VOLATILE_BLOCK_BUDGET = 8192 # 32 MiB on a 4 KiB-block fs
  private VOLATILE_INODE_BUDGET = 2048

  # The moving entries sit at the same index in both reference programs
  # below: `stat -f`'s %a/%d and os.statvfs's f_bavail/f_favail.
  private VOLATILE_BLOCK_INDEX = 3
  private VOLATILE_INODE_INDEX = 5

  private def within_reference_window(low : Int64, high : Int64, actual : Int64, budget : Int64 = VOLATILE_BLOCK_BUDGET.to_i64) : Nil
    lo, hi = {low, high}.min, {low, high}.max
    (actual >= lo - budget && actual <= hi + budget).must_equal(
      true, "expected #{actual} to match the reference readings #{lo}..#{hi} within #{budget}")
  end

  # A shard process's own writers are quiesced by exclusive!, but CI's other
  # shards run docker/podman work whose bursts move tens of megabytes in the
  # milliseconds between two readings of the same mount (measured: 50 MiB in
  # 5 ms while another suite ran). One reference before and one after the
  # plugin call cannot tell a window like that from a wrong field or
  # multiplier, so the triple is re-read until the window is quiet enough to
  # trust. A systematic mismatch never settles, so only transient
  # interference is discarded; on timeout the ordinary window assertion
  # fails with the drift it saw.
  private QUIET_WINDOW_SECONDS = 5.seconds

  private def settled_mount_readings(mount : String, &reference : -> Array(Int64))
    deadline = Time.instant + QUIET_WINDOW_SECONDS
    loop do
      before = reference.call
      stats = Krikri::FactsGatherer.gather_mount_space_stats(mount)
      after = reference.call
      return {before, stats, after} if quiet_reference_window?(before, after, stats)
      return {before, stats, after} if Time.instant >= deadline
      # Yield to the writer instead of sampling into it again.
      sleep 1.millisecond
    end
  end

  private def quiet_reference_window?(before : Array(Int64), after : Array(Int64),
                                      stats : Hash(String, Int64 | String)) : Bool
    block_available = stats["block_available"].as(Int64)
    inode_available = stats["inode_available"].as(Int64)
    {before, after}.all? do |reference|
      (reference[VOLATILE_BLOCK_INDEX] - block_available).abs <= VOLATILE_BLOCK_BUDGET &&
        (reference[VOLATILE_INODE_INDEX] - inode_available).abs <= VOLATILE_INODE_BUDGET
    end && (before[VOLATILE_BLOCK_INDEX] - after[VOLATILE_BLOCK_INDEX]).abs <= VOLATILE_BLOCK_BUDGET &&
      (before[VOLATILE_INODE_INDEX] - after[VOLATILE_INODE_INDEX]).abs <= VOLATILE_INODE_BUDGET
  end

  it "matches stat -f exactly for every mount-space field on / and /tmp" do
    {"/", "/tmp"}.each do |mount|
      read = -> {
        `stat -f --format='%S %b %f %a %c %d' #{mount}`.strip.split(" ").map(&.to_i64)
      }
      before, stats, after = settled_mount_readings(mount) { read.call }
      frsize, block_total, _, block_available, inode_total, inode_free = before
      _, _, _, block_available2, _, inode_free2 = after

      # `stat -f`'s %S is f_frsize, the multiplier ansible's get_mount_size
      # uses for size_total/size_available. `block_size` is f_bsize instead,
      # and block_used counts f_bavail (non-root) as taken, both pinned
      # against os.statvfs in the python test below.
      stats["block_total"].must_equal(block_total)
      within_reference_window(block_available, block_available2, stats["block_available"].as(Int64))
      within_reference_window(block_total - block_available, block_total - block_available2, stats["block_used"].as(Int64))
      stats["size_total"].must_equal(frsize * block_total)
      within_reference_window(frsize * block_available, frsize * block_available2, stats["size_available"].as(Int64), VOLATILE_BLOCK_BUDGET * frsize)
      stats["inode_total"].must_equal(inode_total)
      within_reference_window(inode_free, inode_free2, stats["inode_available"].as(Int64), VOLATILE_INODE_BUDGET)
      within_reference_window(inode_total - inode_free, inode_total - inode_free2, stats["inode_used"].as(Int64), VOLATILE_INODE_BUDGET)
    end
  end

  it "matches python3 os.statvfs f_bsize/f_frsize/f_blocks/f_bavail for block_size/size math" do
    python = Process.find_executable("python3")
    skip "python3 not available" unless python

    pycode = "import os; s=os.statvfs('/'); print(s.f_bsize, s.f_frsize, s.f_blocks, s.f_bavail, s.f_files, s.f_favail)"
    read = -> {
      Krikri::FactsGatherer.capture(python, ["-c", pycode]).split(" ").map(&.to_i64)
    }
    before, stats, after = settled_mount_readings("/") { read.call }
    bsize, frsize, blocks, bavail, files, favail = before
    _, _, _, bavail2, _, favail2 = after

    stats["block_size"].must_equal(bsize)
    stats["block_total"].must_equal(blocks)
    stats["size_total"].must_equal(frsize * blocks)
    within_reference_window(bavail, bavail2, stats["block_available"].as(Int64))
    stats["inode_total"].must_equal(files)
    within_reference_window(favail, favail2, stats["inode_available"].as(Int64), VOLATILE_INODE_BUDGET)
  end

  it "returns an empty hash when statvfs fails on a nonexistent path" do
    missing = PluginSpecHelper.tmp_path("facts-statvfs", "no-such-mount")
    Krikri::FactsGatherer.gather_mount_space_stats(missing).must_equal({} of String => Int64 | String)
  end

  it "reads a /proc file identically to cat, stripped" do
    path = "/proc/sys/kernel/hostname"
    Krikri::FactsGatherer.read_file_stripped(path).must_equal(`cat #{path}`.strip)
  end

  it "strips surrounding whitespace from a read file like capture cat did" do
    path = PluginSpecHelper.tmp_path("facts-statvfs", "padded.txt")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "  padded value\n")
    Krikri::FactsGatherer.read_file_stripped(path).must_equal("padded value")
  end

  it "returns an empty string for a missing file, like capture cat did" do
    missing = PluginSpecHelper.tmp_path("facts-statvfs", "no-such-file")
    Krikri::FactsGatherer.read_file_stripped(missing).must_equal("")
  end

  it "returns an empty string for an unreadable /proc-style file" do
    # /proc/sys/vm/drop_caches exists but is writable-only, never readable;
    # the contract is "" rather than a raise.
    Krikri::FactsGatherer.read_file_stripped("/proc/sys/vm/drop_caches").must_equal("")
  end
end
