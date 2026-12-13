describe "divergence corpus" do
  it "replays 2711-cross-tree-layers" do
    expected, actual, report = divergence_transcripts(2711, "cross-tree-layers")
    assert_equal(expected, actual, report)
  end
end
