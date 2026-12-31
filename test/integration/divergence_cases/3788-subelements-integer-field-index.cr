describe "divergence corpus" do
  it "replays 3788-subelements-integer-field-index" do
    expected, actual, report = divergence_transcripts(3788, "subelements-integer-field-index")
    assert_equal(expected, actual, report)
  end
end
