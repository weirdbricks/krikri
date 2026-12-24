describe "divergence corpus" do
  it "replays 3290-quoted-literal-reachability" do
    expected, actual, report = divergence_transcripts(3290, "quoted-literal-reachability")
    assert_equal(expected, actual, report)
  end
end
