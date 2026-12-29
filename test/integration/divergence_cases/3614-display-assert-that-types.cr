describe "divergence corpus" do
  it "replays 3614-display-assert-that-types" do
    expected, actual, report = divergence_transcripts(3614, "display-assert-that-types")
    assert_equal(expected, actual, report)
  end
end
