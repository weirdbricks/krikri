describe "divergence corpus" do
  it "replays 2574-validate-argument-spec-inline-finalization" do
    expected, actual, report = divergence_transcripts(2574, "validate-argument-spec-inline-finalization")
    assert_equal(expected, actual, report)
  end
end
