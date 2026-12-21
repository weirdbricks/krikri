describe "divergence corpus" do
  it "replays 3146-openssl-privatekey" do
    expected, actual, report = divergence_transcripts(3146, "openssl-privatekey")
    assert_equal(expected, actual, report)
  end
end
