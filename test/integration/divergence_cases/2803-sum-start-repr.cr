describe "divergence corpus" do
  it "replays 2803-sum-start-repr" do
    expected, actual, report = divergence_transcripts(2803, "sum-start-repr")
    assert_equal(expected, actual, report)
  end
end
