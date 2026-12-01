describe "divergence corpus" do
  it "replays 2139-docker-volume-ca-file-vs-api-version" do
    expected, actual, report = divergence_transcripts(2139, "docker-volume-ca-file-vs-api-version")
    assert_equal(expected, actual, report)
  end
end
