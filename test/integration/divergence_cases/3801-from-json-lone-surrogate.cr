describe "divergence corpus" do
  it "replays 3801-from-json-lone-surrogate" do
    expected, actual, report = divergence_transcripts(3801, "from-json-lone-surrogate")
    assert_equal(expected, actual, report)
  end
end
