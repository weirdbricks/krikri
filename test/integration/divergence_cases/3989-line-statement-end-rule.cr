describe "divergence corpus" do
  it "replays 3989-line-statement-end-rule" do
    expected, actual, report = divergence_transcripts(3989, "line-statement-end-rule")
    assert_equal(expected, actual, report)
  end
end
