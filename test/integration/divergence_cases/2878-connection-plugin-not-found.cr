describe "divergence corpus" do
  it "replays 2878-connection-plugin-not-found" do
    expected, actual, report = divergence_transcripts(2878, "connection-plugin-not-found")
    assert_equal(expected, actual, report)
  end
end
