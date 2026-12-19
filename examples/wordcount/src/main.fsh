// Counts the words read from standard input and prints the five most common, most common first.
async function main() {
  const text = await stdin.text();
  let counts = new Map<string, i64>();
  for (const word of text.toLowerCase().split(/[^a-z']+/)) {
    if (word === "") continue;
    counts.set(word, (counts.get(word) ?? 0) + 1);
  }
  let ranked = [...counts.entries()];
  ranked.sort((a, b) => (a[1] !== b[1] ? b[1] - a[1] : a[0] < b[0] ? -1 : 1));
  for (const [word, n] of ranked.slice(0, 5)) console.log(`${n} ${word}`);
}
