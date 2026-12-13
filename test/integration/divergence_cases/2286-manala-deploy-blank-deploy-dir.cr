describe "divergence corpus" do
  it "replays 2286-manala-deploy-blank-deploy-dir" do
    expected, actual, report = divergence_transcripts(2286, "manala-deploy-blank-deploy-dir")
    assert_equal(expected, actual, report)
  end
end
