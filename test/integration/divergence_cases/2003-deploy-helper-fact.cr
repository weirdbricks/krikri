describe "divergence corpus" do
  it "replays 2003-deploy-helper-fact" do
    expected, actual, report = divergence_transcripts(2003, "deploy-helper-fact")
    assert_equal(expected, actual, report)
  end
end
