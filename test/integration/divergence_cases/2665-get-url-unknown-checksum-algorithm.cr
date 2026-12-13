describe "divergence corpus" do
  it "replays 2665-get-url-unknown-checksum-algorithm" do
    expected, actual, report = divergence_transcripts(2665, "get-url-unknown-checksum-algorithm")
    assert_equal(expected, actual, report)
  end
end
