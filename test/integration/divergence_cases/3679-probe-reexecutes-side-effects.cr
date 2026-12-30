describe "divergence corpus" do
  it "replays 3679-probe-reexecutes-side-effects" do
    expected, actual, report = divergence_transcripts(3679, "probe-reexecutes-side-effects")
    assert_equal(expected, actual, report)
  end
end
