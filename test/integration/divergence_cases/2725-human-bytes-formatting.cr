describe "divergence corpus" do
  it "replays 2725-human-bytes-formatting" do
    expected, actual, report = divergence_transcripts(2725, "human-bytes-formatting")
    assert_equal(expected, actual, report)
  end
end
