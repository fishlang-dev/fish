// A file imported with { type: "text" } is a string constant of its contents, and one imported
// with { type: "bytes" } a u8[] constant of its bytes, both embedded while compiling. A file
// imported as text and as bytes is two values.
// expect: 25 2
// expect: hello, world
// expect: 4 0 1 255 127
// expect: 25
import greeting from "./greeting.txt" with { type: "text" };
import data from "./data.bin" with { type: "bytes" };
import raw from "./greeting.txt" with { type: "bytes" };

function main() {
  const lines = greeting.split("\n");
  console.log(greeting.length, lines.length - 1);
  console.log(lines[0]!);
  console.log(data.length, data[0]!, data[1]!, data[2]!, data[3]!);
  console.log(raw.length);
}
