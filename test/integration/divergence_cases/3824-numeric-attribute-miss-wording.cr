describe "divergence corpus" do
  it "replays 3824-numeric-attribute-miss-wording" do
    expected, actual, report = divergence_transcripts(3824, "numeric-attribute-miss-wording")
    assert_equal(expected, actual, report)
  end
end
