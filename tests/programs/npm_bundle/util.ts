enum Level { Low, High }
interface Shouted { text: string }
export function shout(s: string): string {
  const out: Shouted = { text: s.toUpperCase() + "!".repeat(Level.High) };
  return out.text;
}
