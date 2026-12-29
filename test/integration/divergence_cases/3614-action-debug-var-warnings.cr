describe "divergence corpus" do
  it "replays 3614-action-debug-var-warnings" do
    expected, actual, report = divergence_transcripts(3614, "action-debug-var-warnings")
    assert_equal(expected, actual, report)
  end
end
