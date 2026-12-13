describe "divergence corpus" do
  it "replays 2001-igor-nikiforov-etcd-download-and-install-etcd-3-4-13" do
    expected, actual, report = divergence_transcripts(2001, "igor-nikiforov-etcd-download-and-install-etcd-3-4-13")
    assert_equal(expected, actual, report)
  end
end
