; Fish Lang (.fsh) text-object queries for Zed.

(function_declaration
  body: (statement_block "{" (_)* @function.inside "}")) @function.around

(generator_function_declaration
  body: (statement_block "{" (_)* @function.inside "}")) @function.around

(function_expression
  body: (statement_block "{" (_)* @function.inside "}")) @function.around

(arrow_function
  body: (statement_block "{" (_)* @function.inside "}")) @function.around

(method_definition
  body: (statement_block "{" (_)* @function.inside "}")) @function.around

(macro_declaration
  (function_declaration
    body: (statement_block "{" (_)* @function.inside "}"))) @function.around

(class_declaration
  body: (class_body "{" (_)* @class.inside "}")) @class.around

(interface_declaration
  body: (interface_body "{" (_)* @class.inside "}")) @class.around

(enum_declaration
  body: (enum_body "{" (_)* @class.inside "}")) @class.around

(comment)+ @comment.around
