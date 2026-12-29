describe "divergence corpus" do
  it "replays 3616-group-priority" do
    expected, actual, report = divergence_transcripts(3616, "group-priority")
    assert_equal(expected, actual, report)
  end
end
