describe "divergence corpus" do
  it "replays 2339-mariadb-backup-cores-sibling" do
    expected, actual, report = divergence_transcripts(2339, "mariadb-backup-cores-sibling")
    assert_equal(expected, actual, report)
  end
end
