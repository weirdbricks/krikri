describe "divergence corpus" do
  it "replays 3115-service-facts-register-shape" do
    expected, actual, report = divergence_transcripts(3115, "service-facts-register-shape")
    assert_equal(expected, actual, report)
  end
end
