describe "divergence corpus" do
  it "replays 3630-merge-variables-repr-control" do
    expected, actual, report = divergence_transcripts(3630, "merge-variables-repr-control")
    assert_equal(expected, actual, report)
  end
end
