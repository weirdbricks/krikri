describe "divergence corpus" do
  it "replays 2566-include-role-from-files" do
    expected, actual, report = divergence_transcripts(2566, "include-role-from-files")
    assert_equal(expected, actual, report)
  end
end
