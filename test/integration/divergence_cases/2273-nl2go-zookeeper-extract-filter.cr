describe "divergence corpus" do
  it "replays 2273-nl2go-zookeeper-extract-filter" do
    expected, actual, report = divergence_transcripts(2273, "nl2go-zookeeper-extract-filter")
    assert_equal(expected, actual, report)
  end
end
