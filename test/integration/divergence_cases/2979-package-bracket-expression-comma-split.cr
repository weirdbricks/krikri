describe "divergence corpus" do
  it "replays 2979-package-bracket-expression-comma-split" do
    expected, actual, report = divergence_transcripts(2979, "package-bracket-expression-comma-split")
    assert_equal(expected, actual, report)
  end
end
