describe "divergence corpus" do
  it "replays 2939-elseless-bool-in-when" do
    expected, actual, report = divergence_transcripts(2939, "elseless-bool-in-when")
    assert_equal(expected, actual, report)
  end
end
