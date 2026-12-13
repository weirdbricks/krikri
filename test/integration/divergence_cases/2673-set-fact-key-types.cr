describe "divergence corpus" do
  it "replays 2673-set-fact-key-types" do
    expected, actual, report = divergence_transcripts(2673, "set-fact-key-types")
    assert_equal(expected, actual, report)
  end
end
