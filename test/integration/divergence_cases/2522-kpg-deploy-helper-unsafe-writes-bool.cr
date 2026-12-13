describe "divergence corpus" do
  it "replays 2522-kpg-deploy-helper-unsafe-writes-bool" do
    expected, actual, report = divergence_transcripts(2522, "kpg-deploy-helper-unsafe-writes-bool")
    assert_equal(expected, actual, report)
  end
end
