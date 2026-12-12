describe "divergence corpus" do
  it "replays 2558-openssl-publickey-info-load-shapes" do
    expected, actual, report = divergence_transcripts(2558, "openssl-publickey-info-load-shapes")
    assert_equal(expected, actual, report)
  end
end
