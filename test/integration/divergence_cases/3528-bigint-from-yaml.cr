describe "divergence corpus" do
  it "replays 3528-bigint-from-yaml" do
    expected, actual, report = divergence_transcripts(3528, "bigint-from-yaml")
    assert_equal(expected, actual, report)
  end
end
