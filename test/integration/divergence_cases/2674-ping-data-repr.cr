describe "divergence corpus" do
  it "replays 2674-ping-data-repr" do
    expected, actual, report = divergence_transcripts(2674, "ping-data-repr")
    assert_equal(expected, actual, report)
  end
end
