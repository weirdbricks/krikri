describe "divergence corpus" do
  it "replays 3001-template-validate-spawn-error" do
    expected, actual, report = divergence_transcripts(3001, "template-validate-spawn-error")
    assert_equal(expected, actual, report)
  end
end
