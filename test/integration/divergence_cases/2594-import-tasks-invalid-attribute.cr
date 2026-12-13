describe "divergence corpus" do
  it "replays 2594-import-tasks-invalid-attribute" do
    expected, actual, report = divergence_transcripts(2594, "import-tasks-invalid-attribute")
    assert_equal(expected, actual, report)
  end
end
