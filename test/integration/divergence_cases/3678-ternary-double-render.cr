describe "divergence corpus" do
  it "replays 3678-ternary-double-render" do
    expected, actual, report = divergence_transcripts(3678, "ternary-double-render")
    assert_equal(expected, actual, report)
  end
end
