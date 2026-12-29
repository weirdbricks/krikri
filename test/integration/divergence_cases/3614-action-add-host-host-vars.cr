describe "divergence corpus" do
  it "replays 3614-action-add-host-host-vars" do
    expected, actual, report = divergence_transcripts(3614, "action-add-host-host-vars")
    assert_equal(expected, actual, report)
  end
end
