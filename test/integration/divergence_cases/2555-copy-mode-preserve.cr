describe "divergence corpus" do
  it "replays 2555-copy-mode-preserve" do
    expected, actual, report = divergence_transcripts(2555, "copy-mode-preserve")
    assert_equal(expected, actual, report)
  end
end
