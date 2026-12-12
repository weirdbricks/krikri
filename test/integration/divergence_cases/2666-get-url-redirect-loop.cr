describe "divergence corpus" do
  it "replays 2666-get-url-redirect-loop" do
    expected, actual, report = divergence_transcripts(2666, "get-url-redirect-loop")
    assert_equal(expected, actual, report)
  end
end
