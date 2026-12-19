describe "divergence corpus" do
  it "replays 3104-get-url-308-redirect" do
    expected, actual, report = divergence_transcripts(3104, "get-url-308-redirect")
    assert_equal(expected, actual, report)
  end
end
