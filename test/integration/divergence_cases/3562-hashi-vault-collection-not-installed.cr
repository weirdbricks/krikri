describe "divergence corpus" do
  it "replays 3562-hashi-vault-collection-not-installed" do
    expected, actual, report = divergence_transcripts(3562, "hashi-vault-collection-not-installed")
    assert_equal(expected, actual, report)
  end
end
