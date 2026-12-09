describe "divergence corpus" do
  it "replays 2472-wayofdev-dock-homebrew" do
    expected, actual, report = divergence_transcripts(2472, "wayofdev-dock-homebrew")
    assert_equal(expected, actual, report)
  end
end
