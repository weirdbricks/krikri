describe "divergence corpus" do
  it "replays 2715-ini-section-header-comment" do
    expected, actual, report = divergence_transcripts(2715, "ini-section-header-comment")
    assert_equal(expected, actual, report)
  end
end
