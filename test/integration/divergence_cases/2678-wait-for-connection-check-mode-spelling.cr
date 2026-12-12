describe "divergence corpus" do
  it "replays 2678-wait-for-connection-check-mode-spelling" do
    expected, actual, report = divergence_transcripts(2678, "wait-for-connection-check-mode-spelling")
    assert_equal(expected, actual, report)
  end
end
