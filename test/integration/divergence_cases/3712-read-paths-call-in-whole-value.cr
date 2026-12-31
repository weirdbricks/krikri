describe "divergence corpus" do
  it "replays 3712-read-paths-call-in-whole-value" do
    expected, actual, report = divergence_transcripts(3712, "read-paths-call-in-whole-value")
    assert_equal(expected, actual, report)
  end
end
