describe "divergence corpus" do
  it "replays 2945-template-lookup-whole-scope" do
    expected, actual, report = divergence_transcripts(2945, "template-lookup-whole-scope")
    assert_equal(expected, actual, report)
  end
end
