describe "divergence corpus" do
  it "replays 2630-add-host-empty-group-name" do
    expected, actual, report = divergence_transcripts(2630, "add-host-empty-group-name")
    assert_equal(expected, actual, report)
  end
end
