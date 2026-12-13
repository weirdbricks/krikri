describe "divergence corpus" do
  it "replays 2534-async-status-job-file-shapes" do
    expected, actual, report = divergence_transcripts(2534, "async-status-job-file-shapes")
    assert_equal(expected, actual, report)
  end
end
