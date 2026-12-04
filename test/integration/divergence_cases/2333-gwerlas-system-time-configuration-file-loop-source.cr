describe "divergence corpus" do
  it "replays 2333-gwerlas-system-time-configuration-file-loop-source" do
    expected, actual, report = divergence_transcripts(2333, "gwerlas-system-time-configuration-file-loop-source")
    assert_equal(expected, actual, report)
  end
end
