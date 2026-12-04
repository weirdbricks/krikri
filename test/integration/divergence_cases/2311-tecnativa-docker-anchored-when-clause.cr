describe "divergence corpus" do
  it "replays 2311-tecnativa-docker-anchored-when-clause" do
    expected, actual, report = divergence_transcripts(2311, "tecnativa-docker-anchored-when-clause")
    assert_equal(expected, actual, report)
  end
end
