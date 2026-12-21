describe "divergence corpus" do
  it "replays 3153-service-dispatch-and-validation" do
    expected, actual, report = divergence_transcripts(3153, "service-dispatch-and-validation")
    assert_equal(expected, actual, report)
  end
end
