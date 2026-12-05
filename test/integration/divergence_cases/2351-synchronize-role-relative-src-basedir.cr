describe "divergence corpus" do
  it "replays 2351-synchronize-role-relative-src-basedir" do
    expected, actual, report = divergence_transcripts(2351, "synchronize-role-relative-src-basedir")
    assert_equal(expected, actual, report)
  end
end
