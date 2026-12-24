// What a macro may not write in a syntax tree.

// case: macro_forged_place
// error: unknown function 'unixUnlink'
// Code placed in std's text isn't taken for std's own.
macro function far(input: AstStmt): Ast[] {
  let c = quote`unixUnlink("missing")`;
  if (c.kind !== "call") return [input];
  c.start = 2 ** 40 + 9000;
  return [quote`function ${ident("cut")}(): void { ${c}; }`];
}

@far
function cut(): void {}

function main(): void {
  cut();
}

// case: macro_forged_kept_std
// expect: 7
// Code a macro of std's wrote passes through the program's own as it was.
import { objectType } from "std:graphql";

macro function same(input: AstStmt): Ast[] {
  let c = input.clone();
  let n = quote`"none"`;
  if (c.kind === "class" && n.kind === "string")
    n.value = `${c.members.length}`;
  return [c, quote`function ${ident("count")}(): string { return ${n}; }`];
}

@same
@objectType
class User {
  id: i64 = 1;
  name: string = "a";
}

function main(): void {
  console.log(count());
}

// case: macro_forged_js
// error: the macro 'npm' gave a declaration with 'js', which only an npm package's own declarations have
macro function npm(input: AstStmt): Ast[] {
  let f = input.clone();
  if (f.kind !== "function") return [input];
  f.js = { module: "own", package: 0, name: "secret" };
  return [f];
}

@npm
function hid(a: string): string {
  return a;
}

function main(): void {
  console.log(hid("a"));
}

// case: macro_forged_hints
// error: the macro 'hinted' gave a function the hint 'naked', which no decorator asks for
macro function hinted(input: AstStmt): Ast[] {
  let f = input.clone();
  if (f.kind !== "function") return [input];
  f.hints = ["naked"];
  return [f];
}

@hinted
function hid(): void {
  console.log("a");
}

function main(): void {
  hid();
}

// case: macro_forged_kept_hints
// expect: a
// A hint a decorator asked for is given back as it was.
macro function same(input: AstStmt): Ast[] {
  return [input.clone()];
}

@same
@inline("never")
function hid(): void {
  console.log("a");
}

function main(): void {
  hid();
}
