describe "divergence corpus" do
  it "replays 2467-billyrayvalentine-squid-install-squid-conf" do
    expected, actual, report = divergence_transcripts(2467, "billyrayvalentine-squid-install-squid-conf")
    assert_equal(expected, actual, report)
  end
end
