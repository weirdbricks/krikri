describe "divergence corpus" do
  it "replays 2225-docker-cli-plugin-whitespace-control-tag" do
    expected, actual, report = divergence_transcripts(2225, "docker-cli-plugin-whitespace-control-tag")
    assert_equal(expected, actual, report)
  end
end
