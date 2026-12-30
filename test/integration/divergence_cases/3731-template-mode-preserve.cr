describe "divergence corpus" do
  it "replays 3731-template-mode-preserve" do
    expected, actual, report = divergence_transcripts(3731, "template-mode-preserve")
    assert_equal(expected, actual, report)
  end
end
