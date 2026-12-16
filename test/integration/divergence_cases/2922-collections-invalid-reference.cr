describe "divergence corpus" do
  it "replays 2922-collections-invalid-reference" do
    expected, actual, report = divergence_transcripts(2922, "collections-invalid-reference")
    assert_equal(expected, actual, report)
  end
end
