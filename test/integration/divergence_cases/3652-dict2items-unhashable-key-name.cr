describe "divergence corpus" do
  it "replays 3652-dict2items-unhashable-key-name" do
    expected, actual, report = divergence_transcripts(3652, "dict2items-unhashable-key-name")
    assert_equal(expected, actual, report)
  end
end
