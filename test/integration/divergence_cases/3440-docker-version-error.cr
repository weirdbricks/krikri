describe "divergence corpus" do
  it "replays 3440-docker-version-error" do
    expected, actual, report = divergence_transcripts(3440, "docker-version-error")
    assert_equal(expected, actual, report)
  end
end
