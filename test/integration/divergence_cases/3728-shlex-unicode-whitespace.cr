describe "divergence corpus" do
  it "replays 3728-shlex-unicode-whitespace" do
    expected, actual, report = divergence_transcripts(3728, "shlex-unicode-whitespace")
    assert_equal(expected, actual, report)
  end
end
