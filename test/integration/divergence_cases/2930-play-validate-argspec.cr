describe "divergence corpus" do
  it "replays 2930-play-validate-argspec" do
    expected, actual, report = divergence_transcripts(2930, "play-validate-argspec")
    assert_equal(expected, actual, report)
  end
end
