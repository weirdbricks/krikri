describe "divergence corpus" do
  it "replays 2645-mount-unmounted-result-keys" do
    expected, actual, report = divergence_transcripts(2645, "mount-unmounted-result-keys")
    assert_equal(expected, actual, report)
  end
end
