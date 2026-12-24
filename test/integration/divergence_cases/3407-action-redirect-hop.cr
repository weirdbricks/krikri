describe "divergence corpus" do
  it "replays 3407-action-redirect-hop" do
    expected, actual, report = divergence_transcripts(3407, "action-redirect-hop")
    assert_equal(expected, actual, report)
  end
end
