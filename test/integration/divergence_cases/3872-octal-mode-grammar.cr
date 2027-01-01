describe "divergence corpus" do
  it "replays 3872-octal-mode-grammar" do
    expected, actual, report = divergence_transcripts(3872, "octal-mode-grammar")
    assert_equal(expected, actual, report)
  end
end
