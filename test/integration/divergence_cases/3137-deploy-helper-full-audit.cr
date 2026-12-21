describe "divergence corpus" do
  it "replays 3137-deploy-helper-full-audit" do
    expected, actual, report = divergence_transcripts(3137, "deploy-helper-full-audit")
    assert_equal(expected, actual, report)
  end
end
