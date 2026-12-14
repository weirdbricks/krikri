describe "divergence corpus" do
  it "replays 2799-merge-variables-override" do
    expected, actual, report = divergence_transcripts(2799, "merge-variables-override")
    assert_equal(expected, actual, report)
  end
end
