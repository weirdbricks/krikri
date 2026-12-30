describe "divergence corpus" do
  it "replays 3696-rekey-on-member-unhashable-key" do
    expected, actual, report = divergence_transcripts(3696, "rekey-on-member-unhashable-key")
    assert_equal(expected, actual, report)
  end
end
