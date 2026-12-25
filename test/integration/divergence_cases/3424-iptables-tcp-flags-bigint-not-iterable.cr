describe "divergence corpus" do
  it "replays 3424-iptables-tcp-flags-bigint-not-iterable" do
    expected, actual, report = divergence_transcripts(3424, "iptables-tcp-flags-bigint-not-iterable")
    assert_equal(expected, actual, report)
  end
end
