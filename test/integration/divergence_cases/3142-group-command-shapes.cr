describe "divergence corpus" do
  it "replays 3142-group-command-shapes" do
    expected, actual, report = divergence_transcripts(3142, "group-command-shapes")
    assert_equal(expected, actual, report)
  end
end
