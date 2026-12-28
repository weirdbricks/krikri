describe "divergence corpus" do
  it "replays 3605-default-boolean-kwarg" do
    expected, actual, report = divergence_transcripts(3605, "default-boolean-kwarg")
    assert_equal(expected, actual, report)
  end
end
