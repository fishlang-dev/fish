; Fish Lang (.fsh) indentation queries for Zed.

(_ "[" "]" @end) @indent
(_ "{" "}" @end) @indent
(_ "(" ")" @end) @indent

(match_arm) @indent
(switch_case) @indent
(switch_default) @indent
(jsx_element
  (jsx_opening_element)
  (jsx_closing_element) @end) @indent
