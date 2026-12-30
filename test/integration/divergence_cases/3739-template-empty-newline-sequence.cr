describe "divergence corpus" do
  it "replays 3739-template-empty-newline-sequence" do
    expected, actual, report = divergence_transcripts(3739, "template-empty-newline-sequence")
    assert_equal(expected, actual, report)
  end
end
