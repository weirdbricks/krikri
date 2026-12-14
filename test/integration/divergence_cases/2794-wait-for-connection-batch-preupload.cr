describe "divergence corpus" do
  it "replays 2794-wait-for-connection-batch-preupload" do
    expected, actual, report = divergence_transcripts(2794, "wait-for-connection-batch-preupload")
    assert_equal(expected, actual, report)
  end
end
