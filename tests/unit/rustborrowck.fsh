// tests/programs/rustborrowck.fsh translates Rust's borrow-checker tests into Fish. Each case must
// give rustc's verdict on the original, or name the entry of docs/spec/memory.md's ledger of
// divergences it follows from; the ledger names only entries some case uses, and few cases diverge.
import { join } from "std:path";
import { read, root, same } from "./support.fsh";

type Case = {
  name: string;
  rust: string;
  rustc: string;
  fish: string;
  divergence: string;
};

function directive(line: string, key: string): string {
  return line.startsWith(`// ${key}: `)
    ? line.slice((key.length as i64) + 5).trim()
    : "";
}

// Each case of the program file: rustc's verdict from its `// rust:` line, Fish's from whether it
// states an `// error:`, and the ledger entry it names, if any.
function casesOf(src: string): Case[] {
  let out: Case[] = [];
  for (const line of src.split("\n")) {
    const name = directive(line, "case");
    if (name !== "") {
      out.push({ name, rust: "", rustc: "", fish: "accepts", divergence: "" });
      continue;
    }
    if (out.length === 0) continue;
    const i = out.length - 1;
    const rust = directive(line, "rust");
    if (rust !== "") {
      const words = rust.split(" ");
      out[i]!.rust = words[0]!;
      out[i]!.rustc = words.length === 2 ? words[1]! : "";
    }
    if (directive(line, "error") !== "") out[i]!.fish = "rejects";
    const d = directive(line, "divergence");
    if (d !== "") out[i]!.divergence = d;
  }
  return out;
}

// The ids of the ledger's entries, its `` - `<id>`: `` lines after the heading.
function ledgerOf(chapter: string): string[] {
  const at = chapter.indexOf("\n## Divergences from rustc\n");
  if (at < 0) return [];
  let out: string[] = [];
  for (const line of chapter.slice(at).split("\n")) {
    const m = /^- `([a-z0-9-]+)`: /.exec(line);
    if (m !== null) out.push(m[1]!);
  }
  return out;
}

// What is wrong between the cases and the ledger, one line each.
function problems(cases: Ref<Case[]>, ledger: Ref<string[]>): string[] {
  let out: string[] = [];
  let diverging = 0;
  for (const c of cases) {
    if (
      !c.rust.startsWith("tests/ui/") ||
      (c.rustc !== "accepts" && c.rustc !== "rejects")
    )
      out.push(`${c.name}: no '// rust: tests/ui/<path> accepts|rejects' line`);
    if (c.divergence !== "") diverging++;
    if (c.rustc === c.fish && c.divergence !== "")
      out.push(`${c.name}: gives rustc's verdict, so it names no divergence`);
    if (c.rustc !== "" && c.rustc !== c.fish && c.divergence === "")
      out.push(
        `${c.name}: rustc ${c.rustc} it and Fish doesn't, with no '// divergence:' naming why`,
      );
    if (c.divergence !== "" && !ledger.includes(c.divergence))
      out.push(
        `${c.name}: the divergence '${c.divergence}' is not in the ledger`,
      );
  }
  for (const id of ledger)
    if (!cases.some((c) => c.divergence === id))
      out.push(`the ledger's '${id}' is named by no case`);
  if (diverging * 10 > (cases.length as i64))
    out.push(
      `${diverging} of ${cases.length} cases diverge from rustc, more than one in ten`,
    );
  return out;
}

test("every translated case gives rustc's verdict or names a ledger entry, and few diverge", () => {
  const cases = casesOf(
    read(join(root(), "tests", "programs", "rustborrowck.fsh")),
  );
  const ledger = ledgerOf(read(join(root(), "docs", "spec", "memory.md")));
  assert(cases.length >= 40, `only ${cases.length} translated cases`);
  same(
    problems(cases, ledger).join("\n"),
    "",
    "what is wrong between the translations and the ledger",
  );
});

test("a case differing from rustc without a ledger entry, an unused entry and too many divergences are problems", () => {
  const src =
    "// case: a\n// rust: tests/ui/borrowck/a.rs rejects\n// error: x\n// case: b\n// rust: tests/ui/borrowck/b.rs rejects\n// expect: 1\n// case: c\n// rust: tests/ui/nll/c.rs accepts\n// divergence: odd\n// expect: 1\n// case: d\n// expect: 1\n";
  const cases = casesOf(src);
  same(
    cases
      .map((c) => `${c.name} ${c.rustc} ${c.fish} ${c.divergence}`)
      .join("|"),
    "a rejects rejects |b rejects accepts |c accepts accepts odd|d  accepts ",
    "the cases",
  );
  const ledger = ledgerOf(
    "### memory.x\n\n- `not-here`: no.\n\n## Divergences from rustc\n\nWhy.\n\n- `odd`: one.\n- `unused`: two.\n",
  );
  same(ledger.join("|"), "odd|unused", "the ledger");
  same(
    problems(cases, ledger).join("\n"),
    "b: rustc rejects it and Fish doesn't, with no '// divergence:' naming why\nc: gives rustc's verdict, so it names no divergence\nd: no '// rust: tests/ui/<path> accepts|rejects' line\nthe ledger's 'unused' is named by no case\n1 of 4 cases diverge from rustc, more than one in ten",
    "the problems",
  );
});
