describe "divergence corpus" do
  it "replays 3753-get-url-unknown-shake-algorithm" do
    expected, actual, report = divergence_transcripts(3753, "get-url-unknown-shake-algorithm")
    assert_equal(expected, actual, report)
  end
end
