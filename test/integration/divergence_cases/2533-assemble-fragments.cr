describe "divergence corpus" do
  it "replays 2533-assemble-fragments" do
    expected, actual, report = divergence_transcripts(2533, "assemble-fragments")
    assert_equal(expected, actual, report)
  end
end
