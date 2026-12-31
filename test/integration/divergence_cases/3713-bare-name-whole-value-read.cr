describe "divergence corpus" do
  it "replays 3713-bare-name-whole-value-read" do
    expected, actual, report = divergence_transcripts(3713, "bare-name-whole-value-read")
    assert_equal(expected, actual, report)
  end
end
