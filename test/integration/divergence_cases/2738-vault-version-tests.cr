describe "divergence corpus" do
  it "replays 2738-vault-version-tests" do
    expected, actual, report = divergence_transcripts(2738, "vault-version-tests")
    assert_equal(expected, actual, report)
  end
end
