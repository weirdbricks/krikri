describe "divergence corpus" do
  it "replays 2591-mount-facts-source-and-binary-failures" do
    expected, actual, report = divergence_transcripts(2591, "mount-facts-source-and-binary-failures")
    assert_equal(expected, actual, report)
  end
end
