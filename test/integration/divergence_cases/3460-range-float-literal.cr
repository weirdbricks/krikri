describe "divergence corpus" do
  it "replays 3460-range-float-literal" do
    expected, actual, report = divergence_transcripts(3460, "range-float-literal")
    assert_equal(expected, actual, report)
  end
end
