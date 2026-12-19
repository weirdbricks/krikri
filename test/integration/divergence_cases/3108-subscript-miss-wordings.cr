describe "divergence corpus" do
  it "replays 3108-subscript-miss-wordings" do
    expected, actual, report = divergence_transcripts(3108, "subscript-miss-wordings")
    assert_equal(expected, actual, report)
  end
end
