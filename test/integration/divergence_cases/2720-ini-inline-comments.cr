describe "divergence corpus" do
  it "replays 2720-ini-inline-comments" do
    expected, actual, report = divergence_transcripts(2720, "ini-inline-comments")
    assert_equal(expected, actual, report)
  end
end
