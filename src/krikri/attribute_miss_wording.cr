require "json"
require "./python_repr"

module Krikri
  # The one place that answers what ansible's templating calls the object an
  # attribute read failed on, and how Jinja words that failure.
  #
  # Ansible renders through Jinja2's SandboxedEnvironment, whose getattr asks
  # `getattr(obj, attribute)` FIRST and consults `is_safe_attribute` only
  # once that succeeded. A name the object really carries but the sandbox
  # refuses therefore is not a miss at all: jinja's unsafe_undefined raises
  # `access to attribute '<attribute>' of '<type(obj).__name__>' object is
  # unsafe.`. Only a name the type lacks falls through to the getitem
  # fallback and finally to the undefined jinja words
  # "object of type '<type>' has no attribute '<attribute>'" (live-verified
  # vs ansible-core 2.21.6 right across str/int/float/bool/list/dict/
  # NoneType/Markup: `__class__` is unsafe everywhere while `_private`,
  # `__dict__` on a str and `__len__` on an int keep the has-no-attribute
  # wording).
  #
  # The two shapes are ONE decision, so every emitter of the wording routes
  # through #attribute_miss_wording / #attribute_miss_repr_wording here.
  module AttributeMissWording
    # The attributes every Python instance answers, so a denied read of one
    # is the sandbox refusal rather than a miss.
    OBJECT_DUNDERS = %w[
      __class__ __delattr__ __dir__ __doc__ __eq__ __format__ __ge__
      __getattribute__ __gt__ __hash__ __init__ __init_subclass__ __le__
      __lt__ __ne__ __new__ __reduce__ __reduce_ex__ __repr__ __setattr__
      __sizeof__ __str__ __subclasshook__
    ]

    # int's own dunders, which bool inherits (bool is an int subclass).
    INT_DUNDERS = %w[
      __abs__ __add__ __and__ __bool__ __ceil__ __divmod__ __float__
      __floor__ __floordiv__ __index__ __int__ __invert__ __lshift__ __mod__
      __mul__ __neg__ __or__ __pos__ __pow__ __radd__ __rand__ __rdivmod__
      __rfloordiv__ __rlshift__ __rmod__ __rmul__ __ror__ __round__ __rpow__
      __rrshift__ __rshift__ __rsub__ __rtruediv__ __rxor__ __sub__
      __truediv__ __trunc__ __xor__
    ]

    # Per-type dunders on top of OBJECT_DUNDERS. A name in neither list is a
    # miss, which is what keeps the fallback branch (`__dict__` on a str)
    # on the has-no-attribute wording.
    TYPE_DUNDERS = {
      "str" => %w[
        __add__ __contains__ __getitem__ __getnewargs__ __iter__ __len__
        __mod__ __mul__ __rmod__ __rmul__
      ],
      "int"   => INT_DUNDERS,
      "bool"  => INT_DUNDERS,
      "float" => %w[
        __abs__ __add__ __bool__ __divmod__ __float__ __floordiv__ __ge__
        __getformat__ __getnewargs__ __gt__ __hash__ __int__ __le__ __lt__
        __mod__ __mul__ __ne__ __neg__ __pos__ __pow__ __radd__ __rdivmod__
        __rfloordiv__ __rmod__ __rmul__ __round__ __rpow__ __rsub__
        __rtruediv__ __setformat__ __sub__ __truediv__ __trunc__
      ],
      "list" => %w[
        __add__ __class_getitem__ __contains__ __delitem__ __getitem__
        __iadd__ __imul__ __iter__ __len__ __mul__ __reversed__ __rmul__
        __setitem__
      ],
      "dict" => %w[
        __class_getitem__ __contains__ __delitem__ __getitem__ __ior__
        __iter__ __len__ __or__ __reversed__ __ror__ __setitem__
      ],
      "tuple" => %w[
        __add__ __class_getitem__ __contains__ __getitem__ __iter__ __len__
        __mul__ __rmul__
      ],
      # jinja's Markup is a str subclass that adds its own escaping hook.
      "Markup" => %w[
        __add__ __contains__ __getitem__ __getnewargs__ __html__ __iter__
        __len__ __mod__ __mul__ __rmod__ __rmul__
      ],
    }

    # `type(obj).__name__` for the values ansible's templating hands jinja.
    # A variable's value is YAML-sourced, so it arrives as one of ansible's
    # datatag wrappers (scalars) or lazy containers - the names the unsafe
    # message prints. bool and None are never wrapped (live-verified vs
    # 2.21.6: a `true` variable reports plain 'bool', a null one
    # 'NoneType').
    TAGGED_TYPE_NAMES = {
      "str"   => "_AnsibleTaggedStr",
      "int"   => "_AnsibleTaggedInt",
      "float" => "_AnsibleTaggedFloat",
      "list"  => "_AnsibleLazyTemplateList",
      "dict"  => "_AnsibleLazyTemplateDict",
    }

    # The module path ansible's repr of those classes carries, for the
    # wordings that print `<class '...'>` or the dotted path.
    TAGGED_TYPE_MODULES = {
      "_AnsibleTaggedStr"        => "ansible.module_utils._internal._datatag",
      "_AnsibleTaggedInt"        => "ansible.module_utils._internal._datatag",
      "_AnsibleTaggedFloat"      => "ansible.module_utils._internal._datatag",
      "_AnsibleLazyTemplateList" => "ansible._internal._templating._lazy_containers",
      "_AnsibleLazyTemplateDict" => "ansible._internal._templating._lazy_containers",
    }

    def self.short_type_name(plain_type : String) : String
      TAGGED_TYPE_NAMES[plain_type]? || plain_type
    end

    def self.qualified_type_name(plain_type : String) : String
      short = short_type_name(plain_type)
      if mod = TAGGED_TYPE_MODULES[short]?
        "#{mod}.#{short}"
      else
        short
      end
    end

    # True when *attribute* is a name *plain_type*'s instances really carry,
    # i.e. the read the sandbox refuses instead of reporting a miss.
    def self.denied_attribute?(plain_type : String, attribute : String) : Bool
      return false unless attribute.starts_with?('_')
      return true if OBJECT_DUNDERS.includes?(attribute)
      TYPE_DUNDERS[plain_type]?.try(&.includes?(attribute)) || false
    end

    # jinja's unsafe_undefined wording, or nil when the read is a plain miss.
    def self.unsafe_wording(plain_type : String, attribute : String) : String?
      return nil unless denied_attribute?(plain_type, attribute)
      "access to attribute '#{attribute}' of '#{short_type_name(plain_type)}' object is unsafe."
    end

    # The wording for a `obj.<attribute>` read ansible fails. *plain_type* is
    # the Python type name jinja's own hint carries; the sandbox refusal it
    # may stand for names the runtime class instead. The attribute is a
    # Python repr (issue #3530): ansible keeps the backslash of an
    # escaped-quote key in the value it subscripts with (`a\"]b`), and
    # its repr doubles that backslash, so the miss words `'a\\"]b'`.
    # Bare interpolation dropped it.
    def self.attribute_miss_wording(plain_type : String, attribute : String) : String
      unsafe_wording(plain_type, attribute) || miss_wording(plain_type, attribute)
    end

    # A plain identifier name words bare inside single quotes - the
    # shape every other caller (and the engine's own hint) already
    # produces. Anything else (an escaped-quote key, issue #3530) is a
    # Python repr, whose doubled backslash is ansible's wording.
    private def self.miss_wording(plain_type : String, attribute : String) : String
      shown = attribute.matches?(/\A[A-Za-z_][A-Za-z0-9_.]*\z/) ? "'#{attribute}'" : PythonRepr.string(attribute)
      "object of type '#{plain_type}' has no attribute #{shown}"
    end

    # The same failure with the attribute rendered as a Python repr (a
    # non-string subscript key or an integer index). Those never reach
    # getattr, so the sandbox refusal does not apply.
    def self.attribute_miss_repr_wording(plain_type : String, shown : String) : String
      "object of type '#{plain_type}' has no attribute #{shown}"
    end

    # The wording for an integer-INDEX attribute miss at index 0 - the one
    # falsy integer, so ansible's Marker (whose "has no attribute" hint is
    # only built for a truthy name) lets it fall through to jinja's own
    # element message, which prints the owner's RUNTIME class: ansible's
    # lazy containers for a dict/list owner, the lazy access tuple for a
    # tuple, "None" for a null, and the plain builtins name for the
    # untagged scalars (all live-verified vs ansible-core 2.21.6 on
    # `map(attribute='0')` over literals of each owner type, issue #3824).
    # A TRUTHY index keeps the attribute_miss_repr_wording shape above.
    def self.integer_index_miss_element_wording(plain_type : String) : String
      case plain_type
      when "dict"     then "#{qualified_type_name("dict")} object has no element 0"
      when "list"     then "#{qualified_type_name("list")} object has no element 0"
      when "tuple"    then "ansible._internal._templating._lazy_containers._AnsibleLazyAccessTuple object has no element 0"
      when "NoneType" then "None has no element 0"
      else                 "#{plain_type} object has no element 0"
      end
    end

    # The runtime class label Jinja's own fallback wording prints for an
    # object whose missing non-string key is falsy: ansible wraps variable
    # scalars and containers in their datatag/lazy classes, while a value
    # written in the template stays the plain Python class (bool and None
    # have no wrapper). Kept here next to the class tables so every caller
    # that words a structured miss agrees.
    def self.runtime_type_label(plain_type : String, tagged : Bool = true) : String
      case plain_type
      when "NoneType", "None" then "None"
      when "bool"             then "bool"
      when "str", "int", "float", "list", "dict"
        tagged ? qualified_type_name(plain_type) : plain_type
      when "tuple"
        tagged ? "_AnsibleLazyAccessTuple" : "tuple"
      else
        plain_type
      end
    end

    # Whether a missing item key's text is a Python-falsy literal (Jinja's
    # own fallback wording is chosen only for falsy names; a truthy key gets
    # ansible's attribute message with the key's repr).
    def self.key_falsy?(key : String) : Bool
      text = String.build do |io|
        key.each_char { |char| io << char unless char.whitespace? }
      end
      return true if text.empty?
      return true if {"0", "0.0", "-0", "-0.0", "False", "None", "()", "[]", "{}", "''", "\"\"", "0j"}.includes?(text)
      if number = text.to_f?
        return number == 0.0
      end
      false
    end

    # Wording for a miss carried by the engine's structured Undefined /
    # TemplateError fields (object_type + attribute for a string key or
    # attribute, or object_type + key for any other subscript). Nil when the
    # error has no structured miss context.
    def self.structured_miss_wording(object_type : String?, attribute : String?, key : String?, tagged : Bool = true) : String?
      return nil unless object_type
      if attribute
        if attribute.empty?
          label = runtime_type_label(object_type, tagged)
          return "'#{label} object' has no attribute ''"
        end
        return attribute_miss_wording(object_type, attribute)
      end
      if key
        if key_falsy?(key)
          label = runtime_type_label(object_type, tagged)
          return label == "None" ? "None has no element #{key}" : "#{label} object has no element #{key}"
        end
        return attribute_miss_repr_wording(object_type, key)
      end
      nil
    end
  end
end
