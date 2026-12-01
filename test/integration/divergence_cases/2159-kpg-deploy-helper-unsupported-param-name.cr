describe "divergence corpus" do
  it "replays 2159-kpg-deploy-helper-unsupported-param-name" do
    expected, actual, report = divergence_transcripts(2159, "kpg-deploy-helper-unsupported-param-name")
    assert_equal(expected, actual, report)
  end
end
