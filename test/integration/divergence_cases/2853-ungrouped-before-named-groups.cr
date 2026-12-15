describe "divergence corpus" do
  it "replays 2853-ungrouped-before-named-groups" do
    expected, actual, report = divergence_transcripts(2853, "ungrouped-before-named-groups")
    assert_equal(expected, actual, report)
  end
end
