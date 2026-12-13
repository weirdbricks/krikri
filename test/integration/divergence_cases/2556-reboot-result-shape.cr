describe "divergence corpus" do
  it "replays 2556-reboot-result-shape" do
    expected, actual, report = divergence_transcripts(2556, "reboot-result-shape")
    assert_equal(expected, actual, report)
  end
end
