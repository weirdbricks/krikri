describe "divergence corpus" do
  it "replays 3622-marker-key-type" do
    expected, actual, report = divergence_transcripts(3622, "marker-key-type")
    assert_equal(expected, actual, report)
  end
end
