describe "divergence corpus" do
  it "replays 3523-same-raw-name-dedup" do
    expected, actual, report = divergence_transcripts(3523, "same-raw-name-dedup")
    assert_equal(expected, actual, report)
  end
end
