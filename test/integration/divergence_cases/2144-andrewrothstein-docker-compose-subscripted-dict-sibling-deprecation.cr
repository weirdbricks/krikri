describe "divergence corpus" do
  it "replays 2144-andrewrothstein-docker-compose-subscripted-dict-sibling-deprecation" do
    expected, actual, report = divergence_transcripts(2144, "andrewrothstein-docker-compose-subscripted-dict-sibling-deprecation")
    assert_equal(expected, actual, report)
  end
end
