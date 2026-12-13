describe "divergence corpus" do
  it "replays 2526-check-template-fact-after-failed-span" do
    expected, actual, report = divergence_transcripts(2526, "check-template-fact-after-failed-span")
    assert_equal(expected, actual, report)
  end
end
