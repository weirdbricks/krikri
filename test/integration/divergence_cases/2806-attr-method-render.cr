describe "divergence corpus" do
  it "replays 2806-attr-method-render" do
    expected, actual, report = divergence_transcripts(2806, "attr-method-render")
    assert_equal(expected, actual, report)
  end
end
