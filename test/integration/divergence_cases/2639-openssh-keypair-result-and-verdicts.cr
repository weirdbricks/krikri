describe "divergence corpus" do
  it "replays 2639-openssh-keypair-result-and-verdicts" do
    expected, actual, report = divergence_transcripts(2639, "openssh-keypair-result-and-verdicts")
    assert_equal(expected, actual, report)
  end
end
