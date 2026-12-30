describe "divergence corpus" do
  it "replays 3687-commonpath-dot-segments" do
    expected, actual, report = divergence_transcripts(3687, "commonpath-dot-segments")
    assert_equal(expected, actual, report)
  end
end
