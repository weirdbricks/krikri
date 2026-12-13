describe "divergence corpus" do
  it "replays 2483-cchurch-admin-users-pass-environment-filter" do
    expected, actual, report = divergence_transcripts(2483, "cchurch-admin-users-pass-environment-filter")
    assert_equal(expected, actual, report)
  end
end
