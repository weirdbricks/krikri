describe "divergence corpus" do
  it "replays 3616-play-gather-templated" do
    expected, actual, report = divergence_transcripts(3616, "play-gather-templated")
    assert_equal(expected, actual, report)
  end
end
