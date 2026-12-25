describe "divergence corpus" do
  it "replays 3373-replace-template-edge-cases" do
    expected, actual, report = divergence_transcripts(3373, "replace-template-edge-cases")
    assert_equal(expected, actual, report)
  end
end
