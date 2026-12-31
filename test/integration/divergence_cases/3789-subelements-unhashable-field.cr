describe "divergence corpus" do
  it "replays 3789-subelements-unhashable-field" do
    expected, actual, report = divergence_transcripts(3789, "subelements-unhashable-field")
    assert_equal(expected, actual, report)
  end
end
