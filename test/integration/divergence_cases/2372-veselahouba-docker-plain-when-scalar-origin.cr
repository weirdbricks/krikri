describe "divergence corpus" do
  it "replays 2372-veselahouba-docker-plain-when-scalar-origin" do
    expected, actual, report = divergence_transcripts(2372, "veselahouba-docker-plain-when-scalar-origin")
    assert_equal(expected, actual, report)
  end
end
