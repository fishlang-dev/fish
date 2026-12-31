; Fish Lang (.fsh) syntax highlighting queries.
; Covers TypeScript, JSX, and Fish's own forms in one self-contained file.

; Comments
[
  (comment)
  (html_comment)
] @comment

; Literals
[
  (string)
  (template_string)
] @string

(escape_sequence) @string.escape
(regex) @string.regexp
(number) @number

[
  (true)
  (false)
] @boolean

[
  (null)
  (undefined)
] @constant.builtin

; Variables and built-in bindings
(identifier) @variable

[
  (this)
  (super)
  (topic)
  (wildcard_pattern)
] @variable.builtin

((identifier) @constant
  (#match? @constant "^[A-Z][A-Z0-9_]*$"))

(shorthand_property_identifier) @property
(shorthand_property_identifier_pattern) @variable
(property_identifier) @property
(private_property_identifier) @property

; Parameters
(required_parameter
  pattern: (identifier) @variable.parameter)

(optional_parameter
  pattern: (identifier) @variable.parameter)

(arrow_function
  parameter: (identifier) @variable.parameter)

; Types
(type_identifier) @type
(predefined_type) @type.builtin

((type_identifier) @type.builtin
  (#any-of? @type.builtin
    "i8" "i16" "i32" "i64" "i128" "isize"
    "u8" "u16" "u32" "u64" "u128" "usize"
    "f32" "f64"
    "Ref" "Mut" "Dyn" "Option" "Rc" "Lock" "Atomic" "Cell" "FixedArray"))

((identifier) @constructor
  (#any-of? @constructor "Some" "None"))

; Enum variants and match patterns
(enum_variant
  name: (property_identifier) @constructor)

(variant_pattern
  name: (identifier) @constructor)

(variant_pattern
  member: (property_identifier) @constructor)

; Functions and methods
(function_declaration
  name: (identifier) @function)

(generator_function_declaration
  name: (identifier) @function)

(function_expression
  name: (identifier) @function)

(generator_function
  name: (identifier) @function)

(function_signature
  name: (identifier) @function)

(method_definition
  name: (property_identifier) @function.method)

(method_signature
  name: (property_identifier) @function.method)

(abstract_method_signature
  name: (property_identifier) @function.method)

(call_expression
  function: (identifier) @function.call)

(call_expression
  function: (member_expression
    property: (property_identifier) @function.method.call))

(new_expression
  constructor: (identifier) @constructor)

(decorator
  "@" @attribute)

; JSX
(jsx_opening_element
  name: (identifier) @tag)

(jsx_closing_element
  name: (identifier) @tag)

(jsx_self_closing_element
  name: (identifier) @tag)

(jsx_attribute
  (property_identifier) @attribute)

; Keywords
[
  "as"
  "async"
  "await"
  "class"
  "const"
  "debugger"
  "declare"
  "default"
  "delete"
  "enum"
  "export"
  "extends"
  "from"
  "function"
  "get"
  "implements"
  "import"
  "in"
  "infer"
  "instanceof"
  "interface"
  "is"
  "keyof"
  "let"
  "module"
  "namespace"
  "new"
  "of"
  "readonly"
  "require"
  "satisfies"
  "set"
  "static"
  "type"
  "typeof"
  "var"
  "void"
  "with"
] @keyword

[
  "if"
  "else"
  "switch"
  "case"
  "match"
] @keyword.conditional

[
  "for"
  "while"
  "do"
  "break"
  "continue"
] @keyword.repeat

[
  "return"
  "yield"
] @keyword.return

[
  "try"
  "catch"
  "finally"
  "throw"
  "throws"
] @keyword.exception

[
  "abstract"
  "accessor"
  "comptime"
  "macro"
  "move"
  "override"
  "private"
  "protected"
  "public"
  "unsafe"
] @keyword.modifier

(using_declaration
  kind: "using" @keyword)

(using_declaration
  await: "await" @keyword)

; Operators
[
  "+"
  "-"
  "*"
  "/"
  "%"
  "**"
  "++"
  "--"
  "="
  "+="
  "-="
  "*="
  "/="
  "%="
  "**="
  "=="
  "==="
  "!="
  "!=="
  "<"
  "<="
  ">"
  ">="
  "&&"
  "||"
  "??"
  "&&="
  "||="
  "??="
  "!"
  "&"
  "|"
  "^"
  "~"
  "<<"
  ">>"
  ">>>"
  "&="
  "|="
  "^="
  "<<="
  ">>="
  ">>>="
  "=>"
  "|>"
  "?"
  "?."
  "..."
] @operator

; Punctuation
[
  "("
  ")"
  "["
  "]"
  "{"
  "}"
] @punctuation.bracket

[
  ","
  "."
  ":"
  ";"
] @punctuation.delimiter

(template_substitution
  "${" @punctuation.special
  "}" @punctuation.special)
