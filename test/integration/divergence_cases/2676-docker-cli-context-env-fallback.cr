describe "divergence corpus" do
  it "replays 2676-docker-cli-context-env-fallback" do
    expected, actual, report = divergence_transcripts(2676, "docker-cli-context-env-fallback")
    assert_equal(expected, actual, report)
  end
end
