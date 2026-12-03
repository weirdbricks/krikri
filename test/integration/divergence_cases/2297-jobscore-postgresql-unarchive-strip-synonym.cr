describe "divergence corpus" do
  it "replays 2297-jobscore-postgresql-unarchive-strip-synonym" do
    expected, actual, report = divergence_transcripts(2297, "jobscore-postgresql-unarchive-strip-synonym")
    assert_equal(expected, actual, report)
  end
end
