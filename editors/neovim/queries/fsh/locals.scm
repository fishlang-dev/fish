; Fish Lang (.fsh) locals queries.

; Scopes
[
  (program)
  (statement_block)
  (function_declaration)
  (generator_function_declaration)
  (function_expression)
  (generator_function)
  (arrow_function)
  (method_definition)
  (macro_declaration)
  (class_declaration)
  (class)
  (for_statement)
  (for_in_statement)
  (while_statement)
  (do_statement)
  (catch_clause)
  (match_arm)
  (comptime_statement)
  (unsafe_statement)
  (unsafe_expression)
] @local.scope

; Definitions
(variable_declarator
  name: (identifier) @local.definition)

(required_parameter
  pattern: (identifier) @local.definition)

(optional_parameter
  pattern: (identifier) @local.definition)

(arrow_function
  parameter: (identifier) @local.definition)

(function_declaration
  name: (identifier) @local.definition)

(generator_function_declaration
  name: (identifier) @local.definition)

(class_declaration
  name: (type_identifier) @local.definition)

(interface_declaration
  name: (type_identifier) @local.definition)

(enum_declaration
  name: (identifier) @local.definition)

(type_alias_declaration
  name: (type_identifier) @local.definition)

(import_specifier
  name: (identifier) @local.definition)

(import_specifier
  alias: (identifier) @local.definition)

; References
(identifier) @local.reference
