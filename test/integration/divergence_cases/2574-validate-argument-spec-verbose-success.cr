describe "divergence corpus" do
  it "replays 2574-validate-argument-spec-verbose-success" do
    expected, actual, report = divergence_transcripts(2574, "validate-argument-spec-verbose-success")
    assert_equal(expected, actual, report)
  end
end
