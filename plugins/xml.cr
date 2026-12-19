#!/usr/bin/env crystal

require "json"
require "file_utils"
require "krikri-xml"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/bool_conversion"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # xml plugin - manages bits and pieces of XML files via xpath. Matches
  # community.general.xml's core semantics (value/attribute set, node
  # auto-creation, delete, add/set_children, count, print_match, content
  # get, pretty_print, insertbefore/after, backup,
  # check_mode, namespaced xpath + clark-notation attribute names).
  # Ansible module runs on lxml (also libxml2 underneath), so XPath and
  # serialization behavior match.
  class XmlPlugin < BasePlugin
    # Live-verified against ansible-core 2.19.11 (community.general
    # collection) via `{{ r | to_json }}` dumps. One order covers every
    # success variant: set-attribute runs (changed and unchanged) are
    # actions/changed (msg omitted when empty); count: adds count then
    # msg; print_match adds matches then msg. The executor backfills
    # failed/changed-after; warnings trails.
    SUCCESS_KEY_ORDER = %w[actions changed count matches msg failed warnings]

    def execute : PluginResult
      raw = @config["params"]?.try(&.as_h?) || {} of String => JSON::Any

      path = @params["path"]? || @params["dest"]? || @params["file"]?
      xmlstring = @params["xmlstring"]?
      xpath = @params["xpath"]?
      state = @params["state"]? || @params["ensure"]? || "present"
      attribute = @params["attribute"]?
      content = @params["content"]?
      input_type = @params["input_type"]? || "yaml"
      count = true?(@params["count"]?)
      print_match = true?(@params["print_match"]?)
      pretty_print = true?(@params["pretty_print"]?)
      backup = true?(@params["backup"]?)
      insertbefore = true?(@params["insertbefore"]?)
      insertafter = true?(@params["insertafter"]?)
      # community.general 13.0.0 added create_if_missing (bool, default
      # true): with value: set and a nonmatching xpath, false means "a
      # no-match is silently ignored instead of creating a new node".
      # This used to be rejected as an unsupported parameter - correct
      # for the pre-13.0 collection that verification ran against, but
      # the podman-diff harness pins 13.4.0, where AnsibleModule accepts
      # it (observed live: real reports failed=False changed=False for a
      # value set against a nonmatching xpath) - so rejecting it failed
      # every playbook that used the parameter.
      create_if_missing = @params["create_if_missing"]?.nil? ? true : true?(@params["create_if_missing"]?)
      unless path || xmlstring
        return PluginResult.new(changed: false, failed: true,
          msg: "one of the following is required: path, xmlstring")
      end
      unless xpath || content || count || print_match || pretty_print ||
             @params["add_children"]? || @params["set_children"]? || @params["value"]?
        return PluginResult.new(changed: false, failed: true,
          msg: "one of the following is required: add_children, content, count, pretty_print, print_match, set_children, value")
      end

      # Ansible module argument validation (AnsibleModule init), which runs
      # before any XML parsing: mutually exclusive action params, choice
      # enums, and required_by/required_if relationships.
      action_count = ["add_children", "content", "count", "print_match", "set_children", "value"].count { |prop| raw[prop]? }
      if action_count > 1
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: add_children|content|count|print_match|set_children|value")
      end
      if content && content != "attribute" && content != "text"
        return PluginResult.new(changed: false, failed: true,
          msg: "value of content must be one of: attribute, text, got: #{content}")
      end
      if state != "present" && state != "absent"
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state}")
      end
      if input_type != "xml" && input_type != "yaml"
        return PluginResult.new(changed: false, failed: true,
          msg: "value of input_type must be one of: xml, yaml, got: #{input_type}")
      end
      # Ansible module's required_by treats an explicitly-null value as
      # missing (observed: attribute + `value: null` fails "missing
      # parameter(s) required by 'attribute': value") but accepts an
      # empty string - a quoted `value: ""` or a template that renders
      # to "" (buluma.bamboo sets `bamboo_master_fqdn: ""` and passes
      # `value: "{{ bamboo_master_fqdn }}"`) sets the attribute to
      # empty (live-verified 2026-10-11 against ansible-core 2.19.11 +
      # community.general 12.5.0). The wire distinguishes the two
      # shapes: a null arrives as JSON null or the NONE_SENTINEL (see
      # BasePlugin#explicit_null_param?), an empty string as "".
      # The table itself is checked in ONE place now - Krikri.
      # required_by_error, whose None-is-absent rule every module's
      # required_by shares (issue #2437).
      value_provided = param_given?("value")
      if msg = required_by_error({
           "add_children" => ["xpath"],
           "attribute"    => ["value"],
           "content"      => ["xpath"],
           "set_children" => ["xpath"],
           "value"        => ["xpath"],
         })
        return PluginResult.new(changed: false, failed: true, msg: msg)
      end
      if count && !xpath
        return PluginResult.new(changed: false, failed: true,
          msg: "missing parameter(s) required if count is True: xpath")
      end
      if print_match && !xpath
        return PluginResult.new(changed: false, failed: true,
          msg: "missing parameter(s) required if print_match is True: xpath")
      end
      if insertbefore && !xpath
        return PluginResult.new(changed: false, failed: true,
          msg: "missing parameter(s) required if insertbefore is True: xpath")
      end
      if insertafter && !xpath
        return PluginResult.new(changed: false, failed: true,
          msg: "missing parameter(s) required if insertafter is True: xpath")
      end

      # Ansible module bool-typed args (type='bool') reject non-boolean
      # strings at AnsibleModule init - live-verified: `count:
      # krikri_bool` fails "The value 'krikri_bool' is not a valid
      # boolean". The engine's param pipeline carries these as strings,
      # so validate before the lenient true?() coercion.
      conversion = PluginHelpers::BoolConversion
      {"count", "print_match", "pretty_print", "backup", "insertbefore", "insertafter", "strip_cdata_tags"}.each do |bool_param|
        if (val = @params[bool_param]?) && !conversion.convertible?(val)
          return PluginResult.new(changed: false, failed: true,
            msg: conversion.error(bool_param, "str", conversion.detail(val)))
        end
      end

      @namespaces = namespaces_from(raw)
      @doc = nil

      # Ansible's main() opens with the lxml gate right after its
      # AnsibleModule argument validation and before it touches the
      # target XML source at all: `if not HAS_LXML:
      # module.fail_json(msg=missing_required_lib("lxml"),
      # exception=LXML_IMP_ERR)`. lxml is a module-level import, so a
      # target without it fails HERE - it never reaches the source
      # existence/readability checks or the parse below. krikri parses
      # with its own krikri-xml and so has no lxml dependency of its
      # own, which used to leave it reporting "The target XML source
      # '...' does not exist." (or a parse error) where Ansible reports
      # the missing library. Reproduced as-is, at the same point in the
      # flow. Verified against ansible-playbook 2.19.11 +
      # community.general on a target without lxml. No `exception:`
      # detail rides along: Ansible's LXML_IMP_ERR is a formatted
      # traceback, which its display does not append to this message
      # (confirmed live - the [ERROR] block carries the bare text).
      if gate = Krikri.missing_python_library("lxml", "lxml.etree", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end

      if xp = xpath
        validate_xpath(xp)
        if fr = @failed_result
          return fr
        end
      end

      # real main() gates the source on TRUTHINESS (`if xml_string: ...
      # elif os.path.isfile(xml_file)`), so an empty-string xmlstring falls
      # through to the path check - and with no path either,
      # `os.path.isfile(None)` raises TypeError before any module logic
      # (live-verified vs 2.21.6: "stat: path should be string, bytes,
      # os.PathLike or integer, not NoneType").
      xml_source = xmlstring && !xmlstring.empty? ? xmlstring : nil
      if xml_source
        parse_doc(xml_source, "xml_string", "<string>")
      else
        p = path
        if p.nil? || (p.empty? && {"path", "dest", "file"}.any? { |key| explicit_null_param?(key) })
          return PluginResult.module_crash("stat: path should be string, bytes, os.PathLike or integer, not NoneType")
        end
        unless File.exists?(p)
          return PluginResult.new(changed: false, failed: true,
            msg: "The target XML source '#{p}' does not exist.")
        end
        unless File::Info.readable?(p)
          return PluginResult.new(changed: false, failed: true,
            msg: "The target XML source '#{p}' is not readable.")
        end
        parse_doc(File.read(p), p, File.basename(p))
      end
      if fr = @failed_result
        return fr
      end

      doc = @doc.not_nil!

      # real's parser options (`etree.XMLParser(remove_blank_text=
      # pretty_print, strip_cdata=strip_cdata_tags)`) shape the tree before
      # anything else: see #strip_blank_text_nodes / #strip_cdata_nodes.
      strip_blank_text_nodes(doc) if pretty_print
      strip_cdata_nodes(doc) if true?(@params["strip_cdata_tags"]?)

      # Serialization of the freshly-parsed document with the same options
      # used for output - the "unchanged tree" baseline the Ansible module
      # recomputes from a deepcopy (has_changed). The pretty render
      # alongside it is the diff's before side: real diffs
      # `etree.tostring(orig_doc, xml_declaration=True, encoding="UTF-8",
      # pretty_print=True)` against the same render of the mutated tree -
      # never the file's raw bytes (live-verified vs 2.21.6).
      orig_serial = serialize(doc, pretty_print)
      orig_pretty_serial = serialize(doc, true)

      matches_result : JSON::Any? = nil
      count_result = nil
      msg = ""
      # The count/print_match/content branches exit before any mutation or
      # write in the Ansible module (finish() with changed=has_changed(tree),
      # which is false for a tree that was only read) - byte differences
      # vs the on-disk file must never turn these into changed=true.
      read_only = false
      # Whether a mutation op ran: finish()-style paths decide changed
      # from the tree mutation alone (has_changed), never from on-disk
      # byte differences; only the pretty_print-only path (make_pretty)
      # compares file bytes.
      op_ran = false

      if print_match
        read_only = true
        list = [] of String
        if xpath
          result = evaluate_xpath(doc, xpath)
          unless result.is_a?(KXML::XPath::NodeSet)
            # real iterates the raw result (`for m in match`) - a number
            # or bool raises "'float'/'bool' object is not iterable", a
            # string iterates its characters into getpath's type check
            kind = result.is_a?(String) ? "str" : (result.is_a?(Float64) ? "float" : "bool")
            if kind == "str"
              crash_result("Argument 'element' has incorrect type (expected lxml.etree._Element, got str)")
            else
              crash_result("'#{kind}' object is not iterable")
            end
            return @failed_result.not_nil!
          end
          result.each do |node|
            unless node.is_a?(KXML::Element)
              # real's tree.getpath() rejects anything but an element -
              # attribute and text() matches crash (live-verified vs
              # 2.21.6)
              crash_result("Argument 'element' has incorrect type (expected lxml.etree._Element, got lxml.etree._ElementUnicodeResult)")
              return @failed_result.not_nil!
            end
            list << get_path(node)
          end
        end
        # Real do_print_match never passes the paths to finish(), so the
        # result's "matches" stays the default empty tuple - the paths
        # only appear in msg, rendered with Python's json.dumps (",
        # " separators, ASCII escapes).
        matches_result = JSON.parse("[]")
        msg = "selector '#{xpath}' match: #{json_dumps_str_list(list)}"
      elsif count
        read_only = true
        if xpath
          # real count_nodes evaluates `count(/{xpath})` - the module
          # wraps the xpath in count() verbatim - and reports the FLOAT
          # result in msg ("found 2.0 nodes") while the result's `count`
          # key is int(hits) (live-verified vs 2.21.6). A `//`-leading
          # xpath makes the f-string `count(///...)`, which libxml2 reads
          # exactly like `count(//...)` (live-verified) and the engine's
          # parser rejects, so the extra slash is folded away.
          count_expr = xpath.starts_with?("//") ? "count(#{xpath})" : "count(/#{xpath})"
          hits = evaluate_xpath(doc, count_expr).as(Float64)
          count_result = hits.to_i
          msg = "found #{hits} nodes"
        end
      elsif content == "attribute"
        read_only = true
        elements = [] of Hash(String, JSON::Any)
        if xpath
          match_nodes(doc, xpath).each do |node|
            next unless node.is_a?(KXML::Element)
            attribs = Hash(String, JSON::Any).new
            node.attributes.each do |attr_node|
              key = attr_node.namespace_uri ? "{#{attr_node.namespace_uri}}#{attr_node.local_name}" : attr_node.name
              attribs[key] = JSON::Any.new(attr_node.value)
            end
            elements << {node.local_name => JSON::Any.new(attribs)}
          end
        end
        matches_result = JSON.parse(elements.to_json)
        msg = elements.size.to_s
      elsif content == "text"
        read_only = true
        elements = [] of Hash(String, JSON::Any)
        if xpath
          match_nodes(doc, xpath).each do |node|
            next unless node.is_a?(KXML::Element)
            elements << {node.local_name => JSON::Any.new(node.text_content)}
          end
        end
        matches_result = JSON.parse(elements.to_json)
        msg = elements.size.to_s
      elsif state == "absent"
        op_ran = true
        delete_xpath_target(doc, xpath)
        return @failed_result.not_nil! if @failed_result
      elsif param_given?("set_children")
        # real main(): `if set_children is not None` - an explicit null is
        # absent, but an EMPTY list still runs (it empties the match).
        op_ran = true
        children = children_param(raw, "set_children")
        if children.nil?
          # unreachable: a dict arg is rejected by the argspec layer
          # before dispatch (check_type_list's own refusal)
          return PluginResult.new(changed: false, failed: true,
            msg: "Invalid set_children type: must be a list")
        end
        set_target_children(doc, xpath, children, input_type)
        return @failed_result.not_nil! if @failed_result
      elsif param_given?("add_children") && (arr = children_param(raw, "add_children")) && !arr.empty?
        # real main(): `if add_children:` - Python truthiness, so an empty
        # list is a no-op that falls through to ensure_xpath_exists.
        # Real add_target loops over tree.xpath matches - a nonmatching
        # xpath is a silent no-op (changed=false), NOT an error.
        op_ran = true
        add_target_children(doc, xpath, arr, input_type, insertbefore, insertafter)
        return @failed_result.not_nil! if @failed_result
      elsif value_provided
        op_ran = true
        set_target_inner(doc, xpath, attribute, @params["value"].not_nil!, create_if_missing)
        if @failed_result
          return @failed_result.not_nil!
        end
      elsif xpath
        # Real main()'s ensure_xpath_exists: with no other op, a bare
        # xpath CREATES the missing target - unconditionally, without
        # consulting create_if_missing (that param only gates
        # set_target's value path) - and no-ops when the node exists.
        op_ran = true
        unless node_matches?(doc, xpath)
          check_or_make_target(doc, xpath)
          return @failed_result.not_nil! if @failed_result
        end
      end

      new_serial = serialize(doc, pretty_print)
      tree_changed = new_serial != orig_serial

      if xmlstring
        # Ansible module computes changed from the mutated-vs-original tree
        # comparison alone (has_changed), never from byte-differences
        # against the xmlstring INPUT - re-serialization always prepends
        # an XML declaration and trailing newline, so a byte comparison
        # would report changed on every read-only or idempotent op.
        # The one byte-comparing path is pretty_print with no xpath
        # (make_pretty: "Modifying a string is not considered a change"
        # does not apply - it explicitly compares and reports changed).
        final_changed = if read_only
                          false
                        elsif op_ran || xpath
                          tree_changed
                        elsif pretty_print
                          new_serial != xmlstring
                        else
                          tree_changed
                        end
        result = if op_ran || xpath
                   build_result(final_changed, xpath, state, count_result, matches_result, msg)
                 else
                   PluginResult.new(changed: final_changed, failed: false, msg: "")
                 end
        result.extra["xmlstring"] = JSON::Any.new(new_serial)
        if final_changed && diff_mode?
          result.diff = JSON.parse({"before" => orig_pretty_serial, "after" => serialize(doc, true)}.to_json)
        end
        return result
      end

      p = path.not_nil!
      original_bytes = File.exists?(p) ? File.read(p) : ""
      # Read-only ops never change; mutation ops and the bare-xpath
      # ensure-created path decide from the tree alone (has_changed);
      # only the pretty_print-only path (make_pretty, no xpath - real
      # main() never reaches it when xpath is set) compares file bytes;
      # with no op and no pretty_print there is nothing to do, so
      # changed=false regardless of formatting differences (Ansible module
      # never writes).
      final_changed = if read_only
                        false
                      elsif op_ran || xpath
                        tree_changed
                      elsif pretty_print
                        new_serial != original_bytes
                      else
                        false
                      end
      backup_file = ""
      if final_changed && !check_mode?
        if backup && File.exists?(p)
          backup_file = write_backup(p)
        end
        write_new_content(p, new_serial)
      end

      # real's finish() diff is `dict(before=etree.tostring(orig_doc,
      # xml_declaration=True, encoding="UTF-8", pretty_print=True),
      # after=...)` - the pretty renders of the two trees (each with the
      # trailing newline), never the file's raw bytes - and it carries NO
      # before_header/after_header keys, so the callback prints bare
      # `--- before`/`+++ after` (live-verified vs 2.21.6). Only
      # finish()-style paths diff: the bare pretty_print-only path goes
      # through make_pretty, whose result carries no diff at all.
      diff = if final_changed && diff_mode? && (op_ran || xpath)
               JSON.parse({"before" => orig_pretty_serial, "after" => serialize(doc, true)}.to_json)
             end
      # real's bare pretty_print path goes through make_pretty, whose
      # result carries only changed (+backup_file/xmlstring) - no
      # actions/msg key at all (live-verified vs 2.21.6).
      result = if op_ran || xpath
                 build_result(final_changed, xpath, state, count_result, matches_result, msg)
               else
                 PluginResult.new(changed: final_changed, failed: false, msg: "")
               end
      result.diff = diff if diff
      result.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file != ""
      result
    rescue ex : XPathEvalError
      # An xpath evaluation error real lets escape a module function (the
      # count/print_match/content/ensure_xpath_exists paths) surfaces
      # through AnsibleModule's top-level handler: the module-crash
      # wording (live-verified vs 2.21.6 - "Task failed: Module failed:
      # empty namespace prefix is not supported in XPath").
      PluginResult.module_crash(ex.message || "")
    end

    class XPathEvalError < Exception
    end

    @namespaces : Hash(String, String) = {} of String => String
    @doc : KXML::Document?
    @failed_result : PluginResult?

    private def parse_doc(content : String, source : String, doc_name : String) : Nil
      begin
        # krikri-xml parses strictly and raises on every well-formedness
        # violation, matching real lxml's XMLSyntaxError behavior.
        @doc = KXML.parse(content)
      rescue ex : KXML::Error
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Error while parsing document: #{source} (#{libxml2_parse_error(ex, content, doc_name)})")
      end
      if @failed_result.nil? && @doc.try(&.root).nil?
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Error while parsing document: #{source}")
      end
    end

    # libxml2's parser error wordings (what lxml's XMLSyntaxError str()
    # carries - live-verified vs 2.21.6: "..., line L, column C (NAME,
    # line L)" with NAME the file's BASENAME or `<string>` for an
    # xml_string input). The shard's parser reports the same conditions
    # in its own words; the shapes real's corpus hits most get translated
    # here, anything else keeps the shard's text.
    private def libxml2_parse_error(ex : KXML::Error, content : String, doc_name : String) : String
      raw = (ex.message || "").sub(/ \([a-z]+, line \d+, column \d+\)\z/, "")
      line = ex.line
      column = ex.column
      body = if raw == "no root element found"
               line = 1
               column = 1
               "Document is empty"
             elsif raw.starts_with?("unexpected character before the root element")
               # the scanner already reports this one at the offending
               # character + 1, libxml2's own convention
               "Start tag expected, '<' not found"
             elsif raw.starts_with?("unexpected markup after the root element") ||
                   raw.starts_with?("unexpected character after the root element")
               column += 1
               "Extra content at the end of the document"
             elsif m = raw.match(/\Aunexpected end of file: element '([^']+)' is not closed/)
               # libxml2 points one past the end of the input
               line, column = eof_position(content)
               "Premature end of data in tag #{m[1]} line #{start_line_of(content, m[1])}"
             elsif m = raw.match(/\Amismatched end tag: expected '([^']+)' but found '([^']+)'/)
               # libxml2 points one past the mismatched end tag's '>'
               column = end_tag_end_column(content, ex.line, m[2])
               "Opening and ending tag mismatch: #{m[1]} line #{start_line_of(content, m[1])} and #{m[2]}"
             elsif raw == "expected a quoted attribute value"
               column += 1
               "AttValue: \" or ' expected"
             elsif raw == "expected a name"
               # libxml2 has separate wordings for a bad name where an
               # element name was next (`< x/>`) and where an attribute
               # name was (`<a <b/>`, `<a 5="v"/>`); the character before
               # the offending position says which
               line_text = content.lines[line - 1]? || ""
               before = line_text[column - 1]? || ' '
               column += 1
               before == '<' ? "StartTag: invalid element name" : "error parsing attribute name"
             else
               raw
             end
      "#{body}, line #{line}, column #{column} (#{doc_name}, line #{line})"
    end

    # The (line, column) one past the last character of the input - where
    # libxml2 reports "Premature end of data".
    private def eof_position(content : String) : {Int32, Int32}
      lines = content.split('\n', remove_empty: false)
      if content.ends_with?('\n')
        {lines.size, 1}
      else
        {lines.size, lines.last.size + 1}
      end
    end

    # The column one past the `>` closing `</name>` on *line* - where
    # libxml2 reports an "Opening and ending tag mismatch".
    private def end_tag_end_column(content : String, line : Int32, name : String) : Int32
      text = content.lines[line - 1]? || return 1
      start = text.index("</#{name}") || 0
      gt = text.index('>', start) || return text.size + 1
      gt + 2
    end

    # The line the named element's LAST opening tag sits on - what libxml2
    # reports as `<tag> line N` in its mismatch/premature-end messages.
    private def start_line_of(content : String, name : String) : Int32
      pattern = /<#{Regex.escape(name)}(?=[\s>\/])/
      line = 1
      found = 1
      content.each_line do |text|
        found = line if text =~ pattern
        line += 1
      end
      found
    end

    # lxml's XMLParser(remove_blank_text=pretty_print): when the module
    # pretty-prints, blank text nodes go away AT PARSE time and the
    # serializer re-indents the now element-only document canonically
    # (live-verified vs 2.21.6: a 4-space-indented file pretty_print: true
    # rewrites to 2-space, while a leaf's own blank text - `<a>   </a>` -
    # survives). libxml2 drops a whitespace-only text node that has
    # siblings; an only child stays.
    private def strip_blank_text_nodes(node : KXML::Node) : Nil
      return unless node.is_a?(KXML::Element) || node.is_a?(KXML::Document)
      kids = node.children
      kids.each { |child| strip_blank_text_nodes(child) }
      kids.each do |child|
        next unless child.is_a?(KXML::Text)
        next unless kids.size > 1
        next unless child.content.each_char.all?(&.whitespace?)
        child.unlink
      end
    end

    # strip_cdata_tags (default false): lxml's XMLParser(strip_cdata=...)
    # turns CDATA sections into plain text nodes.
    private def strip_cdata_nodes(node : KXML::Node) : Nil
      return unless node.is_a?(KXML::Element) || node.is_a?(KXML::Document)
      kids = node.children
      kids.each { |child| strip_cdata_nodes(child) }
      kids.each do |child|
        next unless child.is_a?(KXML::CData)
        replacement = KXML::Text.new(child.content)
        child.add_prev_sibling(replacement)
        child.unlink
      end
    end

    private def namespaces_from(raw : Hash(String, JSON::Any)) : Hash(String, String)
      ns = {} of String => String
      if nsv = raw["namespaces"]?
        if h = nsv.as_h?
          copy_namespaces(ns, h)
        elsif s = nsv.as_s?
          # A literal mapping arg (and a whole-span `{{ dict_var }}`
          # container arg) rides the wire under NON_STRING_PARAM_PREFIX, so
          # reading the raw config instead of @params otherwise sees the
          # marker text, JSON.parse fails, and the xpath prefix silently
          # resolves to no namespace. A templated dict that missed the
          # marker still arrives as double-quoted JSON text; unwrap that
          # string once. NEVER a Python-repr repair pass - a value that
          # merely LOOKS like a container is a plain STRING in ansible-core
          # (live-verified vs ansible-playbook 2.19.11, see apt.cr's
          # parse_package_names).
          mapping = if native = Krikri.non_string_scalar(s)
                      native.as_h?
                    else
                      namespace_json_mapping(s)
                    end
          copy_namespaces(ns, mapping) if mapping
        end
      end
      ns
    end

    private def copy_namespaces(ns : Hash(String, String), mapping : Hash(String, JSON::Any)) : Nil
      mapping.each do |k, v|
        ns[k] = v.as_s? || v.to_s
      end
    end

    private def namespace_json_mapping(value : String) : Hash(String, JSON::Any)?
      parsed = JSON.parse(value)
      if h = parsed.as_h?
        return h
      end
      if inner = parsed.as_s?
        return JSON.parse(inner).as_h?
      end
      nil
    rescue
      nil
    end

    # Real's validate_xpath compiles with etree.XPath(xpath) before the XML
    # source is even opened; lxml reports a syntax error as
    # "Invalid expression" (the issue's /web-app/[ shape).
    private def validate_xpath(xp : String) : Nil
      KXML::XPath::Parser.parse(xp)
    rescue KXML::XPath::Error
      @failed_result = PluginResult.new(changed: false, failed: true,
        msg: "Syntax error in xpath expression: #{xp} (Invalid expression)")
    end

    private def match_nodes(ctx : KXML::Document | KXML::Element, xp : String?) : Array(KXML::Node | KXML::Attribute)
      return [] of (KXML::Node | KXML::Attribute) unless xp
      result = evaluate_xpath(ctx, xp)
      result.is_a?(KXML::XPath::NodeSet) ? result : [] of (KXML::Node | KXML::Attribute)
    end

    # lxml's tree.xpath(namespaces=...) raises TypeError before any
    # evaluation when the mapping carries an empty-prefix ("": uri) key:
    # "empty namespace prefix is not supported in XPath" (live-verified vs
    # 2.21.6) - EVERY call site, regardless of the expression. Only
    # set_target_inner and delete_xpath_target wrap it; the count/
    # print_match/content/ensure_xpath_exists paths let it escape to the
    # module-crash wrapper ("Task failed: Module failed: <text>").
    EMPTY_NS_PREFIX_ERROR = "empty namespace prefix is not supported in XPath"

    # The engine's evaluator silently resolves a prefix missing from ns_map to
    # an empty namespace, while lxml's tree.xpath(namespaces=...) raises
    # "Undefined namespace prefix" during evaluation. Check the parsed
    # expression first so the failure surfaces with lxml's wording.
    private def evaluate_xpath(ctx : KXML::Document | KXML::Element, xp : String) : KXML::XPath::Value
      raise XPathEvalError.new(EMPTY_NS_PREFIX_ERROR) if @namespaces.has_key?("")
      expr = KXML::XPath::Parser.parse(xp)
      if undefined_namespace_prefix?(expr)
        raise XPathEvalError.new("Undefined namespace prefix")
      end
      KXML::XPath::Evaluator.new(expr, @namespaces).eval(ctx, 1, 1)
    rescue ex : KXML::XPath::Error
      raise XPathEvalError.new(translate_xpath_error(ex.message))
    end

    private def translate_xpath_error(message : String?) : String
      msg = message || ""
      if msg.includes?("unknown function")
        "Unregistered function"
      elsif msg.includes?("undefined variable") || msg.includes?("variables are not supported")
        "Undefined variable"
      else
        msg.sub(/ \(at character \d+\)\z/, "")
      end
    end

    private def undefined_namespace_prefix?(expr : KXML::XPath::Expr) : Bool
      case expr
      when KXML::XPath::OrExpr, KXML::XPath::AndExpr,
           KXML::XPath::EqExpr, KXML::XPath::RelExpr,
           KXML::XPath::AddExpr, KXML::XPath::MulExpr,
           KXML::XPath::UnionExpr
        undefined_namespace_prefix?(expr.left) || undefined_namespace_prefix?(expr.right)
      when KXML::XPath::NegExpr
        undefined_namespace_prefix?(expr.operand)
      when KXML::XPath::PathExpr
        steps_use_undefined_prefix?(expr.steps)
      when KXML::XPath::FilterPathExpr
        undefined_namespace_prefix?(expr.primary) ||
          expr.predicates.any? { |pred| undefined_namespace_prefix?(pred) } ||
          steps_use_undefined_prefix?(expr.steps)
      when KXML::XPath::FunctionCall
        expr.args.any? { |arg| undefined_namespace_prefix?(arg) }
      else
        false
      end
    end

    private def steps_use_undefined_prefix?(steps : Array(KXML::XPath::Step)) : Bool
      steps.any? do |step|
        test = step.test
        (test.is_a?(KXML::XPath::NameTest) && prefix_undefined?(test.prefix)) ||
          step.predicates.any? { |pred| undefined_namespace_prefix?(pred) }
      end
    end

    private def prefix_undefined?(prefix : String?) : Bool
      return false if prefix.nil? || prefix == "*" || prefix == "xml"
      !@namespaces.has_key?(prefix)
    end

    # lxml's is_node: `bool(tree.xpath(...))` gates, then the result is
    # SUBSCRIPTED with `[0]` whatever it is - so a number raises
    # TypeError "'float' object is not subscriptable" (a `count(...)`/arithmetic
    # xpath under a value: set, live-verified vs 2.21.6: it fails "Xpath
    # count(/web-app/servlet) causes a failure: 'float' object is not
    # subscriptable"), a bool raises the same for 'bool', and a non-empty
    # string silently reads its FIRST CHARACTER (not an element -> False).
    private def node_matches?(ctx : KXML::Document | KXML::Element, xp : String?) : Bool
      return false unless xp
      result = evaluate_xpath(ctx, xp)
      return false unless xpath_truthy?(result)
      xpath_first(result).is_a?(KXML::Element)
    end

    # Python's bool() of an xpath result: 0.0, "", False and an empty
    # node-set are falsy.
    private def xpath_truthy?(result : KXML::XPath::Value) : Bool
      if nodes = result.as?(KXML::XPath::NodeSet)
        !nodes.empty?
      elsif text = result.as?(String)
        !text.empty?
      elsif num = result.as?(Float64)
        num != 0
      else
        result.as(Bool)
      end
    end

    # Python's `match[0]` on an xpath result (see #node_matches?): only a
    # node-set and a string are subscriptable, and a string yields its
    # first character (never an element).
    private def xpath_first(result : KXML::XPath::Value) : KXML::Node | KXML::Attribute | String
      if nodes = result.as?(KXML::XPath::NodeSet)
        nodes[0]
      elsif text = result.as?(String)
        text[0..0]
      elsif result.as?(Float64)
        raise XPathEvalError.new("'float' object is not subscriptable")
      else
        raise XPathEvalError.new("'bool' object is not subscriptable")
      end
    end

    # lxml's tree.getpath() (libxml2 xmlGetNodePath, live-verified vs
    # 2.21.6): one step per ancestor as "prefix:local" (the element's own
    # registered prefix, bare name without one), carrying "[N]" - the
    # 1-based position among same-named siblings - whenever more than one
    # sibling shares the name (display-name -> "/web-app/display-name",
    # the two servlets -> "/web-app/servlet[1]"/"[2]", a unique
    # servlet-name -> no predicate).
    private def get_path(node : KXML::Node | KXML::Attribute) : String
      return "" unless node.is_a?(KXML::Element)
      segments = [] of String
      current : KXML::Node? = node
      while (elem = current.as?(KXML::Element))
        name = elem.prefix && !elem.prefix.not_nil!.empty? ? "#{elem.prefix}:#{elem.local_name}" : elem.local_name
        if parent = elem.parent_node.as?(KXML::Element)
          same_name = 0
          index = 1
          parent.children.each do |sib|
            if sib.same?(elem)
              break
            end
            if sib.is_a?(KXML::Element) && sib.as(KXML::Element).local_name == elem.local_name
              index += 1
            end
          end
          parent.children.each do |sib|
            if sib.is_a?(KXML::Element) && sib.as(KXML::Element).local_name == elem.local_name
              same_name += 1
            end
          end
          if same_name > 1
            segments << "#{name}[#{index}]"
          else
            segments << name
          end
        else
          segments << name
        end
        current = elem.parent_node
      end
      "/" + segments.reverse.join("/")
    end

    # Python's json.dumps of a list of strings: `", "` separators and
    # ASCII escapes (real do_print_match's msg renders the paths this
    # way).
    private def json_dumps_str_list(items : Array(String)) : String
      "[" + items.map { |item| python_json_string(item) }.join(", ") + "]"
    end

    private def python_json_string(text : String) : String
      String.build do |io|
        io << '"'
        text.each_char do |char|
          case char
          when '"'  then io << "\\\""
          when '\\' then io << "\\\\"
          when '\n' then io << "\\n"
          when '\r' then io << "\\r"
          when '\t' then io << "\\t"
          when '\b' then io << "\\b"
          when '\f' then io << "\\f"
          else
            if char.ord < 0x20 || char.ord > 0x7E
              if char.ord > 0xFFFF
                # Python's surrogate pairs for astral characters
                adjusted = char.ord - 0x10000
                io << "\\u" << (0xD800 + (adjusted >> 10)).to_s(16).rjust(4, '0')
                io << "\\u" << (0xDC00 + (adjusted & 0x3FF)).to_s(16).rjust(4, '0')
              else
                io << "\\u" << char.ord.to_s(16).rjust(4, '0')
              end
            else
              io << char
            end
          end
        end
        io << '"'
      end
    end

    private def find_attribute_owner(doc : KXML::Document, attr : KXML::Attribute) : KXML::Element?
      stack = [doc.as(KXML::Node)]
      until stack.empty?
        n = stack.pop
        if n.is_a?(KXML::Element)
          return n if n.attributes.any? { |a| a.same?(attr) }
        end
        stack.concat(n.children) if n.is_a?(KXML::Element) || n.is_a?(KXML::Document)
      end
      nil
    end

    private def delete_xpath_target(doc : KXML::Document, xp : String?) : Bool
      changed = false
      match_nodes(doc, xp).each do |result|
        changed = true
        if result.is_a?(KXML::Attribute)
          owner = find_attribute_owner(doc, result)
          if owner
            if href = result.namespace_uri
              owner.delete_attribute("{#{href}}#{result.local_name}")
            else
              owner.delete_attribute(result.name)
            end
          end
        else
          elem = result.as(KXML::Node)
          tail = sibling_after(elem)
          elem.unlink
          # lxml's ElementTree.remove() also deletes the removed
          # element's tail text (live-verified: deleting <count> between
          # two whitespace text nodes leaves a single separator).
          tail.unlink if tail.is_a?(KXML::Text)
        end
      end
      changed
    rescue ex : XPathEvalError
      @failed_result = PluginResult.new(changed: false, failed: true,
        msg: "Couldn't delete xpath target: #{xp} (#{ex.message})")
      false
    end

    private def sibling_after(node : KXML::Node) : KXML::Node?
      parent = node.parent_node
      return nil unless parent.is_a?(KXML::Element)
      index = parent.children.index { |child| child.same?(node) } || return nil
      parent.children[index + 1]?
    end

    # real add_target_children: `if is_node(...)` gates EVERYTHING - the
    # children materialize (and their errors fire) only when the xpath
    # matches at least one element node, so an invalid child under a
    # non-matching xpath is a silent no-op (live-verified vs 2.21.6). A
    # matching run always finishes changed=True.
    private def add_target_children(doc : KXML::Document, xp : String?, children : Array(JSON::Any),
                                    input_type : String, insertbefore : Bool, insertafter : Bool) : Bool
      return false unless xp
      return false unless node_matches?(doc, xp)
      new_kids = children_to_nodes(doc, children, input_type)
      return false if @failed_result
      kids = new_kids.not_nil!
      if insertbefore || insertafter
        insert_target_children(doc, xp, kids, insertbefore)
      else
        # real `node.extend(new_kids)` over every match with the SAME kid
        # objects: lxml MOVES an already-parented element on append, so
        # the children end up under the LAST match (live-verified vs
        # 2.21.6: two matching parents leave the first empty).
        match_nodes(doc, xp).each do |node|
          next unless node.is_a?(KXML::Element)
          kids.each { |kid| node.append_child(kid) }
        end
      end
      true
    end

    # real insert_target_children: every child lands in the FIRST match's
    # parent at the element index of the first (insertbefore) or last
    # (insertafter) match - past-the-target for insertafter - incremented
    # per child, so the list keeps its order. lxml's insert() counts
    # ELEMENT children only and lands between the neighbours' tail texts
    # (live-verified vs 2.21.6: inserting after a tailed last child puts
    # the new node after its tail).
    private def insert_target_children(doc : KXML::Document, xp : String?, new_kids : Array(KXML::Node),
                                       insertbefore : Bool) : Nil
      matches = match_nodes(doc, xp).compact_map(&.as?(KXML::Element))
      return if matches.empty?
      loc = insertbefore ? matches.first : matches.last
      loc_parent = loc.parent_node
      return unless loc_parent.is_a?(KXML::Element)
      parent = matches.first.parent_node
      return unless parent.is_a?(KXML::Element)
      index_in_parent = element_index(loc_parent, loc)
      index_in_parent += 1 unless insertbefore
      new_kids.each do |kid|
        insert_at_element_index(parent, index_in_parent, kid)
        index_in_parent += 1
      end
    end

    # lxml's _Element.index(): the position among ELEMENT children.
    private def element_index(parent : KXML::Element, child : KXML::Element) : Int32
      idx = 0
      parent.children.each do |node|
        return idx if node.same?(child)
        idx += 1 if node.is_a?(KXML::Element)
      end
      idx
    end

    # lxml's _Element.insert(i, kid): before the i-th element child -
    # after whatever text precedes it - or appended past the last one.
    private def insert_at_element_index(parent : KXML::Element, index : Int32, kid : KXML::Node) : Nil
      count = 0
      parent.children.each do |node|
        if node.is_a?(KXML::Element)
          if count == index
            node.add_prev_sibling(kid)
            return
          end
          count += 1
        end
      end
      parent.append_child(kid)
    end

    # real set_target_children_inner compares `etree.tostring(element)` -
    # which INCLUDES the element's tail text, with_tail defaulting true -
    # against the fresh children's serialization, so a tailed (pretty
    # printed) child always differs and the replacement runs. The
    # replacement is lxml's `match.remove(element)` (deletes each child's
    # tail text WITH it) then `match.extend(children)` with the SAME kid
    # objects per match, so a later match's replace MOVES them out of the
    # earlier one (live-verified vs 2.21.6: two matching parents leave
    # the first empty and the kids under the last).
    private def set_target_children(doc : KXML::Document, xp : String?, children : Array(JSON::Any), input_type : String) : Bool
      return false unless xp
      matches = match_nodes(doc, xp)
      new_kids = children_to_nodes(doc, children, input_type)
      return false if @failed_result
      kids = new_kids.not_nil!
      children_as_xml = kids.map(&.to_xml)
      changed = false
      matches.each do |match|
        next unless match.is_a?(KXML::Element)
        existing = match.elements
        if existing.size == kids.size
          same = existing.each_with_index.all? do |elem, index|
            tail = tail_text(elem)
            elem.to_xml == children_as_xml[index] && (tail.nil? || tail.empty?)
          end
          next if same
        end
        existing.each { |child| remove_with_tail(child) }
        kids.each { |kid| match.append_child(kid) }
        changed = true
      end
      changed
    end

    # The text node playing the role of lxml's element.tail - the Text
    # sibling immediately after the element (libxml2 model: the tail
    # belongs to the element and dies/moves with it).
    private def tail_text(node : KXML::Node) : String?
      tail = sibling_after(node)
      tail.is_a?(KXML::Text) ? tail.content : nil
    end

    # lxml's parent.remove(element): unlinks the element AND its tail.
    private def remove_with_tail(elem : KXML::Node) : Nil
      tail = sibling_after(elem)
      elem.unlink
      tail.unlink if tail.is_a?(KXML::Text)
    end

    # AnsibleModule's check_type_list coercion of one children param
    # (validation.py, live-verified vs 2.21.6): a list keeps its members
    # and THEIR YAML types, a string comma-splits (Python's str.split -
    # empties kept: "" is one empty member), an int/float/bool becomes
    # its one-element str() list ("5", "5.5", "True"), and only a dict is
    # refused (the argspec layer reports that before dispatch). An
    # explicit null is never coerced - real's `if set_children is not
    # None`/`if add_children:` gates see None - so the callers gate on
    # #param_given? first. The wire forms: a literal list rides the
    # whole-value marker (playbook_parser's xml branch), a whole-span
    # templated container arrives as a native JSON array, and a
    # literal/templated empty container as "[]" text.
    private def children_param(raw : Hash(String, JSON::Any), key : String) : Array(JSON::Any)?
      node = raw[key]?
      return nil unless node
      if arr = node.as_a?
        return arr
      end
      if node.raw.is_a?(Int64 | Float64 | Bool)
        return [JSON::Any.new(Krikri.non_string_param_text(node))]
      end
      text = node.as_s? || return nil
      if native = Krikri.non_string_scalar(text)
        case native.raw
        when Array
          return native.as_a
        when Bool, Int64, Float64
          return [JSON::Any.new(Krikri.non_string_param_text(native))]
        else
          # a marked dict (argspec-rejected) or marked nil (explicit
          # null): no list to build
          return nil
        end
      end
      if text.starts_with?('[')
        if parsed = (JSON.parse(text) rescue nil)
          return parsed.as_a if parsed.as_a?
        end
      end
      text.split(',', remove_empty: false).map { |part| JSON::Any.new(part) }
    end

    private def set_target_inner(doc : KXML::Document, xp : String?, attribute : String?, value : String, create_if_missing : Bool = true) : Bool
      return false unless xp
      # Real set_target_inner auto-creates a missing target through
      # check_or_make_target and fails only when the target still doesn't
      # exist afterwards. With create_if_missing=false (community.general
      # >= 13.0.0) a no-match returns BEFORE that creation attempt and
      # before the "does not reference a node" failure - set_target then
      # finishes the module with changed=false, a plain success. Both
      # lookups sit inside real's try/except, which turns an XPath
      # evaluation error into the module's "causes a failure" message.
      begin
        if !node_matches?(doc, xp)
          return false unless create_if_missing
          check_or_make_target(doc, xp)
          return false if @failed_result
        end
      rescue ex : XPathEvalError
        fail_xpath_tree(doc, xp, ex.message || "")
        return false
      end
      unless node_matches?(doc, xp)
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Xpath #{xp} does not reference a node! tree is #{tree_bytes_repr(doc)}")
        return false
      end

      changed = false
      attr_clark = attribute ? (attribute.includes?(":") ? to_clark(attribute) : attribute) : nil
      match_nodes(doc, xp).each do |node|
        next unless node.is_a?(KXML::Element)
        if attr_clark.nil?
          if node.text_content != value
            node.text = value
            changed = true
          end
        else
          if attr_value(node, attr_clark) != value
            set_attr(node, attr_clark, value)
            changed = true
          end
        end
      end
      changed
    end

    private def fail_xpath_tree(doc : KXML::Document, xp : String, reason : String) : Nil
      missing_namespace = ""
      if root = doc.root
        if !xp.includes?(":") && root_declares_namespace?(root)
          missing_namespace = "XML document has namespace(s) defined, but no namespace prefix(es) used in xpath!\n"
        end
      end
      @failed_result = PluginResult.new(changed: false, failed: true,
        msg: "#{missing_namespace}Xpath #{xp} causes a failure: #{reason}\n  -- tree is #{tree_bytes_repr(doc)}")
    end

    private def root_declares_namespace?(root : KXML::Element) : Bool
      root.attributes.any? do |attr|
        attr.prefix == "xmlns" || (attr.prefix.nil? && attr.local_name == "xmlns")
      end
    end

    # Python interpolates etree.tostring()'s bytes with bytes.__repr__:
    # literal \n escapes and the b'...' wrapper are part of the message.
    private def tree_bytes_repr(ctx : KXML::Document | KXML::Element) : String
      text = libxml2_to_string(ctx, pretty: true)
      bytes_repr(text)
    end

    # bytes.__repr__ of the serialized tree - the b'...' wrapper and the
    # \n/\r/\t/\xNN escapes are part of the message text.
    private def bytes_repr(text : String) : String
      quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
      String.build do |io|
        io << 'b' << quote
        text.each_byte do |byte|
          char = byte.unsafe_chr
          case char
          when quote then io << '\\' << char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          else
            if byte < 0x20 || byte >= 0x7f
              io << "\\x" << byte.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
        io << quote
      end
    end

    # ------------------------------------------------------------------
    # libxml2 serialization (xmlNodeDumpOutput - the engine behind
    # etree.tostring/tree.write), reproduced here because the shard's
    # pretty printer reformats element-only subtrees that libxml2 leaves
    # VERBATIM: once a child list mixes text with nodes, libxml2 dumps
    # that whole subtree with no indentation anywhere below (contagious,
    # live-verified vs 2.21.6: the "tree is" dump of a fresh
    # <a><b><c>deep</c></b></a> under a whitespace-indented document is
    # unindented in real ansible and was re-indented through the shard).
    # `pretty` also appends the trailing newline
    # etree.tostring(pretty_print=True)/tree.write carry (real's pretty
    # writes END in a newline - live-verified), and the escaping tables
    # follow libxml2 exactly: text escapes &, <, > and CR; attributes
    # additionally ", TAB and LF.
    private def libxml2_to_string(node : KXML::Node, pretty : Bool) : String
      String.build do |io|
        if doc = node.as?(KXML::Document)
          dump_xml_document(io, doc, pretty)
        else
          dump_xml_node(io, node, pretty, 0)
          # a standalone element's tail text rides along (lxml's
          # with_tail defaults true)
          if elem = node.as?(KXML::Element)
            if tail = tail_text(elem)
              escape_xml_text(io, tail)
            end
          end
        end
        io << '\n' if pretty
      end
    end

    # libxml2 drops whitespace between prolog/epilog items; a formatted
    # document puts each item (comments/PIs/doctype/root) on its own line.
    private def dump_xml_document(io : IO, doc : KXML::Document, pretty : Bool) : Nil
      items = doc.children.reject(KXML::Text)
      items.each_with_index do |child, index|
        io << '\n' if pretty && index > 0
        dump_xml_node(io, child, pretty, 0)
      end
    end

    private def dump_xml_node(io : IO, node : KXML::Node, format : Bool, depth : Int32) : Nil
      case node
      when KXML::Element
        kids = node.children
        # libxml2 FORMAT: one child per line only while every child is an
        # element/comment/PI and no ancestor's list went inline - any
        # text/CDATA child keeps this subtree AND everything under it
        # inline.
        format_here = format && kids.all? do |child|
          !child.is_a?(KXML::Text) && !child.is_a?(KXML::CData)
        end
        io << '<' << node.name
        node.attributes.each do |attr|
          io << ' ' << attr.name << "=\""
          escape_xml_attribute(io, attr.value)
          io << '"'
        end
        if kids.empty?
          io << "/>"
          return
        end
        io << '>'
        if format_here
          kids.each do |child|
            io << '\n' << ("  " * (depth + 1))
            dump_xml_node(io, child, true, depth + 1)
          end
          io << '\n' << ("  " * depth)
        else
          kids.each { |child| dump_xml_node(io, child, false, depth + 1) }
        end
        io << "</" << node.name << '>'
      when KXML::Text
        escape_xml_text(io, node.content)
      else
        node.to_xml(io)
      end
    end

    private def escape_xml_text(io : IO, text : String) : Nil
      text.each_char do |char|
        case char
        when '&'  then io << "&amp;"
        when '<'  then io << "&lt;"
        when '>'  then io << "&gt;"
        when '\r' then io << "&#13;"
        else           io << char
        end
      end
    end

    private def escape_xml_attribute(io : IO, text : String) : Nil
      text.each_char do |char|
        case char
        when '&'  then io << "&amp;"
        when '<'  then io << "&lt;"
        when '>'  then io << "&gt;"
        when '"'  then io << "&quot;"
        when '\t' then io << "&#9;"
        when '\n' then io << "&#10;"
        when '\r' then io << "&#13;"
        else           io << char
        end
      end
    end

    private def check_or_make_target(ctx : KXML::Document | KXML::Element, xp : String) : Bool
      inner_xpath, changes = split_xpath_last(xp)
      if inner_xpath == xp || changes.empty?
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Can't process Xpath #{xp} in order to spawn nodes! tree is #{tree_bytes_repr(ctx)}")
        return false
      end

      changed = false

      if !node_matches?(ctx, inner_xpath)
        changed = check_or_make_target(ctx, inner_xpath)
        if @failed_result
          return false
        end
      end

      if node_matches?(ctx, inner_xpath)
        changes.each do |change|
          eoa = change[:eoa]
          eoa_value = change[:value]
          if !eoa.empty? && !eoa.starts_with?('@') && !eoa.starts_with?('/')
            name = eoa.includes?(":") ? to_clark(eoa) : eoa
            changed_here = create_and_attach(ctx, inner_xpath, name, eoa_value)
            changed ||= changed_here
          elsif eoa.starts_with?('/')
            # real's RE_SPLITSUBLAST branch (`/child[pred]`): spawn the
            # child under every match, then materialize each predicate on
            # it through a recursive check_or_make_target(nk, "./<pred>")
            # (live-verified vs 2.21.6: `/web-app/servlet[@name='zzz']`
            # with value: creates <servlet name="zzz">1</servlet>).
            changed_here = spawn_predicate_children(ctx, inner_xpath, eoa[1..], eoa_value)
            return false if @failed_result
            changed ||= changed_here
          elsif eoa.empty?
            next if eoa_value.nil?
            match_nodes(ctx, inner_xpath).each do |node|
              next unless node.is_a?(KXML::Element)
              if node.text_content != eoa_value
                node.text = eoa_value
                changed = true
              end
            end
          elsif eoa.starts_with?('@')
            attr = eoa[1..]
            attr_clark = attr.includes?(":") ? to_clark(attr) : attr
            match_nodes(ctx, inner_xpath).each do |element|
              next unless element.is_a?(KXML::Element)
              current = attr_value(element, attr_clark)
              if current.nil? || current != eoa_value
                set_attr(element, attr_clark, eoa_value || "")
                changed = true
              end
            end
          end
        end
      end

      changed
    end

    # The `/child[pred]` spawn (real's check_or_make_target RE_SPLITSUBLAST
    # branch): the children are built ONCE and appended to every match
    # (shared nodes move between matches), then each predicate - split on
    # a naive " and " - is applied to the spawned node by recursing with
    # "./<pred>", which the simple @attr='v'/text()='v'/name branches
    # above service.
    private def spawn_predicate_children(ctx : KXML::Document | KXML::Element, inner_xpath : String,
                                         element : String, eoa_value : String?) : Bool
      name = element.includes?(":") ? to_clark(element) : element
      new_kids = children_to_nodes(@doc.not_nil!, [JSON::Any.new(name)], "yaml")
      return false if @failed_result
      kids = new_kids.not_nil!
      changed = false
      match_nodes(ctx, inner_xpath).each do |node|
        next unless node.is_a?(KXML::Element)
        kids.each { |kid| node.append_child(kid) }
        kids.each do |spawned|
          (eoa_value || "").split(" and ", remove_empty: false).each do |subexpr|
            check_or_make_target(spawned.as(KXML::Element), "./#{subexpr.strip}")
            return false if @failed_result
          end
        end
        changed = true
      end
      changed
    end

    private def create_and_attach(ctx : KXML::Document | KXML::Element, inner_xpath : String, name : String, text : String?) : Bool
      changed = false
      match_nodes(ctx, inner_xpath).each do |node|
        next unless node.is_a?(KXML::Element)
        node.append_child(new_element(name, text, node))
        changed = true
      end
      changed
    end

    private def new_element(name : String, text : String?, parent : KXML::Element) : KXML::Element
      doc = @doc.not_nil!
      elem = default_namespace_element(name, parent) || doc.create_element(name, parent, clark_prefix_hint)
      doc.allocate_order(elem)
      # real's spawn path sets the text only when truthy (`if eoa_value:
      # nk.text = eoa_value`), so an empty value leaves the element EMPTY
      # rather than carrying an empty text node.
      if text && !text.empty?
        t = doc.create_text(text)
        doc.allocate_order(t)
        elem.append_child(t)
      end
      elem
    end

    # lxml reuses a default xmlns binding for a Clark-notated child, writing
    # an unprefixed element (and leaving the matchable namespace URI intact);
    # KXML's create_element turns the empty default prefix into ":local".
    private def default_namespace_element(name : String, parent : KXML::Element) : KXML::Element?
      href, local = KXML::Element.parse_clark(name)
      return nil unless href
      return nil unless parent.find_ns_prefix(href) == ""
      KXML::Element.new(local, nil, local, href, [] of KXML::Attribute)
    end

    @clark_ns_counter = 0

    private def clark_prefix_hint : String
      @clark_ns_counter += 1
      "ns#{@clark_ns_counter}"
    end

    # real child_to_element/children_to_nodes (community.general.xml,
    # live-verified vs 2.21.6): a str member becomes etree.Element(name),
    # a one-key dict builds a nested element, anything else fails
    # "Invalid child type: <class 'X'>. Children must be either strings or
    # hashes.". The lxml calls raise UNCAUGHT (the module-crash shape):
    # an invalid tag name ValueError "Invalid tag name 'x'"/"Empty tag
    # name", an empty or invalid attribute name ValueError "Invalid
    # attribute name 'x'"/"Empty tag name", a non-string key/attr value/
    # `+value` TypeError "Argument must be bytes or unicode, got 'X'",
    # and `list(child.items())[0]` on an empty mapping IndexError
    # "list index out of range".
    private def children_to_nodes(doc : KXML::Document, children : Array(JSON::Any), input_type : String) : Array(KXML::Node)?
      out = [] of KXML::Node
      children.each do |child|
        node = child_to_element(doc, child, input_type)
        return nil if @failed_result
        out << node.not_nil!
      end
      out
    end

    private def child_to_element(doc : KXML::Document, child : JSON::Any, input_type : String) : KXML::Node?
      if input_type == "xml"
        return xml_child_element(doc, child)
      end
      if name = child.as_s?
        return lxml_element(name)
      end
      if h = child.as_h?
        return hash_child_element(doc, h)
      end
      @failed_result = PluginResult.new(changed: false, failed: true,
        msg: "Invalid child type: <class '#{python_type_name(child)}'>. Children must be either strings or hashes.")
      nil
    end

    # input_type: xml - real runs to_bytes(child) (non-strings coerce via
    # Python's repr/str - `{'k': 'v'}`, `[1, 'a']`, `5`, `None`) and
    # parses the text as an XML fragment, failing "Error while parsing
    # child element: <lxml error>" on a syntax error (live-verified vs
    # 2.21.6).
    private def xml_child_element(doc : KXML::Document, child : JSON::Any) : KXML::Node?
      text = child.as_s? || python_repr_value(child)
      begin
        fragment = KXML.parse(text)
        root = fragment.root
        return root if root
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Error while parsing child element: ")
        nil
      rescue ex : KXML::Error
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Error while parsing child element: #{libxml2_parse_error(ex, text, "<string>")}")
        nil
      end
    end

    private def hash_child_element(doc : KXML::Document, h : Hash(String, JSON::Any)) : KXML::Node?
      if h.size > 1
        @failed_result = PluginResult.new(changed: false, failed: true,
          msg: "Can only create children from hashes with one key")
        return nil
      end
      if h.empty?
        crash_result("list index out of range")
        return nil
      end
      key, value = h.first
      if sub = value.as_h?
        attrs = sub.dup
        children_json = attrs.delete("_")
        child_value = attrs.delete("+value")
        elem = lxml_element_with_attrs(key, attrs)
        return nil unless elem
        if children_json && !children_json.raw.nil?
          unless (sub_kids_arr = children_json.as_a?)
            @failed_result = PluginResult.new(changed: false, failed: true,
              msg: "Invalid children type: <class '#{python_type_name(children_json)}'>, must be list.")
            return nil
          end
          sub_kids = children_to_nodes(doc, sub_kids_arr, "yaml")
          return nil if @failed_result
          sub_kids.not_nil!.each { |kid| elem.append_child(kid) }
        end
        if child_value && !child_value.raw.nil?
          text = child_value.as_s?
          unless text
            crash_result("Argument must be bytes or unicode, got '#{python_type_name(child_value)}'")
            return nil
          end
          elem.text = text
        end
        elem
      else
        elem = lxml_element(key)
        return nil unless elem
        unless value.raw.nil?
          text = value.as_s?
          unless text
            crash_result("Argument must be bytes or unicode, got '#{python_type_name(value)}'")
            return nil
          end
          elem.text = text
        end
        elem
      end
    end

    # etree.Element(name) name validation (libxml2's xmlValidateName minus
    # the colon: lxml rejects ':'-bearing names too), then creation under
    # the document root's namespace context.
    private def lxml_element(name : String) : KXML::Element?
      if name.empty?
        crash_result("Empty tag name")
        return nil
      end
      unless xml_name?(name)
        crash_result("Invalid tag name '#{name}'")
        return nil
      end
      new_element(name, nil, @doc.not_nil!.root.not_nil!)
    end

    # etree.Element(name, attrib): the tag name is validated first
    # (live-verified: `{"5": {"a b": "v"}}` fails "Invalid tag name '5'"),
    # then each attribute's name and value in mapping order.
    private def lxml_element_with_attrs(name : String, attrs : Hash(String, JSON::Any)) : KXML::Element?
      elem = lxml_element(name)
      return nil unless elem
      attrs.each do |attr_name, attr_json|
        if attr_name.empty?
          crash_result("Empty tag name")
          return nil
        end
        unless xml_name?(attr_name)
          crash_result("Invalid attribute name '#{attr_name}'")
          return nil
        end
        text = attr_json.as_s?
        unless text
          crash_result("Argument must be bytes or unicode, got '#{python_type_name(attr_json)}'")
          return nil
        end
        elem.set_attribute(attr_name, text)
      end
      elem
    end

    # The XML 1.0 Name production minus ':': lxml wants a plain name for
    # etree.Element/attribute keys and rejects ':'-bearing ones
    # (live-verified vs 2.21.6: 'a:b' and ':a' are "Invalid tag name",
    # while '_'/'é'/'a·b'/'a\u0300b' pass and '-a'/'·a'/'1a' fail).
    private def xml_name?(name : String) : Bool
      first = true
      name.each_char do |char|
        if first
          return false unless xml_name_start_char?(char)
          first = false
        else
          return false unless xml_name_start_char?(char) || xml_name_char?(char)
        end
      end
      !first
    end

    private def xml_name_start_char?(char : Char) : Bool
      code = char.ord
      code == 0x5F || code.in?(0x41..0x5A) || code.in?(0x61..0x7A) ||
        code.in?(0xC0..0xD6) || code.in?(0xD8..0xF6) || code.in?(0xF8..0x2FF) ||
        code.in?(0x370..0x37D) || code.in?(0x37F..0x1FFF) || code.in?(0x200C..0x200D) ||
        code.in?(0x2070..0x218F) || code.in?(0x2C00..0x2FEF) || code.in?(0x3001..0xD7FF) ||
        code.in?(0xF900..0xFDCF) || code.in?(0xFDF0..0xFFFD) || code.in?(0x10000..0xEFFFF)
    end

    private def xml_name_char?(char : Char) : Bool
      code = char.ord
      code == 0x2D || code == 0x2E || code.in?(0x30..0x39) || code == 0xB7 ||
        code.in?(0x300..0x36F) || code.in?(0x203F..0x2040)
    end

    # Python's class name for the module-error messages
    # ("<class 'int'>", "<class 'NoneType'>", ...).
    private def python_type_name(value : JSON::Any) : String
      case value.raw
      when Nil          then "NoneType"
      when Bool         then "bool"
      when Int64, Int32 then "int"
      when Float64      then "float"
      when String       then "str"
      when Array        then "list"
      else                   "dict"
      end
    end

    # Python repr of a scalar/container, for input_type: xml's to_bytes
    # coercion (simplerepr): containers render like `{'k': 'v'}`/`[1, 'a']`
    # and scalars like their str() text.
    private def python_repr_value(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        "{" + raw.map { |k, v| "#{ResultDisplay.python_repr_string(k)}: #{python_repr_value(v)}" }.join(", ") + "}"
      when Array
        "[" + raw.map { |v| python_repr_value(v) }.join(", ") + "]"
      when String
        ResultDisplay.python_repr_string(raw)
      when Nil
        "None"
      else
        Krikri.non_string_param_text(value)
      end
    end

    # The module-crash shape (AnsibleModule's top-level handler): real's
    # uncaught lxml/interpreter exception becomes
    # "Task failed: Module failed: <str(e)>" (live-verified vs 2.21.6).
    private def crash_result(detail : String) : Nil
      @failed_result = PluginResult.module_crash(detail)
    end

    private def to_clark(prefixed : String) : String
      return prefixed unless prefixed.includes?(":")
      prefix, rawname = prefixed.split(":", 2)
      href = @namespaces[prefix]? || ""
      "{#{href}}#{rawname}"
    end

    private def attr_value(element : KXML::Element, name : String) : String?
      element.attribute_value(name)
    end

    private def set_attr(element : KXML::Element, name : String, value : String) : Nil
      element.set_attribute(name, value)
    end

    # split_xpath_last - the Ansible module's regex cascade for turning an
    # XPath with a simple "last step" into (parent path, change spec),
    # used only by the node auto-creation path.
    IDENT               = "[a-zA-Z-][a-zA-Z0-9_\\-\\.]*"
    NSIDENT             = "(?:#{IDENT}|#{IDENT}:#{IDENT})"
    XPSTR               = "('(?:.*)'|\"(?:.*)\")"
    RE_SIMPLE_LAST      = /^(.*)\/(#{NSIDENT})$/
    RE_SIMPLE_LAST_EQ   = /^(.*)\/(#{NSIDENT})\/text\(\)=#{XPSTR}$/
    RE_SIMPLE_ATTR_LAST = /^(.*)\/(@#{NSIDENT})$/
    RE_SIMPLE_ATTR_EQ   = /^(.*)\/(@#{NSIDENT})=#{XPSTR}$/
    RE_SUB_LAST         = /^(.*)\/(#{NSIDENT})\[(.*)\]$/
    RE_ONLY_EQ          = /^(.*)\/text\(\)=#{XPSTR}$/

    alias XpathChange = {eoa: String, value: String?}
    alias XpathSplit = {String, Array(XpathChange)}

    private def split_xpath_last(xp : String) : XpathSplit
      xp = xp.strip
      if m = xp.match(RE_SIMPLE_LAST)
        return {m[1], [{eoa: m[2], value: nil.as(String?)}]}
      end
      if m = xp.match(RE_SIMPLE_LAST_EQ)
        return {m[1], [{eoa: m[2], value: extract_xpstr(m[3]).as(String?)}]}
      end
      if m = xp.match(RE_SIMPLE_ATTR_LAST)
        return {m[1], [{eoa: m[2], value: nil.as(String?)}]}
      end
      if m = xp.match(RE_SIMPLE_ATTR_EQ)
        return {m[1], [{eoa: m[2], value: extract_xpstr(m[3]).as(String?)}]}
      end
      if m = xp.match(RE_SUB_LAST)
        content = m[3].split(" and ").map(&.strip)
        return {m[1], [{eoa: "/#{m[2]}", value: content.join(" and ").as(String?)}]}
      end
      if m = xp.match(RE_ONLY_EQ)
        return {m[1], [{eoa: "", value: extract_xpstr(m[2]).as(String?)}]}
      end
      {xp, [] of XpathChange}
    end

    private def extract_xpstr(s : String) : String
      s[1..-2]
    end

    # Ansible writes/returns with xml_declaration=True, encoding="UTF-8"
    # via lxml: the normalized single-quote declaration is always followed
    # by a newline (live-verified: both file and xmlstring outputs), and
    # the pretty form carries a trailing newline after the root while the
    # raw form does not (live-verified vs 2.21.6: a pretty_print: true
    # write ENDS in \n where the raw write has no final newline).
    private def serialize(doc : KXML::Document, pretty_print : Bool) : String
      decl = "<?xml version='1.0' encoding='UTF-8'?>"
      "#{decl}\n#{libxml2_to_string(doc, pretty: pretty_print)}"
    end

    private def build_result(changed : Bool, xp : String?, state : String,
                             count_result : Int32?, matches_result : JSON::Any?,
                             msg : String) : PluginResult
      namespaces = Hash(String, JSON::Any).new
      @namespaces.each { |k, v| namespaces[k] = JSON::Any.new(v) }
      actions = {
        "xpath"      => xp.nil? ? JSON::Any.new("") : JSON::Any.new(xp),
        "namespaces" => JSON::Any.new(namespaces),
        "state"      => JSON::Any.new(state),
      }
      result = PluginResult.new(changed: changed, failed: false, msg: msg, key_order: SUCCESS_KEY_ORDER)
      result.extra["actions"] = JSON::Any.new(actions)
      result.extra["count"] = JSON::Any.new(count_result) if count_result
      result.extra["matches"] = matches_result if matches_result
      result
    end

    private def write_backup(path : String) : String
      timestamp = Time.utc.to_s("%Y-%m-%d@%H:%M:%S")
      backup_file = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"
      File.copy(path, backup_file)
      backup_file
    end

    private def write_new_content(path : String, content : String) : Nil
      dir = File.dirname(path)
      Dir.mkdir_p(dir) unless Dir.exists?(dir)
      File.write(path, content)
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::XmlPlugin.new(config)
plugin.run
