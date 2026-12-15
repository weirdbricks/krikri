describe "divergence corpus" do
  it "replays 2889-elseless-var-undefined" do
    expected, actual, report = divergence_transcripts(2889, "elseless-var-undefined")
    assert_equal(expected, actual, report)
  end
end
