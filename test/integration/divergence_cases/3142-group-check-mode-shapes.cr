describe "divergence corpus" do
  it "replays 3142-group-check-mode-shapes" do
    expected, actual, report = divergence_transcripts(3142, "group-check-mode-shapes")
    assert_equal(expected, actual, report)
  end
end
