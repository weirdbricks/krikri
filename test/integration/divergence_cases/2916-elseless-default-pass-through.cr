describe "divergence corpus" do
  it "replays 2916-elseless-default-pass-through" do
    expected, actual, report = divergence_transcripts(2916, "elseless-default-pass-through")
    assert_equal(expected, actual, report)
  end
end
