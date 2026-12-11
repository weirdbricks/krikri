describe "divergence corpus" do
  it "replays 2630-add-host-argument-and-result-shapes" do
    expected, actual, report = divergence_transcripts(2630, "add-host-argument-and-result-shapes")
    assert_equal(expected, actual, report)
  end
end
