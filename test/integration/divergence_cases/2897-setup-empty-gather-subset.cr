describe "divergence corpus" do
  it "replays 2897-setup-empty-gather-subset" do
    expected, actual, report = divergence_transcripts(2897, "setup-empty-gather-subset")
    assert_equal(expected, actual, report)
  end
end
