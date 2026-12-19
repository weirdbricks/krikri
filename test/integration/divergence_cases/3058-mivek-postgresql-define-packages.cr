describe "divergence corpus" do
  it "replays 3058-mivek-postgresql-define-packages" do
    expected, actual, report = divergence_transcripts(3058, "mivek-postgresql-define-packages")
    assert_equal(expected, actual, report)
  end
end
