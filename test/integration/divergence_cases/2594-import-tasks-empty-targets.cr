describe "divergence corpus" do
  it "replays 2594-import-tasks-empty-targets" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-empty-targets")
    assert_equal(expected, actual, report)
  end
end
