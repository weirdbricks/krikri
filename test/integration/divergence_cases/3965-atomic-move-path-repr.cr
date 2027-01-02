describe "divergence corpus" do
  it "replays 3965-atomic-move-path-repr" do
    expected, actual, report = divergence_transcripts(3965, "atomic-move-path-repr")
    assert_equal(expected, actual, report)
  end
end
