describe "divergence corpus" do
  it "replays 3884-subelements-wide-index" do
    expected, actual, report = divergence_transcripts(3884, "subelements-wide-index")
    assert_equal(expected, actual, report)
  end
end
