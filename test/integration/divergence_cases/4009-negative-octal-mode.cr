describe "divergence corpus" do
  it "replays 4009-negative-octal-mode" do
    expected, actual, report = divergence_transcripts(4009, "negative-octal-mode")
    assert_equal(expected, actual, report)
  end
end
