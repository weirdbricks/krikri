describe "divergence corpus" do
  it "replays 3440-docker-info-error-status" do
    expected, actual, report = divergence_transcripts(3440, "docker-info-error-status")
    assert_equal(expected, actual, report)
  end
end
