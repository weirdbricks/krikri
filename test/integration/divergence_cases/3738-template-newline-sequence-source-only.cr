describe "divergence corpus" do
  it "replays 3738-template-newline-sequence-source-only" do
    expected, actual, report = divergence_transcripts(3738, "template-newline-sequence-source-only")
    assert_equal(expected, actual, report)
  end
end
