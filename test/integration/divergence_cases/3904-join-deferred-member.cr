describe "divergence corpus" do
  it "replays 3904-join-deferred-member" do
    expected, actual, report = divergence_transcripts(3904, "join-deferred-member")
    assert_equal(expected, actual, report)
  end
end
