describe "divergence corpus" do
  it "replays 2786-debug-var-untrusted-template" do
    expected, actual, report = divergence_transcripts(2786, "debug-var-untrusted-template")
    assert_equal(expected, actual, report)
  end
end
