describe "divergence corpus" do
  it "replays 3592-when-joined-literals-chained-comparison" do
    expected, actual, report = divergence_transcripts(3592, "when-joined-literals-chained-comparison")
    assert_equal(expected, actual, report)
  end
end
