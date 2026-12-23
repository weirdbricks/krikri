describe "divergence corpus" do
  it "replays 3237-jagregory-sinopia-inf-role-default" do
    expected, actual, report = divergence_transcripts(3237, "jagregory-sinopia-inf-role-default")
    assert_equal(expected, actual, report)
  end
end
