describe "divergence corpus" do
  it "replays 3832-any-all-mapping-operands" do
    expected, actual, report = divergence_transcripts(3832, "any-all-mapping-operands")
    assert_equal(expected, actual, report)
  end
end
