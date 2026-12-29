describe "divergence corpus" do
  it "replays 3614-action-diff-nolog" do
    expected, actual, report = divergence_transcripts(3614, "action-diff-nolog")
    assert_equal(expected, actual, report)
  end
end
