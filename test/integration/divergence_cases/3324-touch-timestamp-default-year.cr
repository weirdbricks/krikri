describe "divergence corpus" do
  it "replays 3324-touch-timestamp-default-year" do
    expected, actual, report = divergence_transcripts(3324, "touch-timestamp-default-year")
    assert_equal(expected, actual, report)
  end
end
