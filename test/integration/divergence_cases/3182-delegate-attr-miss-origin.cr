describe "divergence corpus" do
  it "replays 3182-delegate-attr-miss-origin" do
    expected, actual, report = divergence_transcripts(3182, "delegate-attr-miss-origin")
    assert_equal(expected, actual, report)
  end
end
