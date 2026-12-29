describe "divergence corpus" do
  it "replays 3632-float-text-1e15-boundary" do
    expected, actual, report = divergence_transcripts(3632, "float-text-1e15-boundary")
    assert_equal(expected, actual, report)
  end
end
