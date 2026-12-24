describe "divergence corpus" do
  it "replays 3422-debug-var-dict-class-name" do
    expected, actual, report = divergence_transcripts(3422, "debug-var-dict-class-name")
    assert_equal(expected, actual, report)
  end
end
