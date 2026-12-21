describe "divergence corpus" do
  it "replays 3147-openssl-privatekey-info" do
    expected, actual, report = divergence_transcripts(3147, "openssl-privatekey-info")
    assert_equal(expected, actual, report)
  end
end
