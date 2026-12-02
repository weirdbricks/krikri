describe "divergence corpus" do
  it "replays 2233-cloud-vpn-responder-defaults" do
    expected, actual, report = divergence_transcripts(2233, "cloud-vpn-responder-defaults")
    assert_equal(expected, actual, report)
  end
end
