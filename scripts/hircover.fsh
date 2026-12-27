// Lowers every instance of every program in `tests/programs`, or of the entries named, to its typed
// tree, and reports each fact the check recorded on a node the tree's walk never reached. A
// program that doesn't check is passed over: it has no instances to lower.
//
//   fishc run scripts/hircover.fsh -- [<entry>...]
import { mkdtempSync, readdirSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { programsOf } from "../tests/harness.fsh";
import { buildFor, newCompilation, newSession } from "../src/compilation.fsh";
import { checkedSource } from "../src/queries.fsh";
import { lowerInstance, type HirNode } from "../src/hir.fsh";
import type { InstanceId } from "../src/arenas.fsh";

/** @throws {IoError} */
async function main(): Promise<void> {
  const dir = join(import.meta.dir, "..", "tests", "programs");
  const given = process.argv.slice(2);
  let entries =
    given.length > 0
      ? given
      : readdirSync(dir).filter((e) => !e.startsWith("."));
  entries.sort();
  const tmp = mkdtempSync(join(tmpdir(), "hircover-"));
  let programs: usize = 0;
  let checked: usize = 0;
  let instances: usize = 0;
  let nodes: usize = 0;
  let detached: usize = 0;
  for (const entry of entries) {
    for (const p of programsOf(dir, tmp, entry)) {
      if (p.problem !== "") continue;
      programs++;
      let compilation = newCompilation(newSession());
      compilation.session.build = buildFor(
        compilation.session.build,
        undefined,
        false,
      );
      let looked: string[] = [];
      try {
        const made = checkedSource(compilation, p.file, p.src, false, looked);
        checked++;
        const arenas = made.checked.tables.arenas;
        const count = arenas.instanceCount();
        for (let i: usize = 1; i <= count; i++) {
          const hir = lowerInstance(arenas, i as InstanceId);
          instances++;
          nodes += hir.nodes.length;
          for (const at of hir.detached) {
            const n: Ref<HirNode> = hir.nodes[at]!;
            let facts: string[] = [];
            if (n.type !== undefined) facts.push("type");
            if (n.local !== undefined) facts.push("local");
            if (n.call !== undefined) facts.push("call");
            if (n.setter !== undefined) facts.push("setter");
            if (n.coercion !== undefined) facts.push("coercion");
            if (n.jump !== undefined) facts.push("jump");
            console.log(
              `${p.name}: ${arenas.instanceOf(i as InstanceId)!.symbol}: node ${n.id} off the tree: ${facts.join(", ")}`,
            );
            detached++;
          }
        }
      } catch (e) {
        continue;
      }
    }
  }
  console.log(
    `${programs} programs, ${checked} checked, ${instances} instances, ${nodes} nodes, ${detached} facts off the tree`,
  );
}
