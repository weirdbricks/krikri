describe "divergence corpus" do
  it "replays 3501-qualified-listen-topic" do
    expected, actual, report = divergence_transcripts(3501, "qualified-listen-topic")
    assert_equal(expected, actual, report)
  end
end
