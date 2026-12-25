describe "divergence corpus" do
  it "replays 3449-vars-dict-leaf-origin" do
    expected, actual, report = divergence_transcripts(3449, "vars-dict-leaf-origin")
    assert_equal(expected, actual, report)
  end
end
