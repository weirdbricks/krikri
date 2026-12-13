describe "divergence corpus" do
  it "replays 2579-user-expires-out-of-range" do
    expected, actual, report = divergence_transcripts(2579, "user-expires-out-of-range")
    assert_equal(expected, actual, report)
  end
end
