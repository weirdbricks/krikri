describe "divergence corpus" do
  it "replays 2559-script-check-mode-gated" do
    expected, actual, report = divergence_transcripts(2559, "script-check-mode-gated")
    assert_equal(expected, actual, report)
  end
end
