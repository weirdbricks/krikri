describe "divergence corpus" do
  it "replays 2262-bodsch-mariadb-role-filter-import-order" do
    expected, actual, report = divergence_transcripts(2262, "bodsch-mariadb-role-filter-import-order")
    assert_equal(expected, actual, report)
  end
end
