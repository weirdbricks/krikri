describe "divergence corpus" do
  it "replays 3734-template-vault-decryption" do
    expected, actual, report = divergence_transcripts(3734, "template-vault-decryption")
    assert_equal(expected, actual, report)
  end
end
