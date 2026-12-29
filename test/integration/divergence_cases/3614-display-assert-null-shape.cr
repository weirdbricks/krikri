describe "divergence corpus" do
  it "replays 3614-display-assert-null-shape" do
    expected, actual, report = divergence_transcripts(3614, "display-assert-null-shape")
    assert_equal(expected, actual, report)
  end
end
