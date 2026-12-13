describe "divergence corpus" do
  it "replays 2150-role-vars-connection-at-gather" do
    expected, actual, report = divergence_transcripts(2150, "role-vars-connection-at-gather")
    assert_equal(expected, actual, report)
  end
end
