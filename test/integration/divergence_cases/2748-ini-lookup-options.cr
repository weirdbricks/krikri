describe "divergence corpus" do
  it "replays 2748-ini-lookup-options" do
    expected, actual, report = divergence_transcripts(2748, "ini-lookup-options")
    assert_equal(expected, actual, report)
  end
end
