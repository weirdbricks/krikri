describe "divergence corpus" do
  it "replays 3556-version-loose-unmatched-span" do
    expected, actual, report = divergence_transcripts(3556, "version-loose-unmatched-span")
    assert_equal(expected, actual, report)
  end
end
