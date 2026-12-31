# Mapping-key provenance for loop items (issue #3786).
#
# Real ansible's dict lookup yields `{'key': <raw key>, 'value': ...}` and
# its result export serializes that bound object WITHOUT templating it
# (`utr.loop_item = self._item`, _internal/_task.py), so the result
# payload's `item` field keeps the raw mapping-key text, while every
# templar-mediated read - the module args and the `(item=...)` label,
# which resolves the loop variable through the engine - sees the rendered
# form (live-verified vs ansible-core 2.21.6: a `with_dict` over
# `"pgdg{{ pgdg_version|replace(...) }}"` payloads the raw key and labels
# the rendered one). krikri renders loop items up front (the bound item
# feeds label and module args, matching real's rendered reads), so the
# renderer instead builds a PARALLEL payload-form item whose key field
# keeps the raw text, and the result-payload binding sites carry that.
#
# This registry carries the provenance between the two construction sites
# (LoopResolver.with_dict and the dict2items filter) and the loop-item
# renderer that consults it. Marks are scoped to one loop pipeline
# (#with_item_key_marks) so a mark placed by one task's with_dict/
# dict2items never leaks into another task's literal loop items. A key
# kept alone in its own file (no requires beyond stdlib) so the filter
# engine can reach it without a require cycle.
module Krikri
  module LoopItemKeys
    # {key-field name, raw key text} pairs: with_dict's field is always
    # "key"; dict2items renames it (key_name=), so the name is part of
    # the mark and the renderer only ever replaces the named field.
    @@marks = Set({String, String}).new

    def self.mark_item_key(field : String, text : String) : Nil
      @@marks << {field, text}
    end

    def self.item_key_marked?(field : String, text : String) : Bool
      @@marks.includes?({field, text})
    end

    # Runs *with an empty mark set*, restoring the previous one afterwards
    # and returning the block's value (the loop pipelines wrap their whole
    # resolve+render in it and early-return through it): one loop pipeline
    # (source resolution + item render) marks and consults within its own
    # window. Nesting is safe - a nested pipeline (an include's loop
    # resolving inside an outer task's run) consumes or drops its own
    # marks before restoring the outer set, whose render has already
    # completed by then.
    def self.with_item_key_marks(&)
      saved = @@marks
      @@marks = Set({String, String}).new
      begin
        yield
      ensure
        @@marks = saved
      end
    end
  end
end
