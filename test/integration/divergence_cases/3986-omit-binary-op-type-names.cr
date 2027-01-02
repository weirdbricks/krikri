describe "divergence corpus" do
  it "replays 3986-omit-binary-op-type-names" do
    expected, actual, report = divergence_transcripts(3986, "omit-binary-op-type-names")
    assert_equal(expected, actual, report)
  end
end
