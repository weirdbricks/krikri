describe "divergence corpus" do
  it "replays 3854-regex-test-plugin-wording" do
    expected, actual, report = divergence_transcripts(3854, "regex-test-plugin-wording")
    assert_equal(expected, actual, report)
  end
end
