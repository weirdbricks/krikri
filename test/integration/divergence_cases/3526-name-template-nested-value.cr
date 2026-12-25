describe "divergence corpus" do
  it "replays 3526-name-template-nested-value" do
    expected, actual, report = divergence_transcripts(3526, "name-template-nested-value")
    assert_equal(expected, actual, report)
  end
end
