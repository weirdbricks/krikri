require "../minitest_helper"
require "../../src/krikri/gc_warning_guard"

# Boehm's finalization-cycle warning is emitted mid-run on stderr whenever
# finalizable objects form an unreachable cycle (Crystal's Process pipe
# fibers do), which made a divergence transcript differ from ansible's by
# a stray "GC Warning: Finalization cycle involving (???)" line. The guard
# drops that line and the repeated-large-block warning Crystal already
# dropped; every other GC warning still reaches stderr.
describe "GC warning guard" do
  it "silences the finalization-cycle and repeated-large-block warnings" do
    Krikri::GCWarningGuard.silenced?("GC Warning: Finalization cycle involving 0x1234\n".to_unsafe).must_equal(true)
    Krikri::GCWarningGuard.silenced?("GC Warning: Repeated allocation of very large block (appr. size 4096):\n".to_unsafe).must_equal(true)
  end

  it "keeps unrelated GC warnings" do
    Krikri::GCWarningGuard.silenced?("GC Warning: Out of Memory! Returning NIL!\n".to_unsafe).must_equal(false)
    Krikri::GCWarningGuard.silenced?("GC Warning: Finalization cycle".to_unsafe).must_equal(false)
  end
end
