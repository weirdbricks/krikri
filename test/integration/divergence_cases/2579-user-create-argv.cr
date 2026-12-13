describe "divergence corpus" do
  it "replays 2579-user-create-argv" do
    expected, actual, report = divergence_transcripts(2579, "user-create-argv")
    assert_equal(expected, actual, report)
  end
end
