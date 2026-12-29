describe "divergence corpus" do
  it "replays 3614-action-synchronize-unsupported-name" do
    expected, actual, report = divergence_transcripts(3614, "action-synchronize-unsupported-name")
    assert_equal(expected, actual, report)
  end
end
