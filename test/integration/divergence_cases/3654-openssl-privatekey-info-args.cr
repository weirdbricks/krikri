describe "divergence corpus" do
  it "replays 3654-openssl-privatekey-info-args" do
    expected, actual, report = divergence_transcripts(3654, "openssl-privatekey-info-args")
    assert_equal(expected, actual, report)
  end
end
