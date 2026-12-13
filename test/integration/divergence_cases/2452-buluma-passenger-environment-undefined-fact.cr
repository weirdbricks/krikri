describe "divergence corpus" do
  it "replays 2452-buluma-passenger-environment-undefined-fact" do
    expected, actual, report = divergence_transcripts(2452, "buluma-passenger-environment-undefined-fact")
    assert_equal(expected, actual, report)
  end
end
