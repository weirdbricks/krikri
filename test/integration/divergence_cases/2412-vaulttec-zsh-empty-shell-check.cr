describe "divergence corpus" do
  it "replays 2412-vaulttec-zsh-empty-shell-check" do
    expected, actual, report = divergence_transcripts(2412, "vaulttec-zsh-empty-shell-check")
    assert_equal(expected, actual, report)
  end
end
