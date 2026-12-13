describe "divergence corpus" do
  it "replays 2579-user-home-empty" do
    expected, actual, report = divergence_transcripts(2579, "user-home-empty")
    assert_equal(expected, actual, report)
  end
end
