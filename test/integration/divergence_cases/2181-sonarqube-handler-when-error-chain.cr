describe "divergence corpus" do
  it "replays 2181-sonarqube-handler-when-error-chain" do
    expected, actual, report = divergence_transcripts(2181, "sonarqube-handler-when-error-chain")
    assert_equal(expected, actual, report)
  end
end
