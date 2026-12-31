describe "divergence corpus" do
  it "replays 3767-subelements-empty-fields" do
    expected, actual, report = divergence_transcripts(3767, "subelements-empty-fields")
    assert_equal(expected, actual, report)
  end
end
