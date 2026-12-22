describe "divergence corpus" do
  it "replays 3220-skipped-no-log-bool-none" do
    expected, actual, report = divergence_transcripts(3220, "skipped-no-log-bool-none")
    assert_equal(expected, actual, report)
  end
end
