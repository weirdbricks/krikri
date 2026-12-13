describe "divergence corpus" do
  it "replays 2744-lookup-list-result-convention" do
    expected, actual, report = divergence_transcripts(2744, "lookup-list-result-convention")
    assert_equal(expected, actual, report)
  end
end
