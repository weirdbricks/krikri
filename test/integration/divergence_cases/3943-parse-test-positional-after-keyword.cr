describe "divergence corpus" do
  it "replays 3943-parse-test-positional-after-keyword" do
    expected, actual, report = divergence_transcripts(3943, "parse-test-positional-after-keyword")
    assert_equal(expected, actual, report)
  end
end
