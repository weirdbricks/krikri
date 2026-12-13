describe "divergence corpus" do
  it "replays 2579-user-uid-min-local" do
    expected, actual, report = divergence_transcripts(2579, "user-uid-min-local")
    assert_equal(expected, actual, report)
  end
end
