describe "divergence corpus" do
  it "replays 3441-docker-container-warn-once" do
    expected, actual, report = divergence_transcripts(3441, "docker-container-warn-once")
    assert_equal(expected, actual, report)
  end
end
