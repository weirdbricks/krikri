describe "divergence corpus" do
  it "replays 3119-yum-use-backend-machinery" do
    expected, actual, report = divergence_transcripts(3119, "yum-use-backend-machinery")
    assert_equal(expected, actual, report)
  end
end
