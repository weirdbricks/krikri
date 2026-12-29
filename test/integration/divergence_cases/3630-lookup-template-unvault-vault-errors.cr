describe "divergence corpus" do
  it "replays 3630-lookup-template-unvault-vault-errors" do
    expected, actual, report = divergence_transcripts(3630, "lookup-template-unvault-vault-errors")
    assert_equal(expected, actual, report)
  end
end
