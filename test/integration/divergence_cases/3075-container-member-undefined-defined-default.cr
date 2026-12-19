describe "divergence corpus" do
  it "replays 3075-container-member-undefined-defined-default" do
    expected, actual, report = divergence_transcripts(3075, "container-member-undefined-defined-default")
    assert_equal(expected, actual, report)
  end
end
