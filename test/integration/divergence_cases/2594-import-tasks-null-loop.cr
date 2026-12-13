describe "divergence corpus" do
  it "replays 2594-import-tasks-null-loop" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-null-loop")
    assert_equal(expected, actual, report)
  end
end
