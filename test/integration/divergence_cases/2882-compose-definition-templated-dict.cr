describe "divergence corpus" do
  it "replays 2882-compose-definition-templated-dict" do
    expected, actual, report = divergence_transcripts(2882, "compose-definition-templated-dict")
    assert_equal(expected, actual, report)
  end
end
