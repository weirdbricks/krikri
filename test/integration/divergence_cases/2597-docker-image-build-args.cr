describe "divergence corpus" do
  it "replays 2597-docker-image-build-args" do
    expected, actual, report = divergence_transcripts(2597, "docker-image-build-args")
    assert_equal(expected, actual, report)
  end
end
