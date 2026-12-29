describe "divergence corpus" do
  it "replays 3615-validate-argument-spec-parity" do
    expected, actual, report = divergence_transcripts(3615, "validate-argument-spec-parity")
    assert_equal(expected, actual, report)
  end
end
