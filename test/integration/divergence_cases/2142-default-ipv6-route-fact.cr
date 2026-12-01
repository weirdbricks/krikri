describe "divergence corpus" do
  it "replays 2142-default-ipv6-route-fact" do
    expected, actual, report = divergence_transcripts(2142, "default-ipv6-route-fact")
    assert_equal(expected, actual, report)
  end
end
