describe "divergence corpus" do
  it "replays 2362-kpg-openssl-privatekey-diff" do
    expected, actual, report = divergence_transcripts(2362, "kpg-openssl-privatekey-diff")
    assert_equal(expected, actual, report)
  end
end
