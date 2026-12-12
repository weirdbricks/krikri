describe "divergence corpus" do
  it "replays 2674-add-host-typed-name" do
    expected, actual, report = divergence_transcripts(2674, "add-host-typed-name")
    assert_equal(expected, actual, report)
  end
end
