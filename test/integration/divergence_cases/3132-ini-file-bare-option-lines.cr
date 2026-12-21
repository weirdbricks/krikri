describe "divergence corpus" do
  it "replays 3132-ini-file-bare-option-lines" do
    expected, actual, report = divergence_transcripts(3132, "ini-file-bare-option-lines")
    assert_equal(expected, actual, report)
  end
end
