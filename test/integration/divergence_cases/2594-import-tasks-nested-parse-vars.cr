describe "divergence corpus" do
  it "replays 2594-import-tasks-nested-parse-vars" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-nested-parse-vars")
    assert_equal(expected, actual, report)
  end
end
