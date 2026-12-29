describe "divergence corpus" do
  it "replays 3653-crypto-filter-type-message" do
    expected, actual, report = divergence_transcripts(3653, "crypto-filter-type-message")
    assert_equal(expected, actual, report)
  end
end
