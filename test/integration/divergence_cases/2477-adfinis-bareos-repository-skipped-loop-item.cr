describe "divergence corpus" do
  it "replays 2477-adfinis-bareos-repository-skipped-loop-item" do
    expected, actual, report = divergence_transcripts(2477, "adfinis-bareos-repository-skipped-loop-item")
    assert_equal(expected, actual, report)
  end
end
