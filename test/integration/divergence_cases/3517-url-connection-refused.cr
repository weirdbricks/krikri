describe "divergence corpus" do
  it "replays 3517-url-connection-refused" do
    expected, actual, report = divergence_transcripts(3517, "url-connection-refused")
    assert_equal(expected, actual, report)
  end
end
