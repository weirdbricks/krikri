describe "divergence corpus" do
  it "replays 3726-shlex-dquote-backslash-escape" do
    expected, actual, report = divergence_transcripts(3726, "shlex-dquote-backslash-escape")
    assert_equal(expected, actual, report)
  end
end
