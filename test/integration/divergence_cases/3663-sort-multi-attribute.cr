describe "divergence corpus" do
  it "replays 3663-sort-multi-attribute" do
    expected, actual, report = divergence_transcripts(3663, "sort-multi-attribute")
    assert_equal(expected, actual, report)
  end
end
