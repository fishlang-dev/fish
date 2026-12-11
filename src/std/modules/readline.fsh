import { type WriteStream } from "std:process";
import { lines } from "stdin";

// What createInterface takes, as Node's options are written: `input` is process.stdin, which is
// all an interface reads, and `output`, when given, is where a question is written. crlfDelay
// changes nothing, as every line already loses its "\r\n" or "\n".
export type ReadLineOptions<I> = {
  input: I;
  output?: WriteStream;
  crlfDelay?: f64;
};

// Node's readline.Interface over standard input, with its lines read through readLine's buffer,
// so other readers of standard input can be mixed with it.
export class Interface {
  output: WriteStream | null;
  closed: Atomic<i64>;

  constructor(output: WriteStream | null) {
    this.output = output;
    this.closed = new Atomic(0);
  }

  // Writes the query to the output, reads the next line and calls back with it, waiting on this
  // thread as prompt() does, so the callback can close the interface it was asked through. Input
  // that has ended never calls back.
  question(query: string, callback: (answer: string) => void): void {
    assert(
      this.closed.load() === 0,
      "this readline interface was closed, so it can't ask a question; ask before calling close()",
    );
    if (this.output !== null) this.output.write(query);
    const line = __stdinTake(0);
    if (line === null) return;
    let end = line.length;
    if (end > 0 && line[end - 1] === 10) end--;
    if (end > 0 && line[end - 1] === 13) end--;
    callback(new TextDecoder().decode(line.slice(0, end as i64)));
  }

  close(): void {
    this.closed.store(1);
  }

  // What 'for await' over the interface reads: each line of standard input until it ends.
  __lines(): AsyncGenerator<string> {
    return lines();
  }
}

export function createInterface<I>(options: ReadLineOptions<I>): Interface {
  return new Interface(options.output ?? null);
}
