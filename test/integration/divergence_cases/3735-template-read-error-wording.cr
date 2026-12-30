describe "divergence corpus" do
  it "replays 3735-template-read-error-wording" do
    expected, actual, report = divergence_transcripts(3735, "template-read-error-wording")
    assert_equal(expected, actual, report)
  end
end
