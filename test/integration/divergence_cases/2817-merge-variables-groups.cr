describe "divergence corpus" do
  it "replays 2817-merge-variables-groups" do
    expected, actual, report = divergence_transcripts(2817, "merge-variables-groups")
    assert_equal(expected, actual, report)
  end
end
