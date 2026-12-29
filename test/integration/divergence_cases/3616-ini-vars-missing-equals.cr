describe "divergence corpus" do
  it "replays 3616-ini-vars-missing-equals" do
    expected, actual, report = divergence_transcripts(3616, "ini-vars-missing-equals")
    assert_equal(expected, actual, report)
  end
end
