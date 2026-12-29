describe "divergence corpus" do
  it "replays 3651-path-test-lstat-semantics" do
    expected, actual, report = divergence_transcripts(3651, "path-test-lstat-semantics")
    assert_equal(expected, actual, report)
  end
end
