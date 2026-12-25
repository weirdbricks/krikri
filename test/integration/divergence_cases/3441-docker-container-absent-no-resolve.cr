describe "divergence corpus" do
  it "replays 3441-docker-container-absent-no-resolve" do
    expected, actual, report = divergence_transcripts(3441, "docker-container-absent-no-resolve")
    assert_equal(expected, actual, report)
  end
end
