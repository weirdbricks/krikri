describe "divergence corpus" do
  it "replays 2788-debug-var-undefined-markers" do
    expected, actual, report = divergence_transcripts(2788, "debug-var-undefined-markers")
    assert_equal(expected, actual, report)
  end
end
