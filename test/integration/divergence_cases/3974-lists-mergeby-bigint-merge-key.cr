describe "divergence corpus" do
  it "replays 3974-lists-mergeby-bigint-merge-key" do
    expected, actual, report = divergence_transcripts(3974, "lists-mergeby-bigint-merge-key")
    assert_equal(expected, actual, report)
  end
end
