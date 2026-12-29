describe "divergence corpus" do
  it "replays 3622-marker-prefix-params" do
    expected, actual, report = divergence_transcripts(3622, "marker-prefix-params")
    assert_equal(expected, actual, report)
  end
end
