// Declared module boundary checking: extracts the resolved module import graph from a loaded
// program and verifies direct and transitive reachability against each package's `[boundaries]`
// rules in `fish.toml`.
import { relative, sep } from "std:path";
import { CompileError, compileErrors } from "./diag.fsh";
import type { BoundariesConfig, BoundaryLayer } from "./manifest.fsh";
import { specifierOf, type Loaded } from "./modules.fsh";
import { listed } from "./reads.fsh";

// One directed import or re-export edge between two modules inside a package.
export type ModuleEdge = {
  from: string;
  to: string;
  specifier: string;
  start: usize;
  end: usize;
};

// One module in a package's resolved import graph, with the `[boundaries]` layers it matches.
export type ModuleNode = {
  path: string;
  absPath: string;
  layers: string[];
  imports: ModuleEdge[];
};

// The resolved internal module import graph of one package.
export type ModuleGraph = {
  packageDir: string;
  packageName: string;
  nodes: ModuleNode[];
  edges: ModuleEdge[];
};

// One forbidden direct or transitive import path crossing a declared `[boundaries]` rule.
export type BoundaryViolation = {
  packageName: string;
  sourceLayer: string;
  targetLayer: string;
  rule: "allow" | "deny";
  allowed?: string[];
  chain: string[];
  start: usize;
  end: usize;
  message: string;
};

// Combined graph and boundary-check report for `fishc boundaries`.
export type BoundariesReport = {
  ok: boolean;
  graphs: ModuleGraph[];
  violations: BoundaryViolation[];
};

type QueueItem = {
  path: string;
  chain: string[];
  firstStart: usize;
  firstEnd: usize;
};

function isSyntheticModulePath(path: string): boolean {
  return /^(?:std|dts|pkg|rust|build|memory):/.test(path);
}

function normalizedRelPath(pkgDir: string, absPath: string): string {
  const rel = relative(pkgDir, absPath);
  return sep === "/" ? rel : rel.split(sep).join("/");
}

const EMPTY_BOUNDARIES: BoundariesConfig = { layers: [] };

function matchingLayers(
  relPath: string,
  config: Ref<BoundariesConfig>,
): string[] {
  let matched: string[] = [];
  for (const layer of config.layers) {
    if (listed(layer.files, relPath)) matched.push(layer.name);
  }
  return matched;
}

// Builds the structured internal module import graph for the package at `pkgDir` from `loaded`.
export function buildModuleGraph(
  loaded: Ref<Loaded>,
  pkgDir: string,
  pkgName: string,
  config: Ref<BoundariesConfig>,
): ModuleGraph {
  let nodes: ModuleNode[] = [];
  let allEdges: ModuleEdge[] = [];

  for (const m of loaded.modules) {
    if (m.pkg !== pkgDir || isSyntheticModulePath(m.path)) continue;
    const fromRel = normalizedRelPath(pkgDir, m.path);
    const layers = matchingLayers(fromRel, config);
    let imports: ModuleEdge[] = [];
    let seenTargets = new Set<string>();
    for (const s of m.statements) {
      const specifier = specifierOf(s);
      if (specifier === undefined) continue;
      const target = m.targets.get(s);
      if (target === undefined) continue;
      if (target.pkg !== pkgDir || isSyntheticModulePath(target.path)) continue;
      const toRel = normalizedRelPath(pkgDir, target.path);
      if (seenTargets.has(toRel)) continue;
      seenTargets.add(toRel);
      const edge: ModuleEdge = {
        from: fromRel,
        to: toRel,
        specifier: specifier!,
        start: s.start,
        end: s.end,
      };
      imports.push(edge.clone());
      allEdges.push(edge);
    }
    imports.sort((a, b) => (a.to < b.to ? -1 : a.to > b.to ? 1 : 0));
    nodes.push({
      path: fromRel,
      absPath: m.path,
      layers,
      imports,
    });
  }

  nodes.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  allEdges.sort((a, b) =>
    a.from !== b.from
      ? a.from < b.from
        ? -1
        : 1
      : a.to < b.to
        ? -1
        : a.to > b.to
          ? 1
          : 0,
  );
  return {
    packageDir: pkgDir,
    packageName: pkgName,
    nodes,
    edges: allEdges,
  };
}

