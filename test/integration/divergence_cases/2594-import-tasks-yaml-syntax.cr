describe "divergence corpus" do
  it "replays 2594-import-tasks-yaml-syntax" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-yaml-syntax")
    assert_equal(expected, actual, report)
  end
end
