describe "divergence corpus" do
  it "replays 2277-modprobe-check-mode-runs-dry-run" do
    expected, actual, report = divergence_transcripts(2277, "modprobe-check-mode-runs-dry-run")
    assert_equal(expected, actual, report)
  end
end
