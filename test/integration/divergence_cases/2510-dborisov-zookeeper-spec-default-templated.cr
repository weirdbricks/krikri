describe "divergence corpus" do
  it "replays 2510-dborisov-zookeeper-spec-default-templated" do
    expected, actual, report = divergence_transcripts(2510, "dborisov-zookeeper-spec-default-templated")
    assert_equal(expected, actual, report)
  end
end
