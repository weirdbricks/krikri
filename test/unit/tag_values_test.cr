require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/tag_filter"

# Issue #3625: ansible-core 2.21.6 Taggable._load_tags comma-splits and
# strips a scalar string tag, keeps list items' native scalar types (and
# never comma-splits inside a list item), drops None items, and selects
# only string tags against the CLI's string --tags/--skip-tags names.
describe "typed tag loading and selection" do
  it "splits and strips a scalar comma tag string" do
    play = Krikri::PlaybookParser.parse_string(<<-YAML).plays[0]
      ---
      - name: p
        hosts: localhost
        tasks:
          - name: t
            debug: msg=x
            tags: " a , b "
      YAML
    play.tasks[0].tags.must_equal(["a", "b"])
  end

  it "does not split commas inside list items" do
    play = Krikri::PlaybookParser.parse_string(<<-YAML).plays[0]
      ---
      - name: p
        hosts: localhost
        tasks:
          - name: t
            debug: msg=x
            tags: ["x, y"]
      YAML
    play.tasks[0].tags.must_equal(["x, y"])
  end

  it "keeps list item native scalar types and drops None items" do
    play = Krikri::PlaybookParser.parse_string(<<-YAML).plays[0]
      ---
      - name: p
        hosts: localhost
        tasks:
          - name: t
            debug: msg=x
            tags: [2, true, 1.5, null, "2"]
      YAML
    tags = play.tasks[0].tags
    tags.size.must_equal(4)
    tags[0].value.must_equal(2_i64)
    tags[1].value.must_equal(true)
    tags[2].value.must_equal(1.5)
    tags[3].value.must_equal("2")
  end

  it "matches CLI string tags only against string tag items" do
    play = Krikri::PlaybookParser.parse_string(<<-YAML).plays[0]
      ---
      - name: p
        hosts: localhost
        tasks:
          - name: native int
            debug: msg=x
            tags: [2]
          - name: string two
            debug: msg=x
            tags: ["2"]
          - name: native bool
            debug: msg=x
            tags: [true]
          - name: string true
            debug: msg=x
            tags: ["true"]
      YAML
    selected = Krikri::TagFilter.apply(play.tasks, ["2", "true"], [] of String, play.tags)
    selected.map(&.name).must_equal(["string two", "string true"])
  end

  it "renders a templated native tag value as its native type" do
    play = Krikri::PlaybookParser.parse_string(<<-YAML).plays[0]
      ---
      - name: p
        hosts: localhost
        vars:
          t: 2
        tasks:
          - name: t
            debug: msg=x
            tags: "{{ t }}"
      YAML
    play.tasks[0].tags.size.must_equal(1)
    play.tasks[0].tags[0].value.must_equal(2_i64)
  end

  it "reports float/date/datetime tag items as invalid post-validation types" do
    now = Time.utc(2026, 3, 10, 1, 2, 3)
    Krikri::TagValues.invalid_type_name(Krikri::Tag.new(1.5)).must_equal("float")
    Krikri::TagValues.invalid_type_name(Krikri::Tag.new(Time.utc(2026, 1, 2))).must_equal("date")
    Krikri::TagValues.invalid_type_name(Krikri::Tag.new(now)).must_equal("datetime")
    Krikri::TagValues.invalid_type_name(Krikri::Tag.new(2_i64)).must_be_nil
    Krikri::TagValues.invalid_type_name(Krikri::Tag.new(true)).must_be_nil
    Krikri::TagValues.python_repr([Krikri::Tag.new(1.5)]).must_equal("[1.5]")
  end
end
