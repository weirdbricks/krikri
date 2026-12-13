describe "divergence corpus" do
  it "replays 2627-openssl-publickey-result-and-diff-shape" do
    expected, actual, report = divergence_transcripts(2627, "openssl-publickey-result-and-diff-shape")
    assert_equal(expected, actual, report)
  end
end
