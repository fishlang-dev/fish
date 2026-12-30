export type Options = {
  /** Who to greet. */
  name?: string;
  /** Repeat the greeting this many times. */
  count?: u16;
  /** Print the greeting in upper case. */
  shout: boolean;
  /** Extra words added after the greeting. */
  positionals: string[];
};

export function formatGreeting(options: Ref<Options>): string {
  const target = options.name ?? "world";
  const extra =
    options.positionals.length > 0 ? " " + options.positionals.join(" ") : "";
  const base = `Hello, ${target}!${extra}`;
  const line = options.shout ? base.toUpperCase() : base;
  const times = (options.count ?? 1) as i64;
  let lines: string[] = [];
  for (let i: i64 = 0; i < times; i++) lines.push(line.clone());
  return lines.join("\n");
}
