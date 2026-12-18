describe "divergence corpus" do
  it "replays 3024-templated-keyword-omit" do
    expected, actual, report = divergence_transcripts(3024, "templated-keyword-omit")
    assert_equal(expected, actual, report)
  end
end
