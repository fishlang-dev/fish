; Fish Lang (.fsh) indentation queries for Neovim (nvim-treesitter).

[
  (statement_block)
  (class_body)
  (interface_body)
  (enum_body)
  (switch_body)
  (switch_case)
  (switch_default)
  (match_expression)
  (match_arm)
  (comptime_statement)
  (unsafe_statement)
  (unsafe_expression)
  (object)
  (object_pattern)
  (object_match_pattern)
  (object_type)
  (array)
  (array_pattern)
  (array_match_pattern)
  (tuple_type)
  (arguments)
  (formal_parameters)
  (type_parameters)
  (type_arguments)
  (parenthesized_expression)
  (jsx_element)
  (pipe_expression)
  (ternary_expression)
] @indent.begin

[
  "}"
  "]"
  ")"
] @indent.branch

[
  "}"
  "]"
  ")"
] @indent.end

(jsx_closing_element) @indent.branch
(jsx_closing_element) @indent.end

[
  (comment)
  (template_string)
] @indent.auto
