describe "divergence corpus" do
  it "replays 3634-int-unicode-digits" do
    expected, actual, report = divergence_transcripts(3634, "int-unicode-digits")
    assert_equal(expected, actual, report)
  end
end
