describe "divergence corpus" do
  it "replays 3386-assemble-audit-parity" do
    expected, actual, report = divergence_transcripts(3386, "assemble-audit-parity")
    assert_equal(expected, actual, report)
  end
end
