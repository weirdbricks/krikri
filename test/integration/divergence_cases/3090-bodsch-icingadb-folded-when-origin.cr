describe "divergence corpus" do
  it "replays 3090-bodsch-icingadb-folded-when-origin" do
    expected, actual, report = divergence_transcripts(3090, "bodsch-icingadb-folded-when-origin")
    assert_equal(expected, actual, report)
  end
end
