describe "divergence corpus" do
  it "replays 3614-display-no-log-failed-vvv" do
    expected, actual, report = divergence_transcripts(3614, "display-no-log-failed-vvv")
    assert_equal(expected, actual, report)
  end
end
