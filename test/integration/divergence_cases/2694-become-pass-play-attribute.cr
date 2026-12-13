describe "divergence corpus" do
  it "replays 2694-become-pass-play-attribute" do
    expected, actual, report = divergence_transcripts(2694, "become-pass-play-attribute")
    assert_equal(expected, actual, report)
  end
end
