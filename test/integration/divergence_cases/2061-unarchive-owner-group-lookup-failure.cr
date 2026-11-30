describe "divergence corpus" do
  it "replays 2061-unarchive-owner-group-lookup-failure" do
    expected, actual, report = divergence_transcripts(2061, "unarchive-owner-group-lookup-failure")
    assert_equal(expected, actual, report)
  end
end
