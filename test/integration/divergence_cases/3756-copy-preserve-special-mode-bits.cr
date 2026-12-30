describe "divergence corpus" do
  it "replays 3756-copy-preserve-special-mode-bits" do
    expected, actual, report = divergence_transcripts(3756, "copy-preserve-special-mode-bits")
    assert_equal(expected, actual, report)
  end
end
