describe "divergence corpus" do
  it "replays 3199-gzm55-local-openssh-client-permission" do
    expected, actual, report = divergence_transcripts(3199, "gzm55-local-openssh-client-permission")
    assert_equal(expected, actual, report)
  end
end
