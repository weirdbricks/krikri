describe "divergence corpus" do
  it "replays 2329-webplates-xtrabackup-library-mysql-user-deprecation" do
    expected, actual, report = divergence_transcripts(2329, "webplates-xtrabackup-library-mysql-user-deprecation")
    assert_equal(expected, actual, report)
  end
end
