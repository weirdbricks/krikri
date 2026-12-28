describe "divergence corpus" do
  it "replays 3612-mapping-loop-unpacking" do
    expected, actual, report = divergence_transcripts(3612, "mapping-loop-unpacking")
    assert_equal(expected, actual, report)
  end
end
