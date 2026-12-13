describe "divergence corpus" do
  it "replays 2352-yourlabs-docker-failed-include-when-deprecation" do
    expected, actual, report = divergence_transcripts(2352, "yourlabs-docker-failed-include-when-deprecation")
    assert_equal(expected, actual, report)
  end
end
