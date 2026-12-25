describe "divergence corpus" do
  it "replays 3529-bigint-type-names" do
    expected, actual, report = divergence_transcripts(3529, "bigint-type-names")
    assert_equal(expected, actual, report)
  end
end
