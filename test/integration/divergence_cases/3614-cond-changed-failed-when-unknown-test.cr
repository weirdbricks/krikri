describe "divergence corpus" do
  it "replays 3614-cond-changed-failed-when-unknown-test" do
    expected, actual, report = divergence_transcripts(3614, "cond-changed-failed-when-unknown-test")
    assert_equal(expected, actual, report)
  end
end
