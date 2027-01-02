describe "divergence corpus" do
  it "replays 3972-lists-mergeby-nondict-wording" do
    expected, actual, report = divergence_transcripts(3972, "lists-mergeby-nondict-wording")
    assert_equal(expected, actual, report)
  end
end
