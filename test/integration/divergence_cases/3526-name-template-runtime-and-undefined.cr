describe "divergence corpus" do
  it "replays 3526-name-template-runtime-and-undefined" do
    expected, actual, report = divergence_transcripts(3526, "name-template-runtime-and-undefined")
    assert_equal(expected, actual, report)
  end
end
