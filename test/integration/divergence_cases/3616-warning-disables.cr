describe "divergence corpus" do
  it "replays 3616-warning-disables" do
    expected, actual, report = divergence_transcripts(3616, "warning-disables")
    assert_equal(expected, actual, report)
  end
end
