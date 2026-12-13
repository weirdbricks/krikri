describe "divergence corpus" do
  it "replays 2328-verdaccio-inf-role-default" do
    expected, actual, report = divergence_transcripts(2328, "verdaccio-inf-role-default")
    assert_equal(expected, actual, report)
  end
end
