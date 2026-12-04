describe "divergence corpus" do
  it "replays 2322-gwerlas-system-networks-ipv6-key" do
    expected, actual, report = divergence_transcripts(2322, "gwerlas-system-networks-ipv6-key")
    assert_equal(expected, actual, report)
  end
end
