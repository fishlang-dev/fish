export class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("close", this.name);
  }
}
export const {
  log,
  list: [first],
} = { log: new Res("log"), list: [new Res("first")] };
