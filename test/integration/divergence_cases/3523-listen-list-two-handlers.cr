describe "divergence corpus" do
  it "replays 3523-listen-list-two-handlers" do
    expected, actual, report = divergence_transcripts(3523, "listen-list-two-handlers")
    assert_equal(expected, actual, report)
  end
end
