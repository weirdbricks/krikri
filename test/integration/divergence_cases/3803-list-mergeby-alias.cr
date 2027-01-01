describe "divergence corpus" do
  it "replays 3803-list-mergeby-alias" do
    expected, actual, report = divergence_transcripts(3803, "list-mergeby-alias")
    assert_equal(expected, actual, report)
  end
end
