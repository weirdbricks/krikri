describe "divergence corpus" do
  it "replays 2273-metno-chrony-assert-that-folded-scalar" do
    expected, actual, report = divergence_transcripts(2273, "metno-chrony-assert-that-folded-scalar")
    assert_equal(expected, actual, report)
  end
end
