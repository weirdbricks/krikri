describe "divergence corpus" do
  it "replays 2594-import-tasks-malformed-list" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-malformed-list")
    assert_equal(expected, actual, report)
  end
end