function violationMessage(
  srcLayer: string,
  dstLayer: string,
  rule: "allow" | "deny",
  allowed: Ref<string[]>,
  chain: Ref<string[]>,
): string {
  const renderedChain = chain.join(" -> ");
  if (rule === "deny") {
    return `module boundary violation: layer '${srcLayer}' may not reach layer '${dstLayer}' (layer '${srcLayer}' denies '${dstLayer}'); import chain: ${renderedChain}`;
  }
  const reason =
    allowed.length === 0
      ? `layer '${srcLayer}' allows no other layers`
      : `layer '${srcLayer}' only allows [${allowed.join(", ")}]`;
  return `module boundary violation: layer '${srcLayer}' may not reach layer '${dstLayer}' (${reason}); import chain: ${renderedChain}`;
}

// Checks every direct and transitive import in `graph` against `config`, using BFS per source
// module so cycles terminate cleanly and every reported violation names a shortest import chain.
export function checkModuleGraph(
  graph: Ref<ModuleGraph>,
  config: Ref<BoundariesConfig>,
): BoundaryViolation[] {
  let layerByName = new Map<string, usize>();
  for (let i: usize = 0; i < config.layers.length; i++) {
    layerByName.set(config.layers[i]!.name, i);
  }
  let nodeByPath = new Map<string, usize>();
  for (let i: usize = 0; i < graph.nodes.length; i++) {
    nodeByPath.set(graph.nodes[i]!.path, i);
  }

  let violations: BoundaryViolation[] = [];
  for (let ni: usize = 0; ni < graph.nodes.length; ni++) {
    const srcNode: Ref<ModuleNode> = graph.nodes[ni]!;
    if (srcNode.layers.length === 0 || srcNode.imports.length === 0) continue;

    for (const srcLayerName of srcNode.layers) {
      const layerIdx = layerByName.get(srcLayerName);
      if (layerIdx === undefined) continue;
      const srcLayer: Ref<BoundaryLayer> = config.layers[layerIdx!]!;
      if (srcLayer.allow === undefined && srcLayer.deny === undefined) continue;

      let visited = new Set<string>();
      visited.add(srcNode.path);
      let queue: QueueItem[] = [];
      for (const e of srcNode.imports) {
        if (visited.has(e.to)) continue;
        visited.add(e.to);
        queue.push({
          path: e.to,
          chain: [srcNode.path, e.to],
          firstStart: e.start,
          firstEnd: e.end,
        });
      }

      let head: usize = 0;
      while (head < queue.length) {
        const item = queue[head]!.clone();
        head++;
        const currIdx = nodeByPath.get(item.path);
        if (currIdx === undefined) continue;
        const currNode: Ref<ModuleNode> = graph.nodes[currIdx!]!;

        for (const dstLayerName of currNode.layers) {
          let violatedRule: "allow" | "deny" | undefined = undefined;
          if (
            srcLayer.deny !== undefined &&
            srcLayer.deny!.includes(dstLayerName)
          ) {
            violatedRule = "deny";
          } else if (
            srcLayer.allow !== undefined &&
            dstLayerName !== srcLayerName &&
            !srcLayer.allow!.includes(dstLayerName)
          ) {
            violatedRule = "allow";
          }
          if (violatedRule !== undefined) {
            const allowedList: string[] =
              srcLayer.allow !== undefined ? [...srcLayer.allow!] : [];
            const msg = violationMessage(
              srcLayerName,
              dstLayerName,
              violatedRule!,
              allowedList,
              item.chain,
            );
            let v: BoundaryViolation = {
              packageName: graph.packageName,
              sourceLayer: srcLayerName,
              targetLayer: dstLayerName,
              rule: violatedRule!,
              chain: [...item.chain],
              start: item.firstStart,
              end: item.firstEnd,
              message: msg,
            };
            if (srcLayer.allow !== undefined) v.allowed = allowedList;
            violations.push(v);
          }
        }

        for (const nextEdge of currNode.imports) {
          if (visited.has(nextEdge.to)) continue;
          visited.add(nextEdge.to);
          let nextChain = [...item.chain];
          nextChain.push(nextEdge.to);
          queue.push({
            path: nextEdge.to,
            chain: nextChain,
            firstStart: item.firstStart,
            firstEnd: item.firstEnd,
          });
        }
      }
    }
  }
  return violations;
}

// Checks every package in `loaded` that declares `[boundaries]` in its `fish.toml`.
export function checkBoundaries(loaded: Ref<Loaded>): BoundaryViolation[] {
  if (loaded.fish === undefined) return [];
  let violations: BoundaryViolation[] = [];
  for (const pkg of loaded.fish!) {
    if (pkg.manifest.boundaries === undefined) continue;
    const graph = buildModuleGraph(
      loaded,
      pkg.dir,
      pkg.manifest.name,
      pkg.manifest.boundaries!,
    );
    for (const v of checkModuleGraph(graph, pkg.manifest.boundaries!))
      violations.push(v.clone());
  }
  return violations;
}

