describe "divergence corpus" do
  it "replays 2594-import-tasks-runtime-loop" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-runtime-loop")
    assert_equal(expected, actual, report)
  end
end
