describe "divergence corpus" do
  it "replays 3062-pip-check-mode-freeze-probe" do
    expected, actual, report = divergence_transcripts(3062, "pip-check-mode-freeze-probe")
    assert_equal(expected, actual, report)
  end
end
