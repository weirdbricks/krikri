describe "divergence corpus" do
  it "replays 2594-import-tasks-vars-precedence" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-vars-precedence")
    assert_equal(expected, actual, report)
  end
end
