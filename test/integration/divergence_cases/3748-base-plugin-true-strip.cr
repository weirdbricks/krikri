describe "divergence corpus" do
  it "replays 3748-base-plugin-true-strip" do
    expected, actual, report = divergence_transcripts(3748, "base-plugin-true-strip")
    assert_equal(expected, actual, report)
  end
end
