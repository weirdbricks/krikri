describe "divergence corpus" do
  it "replays 2809-merge-variables-strategies" do
    expected, actual, report = divergence_transcripts(2809, "merge-variables-strategies")
    assert_equal(expected, actual, report)
  end
end
