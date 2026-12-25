describe "divergence corpus" do
  it "replays 3460-range-none" do
    expected, actual, report = divergence_transcripts(3460, "range-none")
    assert_equal(expected, actual, report)
  end
end
