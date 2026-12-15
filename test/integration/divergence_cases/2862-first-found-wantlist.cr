describe "divergence corpus" do
  it "replays 2862-first-found-wantlist" do
    expected, actual, report = divergence_transcripts(2862, "first-found-wantlist")
    assert_equal(expected, actual, report)
  end
end
