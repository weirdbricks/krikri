describe "divergence corpus" do
  it "replays 2535-assert-that-types" do
    expected, actual, report = divergence_transcripts(2535, "assert-that-types")
    assert_equal(expected, actual, report)
  end
end
