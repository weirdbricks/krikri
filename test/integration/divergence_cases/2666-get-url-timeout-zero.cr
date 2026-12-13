describe "divergence corpus" do
  it "replays 2666-get-url-timeout-zero" do
    expected, actual, report = divergence_transcripts(2666, "get-url-timeout-zero")
    assert_equal(expected, actual, report)
  end
end
