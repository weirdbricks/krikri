describe "divergence corpus" do
  it "replays 3693-human-to-bytes-empty-unit" do
    expected, actual, report = divergence_transcripts(3693, "human-to-bytes-empty-unit")
    assert_equal(expected, actual, report)
  end
end
