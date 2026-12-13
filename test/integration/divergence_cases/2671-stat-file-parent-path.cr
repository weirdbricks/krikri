describe "divergence corpus" do
  it "replays 2671-stat-file-parent-path" do
    expected, actual, report = divergence_transcripts(2671, "stat-file-parent-path")
    assert_equal(expected, actual, report)
  end
end
