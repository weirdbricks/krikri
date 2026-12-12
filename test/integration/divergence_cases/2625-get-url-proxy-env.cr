describe "divergence corpus" do
  it "replays 2625-get-url-proxy-env" do
    expected, actual, report = divergence_transcripts(2625, "get-url-proxy-env")
    assert_equal(expected, actual, report)
  end
end
