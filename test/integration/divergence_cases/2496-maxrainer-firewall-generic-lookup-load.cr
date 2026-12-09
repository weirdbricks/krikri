describe "divergence corpus" do
  it "replays 2496-maxrainer-firewall-generic-lookup-load" do
    expected, actual, report = divergence_transcripts(2496, "maxrainer-firewall-generic-lookup-load")
    assert_equal(expected, actual, report)
  end
end
