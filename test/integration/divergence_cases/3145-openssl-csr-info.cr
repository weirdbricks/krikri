describe "divergence corpus" do
  it "replays 3145-openssl-csr-info" do
    expected, actual, report = divergence_transcripts(3145, "openssl-csr-info")
    assert_equal(expected, actual, report)
  end
end
