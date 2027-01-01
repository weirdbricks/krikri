describe "divergence corpus" do
  it "replays 3871-symbolic-empty-user-clause" do
    expected, actual, report = divergence_transcripts(3871, "symbolic-empty-user-clause")
    assert_equal(expected, actual, report)
  end
end
