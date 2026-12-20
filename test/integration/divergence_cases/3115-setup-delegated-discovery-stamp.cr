describe "divergence corpus" do
  it "replays 3115-setup-delegated-discovery-stamp" do
    expected, actual, report = divergence_transcripts(3115, "setup-delegated-discovery-stamp")
    assert_equal(expected, actual, report)
  end
end
