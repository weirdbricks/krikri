describe "divergence corpus" do
  it "replays 3517-sequence-unbalanced-quote" do
    expected, actual, report = divergence_transcripts(3517, "sequence-unbalanced-quote")
    assert_equal(expected, actual, report)
  end
end
