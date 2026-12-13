describe "divergence corpus" do
  it "replays 2645-mount-swap-none-src-matching" do
    expected, actual, report = divergence_transcripts(2645, "mount-swap-none-src-matching")
    assert_equal(expected, actual, report)
  end
end
