describe "divergence corpus" do
  it "replays 2594-import-tasks-runtime-vars" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-runtime-vars")
    assert_equal(expected, actual, report)
  end
end
