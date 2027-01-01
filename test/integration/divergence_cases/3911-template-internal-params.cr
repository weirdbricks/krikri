describe "divergence corpus" do
  it "replays 3911-template-internal-params" do
    expected, actual, report = divergence_transcripts(3911, "template-internal-params")
    assert_equal(expected, actual, report)
  end
end
