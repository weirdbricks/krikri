describe "divergence corpus" do
  it "replays 3614-action-synchronize-empty-dest" do
    expected, actual, report = divergence_transcripts(3614, "action-synchronize-empty-dest")
    assert_equal(expected, actual, report)
  end
end
