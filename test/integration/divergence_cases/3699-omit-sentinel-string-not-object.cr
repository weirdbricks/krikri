describe "divergence corpus" do
  it "replays 3699-omit-sentinel-string-not-object" do
    expected, actual, report = divergence_transcripts(3699, "omit-sentinel-string-not-object")
    assert_equal(expected, actual, report)
  end
end
