describe "divergence corpus" do
  it "replays 2772-attribute-miss-errors" do
    expected, actual, report = divergence_transcripts(2772, "attribute-miss-errors")
    assert_equal(expected, actual, report)
  end
end
