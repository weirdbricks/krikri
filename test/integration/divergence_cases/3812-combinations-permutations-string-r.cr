describe "divergence corpus" do
  it "replays 3812-combinations-permutations-string-r" do
    expected, actual, report = divergence_transcripts(3812, "combinations-permutations-string-r")
    assert_equal(expected, actual, report)
  end
end
