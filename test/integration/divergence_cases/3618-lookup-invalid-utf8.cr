describe "divergence corpus" do
  it "replays 3618-lookup-invalid-utf8" do
    expected, actual, report = divergence_transcripts(3618, "lookup-invalid-utf8")
    assert_equal(expected, actual, report)
  end
end
