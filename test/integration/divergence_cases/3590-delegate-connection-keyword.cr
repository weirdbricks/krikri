describe "divergence corpus" do
  it "replays 3590-delegate-connection-keyword" do
    expected, actual, report = divergence_transcripts(3590, "delegate-connection-keyword")
    assert_equal(expected, actual, report)
  end
end
