import { readFileSync } from "node:fs";

// `search <word> <file>...`: each line of each file holding the word, with its file and line
// number, as grep -n does. Exits 1 when no line matched, and 2 on a bad argument or file.
function main() {
  const args = process.argv.slice(2);
  if (args.length < 2) {
    console.error("usage: search <word> <file>...");
    process.exit(2);
  }
  const word = args[0]!;
  let found = 0;
  for (const file of args.slice(1)) {
    let text = "";
    try {
      text = readFileSync(file, "utf8");
    } catch (e) {
      console.error(`search: can't read ${file}: ${e.message}`);
      process.exit(2);
    }
    const lines = text.split("\n");
    for (let i = 0; i < lines.length; i++) {
      if (!lines[i]!.includes(word)) continue;
      console.log(`${file}:${i + 1}:${lines[i]!}`);
      found++;
    }
  }
  if (found === 0) process.exit(1);
}
