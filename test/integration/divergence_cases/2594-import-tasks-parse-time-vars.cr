describe "divergence corpus" do
  it "replays 2594-import-tasks-parse-time-vars" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-parse-time-vars")
    assert_equal(expected, actual, report)
  end
end
