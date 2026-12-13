describe "divergence corpus" do
  it "replays 2369-githubixx-etcd-copy-certificates-no-log" do
    expected, actual, report = divergence_transcripts(2369, "githubixx-etcd-copy-certificates-no-log")
    assert_equal(expected, actual, report)
  end
end
