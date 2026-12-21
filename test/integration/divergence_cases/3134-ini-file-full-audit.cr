describe "divergence corpus" do
  it "replays 3134-ini-file-full-audit" do
    expected, actual, report = divergence_transcripts(3134, "ini-file-full-audit")
    assert_equal(expected, actual, report)
  end
end
