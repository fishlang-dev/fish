# Fish language specification

This is the normative specification of Fish. A compiler conforms when every program it accepts
behaves as the rules below say, and every program they refuse it refuses. Each chapter states
rules under headings naming them, such as `memory.ownership`; the rule's text is normative.

Each rule lists the golden programs in `tests/programs` that check it, tagged with a
`// spec: <rule> normative` or `// spec: <rule> implementation` line:

- **Normative** programs state what every conforming compiler must give: whether the program
  builds, what it prints, and how it exits. A refusal's wording and a panic's message are
  fishc's, not the rule's: a conforming compiler refuses the program, or exits as a panic does,
  in its own words.
- **Implementation-specific** programs state what fishc chose where a rule leaves a choice open,
  such as what runs while a panic unwinds.

Where the text says a compiler refuses a program, it refuses it while compiling. Where it says a
program panics, the program stops with exit status 101, after flushing what it printed, unless it
was built to abort on a panic, when it ends by `SIGABRT`.

`fishc run scripts/spec.fsh -- --fishc <compiler>` scores a compiler against these programs, per
chapter, normative and implementation-specific apart. The compiler is driven as fishc is: `build
<file> -o <out>`, with `--release` and `--panic=abort` where a program asks for them.
`fishc run scripts/speclinks.fsh` writes each rule's list of programs from their tags.

The [language reference](../reference/README.md) is informative: it shows each feature through
programs and their output, and says nothing a conforming compiler must do.

## Chapters

- [Memory and ownership](memory.md)
- [Errors and panics](errors.md)
