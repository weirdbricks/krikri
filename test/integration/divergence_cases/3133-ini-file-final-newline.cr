describe "divergence corpus" do
  it "replays 3133-ini-file-final-newline" do
    expected, actual, report = divergence_transcripts(3133, "ini-file-final-newline")
    assert_equal(expected, actual, report)
  end
end
