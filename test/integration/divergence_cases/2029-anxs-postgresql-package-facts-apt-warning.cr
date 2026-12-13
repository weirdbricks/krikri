describe "divergence corpus" do
  it "replays 2029-anxs-postgresql-package-facts-apt-warning" do
    expected, actual, report = divergence_transcripts(2029, "anxs-postgresql-package-facts-apt-warning")
    assert_equal(expected, actual, report)
  end
end
