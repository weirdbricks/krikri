describe "divergence corpus" do
  it "replays 2594-import-tasks-unreadable-target" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-unreadable-target")
    assert_equal(expected, actual, report)
  end
end
