describe "divergence corpus" do
  it "replays 3979-arg-binding-did-you-mean" do
    expected, actual, report = divergence_transcripts(3979, "arg-binding-did-you-mean")
    assert_equal(expected, actual, report)
  end
end
