describe "divergence corpus" do
  it "replays 3787-subelements-typed-field-items" do
    expected, actual, report = divergence_transcripts(3787, "subelements-typed-field-items")
    assert_equal(expected, actual, report)
  end
end
