describe "divergence corpus" do
  it "replays 2264-jtyr-yumrepo-conditional-operand-skipped-reason" do
    expected, actual, report = divergence_transcripts(2264, "jtyr-yumrepo-conditional-operand-skipped-reason")
    assert_equal(expected, actual, report)
  end
end
