describe "divergence corpus" do
  it "replays 2666-get-url-proxy-authority" do
    expected, actual, report = divergence_transcripts(2666, "get-url-proxy-authority")
    assert_equal(expected, actual, report)
  end
end
