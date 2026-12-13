describe "divergence corpus" do
  it "replays 2793-play-vars-nested-template-path" do
    expected, actual, report = divergence_transcripts(2793, "play-vars-nested-template-path")
    assert_equal(expected, actual, report)
  end
end
