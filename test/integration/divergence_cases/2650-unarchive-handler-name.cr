describe "divergence corpus" do
  it "replays 2650-unarchive-handler-name" do
    expected, actual, report = divergence_transcripts(2650, "unarchive-handler-name")
    assert_equal(expected, actual, report)
  end
end
