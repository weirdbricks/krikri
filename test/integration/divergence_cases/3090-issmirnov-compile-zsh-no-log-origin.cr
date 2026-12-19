describe "divergence corpus" do
  it "replays 3090-issmirnov-compile-zsh-no-log-origin" do
    expected, actual, report = divergence_transcripts(3090, "issmirnov-compile-zsh-no-log-origin")
    assert_equal(expected, actual, report)
  end
end
