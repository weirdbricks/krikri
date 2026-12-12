describe "divergence corpus" do
  it "replays 2625-get-url-username-alias" do
    expected, actual, report = divergence_transcripts(2625, "get-url-username-alias")
    assert_equal(expected, actual, report)
  end
end
