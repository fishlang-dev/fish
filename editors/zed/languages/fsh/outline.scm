; Fish Lang (.fsh) outline queries for Zed.

(function_declaration
  "function" @context
  name: (identifier) @name) @item

(generator_function_declaration
  "function" @context
  name: (identifier) @name) @item

(macro_declaration
  "macro" @context
  (function_declaration
    name: (identifier) @name)) @item

(class_declaration
  "class" @context
  name: (type_identifier) @name) @item

(abstract_class_declaration
  "class" @context
  name: (type_identifier) @name) @item

(interface_declaration
  "interface" @context
  name: (type_identifier) @name) @item

(enum_declaration
  "enum" @context
  name: (identifier) @name) @item

(type_alias_declaration
  "type" @context
  name: (type_identifier) @name) @item

(method_definition
  name: (property_identifier) @name) @item
