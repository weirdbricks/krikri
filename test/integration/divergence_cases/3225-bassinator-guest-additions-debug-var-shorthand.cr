describe "divergence corpus" do
  it "replays 3225-bassinator-guest-additions-debug-var-shorthand" do
    expected, actual, report = divergence_transcripts(3225, "bassinator-guest-additions-debug-var-shorthand")
    assert_equal(expected, actual, report)
  end
end
