; Fish Lang (.fsh) text-object queries.

; Functions and methods
(function_declaration
  body: (statement_block) @function.inner) @function.outer

(generator_function_declaration
  body: (statement_block) @function.inner) @function.outer

(function_expression
  body: (statement_block) @function.inner) @function.outer

(generator_function
  body: (statement_block) @function.inner) @function.outer

(arrow_function
  body: (_) @function.inner) @function.outer

(method_definition
  body: (statement_block) @function.inner) @function.outer

(macro_declaration
  (function_declaration
    body: (statement_block) @function.inner)) @function.outer

; Classes, interfaces, and enums
(class_declaration
  body: (class_body) @class.inner) @class.outer

(abstract_class_declaration
  body: (class_body) @class.inner) @class.outer

(class
  body: (class_body) @class.inner) @class.outer

(interface_declaration
  body: (interface_body) @class.inner) @class.outer

(enum_declaration
  body: (enum_body) @class.inner) @class.outer

; Parameters and arguments
(formal_parameters
  (required_parameter) @parameter.inner) @parameter.outer

(formal_parameters
  (optional_parameter) @parameter.inner) @parameter.outer

(arguments
  (_) @parameter.inner)

; Conditionals and match expressions
(if_statement
  consequence: (_) @conditional.inner) @conditional.outer

(switch_statement
  body: (switch_body) @conditional.inner) @conditional.outer

(match_expression) @conditional.outer

(match_arm
  body: (_) @conditional.inner) @conditional.outer

(ternary_expression) @conditional.outer

; Loops
(for_statement
  body: (_) @loop.inner) @loop.outer

(for_in_statement
  body: (_) @loop.inner) @loop.outer

(while_statement
  body: (_) @loop.inner) @loop.outer

(do_statement
  body: (_) @loop.inner) @loop.outer

; Calls
(call_expression
  arguments: (arguments) @call.inner) @call.outer

; Blocks (including comptime and unsafe blocks)
(statement_block) @block.outer

(comptime_statement
  body: (statement_block) @block.inner) @block.outer

(unsafe_statement
  body: (statement_block) @block.inner) @block.outer

(unsafe_expression
  body: (_) @block.inner) @block.outer

; Comments
(comment) @comment.outer
