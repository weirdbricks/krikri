describe "divergence corpus" do
  it "replays 2648-set-fact-value-shapes" do
    expected, actual, report = divergence_transcripts(2648, "set-fact-value-shapes")
    assert_equal(expected, actual, report)
  end
end
