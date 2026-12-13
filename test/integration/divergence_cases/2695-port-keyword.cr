describe "divergence corpus" do
  it "replays 2695-port-keyword" do
    expected, actual, report = divergence_transcripts(2695, "port-keyword")
    assert_equal(expected, actual, report)
  end
end
