describe "divergence corpus" do
  it "replays 2184-docker-container-restarting-check-mode" do
    expected, actual, report = divergence_transcripts(2184, "docker-container-restarting-check-mode")
    assert_equal(expected, actual, report)
  end
end
