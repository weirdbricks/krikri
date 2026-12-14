describe "divergence corpus" do
  it "replays 2773-regex-yaml-parse-wording" do
    expected, actual, report = divergence_transcripts(2773, "regex-yaml-parse-wording")
    assert_equal(expected, actual, report)
  end
end
