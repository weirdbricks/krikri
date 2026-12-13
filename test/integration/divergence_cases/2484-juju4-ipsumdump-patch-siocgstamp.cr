describe "divergence corpus" do
  it "replays 2484-juju4-ipsumdump-patch-siocgstamp" do
    expected, actual, report = divergence_transcripts(2484, "juju4-ipsumdump-patch-siocgstamp")
    assert_equal(expected, actual, report)
  end
end
