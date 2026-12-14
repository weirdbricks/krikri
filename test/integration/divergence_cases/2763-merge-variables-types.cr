describe "divergence corpus" do
  it "replays 2763-merge-variables-types" do
    expected, actual, report = divergence_transcripts(2763, "merge-variables-types")
    assert_equal(expected, actual, report)
  end
end
