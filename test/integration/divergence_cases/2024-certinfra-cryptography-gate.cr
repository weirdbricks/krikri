describe "divergence corpus" do
  it "replays 2024-certinfra-cryptography-gate" do
    expected, actual, report = divergence_transcripts(2024, "certinfra-cryptography-gate")
    assert_equal(expected, actual, report)
  end
end
