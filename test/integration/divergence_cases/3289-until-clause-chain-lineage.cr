describe "divergence corpus" do
  it "replays 3289-until-clause-chain-lineage" do
    expected, actual, report = divergence_transcripts(3289, "until-clause-chain-lineage")
    assert_equal(expected, actual, report)
  end
end
