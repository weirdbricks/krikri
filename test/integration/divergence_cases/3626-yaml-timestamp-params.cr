describe "divergence corpus" do
  it "replays 3626-yaml-timestamp-params" do
    expected, actual, report = divergence_transcripts(3626, "yaml-timestamp-params")
    assert_equal(expected, actual, report)
  end
end
