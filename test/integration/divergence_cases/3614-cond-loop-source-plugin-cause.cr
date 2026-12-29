describe "divergence corpus" do
  it "replays 3614-cond-loop-source-plugin-cause" do
    expected, actual, report = divergence_transcripts(3614, "cond-loop-source-plugin-cause")
    assert_equal(expected, actual, report)
  end
end
