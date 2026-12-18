describe "divergence corpus" do
  it "replays 3041-bigint-filter-stringification" do
    expected, actual, report = divergence_transcripts(3041, "bigint-filter-stringification")
    assert_equal(expected, actual, report)
  end
end
