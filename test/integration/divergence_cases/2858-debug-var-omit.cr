describe "divergence corpus" do
  it "replays 2858-debug-var-omit" do
    expected, actual, report = divergence_transcripts(2858, "debug-var-omit")
    assert_equal(expected, actual, report)
  end
end
