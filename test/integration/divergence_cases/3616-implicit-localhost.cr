describe "divergence corpus" do
  it "replays 3616-implicit-localhost" do
    expected, actual, report = divergence_transcripts(3616, "implicit-localhost")
    assert_equal(expected, actual, report)
  end
end
