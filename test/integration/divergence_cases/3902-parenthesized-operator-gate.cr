describe "divergence corpus" do
  it "replays 3902-parenthesized-operator-gate" do
    expected, actual, report = divergence_transcripts(3902, "parenthesized-operator-gate")
    assert_equal(expected, actual, report)
  end
end
