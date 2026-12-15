describe "divergence corpus" do
  it "replays 2943-apt-name-param-lookup-origin" do
    expected, actual, report = divergence_transcripts(2943, "apt-name-param-lookup-origin")
    assert_equal(expected, actual, report)
  end
end
