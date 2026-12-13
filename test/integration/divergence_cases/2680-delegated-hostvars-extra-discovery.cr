describe "divergence corpus" do
  it "replays 2680-delegated-hostvars-extra-discovery" do
    expected, actual, report = divergence_transcripts(2680, "delegated-hostvars-extra-discovery")
    assert_equal(expected, actual, report)
  end
end