// Enforces `[boundaries]` rules for every package in `loaded`, throwing `E0915` on violation.
/** @throws {CompileError} */
export function enforceBoundaries(loaded: Ref<Loaded>): void {
  const violations = checkBoundaries(loaded);
  if (violations.length === 0) return;
  let errs: CompileError[] = [];
  for (const v of violations) {
    let err = new CompileError("E0915", v.message, v.start, v.end);
    err.sources = [...loaded.sources];
    errs.push(err);
  }
  let combined = errs.length === 1 ? errs.pop()! : compileErrors(errs);
  combined.sources = [...loaded.sources];
  throw combined;
}

// Builds module graphs and evaluates `[boundaries]` rules for all packages in `loaded`.
export function inspectBoundaries(loaded: Ref<Loaded>): BoundariesReport {
  let graphs: ModuleGraph[] = [];
  let violations: BoundaryViolation[] = [];
  if (loaded.fish !== undefined) {
    for (const pkg of loaded.fish!) {
      const hasRules = pkg.manifest.boundaries !== undefined;
      const graph = hasRules
        ? buildModuleGraph(
            loaded,
            pkg.dir,
            pkg.manifest.name,
            pkg.manifest.boundaries!,
          )
        : buildModuleGraph(
            loaded,
            pkg.dir,
            pkg.manifest.name,
            EMPTY_BOUNDARIES,
          );
      if (hasRules) {
        for (const v of checkModuleGraph(graph, pkg.manifest.boundaries!))
          violations.push(v.clone());
      }
      graphs.push(graph);
    }
  }
  return {
    ok: violations.length === 0,
    graphs,
    violations,
  };
}

export function formatBoundariesText(report: Ref<BoundariesReport>): string[] {
  let lines: string[] = [];
  for (const g of report.graphs) {
    lines.push(`package ${g.packageName} (${g.nodes.length} modules, ${g.edges.length} internal imports)`);
    for (const n of g.nodes) {
      const layerTag =
        n.layers.length > 0 ? ` [${n.layers.join(", ")}]` : "";
      lines.push(`  ${n.path}${layerTag}`);
      for (const e of n.imports) {
        lines.push(`    -> ${e.to}`);
      }
    }
  }
  if (report.violations.length === 0) {
    lines.push("boundaries: ok (0 violations)");
  } else {
    lines.push(`boundaries: ${report.violations.length} violation(s)`);
    for (const v of report.violations) {
      lines.push(`  error[E0915]: ${v.message}`);
    }
  }
  return lines;
}

function jsonString(s: string): string {
  return JSON.stringify(s);
}

export function formatBoundariesJson(report: Ref<BoundariesReport>): string {
  let graphParts: string[] = [];
  for (const g of report.graphs) {
    let nodeParts: string[] = [];
    for (const n of g.nodes) {
      const layersJson = n.layers.map((l) => jsonString(l)).join(",");
      let impParts: string[] = [];
      for (const e of n.imports) {
        impParts.push(
          `{"to":${jsonString(e.to)},"specifier":${jsonString(e.specifier)}}`,
        );
      }
      nodeParts.push(
        `{"path":${jsonString(n.path)},"layers":[${layersJson}],"imports":[${impParts.join(",")}]}`,
      );
    }
    let edgeParts: string[] = [];
    for (const e of g.edges) {
      edgeParts.push(
        `{"from":${jsonString(e.from)},"to":${jsonString(e.to)},"specifier":${jsonString(e.specifier)}}`,
      );
    }
    graphParts.push(
      `{"package":${jsonString(g.packageName)},"nodes":[${nodeParts.join(",")}],"edges":[${edgeParts.join(",")}]}`,
    );
  }
  let violParts: string[] = [];
  for (const v of report.violations) {
    const chainJson = v.chain.map((c) => jsonString(c)).join(",");
    const allowedField =
      v.allowed !== undefined
        ? `,"allowed":[${v.allowed!.map((a) => jsonString(a)).join(",")}]`
        : "";
    violParts.push(
      `{"code":"E0915","package":${jsonString(v.packageName)},"sourceLayer":${jsonString(v.sourceLayer)},"targetLayer":${jsonString(v.targetLayer)},"rule":${jsonString(v.rule)}${allowedField},"chain":[${chainJson}],"message":${jsonString(v.message)}}`,
    );
  }
  return `{"ok":${report.ok ? "true" : "false"},"graphs":[${graphParts.join(",")}],"violations":[${violParts.join(",")}]}`;
}
