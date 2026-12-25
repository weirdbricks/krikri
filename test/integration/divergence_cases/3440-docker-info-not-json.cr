describe "divergence corpus" do
  it "replays 3440-docker-info-not-json" do
    expected, actual, report = divergence_transcripts(3440, "docker-info-not-json")
    assert_equal(expected, actual, report)
  end
end
